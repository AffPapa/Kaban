import Foundation
import Network
import WebKit

/// Реестр хранилищ WebKit: один экземпляр WKWebsiteDataStore на профиль (правило плана 4.3).
/// Прокси назначается хранилищу ДО создания первой вкладки; смена прокси пересоздаёт хранилище.
///
/// Реестр же ведёт счёт запаса WebKit (`StoreBudget`): сколько РАЗНЫХ хранилищ профилей заведено с тех пор, как
/// сменился сетевой процесс WebKit. Чтобы процесс мог смениться без перезапуска программы, хранилище, которым никто
/// не пользуется, реестр через пару минут отпускает (`sweep`).
@MainActor
final class DataStoreRegistry {
    private var stores: [UUID: WKWebsiteDataStore] = [:]       // ключ — store_uuid профиля
    private var privateStores: [UUID: WKWebsiteDataStore] = [:]
    /// Ключ прокси, который сейчас стоит у хранилища частной сессии («» — без прокси).
    private var privateProxyKey: [UUID: String] = [:]
    func appliedPrivateProxyKey(_ sessionID: UUID) -> String? { privateProxyKey[sessionID] }
    private var appliedProxyKey: [UUID: String] = [:]

    // MARK: Счёт запаса WebKit

    private struct WeakStore { weak var store: WKWebsiteDataStore?; var uuid: UUID? }
    /// Все выданные хранилища (и частных окон тоже) — чтобы знать, жив ли хоть кто-то.
    private var handedOut: [WeakStore] = []
    /// Когда хранилище профиля последний раз спрашивали.
    private var askedAt: [UUID: Date] = [:]
    /// Разные хранилища профилей, заведённые с последней смены сетевого процесса WebKit.
    private var seen: Set<UUID> = []
    /// Из них заведённые уже за порогом: у этих профилей сайты могут не запоминать данные.
    private var late: Set<UUID> = []
    /// С какого момента в программе нет ни хранилищ, ни окон.
    private var emptySince: Date?
    private var timer: Timer?

    /// Сколько раз за запуск заводилось новое для сетевого процесса хранилище (не обнуляется; для сторожа тестов).
    private(set) var storesCreatedThisLaunch = 0
    /// Сколько раз счёт обнулялся (сетевой процесс WebKit сменился без перезапуска программы).
    private(set) var budgetResets = 0

    /// Наибольший счёт за запуск (для сторожа тестов).
    private(set) var budgetPeak = 0

    private static let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    // Подменяется в тестах: часы, порог, есть ли окна, работает ли проверка по таймеру, чем заводится хранилище.
    var now: () -> Date = { Date() }
    /// Под XCTest порога нет, пока тест сам его не поставит: остальные тесты не меняются (как `AutoWarm.armed`).
    var threshold = DataStoreRegistry.underTests ? Int.max : StoreBudget.threshold
    var hasWindows: () -> Bool = { !BrowserApp.shared.windows.controllers.isEmpty }
    /// Под XCTest таймера нет — тесты зовут `sweep()` сами (как у остальных автоматов).
    var sweepsByTimer = !DataStoreRegistry.underTests
    var makeStore: (UUID) -> WKWebsiteDataStore = { WKWebsiteDataStore(forIdentifier: $0) }
    var privateSessionHasWindow: (UUID) -> Bool = { sid in
        BrowserApp.shared.windows.controllers.contains { $0.ref == .privateSession(sid) }
    }
    /// Чьи выданные хранилища ещё живы (nil — частное окно): для разбора, кто не отпускает хранилище.
    var aliveHandedOutUUIDs: [UUID?] { handedOut.filter { $0.store != nil }.map(\.uuid) }

    /// Разных хранилищ профилей с последней смены сетевого процесса.
    var budgetUsed: Int { seen.count }
    /// Порог достигнут: новых профилей автоматы не открывают.
    var isOverBudget: Bool { seen.count >= threshold }
    /// Можно ли открыть профиль, не тратя запас сверх порога: уже знакомое хранилище — всегда.
    /// `reserve` — запас сверх порога для чатов Telegram: они открываются, когда профили уже просят перезапуск.
    func canOpen(_ uuid: UUID, reserve: Int = 0) -> Bool { seen.contains(uuid) || seen.count - reserve < threshold }
    /// Хранилище заведено за порогом.
    func isLate(_ uuid: UUID) -> Bool { late.contains(uuid) }
    /// Хранилище уже в счёте: открыть этот профиль ещё раз запас не тратит.
    func isCounted(_ uuid: UUID) -> Bool { seen.contains(uuid) }
    /// Сколько ещё незнакомых профилей можно открыть до порога.
    var budgetLeft: Int { max(0, threshold - seen.count) }
    /// Счёт обнулится сам, когда закончатся идущие проходы: ни окон, ни рабочих чатов в программе нет.
    var budgetResetsItself: Bool { !hasWindows() && !WorkChatsModel.shared.holdsStores }

    /// Хранилище постоянного профиля. proxy == nil → без прокси.
    func store(forStoreUUID uuid: UUID, proxy: ProxyEndpoint?) -> WKWebsiteDataStore {
        let key = proxy?.cacheKey ?? ""
        askedAt[uuid] = now()
        if late.contains(uuid) { announce(uuid) }   // новое окно профиля за порогом — полоска и в нём
        if let s = stores[uuid], appliedProxyKey[uuid] == key { return s }
        let s = stores[uuid] ?? create(uuid)
        apply(proxy: proxy, to: s)
        stores[uuid] = s
        appliedProxyKey[uuid] = key
        return s
    }

