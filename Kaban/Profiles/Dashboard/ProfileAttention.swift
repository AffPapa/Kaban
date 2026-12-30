import AppKit
import Combine

/// Список «Требует внимания» раздела «Профили»: только профили с жёлтым или красным светофором (`ProfileHealth`).
///
/// Это не раздел таблицы (`ProfilesModel.Section`), а отдельный выключатель поверх «Всех профилей»: у списка своё
/// условие (`ProfileHealth.needsAttention`) и свой пункт бокового меню (`ControlSidebarItem.attention`), от быстрых
/// фильтров и «своих списков» он не зависит. Поиск и быстрый фильтр внутри списка работают как обычно.
/// Любой уход в другой раздел (группа, тег, архив, показ скрытого профиля) список выключает.
@MainActor
final class ProfileAttention: ObservableObject {
    static let shared = ProfileAttention()

    /// Таблица показывает только профили, которые требуют внимания.
    @Published private(set) var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            Self.active = isOn
            let model = ProfilesWindow.model
            model.invalidateRows()
            model.tick += 1
            ControlCenter.model.objectWillChange.send()   // подсветка пункта бокового меню
        }
    }

    /// То же, что `shared.isOn`, но без обращения к `shared`: модель профилей спрашивает это, ещё пока создаётся сама
    /// (а `shared` при создании подписывается на модель).
    private(set) static var active = false

    /// Обычные профили, которые были, когда список включили: появились новые — список уступает место «Всем профилям»,
    /// иначе только что созданный профиль (он здоров) не был бы виден.
    private var known = Set<UUID>()
    private var sectionWatch: AnyCancellable?
    private var listWatch: AnyCancellable?
    private var observer: NSObjectProtocol?

    private init() {
        // Раздел назначили (даже тот же самый) — человек ушёл из списка. Первое значение — текущее, его пропускаем.
        sectionWatch = ProfilesWindow.model.$section.dropFirst().sink { [weak self] _ in self?.leave() }
        // Открыли свой список (`ProfileSavedLists`): он тоже живёт поверх «Всех профилей» и уже поставил свои условия —
        // выключаемся, вид не трогаем.
        listWatch = ProfilesWindow.model.$activeList.sink { [weak self] id in if id != nil { self?.isOn = false } }
        observer = NotificationCenter.default.addObserver(forName: .kabanProfilesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.profilesChanged() }
        }
    }

    /// Сортировка и быстрый фильтр «Всех профилей», какими они были до списка: у списка они свои и не запоминаются,
    /// а при уходе возвращаются прежние.
    private var saved = ProfileViewState()

    /// Показать список в пульте (пункт бокового меню, команда ⌘K).
    func show() { PultHistory.shared.step { enter() } }

    private func enter() {
        let model = ProfilesWindow.model
        HomeTable.giveWay()
        if !isOn {
            model.leaveList()             // из своего списка — сначала к обычным «Всем профилям» с их видом
            model.section = .all          // список живёт поверх «Всех профилей»; назначение раздела его выключает — включаем после
            saved = ProfileViewState(sort: model.sortOrder, filter: model.quickFilter)
            // Чужой фильтр «Всех профилей» не должен прятать беду, а правки вида внутри списка — запоминаться за «Всеми».
            model.recallingView = true
            model.query = ""
            if model.quickFilter.isActive { model.quickFilter = ProfileQuickFilter() }
            // Как у своих списков: сортировка, с которой список оставили в прошлый раз.
            let sort = model.remembersView ? Self.storedSort : []
            if model.sortOrder != sort { model.sortOrder = sort }
            // Флаг «восстанавливаем вид» нужен только на время расстановки: дальше правки вида внутри списка ловит
            // `rememberView` (список включён — сортировка запоминается за ним, а не за «Всеми профилями»).
            model.recallingView = false
            known = activeIDs
            isOn = true
        }
        ControlCenter.model.pane = .profiles
    }

    /// Уйти из списка: вид «Всех профилей» становится прежним.
    func leave() {
        guard isOn else { return }
        isOn = false
        let model = ProfilesWindow.model
        model.recallingView = true
        if model.sortOrder != saved.sort { model.sortOrder = saved.sort }
        if model.quickFilter != saved.filter { model.quickFilter = saved.filter }
        model.recallingView = false
    }

    // MARK: Своя сортировка — как у своих списков

    /// Сортировка списка хранится в общих настройках программы (как вид разделов и свои списки). Быстрый фильтр
    /// внутри списка не запоминается: чужое условие не должно прятать беду при следующем входе.
    static let sortKey = "profiles.attention.view"

    static var storedSort: [KeyPathComparator<ProfileRow>] {
        ProfileViewMemory.decode(BrowserApp.shared.database.setting(sortKey)).sort
    }

    /// Сортировку в списке сменили — запомнить за списком (не за «Всеми профилями»).
    func rememberSort() {
        let model = ProfilesWindow.model
        guard isOn, model.remembersView else { return }
        let text = ProfileViewMemory.encode(ProfileViewState(sort: model.sortOrder))
        let db = BrowserApp.shared.database
        if db.setting(Self.sortKey) != text { db.setSetting(Self.sortKey, text) }
    }

    /// Профили списка (не в архиве) в порядке общего списка — для «Открыть все и разложить» в боковом меню.
    static var profiles: [UUID] {
        let app = BrowserApp.shared
        let book = ProfileHealthBook.shared
        let now = book.now()
        let proxies = Dictionary(app.proxies.proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return app.profiles.profiles
            .filter { $0.state == .active && book.stored($0, proxy: $0.proxyID.flatMap { proxies[$0] }, now: now).needsAttention }
            .map(\.id)
    }

    private var activeIDs: Set<UUID> { Set(BrowserApp.shared.profiles.profiles.lazy.filter { $0.state == .active }.map(\.id)) }

    private func profilesChanged() {
        guard isOn else { return }
        let now = activeIDs
        let fresh = now.subtracting(known)
        known = now
        guard !fresh.isEmpty else { return }
        let book = ProfileHealthBook.shared
        if fresh.contains(where: { !book.health(of: $0).needsAttention }) { leave() }
    }

    // MARK: Боковое меню

    /// Число для пункта бокового меню; nil — пункта нет (всё в порядке и список не открыт: новичку лишняя строка не нужна).
    static var sidebarCount: Int? {
        let n = ProfileHealthBook.shared.attentionCount
        return n > 0 || shared.isOn ? n : nil
    }

    // MARK: Починка

    /// Чем перепроверять прокси (номера прокси). Подменяется в тестах: в сеть они не ходят.
    static var recheckProxies: @MainActor ([UUID]) -> Void = { ProxiesWindow.model.check($0) }
    /// Чем раздавать свободные рабочие прокси. Подменяется в тестах (там был бы лист с вопросом).
    static var giveProxies: @MainActor ([UUID]) -> Void = { ProfilesWindow.model.assignFreeWorking($0) }

    /// Профили из `ids`, которым помогает эта починка.
    static func fixable(_ ids: [UUID], by fix: ProfileHealth.Fix) -> [UUID] {
        let book = ProfileHealthBook.shared
        return ids.filter { book.health(of: $0).fixes.contains(fix) }
    }

    /// Прокси профилей, которым помогает эта починка, — каждый один раз.
    static func proxies(_ ids: [UUID], by fix: ProfileHealth.Fix) -> [UUID] {
        var seen = Set<UUID>()
        return fixable(ids, by: fix).compactMap { BrowserApp.shared.profiles.profile($0)?.proxyID }.filter { seen.insert($0).inserted }
    }

    /// «Перепроверить»: прокси этих профилей (каждый один раз) встают на проверку. Возвращает номера прокси.
    @discardableResult
    static func recheck(_ ids: [UUID]) -> [UUID] {
        let proxies = proxies(ids, by: .recheckProxy)
        if !proxies.isEmpty { recheckProxies(proxies) }
        return proxies
    }

    /// «Дать свободные прокси» профилям, которые ходят только через прокси, а прокси у них нет.
    @discardableResult
    static func giveProxy(_ ids: [UUID]) -> [UUID] {
        let list = fixable(ids, by: .giveProxy)
        if !list.isEmpty { giveProxies(list) }
        return list
    }

    static let deviceBarKey = "device.fit"

    /// «Подобрать устройство»: пояс и место — как у проверенного прокси; у профиля без прокси — как у этого Mac.
    /// Только маскировка «Авто» и только там, где автомату это разрешено (правило `DeviceAutomat`). Одна запись в базу
    /// на всю пачку. Открытые профили молча не перезагружаются — в их окнах полоска «Перезагрузить вкладки».
    /// Возвращает профили, у которых устройство действительно поменялось.
    @discardableResult
    static func fitDevices(_ ids: [UUID]) -> [UUID] {
        let app = BrowserApp.shared
        let store = app.profiles
        var before: [UUID: String] = [:], after: [UUID: String] = [:]
        for id in fixable(ids, by: .fitDevice) {
            guard let p = store.profile(id) else { continue }
            let action: DeviceAutomat.LineAction = p.proxyID == nil ? .useMac : .fitNow
            guard let json = DeviceAutomat.perform(action, on: p, db: store.dbHandle) else { continue }
            before[id] = p.fingerprintJSON
            after[id] = json
        }
        let changed = ids.filter { after[$0] != nil }
        guard !changed.isEmpty else { return [] }
        // База запись не приняла — устройство прежнее: ни полосы «перезагрузить», ни «подобрано», ни «Вернуть».
        guard store.update(ids: changed, { p in if let json = after[p.id] { p.fingerprintJSON = json } }) else { return [] }
        for id in changed { offerReload(id) }
        let text = changed.count == 1 ? String(localized: "Устройство подобрано: «\(store.profile(changed[0])?.name ?? "")»")
                                      : String(localized: "Устройство подобрано: \(changed.count)")
        UndoCenter.offer(text, actionName: String(localized: "подбор устройства"), profiles: Set(changed)) {
            // Возвращаем только то, что с тех пор не трогали. Подбор под прокси отменяет сам автомат устройства
            // (маскировка станет «Вручную», иначе следующая проверка прокси подобрала бы снова).
            for id in changed where store.profile(id)?.fingerprintJSON == after[id] {
                if !DeviceAutomat.undo(profileID: id, in: store), let old = before[id] {
                    store.update(id) { $0.fingerprintJSON = old }
                }
            }
        }
        return changed
    }

    /// Полоска в открытых окнах профиля: устройство сайты увидят после перезагрузки вкладок.
    private static func offerReload(_ id: UUID) {
        guard !SmokeTest.isActive else { return }
        for wc in BrowserApp.shared.windows.controllers where wc.ref.profileID == id {
            let bar = InfoBarView(key: deviceBarKey, symbol: "desktopcomputer", tint: .systemTeal,
                                  text: String(localized: "Устройство подобрано под прокси"), actions: [
                InfoBarAction(title: String(localized: "Перезагрузить вкладки"), primary: true) { BrowserApp.shared.reapplyProfile(id) },
            ])
            bar.toolTip = String(localized: "Сайты увидят новые часовой пояс и место после перезагрузки вкладок — недописанное на страницах пропадёт.")
            wc.showInfoBar(bar)
        }
    }
}
