import AppKit
import IOKit.ps

/// «Сон с пробуждением»: спящая вкладка мессенджера или сайта с уведомлениями раз в четверть часа ненадолго
/// просыпается, обновляет число непрочитанного и снова засыпает. Иначе вкладка, которую вернули при запуске и ещё
/// не открывали, или усыплённая при нехватке памяти, молчала бы о новых сообщениях.
///
/// Не будим: в запертом Kaban, при почти севшей батарее, в режиме экономии энергии и на перегретом Mac, у профиля
/// с неработающим прокси, у профиля, которому обслуживание запрещено, и в частных окнах. Одновременно — не больше
/// двух вкладок, новые — раз в минуту: сотня мессенджеров проверяется реже, а не все сразу. Круг растёт вместе с числом
/// наблюдаемых вкладок (`effectivePeriod`), чтобы очередь пустела и Mac отдыхал; у профиля на платном прокси
/// (у прокси указано «оплачен до») круг экономный — раз в час, если включить `thriftyOnPaid` в настройках (по умолчанию выключено: сообщения иначе придут с задержкой).
@MainActor
final class SleepWatch {
    static let shared = SleepWatch()

    nonisolated static let period: TimeInterval = 15 * 60
    /// У профиля с экономией трафика — реже: каждое пробуждение загружает страницу через его прокси.
    nonisolated static let thriftyPeriod: TimeInterval = 60 * 60
    /// Сколько очереди стоит одна наблюдаемая вкладка: проверки начинаются раз в минуту по две (30 с на вкладку), с запасом на
    /// передышку — Mac не занят проверками всё время. Круг не короче `число вкладок × perWatchedTab` (KK40).
    nonisolated static let perWatchedTab: TimeInterval = 45
    /// Круг не растёт сверх этого срока, как бы много вкладок ни было.
    nonisolated static let longestPeriod: TimeInterval = 4 * 3600
    /// Включён ли «экономный» круг по умолчанию для профилей на платном прокси (с отметкой «оплачен до»); выбрал человек — не меняется.
    nonisolated static let thriftyOnPaidKey = "sleepThriftyOnPaid"
    static let atOnce = 2
    /// Сколько ждать после загрузки: число появилось и не меняется; числа нет; числа нет, а раньше было
    /// (мессенджер мог просто не успеть соединиться — прежнее число зря не стираем).
    static let steady: TimeInterval = 3, settle: TimeInterval = 12, settleAfterCount: TimeInterval = 25
    /// Дольше этого вкладку бодрствующей не держим.
    static let limit: TimeInterval = 60
    nonisolated static let lowBattery = 20

    // Подменяется в тестах.
    var now: () -> Date = { Date() }
    var pause: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
    var isLocked: () -> Bool = { KabanLock.shared.isLocked }
    var hasPower: () -> Bool = { SleepWatch.macHasPower() }
    var isWatchedTab: (BrowserTab, Set<String>) -> Bool = { SleepWatch.isWatched($0, ownHosts: $1) }

    /// Когда вкладку проверяли последний раз (или впервые увидели спящей).
    private var checkedAt: [UUID: Date] = [:]
    private(set) var running: Set<UUID> = []

    /// То, что решает, пора ли будить (без самой вкладки — для проверки правила).
    struct Facts: Equatable {
        var asleep = true
        var watched = true
        var privateWindow = false
        var selected = false
        var proxyDown = false
        var upkeepOff = false
        var thrifty = false
        var checkedAt: Date
    }

    /// Круг проверок: прежний срок, а когда наблюдаемых вкладок так много, что очередь за него не пустеет, — длиннее,
    /// по минуте на вкладку без четверти (круглое число минут). Меньше прежнего срока не бывает.
    nonisolated static func effectivePeriod(base: TimeInterval, watched: Int) -> TimeInterval {
        let need = (Double(watched) * perWatchedTab / 60).rounded(.up) * 60
        return max(base, min(need, longestPeriod))
    }

    /// `watched` — сколько вкладок наблюдается сейчас (0 — без поправки на очередь).
    nonisolated static func isDue(_ f: Facts, now: Date, watched: Int = 0) -> Bool {
        guard f.asleep, f.watched, !f.privateWindow, !f.selected, !f.proxyDown, !f.upkeepOff else { return false }
        return now.timeIntervalSince(f.checkedAt) >= effectivePeriod(base: f.thrifty ? thriftyPeriod : period, watched: watched)
    }

    /// «Следим за N вкладками, круг M минут» — для строки в пульте. Обновляется каждую минуту.
    private(set) var circle: (watched: Int, minutes: Int) = (0, Int(period / 60))

    /// Экономный круг для профилей на платном прокси (с отметкой «оплачен до»). По умолчанию включён; «0» в настройках — выключен.
    var thriftyOnPaid: Bool {
        get { BrowserApp.shared.database.setting(Self.thriftyOnPaidKey) == "1" }
        set { BrowserApp.shared.database.setSetting(Self.thriftyOnPaidKey, newValue ? "1" : nil) }
    }

    /// Экономный круг у вкладки: человек включил экономию трафика профиля, либо прокси профиля платный и это не выключено.
    func isThrifty(_ tab: BrowserTab, profile p: Profile) -> Bool {
        TrafficSaver.shared.isOn(tab.ref) || (thriftyOnPaid && p.proxyID.map { ProxyNotes.due($0) != nil } == true)
    }