    private func create(_ uuid: UUID) -> WKWebsiteDataStore {
        let s = makeStore(uuid)
        track(s, uuid: uuid)
        if seen.insert(uuid).inserted {
            storesCreatedThisLaunch += 1
            budgetPeak = max(budgetPeak, seen.count)
            let wasOver = seen.count - 1 >= threshold
            if seen.count > threshold { late.insert(uuid); announce(uuid) } else if isOverBudget != wasOver { announce(nil) }
            StoreBudget.counted()   // счётчик «Открыто с запуска: N из 150» в пульте
        }
        return s
    }

    private func track(_ s: WKWebsiteDataStore, uuid: UUID? = nil) {
        handedOut.removeAll { $0.store == nil }
        handedOut.append(WeakStore(store: s, uuid: uuid))
        emptySince = nil
        if sweepsByTimer, timer == nil {
            timer = .common(StoreBudget.sweepEvery, slack: StoreBudget.sweepEvery / 4) { [weak self] in self?.sweep() }
        }
    }

    /// Сообщить окнам и пульту на следующем витке: окно, ради которого хранилище заведено, уже будет в списке окон.
    private func announce(_ uuid: UUID?) {
        DispatchQueue.main.async {
            if let uuid { StoreBudgetNotice.show(storeUUID: uuid) }
            StoreBudget.changed(uuid)
        }
    }

    /// Хранилище частной сессии живёт, пока открыто её окно, а запись прокси за это время могут поправить (другой
    /// адрес или порт) или удалить: прокси хранилища сверяется при каждом вопросе, как у профилей, — иначе страницы
    /// шли бы через прежний сервер, а значки и подсказки — через новый.
    func privateStore(_ sessionID: UUID, proxy: ProxyEndpoint?) -> WKWebsiteDataStore {
        let key = proxy?.cacheKey ?? ""
        if let s = privateStores[sessionID] {
            if privateProxyKey[sessionID] != key { apply(proxy: proxy, to: s); privateProxyKey[sessionID] = key }
            return s
        }
        let s = WKWebsiteDataStore.nonPersistent()
        track(s)
        apply(proxy: proxy, to: s)
        privateStores[sessionID] = s
        privateProxyKey[sessionID] = key
        return s
    }

    func endPrivateSession(_ sessionID: UUID) { privateStores[sessionID] = nil; privateProxyKey[sessionID] = nil }

    func hasLiveStore(_ uuid: UUID) -> Bool { stores[uuid] != nil }
    /// Уже заведённое хранилище профиля — как есть: без нового контекста вкладки, без проверки прокси и без счёта «спросили».
    func liveStore(_ uuid: UUID) -> WKWebsiteDataStore? { stores[uuid] }

    /// Сколько хранилищ профилей реестр держит сейчас.
    var liveStoreCount: Int { stores.count }

    /// Отпустить хранилище (перед удалением профиля или сменой прокси — все вкладки уже закрыты).
    func release(_ uuid: UUID) {
        stores[uuid] = nil
        appliedProxyKey[uuid] = nil
    }

    /// Отпустить хранилища, которыми никто не пользуется, и обнулить счёт, если сетевой процесс WebKit сменился.
    ///
    /// «Никто не пользуется» проверяется честно: реестр на миг убирает свою ссылку; хранилище держит вкладка, прогрев,
    /// мессенджер или окно куки — оно остаётся живым, и ссылка возвращается на место (для них ничего не меняется).
    /// Хранилище, которое спрашивали недавно, не трогаем: разовые действия с куки держат его только на время вызова.
    func sweep(idleAfter: TimeInterval = StoreBudget.idleRelease) {
        let t = now()
        for uuid in Array(stores.keys) where t.timeIntervalSince(askedAt[uuid] ?? .distantPast) >= idleAfter {
            weak let probe = stores[uuid]
            stores[uuid] = nil
            if let still = probe { stores[uuid] = still } else { appliedProxyKey[uuid] = nil; askedAt[uuid] = nil }
        }
        // Хранилище частной сессии, у которой нет ни одного окна и которое никто не держит, — тоже отпускаем
        // (окно сессии так и не открылось). Пока у сессии есть окно, её хранилище не трогаем никогда.
        for sid in Array(privateStores.keys) where !privateSessionHasWindow(sid) {
            weak let probe = privateStores[sid]
            privateStores[sid] = nil
            if let still = probe { privateStores[sid] = still }
        }
        handedOut.removeAll { $0.store == nil }
        guard handedOut.isEmpty, !hasWindows() else { emptySince = nil; return }
        guard let since = emptySince else { emptySince = t; return }
        guard t.timeIntervalSince(since) >= StoreBudget.resetQuiet else { return }
        timer?.invalidate(); timer = nil
        guard !seen.isEmpty else { return }
        seen = []; late = []
        budgetResets += 1
        StoreBudgetNotice.hideAll()
        StoreBudget.changed()
        RobotQueue.shared.pump()   // проходы, ждавшие запаса, идут дальше
    }

    func apply(proxy: ProxyEndpoint?, to store: WKWebsiteDataStore) {
        store.proxyConfigurations = proxy.map { [$0.makeConfiguration()] } ?? []
    }

    static func removeStore(_ uuid: UUID) async throws {
        try await WKWebsiteDataStore.remove(forIdentifier: uuid)
    }

    static func allStoreIdentifiers() async -> [UUID] {
        await WKWebsiteDataStore.allDataStoreIdentifiers
    }
}