    /// Мессенджер или сайт, которому разрешили уведомления. `ownHosts` — мессенджеры, добавленные профилю человеком
    /// (`MessengerStore.ownHosts`): это запрос к базе, поэтому один на окно, а не на вкладку.
    static func isWatched(_ tab: BrowserTab, ownHosts: Set<String>) -> Bool {
        tab.isPanelPage || MessengerPanel.isMessenger(tab.url, ownHosts: ownHosts) || SiteNotifications.keepsAwake(tab)
    }

    /// Раз в минуту. Возвращает вкладки, которые начали просыпаться.
    @discardableResult
    func tick() -> [BrowserTab] {
        let t = now()
        var seen = Set<UUID>(), watching: [(tab: BrowserTab, facts: Facts)] = []
        for wc in BrowserApp.shared.windows.controllers {
            guard let pid = wc.ref.profileID, wc.tabs.contains(where: \.isHibernated) else { continue }
            let app = BrowserApp.shared
            guard let p = app.usableProfile(pid) else { continue }
            let proxyDown = app.proxies.proxy(p.proxyID)?.lastStatus == "fail" || ProxyGate.shared.windowBlock(p) != nil
            let own = MessengerStore.ownHosts(pid)
            for tab in wc.tabs where tab.isHibernated && tab.sleepCheck == nil && isWatchedTab(tab, own) {
                seen.insert(tab.id)
                let at = checkedAt[tab.id] ?? t
                checkedAt[tab.id] = at
                watching.append((tab, Facts(selected: tab === wc.selectedTab, proxyDown: proxyDown, upkeepOff: !p.automation.upkeep,
                                            thrifty: isThrifty(tab, profile: p), checkedAt: at)))
            }
        }
        for tab in WorkChatsModel.shared.sleeping {   // рабочие чаты — тем же порядком
            seen.insert(tab.id)
            let at = checkedAt[tab.id] ?? t
            checkedAt[tab.id] = at
            watching.append((tab, Facts(checkedAt: at)))
        }
        // Круг растёт вместе с числом вкладок: иначе при сотнях мессенджеров очередь не пустеет и страницы подняты всё время.
        let watched = watching.count
        circle = (watched, Int(Self.effectivePeriod(base: Self.period, watched: watched) / 60))
        let due = watching.filter { Self.isDue($0.facts, now: t, watched: watched) }.map { (tab: $0.tab, at: $0.facts.checkedAt) }
        checkedAt = checkedAt.filter { seen.contains($0.key) || running.contains($0.key) }
        guard !due.isEmpty, running.count < Self.atOnce, !isLocked(), hasPower() else { return [] }
        let picked = due.sorted { $0.at < $1.at }.prefix(Self.atOnce - running.count).map(\.tab)
        for tab in picked { Task { await check(tab) } }
        return picked
    }

    /// Разбудить, дождаться числа, усыпить. Время идёт по `now`, ожидание — `pause`.
    func check(_ tab: BrowserTab) async {
        guard running.count < Self.atOnce, running.insert(tab.id).inserted else { return }
        defer { running.remove(tab.id) }
        let start = now()
        checkedAt[tab.id] = start
        let before = tab.unreadCount
        guard tab.startSleepCheck() else { return }
        var loadedAt: Date?, count = 0, changedAt = start
        while true {
            await pause(0.5)
            guard !tab.isClosed, tab.sleepCheck != nil else { return }   // закрыли или открыл человек
            if isLocked() { tab.endSleepCheck(trusted: false); return }
            let s = tab.sampleSleepCheck(), t = now()
            if s.failed { tab.endSleepCheck(trusted: false); return }
            if s.count != count { count = s.count; changedAt = t }
            if s.loaded, loadedAt == nil { loadedAt = t }
            let quietFor = loadedAt.map { t.timeIntervalSince(max($0, changedAt)) } ?? 0
            let enough = count > 0 ? Self.steady : before > 0 ? Self.settleAfterCount : Self.settle
            if loadedAt != nil, quietFor >= enough { break }
            if t.timeIntervalSince(start) >= Self.limit {
                if count > 0 { break }
                tab.endSleepCheck(trusted: false)
                return
            }
        }
        checkedAt[tab.id] = now()
        let notified = tab.sleepCheck?.notified == true
        tab.endSleepCheck(trusted: true)
        if tab.unreadCount > before, !notified { SiteNotifications.shared.foundWhileAsleep(tab) }
    }

    /// Человек открыл вкладку: идущая проверка кончается, звук возвращается.
    func humanCame(to tab: BrowserTab) {
        tab.keepAwakeAfterSleepCheck()
        QuietSound.shared.refresh()
    }

    // MARK: - Питание

    nonisolated static func enoughPower(onBattery: Bool, percent: Int?, saving: Bool) -> Bool {
        !saving && !(onBattery && (percent ?? 100) <= lowBattery)
    }

    static func macHasPower() -> Bool {
        let p = ProcessInfo.processInfo
        let saving = p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
        var onBattery = false, percent: Int?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                onBattery = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
                percent = d[kIOPSCurrentCapacityKey] as? Int
            }
        }
        return enoughPower(onBattery: onBattery, percent: percent, saving: saving)
    }

    func resetForTests() {
        now = { Date() }
        pause = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
        isLocked = { KabanLock.shared.isLocked }
        hasPower = { SleepWatch.macHasPower() }
        isWatchedTab = { SleepWatch.isWatched($0, ownHosts: $1) }
        checkedAt = [:]
        circle = (0, Int(Self.period / 60))
    }
}
