// Пульт: список разделов, открыть нужный (`ControlCenter.show`), окно и его модель.
import AppKit
import Combine
import SwiftUI

/// Разделы пульта.
enum ControlPane: String, CaseIterable, Identifiable {
    case profiles, proxies, cookies, robot, sync, passwords, library, downloads
    /// «Входящие»: один список «где новое» по всем профилям (`InboxView`).
    case inbox
    /// «Сценарии»: показал действие один раз — Kaban повторяет по профилям (`ScenarioPane`).
    case scenarios
    /// «Главная»: закреплённые и недавние профили, дела, новое (`HomePane`); все напоминания — внутри (`TodayPane`).
    case today
    /// «Telegram»: он в самой программе, отдельно от профилей (`WorkChatsPane`). В левом меню пульта строки нет (N1):
    /// раздел открывают панель сайтов («Показать в пульте»), ⌘K и меню «Инструменты» (⌥⌘T).
    case workChats
    /// «Настройки»: те же страницы, что во вкладке окна профиля (`SettingsPageView`); строка прижата к низу левого меню.
    case settings
    /// «Документы»: тексты и файлы внутри Kaban (`DocumentsPane`). Имя прежнее: запомненный раздел «documents» работает.
    case documents
    /// «Таблицы»: тот же `DocumentsPane` и то же хранилище, показаны только таблицы (S13).
    case sheets
    /// «Заметки»: общие заметки двумя колонками (`NotesPane`); те же файлы, что в колонке заметок окна профиля.
    case notes
    /// «Почта»: ящики и письма только на чтение (`MailPane`); общие типы — `Kaban/Mail/MailTypes.swift`.
    case mail
    /// «Временная почта»: адрес на три месяца одной кнопкой (`TempMailPane`).
    case tempMail
    var id: String { rawValue }

    var title: String {
        switch self {
        case .profiles: String(localized: "Профили")
        case .proxies: String(localized: "Прокси")
        case .cookies: String(localized: "Куки")
        case .robot: String(localized: "Прогрев")
        case .sync: String(localized: "Синхронизатор")
        case .passwords: String(localized: "Пароли")
        case .library: String(localized: "Закладки и история")
        case .downloads: String(localized: "Загрузки")
        case .inbox: String(localized: "Входящие")
        case .scenarios: String(localized: "Сценарии")
        case .today: String(localized: "Главная")
        case .workChats: "Telegram"
        case .settings: String(localized: "Настройки")
        case .documents: String(localized: "Документы")
        case .sheets: String(localized: "Таблицы")
        case .notes: String(localized: "Заметки")
        case .mail: String(localized: "Почта")
        case .tempMail: String(localized: "Временная почта")
        }
    }

    var systemImage: String {
        switch self {
        case .profiles: "person.2"
        case .proxies: "network"
        case .cookies: "tray.full"
        case .robot: "wand.and.stars"
        case .sync: "rectangle.on.rectangle"
        case .passwords: "key"
        case .library: "book"
        case .downloads: "arrow.down.circle"
        case .inbox: "tray.and.arrow.down"
        case .scenarios: "list.triangle"
        case .today: "house"
        case .workChats: "paperplane"   // UK1: два пузыря — значок кнопки «Панель сайтов» (`PultSideWords.symbol`); у раздела свой
        case .settings: SettingsTabInfo.symbol
        case .documents: "doc.text"
        case .sheets: "tablecells"
        case .notes: "note.text"
        case .mail: "envelope"
        case .tempMail: "hourglass"
        }
    }
}

/// Куда перейти в пульте (с параметрами).
enum ControlSection: Hashable {
    case profiles(select: UUID? = nil)
    case proxies
    case cookies(profile: ProfileRef? = nil)
    case robot(profiles: [UUID] = [])
    case sync
    case passwords(profile: UUID? = nil)
    case bookmarks(profile: ProfileRef? = nil)
    case history(profile: ProfileRef? = nil)
    case downloads
    case documents
    case sheets
    case notes
    case mail
    case tempMail
    /// «Настройки» разделом пульта (`ControlCenter.openSettings` ставит нужный раздел и строку).
    case settings
    case inbox
    case scenarios(profiles: [UUID] = [])
    case today
    case workChats(UUID? = nil)
}

/// Пункт бокового меню: раздел пульта или подраздел профилей (все, запущенные, группа, тег, архив).
enum ControlSidebarItem: Hashable {
    case pane(ControlPane)
    case profiles(ProfilesModel.Section)
    /// Список «Требует внимания» (`ProfileAttention`): профили с жёлтым или красным светофором.
    case attention
    /// Свой список профилей (`ProfileSavedLists`).
    case list(UUID)
}

@MainActor
final class ControlCenterModel: ObservableObject {
    /// Раздел пульта. Пока программа работает, пульт открывается там, где его закрыли; при запуске — `LaunchStart`.
    /// Перечитывать ли куки при входе в раздел. Под автотестами выключено: наборы таблиц ставят в модель подставные
    /// строки и потом входят в раздел (`WShelfKK30Tests`, `WDataTablesFF1Tests`…); включает проверка `WCY04Tests`.
    static var rereadsCookiesOnEnter = NSClassFromString("XCTestCase") == nil

    @Published var pane: ControlPane = LaunchStart.pane {
        didSet {
            guard pane != oldValue else { return }
            if pane != .settings { UserDefaults.standard.set(pane.rawValue, forKey: Self.lastPaneKey) }   // с настроек пульт при запуске не открывается
            if pane != .today, remindersShown { remindersShown = false }   // без нужды не писать: каждая запись — лишняя перерисовка пульта и `syncHome`
            // Вход в «Куки» любым путём (меню пульта, «Назад», ⌘K): список читается заново — иначе он пуст до первого
            // «Обновить», а после смены аккаунта на сайте выгружались бы куки прошлого входа.
            if pane == .cookies, Self.rereadsCookiesOnEnter { CookiesWindow.model.reload() }
            syncHome()
            ControlCenter.paneChanged()
        }
    }
    static let lastPaneKey = "controlCenter.lastPane"
    /// Раздел, на котором пульт был при прошлом запуске.
    static var savedPane: ControlPane {
        // «Настройки» — раздел пульта, но на нём пульт при запуске не открывается (и старая запись «settings» его не открывает).
        UserDefaults.standard.string(forKey: lastPaneKey).flatMap(ControlPane.init(rawValue:)).flatMap { $0 == .settings ? nil : $0 } ?? .profiles
    }
    /// «Главная» показывает полный список напоминаний.
    @Published var remindersShown = false { didSet { syncHome() } }
    /// Идёт «Настроить меню…»: на месте левого меню — режим настройки (`SidebarCustomizer`).
    @Published var customizing = false
    /// Группа или тег, которые сейчас переименовываются прямо в боковом меню.
    @Published var renaming: SidebarRename? {
        didSet {
            if let g = freshGroup, renaming != .group(g) { freshGroup = nil }
            PultSidebar.shared.renameChanged(active: renaming != nil)
        }
    }
    /// Только что созданная пустая группа, пока правится её название: Esc убирает её (см. `finishRename`).
    var freshGroup: UUID?
    /// Профиль для разделов данных (закладки и история).
    @Published var libraryRef: ProfileRef = .persistent(BrowserApp.shared.defaultProfile.id)
    @Published var libraryPage = 0
    @Published var tick = 0
    let passwords = PasswordsModel(profileID: nil)
    private var changes: StoreChanges?
    private var sectionWatch: AnyCancellable?
    /// Сколько строк во «Входящих» показано значком в боковом меню: меню перерисовывается, только когда число сменилось.
    private var inboxShown = UnreadCenter.shared.inboxCount
    private var inboxWatch: StoreChanges?
    private var listWatch: AnyCancellable?
    private var accountsWatch: StoreChanges?
    private var titleWatch: AnyCancellable?
    /// Рабочие чаты в боковом меню: сколько их и сколько непрочитанного.
    private var chatsShown = SidebarLayout.chats
    private var chatsWatch: AnyCancellable?
    /// Когда перерисовывать окно по рассылкам «данные изменились»: скрытое — никогда, в большой пачке — редко (`PultRefresh`).
    var refresh = PultRefresh()
    private var shownWatch: [NSObjectProtocol] = []

    init() {
        changes = StoreChanges { [weak self] n in
            if n == .kabanProfilesChanged { self?.repairSection() }
            self?.storeChanged()
        }
        // Пульт снова на экране — показать то, что накопилось, пока он был скрыт.
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification] {
            shownWatch.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIfStale() }
            })
        }
        // Боковое меню не следит за моделью профилей целиком — только за сменой раздела (подсветка пункта).
        sectionWatch = ProfilesWindow.model.$section.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }
        inboxWatch = StoreChanges([.kabanUnreadChanged]) { [weak self] _ in
            guard let self else { return }
            let n = UnreadCenter.shared.inboxCount
            // Счётчик своего списка с условием «есть непрочитанное» стоит в том же боковом меню — он тоже пересчитывается.
            // Скрытый пульт не перерисовывается и здесь: сообщения приходят постоянно, а пульт обычно закрыт.
            if n != self.inboxShown || ProfileSavedLists.all.contains(where: { $0.filter.unread }) { self.inboxShown = n; self.storeChanged() }
        }
        // Вход в «Паролях» удалили или добавили: число списка с поиском (он смотрит и в логины) или с условием
        // «есть аккаунты» в боковом меню — уже другое. Без таких списков меню не трогаем.
        accountsWatch = StoreChanges([.kabanPasswordsChanged]) { [weak self] _ in
            if ProfileSavedLists.all.contains(where: { $0.filter.hasAccounts != nil || !($0.query ?? "").isEmpty }) { self?.storeChanged() }
        }
        chatsWatch = WorkChatsModel.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            let now = SidebarLayout.chats
            if let self, now != self.chatsShown { self.chatsShown = now; self.storeChanged() }
        }
        syncHome()   // пульт открывается на «Главной»: смены раздела не было
        listWatch = ProfilesWindow.model.$activeList.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }
        // Раздел сменился, группу переименовали — другое имя и у окна. На следующем витке: новое значение уже записано.
        titleWatch = objectWillChange.receive(on: DispatchQueue.main).sink { _ in MainActor.assumeIsolated { ControlCenter.syncTitle() } }
    }

    /// Заголовок окна: имя группы, тега, этапа или списка, иначе — название раздела пульта.
    var title: String { (pane == .profiles ? ProfilesWindow.model.placeTitle : nil) ?? pane.title }

    /// Конец правки названия в боковом меню: Ввод или уход из поля (название уже записано) либо Esc (`cancelled`).
    /// Esc у только что созданной группы убирает её саму: человек передумал — пустой «Новой группы» не остаётся.
    /// Группа, в которую уже положили профили, остаётся (иначе профили молча вернулись бы обратно).
    func finishRename(cancelled: Bool) {
        let store = BrowserApp.shared.profiles
        if cancelled, let g = freshGroup, renaming == .group(g), !store.profiles.contains(where: { $0.groupID == g }) {
            store.deleteGroup(g)
        }
        renaming = nil
    }

    /// Группу удалили или тег исчез (сняли с последнего профиля), а таблица стояла на нём: такого пункта в боковом
    /// меню уже нет — таблица уходит на «Все профили». Иначе меню не показывает никакого раздела, а таблица пуста.
    func repairSection() {
        let profiles = ProfilesWindow.model, cache = ProfileListCache.shared
        switch profiles.section {
        case .group(let g) where !cache.groups.contains(where: { $0.id == g }): profiles.section = .all
        case .tag(let t) where !cache.tags.contains(where: { $0.name == t }): profiles.section = .all
        case .stage(let s) where BrowserApp.shared.profiles.stageBook.stage(id: s) == nil: profiles.section = .all
        default: break
        }
    }

    /// На экране таблица профилей: её команды (⌘O, ⌘D, набор букв, «+») работают здесь же, а не уводят в другой раздел.
    var showsProfilesTable: Bool { pane == .profiles || HomeTable.isOn }
    /// Таблица занимает весь раздел: «Профили» или «Главная» набором «Только профили». Таблица-блок сюда не входит.
    var showsFullTable: Bool { pane == .profiles || HomeTable.full }

    /// После смены раздела, напоминаний и «Настроить»: стоит ли таблица на «Главной». Таблица ушла с экрана — правки
    /// карточки сохраняются сами, без вопроса.
    func syncHome() {
        let layout = HomeLayout.current
        HomeTable.sync(pane == .today && !remindersShown && (layout.table || layout.tableBlock), returning: pane == .today && remindersShown,
                       full: layout.table, scope: layout.table || !layout.pinnedOnly ? ProfileQuickFilter() : ProfileQuickFilter(pinned: true))
        if !showsProfilesTable { ProfilesWindow.model.resolvePending() }
    }

    /// Перейти в раздел. Раздел тот же — на «Главной» закрываются «Все напоминания».
    func go(_ p: ControlPane) { PultHistory.shared.step { if p == pane { remindersShown = false } else { pane = p } } }

    func showReminders() { PultHistory.shared.step { remindersShown = true } }

    var sidebarSelection: ControlSidebarItem {
        get {
            guard pane == .profiles else { return .pane(pane) }
            if ProfileAttention.shared.isOn { return .attention }
            return ProfilesWindow.model.activeList.map { .list($0) } ?? .profiles(ProfilesWindow.model.section)
        }
        set {
            PultHistory.shared.step {
                // Из таблицы — к паролям выделенного профиля; из других мест — к тем, что были открыты.
                if newValue == .pane(.passwords), pane != .passwords {
                    if let id = showsProfilesTable ? CurrentProfile.selected : nil { passwords.profileID = id }
                    if !passwords.hasProfile, !passwords.allProfiles { passwords.profileID = CurrentProfile.id }
                }
                open(newValue)
            }
        }
    }

    private func open(_ item: ControlSidebarItem) {
        switch item {
        case .pane(let p): go(p)
        case .profiles(let s):
            HomeTable.leave()
            leavePinned()
            ProfileAttention.shared.leave()   // щелчок по «Всем профилям» из «Требует внимания»: раздел тот же — выходим
            // Щелчок по «Всем профилям» из своего списка: раздел тот же — выходим из списка.
            if ProfilesWindow.model.section == s { ProfilesWindow.model.leaveList() } else { ProfilesWindow.model.section = s }
            pane = .profiles
        case .attention: ProfileAttention.shared.show()
        case .list(let id): ProfilesWindow.model.showList(id); pane = .profiles
        }
    }
}

/// Пульт Kaban — одно окно для профилей, прокси, куки, робота, синхронизатора, паролей и закладок.
@MainActor
enum ControlCenter {
    static let model = ControlCenterModel()
    private(set) static var window: NSWindow?
    private static var closeObserver: Any?
    private static let closeGuard = ControlCenterCloseGuard()

    /// Пульт открыт: на экране или убран замком (`KabanLock`) и вернётся после отпирания.
    static var isVisible: Bool { window?.isVisible == true || KabanLock.shared.holds(window) }

    static func show(_ section: ControlSection? = nil) {
        if section == .settings { SettingsMoved.dismiss() }
        // Запертый Kaban пульт не показывает: он откроется после подтверждения.
        guard KabanLock.shared.gate("pult", ask: false, later: { show(section) }) else { return }
        LaunchStart.applyOnce(asked: section != nil)   // выбранная для запуска группа или список
        if let section {
            // Позвали к профилю, а пульт уже стоит в «Профилях» — «Назад» всё равно вернёт к прежнему выделению.
            let toProfile = if case .profiles(select: .some) = section { true } else { false }
            PultHistory.shared.step(jump: toProfile) { apply(section) }
        }
        let fresh = window == nil
        // Пульт открывается сразу на «Куки» (запуск, возврат закрытого пульта): раздел не менялся, а список мог устареть.
        if model.pane == .cookies, window?.isVisible != true, section == nil, ControlCenterModel.rereadsCookiesOnEnter { CookiesWindow.model.reload() }
        let w = window ?? makeWindow()
        paneChanged()
        w.makeKeyAndOrderFront(nil)
        // Пришли на «Главную» клавишами или запуском — стрелки сразу ходят по ней. Второй раз — на следующем витке:
        // при первом показе окно само ставит выделение в боковое меню.
        if fresh || section == .today {
            HomeCursor.enter(w)
            DispatchQueue.main.async { MainActor.assumeIsolated { HomeCursor.enter(w) } }
        }
        // Накопившееся, пока пульт был закрыт, показать сразу: системное событие «окно стало видно» приходит не всегда
        // (например, когда поверх открыта программа во весь экран).
        model.refreshIfStale()
        AppFocus.activate()
        BrowserApp.shared.settings.controlCenterOpen = true
    }

    /// ⇧⌘P из окна профиля — этот профиль, как кнопка «Пульт» в самом окне; окна профиля впереди нет — там, где пульт оставили.
    static func showForFrontWindow(_ front: BrowserWindowController? = BrowserApp.shared.windows.keyBrowser) {
        if let w = window, w.isKeyWindow { show(); return }   // пульт уже впереди — выделение не трогаем
        show(front?.ref.profileID.map { .profiles(select: $0) })
    }

    /// «Настройки» разделом пульта, на нужном разделе и строке (`SettingsPlace`, шестерёнка, ⌘,, ⌘K, «Что нового»).
    static func openSettings(_ tab: SettingsTab?, row: SettingsRow?) {
        guard KabanLock.shared.gate("settings", ask: false, later: { openSettings(tab, row: row) }) else { return }
        SettingsPageModel.shared.go(tab, row: row)
        show(.settings)
        AppFocus.activate()
    }

    private static func apply(_ s: ControlSection) {
        switch s {
        case .profiles(let select):
            HomeTable.leave()
            if let select { ProfilesWindow.model.focus(select) }
            model.go(.profiles)
        case .proxies: model.go(.proxies)
        case .cookies(let profile):
            if let profile, !profile.isPrivate { CookiesWindow.model.ref = profile }
            CookiesWindow.model.reload()
            model.go(.cookies)
        case .robot(let ids):
            if !ids.isEmpty { RobotWindow.model.preselect(ids) }
            model.go(.robot)
        case .sync: model.go(.sync)
        case .passwords(let pid):
            if let pid { model.passwords.profileID = pid } else if !model.passwords.hasProfile, !model.passwords.allProfiles { model.passwords.profileID = CurrentProfile.id }
            model.go(.passwords)
        case .bookmarks(let ref), .history(let ref):
            if let ref { model.libraryRef = ref; BookmarkScope.shared.showsShared = false }   // позвали к профилю — не к «Общим»
            if case .bookmarks = s { model.libraryPage = 0 } else { model.libraryPage = 1 }
            model.go(.library)
        case .downloads: model.go(.downloads)
        case .documents: model.go(.documents)
        case .sheets: model.go(.sheets)
        case .notes: model.go(.notes)
        case .mail: model.go(.mail)
        case .tempMail: model.go(.tempMail)
        case .settings: model.go(.settings)
        case .inbox: model.go(.inbox)
        case .today: model.go(.today)
        case .workChats(let id):
            model.go(.workChats)
            WorkChatsModel.shared.bringToPult(id)
        case .scenarios(let ids):
            if !ids.isEmpty { ScenarioPaneModel.shared.preselect(ids) }
            model.go(.scenarios)
        }
    }

    private static func makeWindow() -> NSWindow {
        let size = NSSize(width: 1240, height: 780)
        let w = ControlCenterWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.toolbarStyle = .unified
        w.identifier = NSUserInterfaceItemIdentifier("KabanControlCenter")
        w.contentMinSize = NSSize(width: 980, height: 600)
        w.delegate = closeGuard
        // Размер и место окна — до содержимого: иначе содержимое раскладывается под размер по умолчанию, а потом
        // ещё раз под запомненный.
        w.setContentSize(size)
        if !w.setFrameUsingName("KabanControlCenter") { w.center() }
        fitOnScreen(w, minContent: NSSize(width: 980, height: 600), preferred: size)
        let frame = w.frame
        let bar = PultBar()
        w.pultBar = bar
        let host = NSHostingView(rootView: ControlCenterView(model: model, nativeBar: bar))
        host.sceneBridgingOptions = []
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        let container = NSView(frame: NSRect(origin: .zero, size: w.contentRect(forFrameRect: frame).size))
        host.frame = container.bounds
        container.addSubview(host)
        w.contentView = container
        w.toolbar = bar.make()
        bar.attached()
        if w.frame != frame { w.setFrame(frame, display: false) }   // содержимое не должно менять выбранную рамку
        w.setFrameAutosaveName("KabanControlCenter")
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                if !BrowserApp.shared.isTerminating { BrowserApp.shared.settings.controlCenterOpen = false }
                model.passwords.revealed = [:]
            }
        }
        window = w
        return w
    }

    /// Запомненный размер меньше допустимого или окно за краем экрана — вернуть в нормальный вид.
    static func fitOnScreen(_ w: NSWindow, minContent: NSSize, preferred: NSSize) {
        let vis = (w.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let content = w.contentRect(forFrameRect: w.frame).size
        var f = w.frame
        if content.width < minContent.width || content.height < minContent.height {
            let want = w.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: min(preferred.width, vis.width), height: min(preferred.height, vis.height)))).size
            f.size = NSSize(width: max(f.width, want.width), height: max(f.height, want.height))
            f.origin = NSPoint(x: vis.midX - f.width / 2, y: vis.midY - f.height / 2)
        }
        f.size.width = min(f.width, vis.width); f.size.height = min(f.height, vis.height)
        f.origin.x = min(max(f.origin.x, vis.minX), vis.maxX - f.width)
        f.origin.y = min(max(f.origin.y, vis.minY), vis.maxY - f.height)
        if f != w.frame { w.setFrame(f, display: false) }
    }

    static func syncTitle() {
        guard let w = window else { return }
        let title = model.title
        if w.title != title { w.title = title }
    }

    static func paneChanged() {
        guard let w = window else { return }
        syncTitle()
        if !w.subtitle.isEmpty { w.subtitle = "" }   // как в Mail и Notes: без повторяющейся подписи «Пульт Kaban» под названием раздела
        let secrets = model.passwords
        if model.pane != .passwords, !secrets.revealed.isEmpty || !secrets.codes.isEmpty || !secrets.backups.isEmpty {
            secrets.hideShownSecrets()
        }
        HomeCursor.shared.sync(w)
        (w as? ControlCenterWindow)?.pultBar?.showAhead(model.pane)
    }

    /// При обычном запуске пульт открывается поверх восстановленных окон браузера.
    static func restoreAtLaunch() {
        guard !SmokeTest.isActive else { return }
        show()
    }
}

/// Окно пульта: ⌘W и ⇧⌘W закрывают его, как обычное окно. Пока пульт впереди, пункты меню с привычными клавишами
/// делают то, что нужно в пульте, и так и называются: ⌘N «Новый профиль», ⌘O «Открыть профиль», ⌘D «Дублировать профиль»,
/// ⌘F «Найти профиль». Ушёл пульт с переднего плана — меню возвращается к браузерному.
final class ControlCenterWindow: NSWindow {
    var pultBar: PultBar?
    @objc func closeTabAction(_ sender: Any?) { performClose(sender) }
    @objc func closeWindowAction(_ sender: Any?) { performClose(sender) }

    override func becomeKey() {
        super.becomeKey()
        ControlCenterMenus.install(on: self)
    }

    override func resignKey() {
        super.resignKey()
        ControlCenterMenus.restore()
    }

    /// Левое меню пульта: те же пункты «Вида» (⇧⌘L, ⌥⇧⌘L, «Полное / Значки / Скрыто»), что у меню вкладок окна профиля.
    @objc func toggleTabSidebar(_ sender: Any?) { PultSidebar.shared.toggleHidden() }
    @objc func toggleTabRail(_ sender: Any?) { PultSidebar.shared.toggleRail() }
    @objc func setTabSidebarState(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let st = TabSidebarState(rawValue: raw) else { return }
        PultSidebar.shared.set(st)
    }

    /// ⌘[ и ⌘] (в браузере — страницы вкладки) — по местам пульта.
    @objc func goBackAction(_ sender: Any?) { if !DocumentsModel.shared.backToList() { PultHistory.shared.goBack() } }
    @objc func goForwardAction(_ sender: Any?) { PultHistory.shared.goForward() }

    /// ⌃⌘S и «Вид» → «Панель сайтов»: полоса значков у правого края пульта (KK37).
    @objc func toggleSidePanelStrip(_ sender: Any?) { PultSidePanel.toggleStrip() }

    /// «Вид» → «Карточка профиля» (⌥⌘I): та же карточка, что кнопка в панели над таблицей профилей.
    @objc func toggleProfileCard(_ sender: Any?) { ProfilesWindow.model.inspectorShown.toggle() }

    @objc func kabanNewProfile(_ sender: Any?) { ControlCenterMenus.newProfile() }
    @objc func kabanOpenProfiles(_ sender: Any?) { ControlCenterMenus.openSelected() }
    /// ⌘D (в браузере — «Добавить в закладки…»).
    @objc func addBookmark(_ sender: Any?) { ControlCenterMenus.duplicateSelected() }
    /// ⌘F (в браузере — «Найти…» на странице). В разделе нет своего поиска — быстрый поиск ⌘K.
    @objc func showFind(_ sender: Any?) {
        if !ControlCenterMenus.focusSearch(in: self) { QuickOpen.show(scope: .controlCenter, origin: nil, anchor: self) }
    }
    /// «Импорт закладок из HTML…» и «Экспорт закладок в HTML…» — в профиль, выбранный в пульте.
    @objc func importBookmarks(_ sender: Any?) {
        if BookmarkScope.shared.sharedOnScreen { BookmarkFiles.importSet(nil, window: self); return }
        guard let p = ControlCenterMenus.bookmarksProfile() else { return }
        BookmarkFiles.importHTML(profileID: p.id, named: p.name, window: self)
    }
    @objc func exportBookmarks(_ sender: Any?) {
        if BookmarkScope.shared.sharedOnScreen { BookmarkFiles.exportSet(nil); return }
        guard let p = ControlCenterMenus.bookmarksProfile() else { return }
        BookmarkFiles.exportHTML(profileID: p.id, named: p.name)
    }

    /// Клавиши кнопок раздела из строки окна (`PaneTop.Item.key`): кнопки там — родной элемент, клавиши ловит окно.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || PaneBarControl.handleKey(event, in: self)
    }

    /// Клавиши таблицы профилей, которые сама таблица не понимает: набор букв и пробел (`ControlCenterMenus.tableKey`).
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, ControlCenterMenus.tableKey(event, in: self) || HomeCursor.key(event, in: self) { return }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        // На следующем витке: выделение меняет и сама отрисовка, а посреди неё страницу менять нельзя.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self { HomeCursor.shared.sync(self) } } }
        return ok
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        ControlCenterMenus.validate(item) ?? super.validateMenuItem(item)
    }
}

/// Пункты строки меню, которые в пульте меняют смысл (см. `ControlCenterWindow`).
@MainActor
enum ControlCenterMenus {
    private struct Saved { let item: NSMenuItem; let title: String; let action: Selector?; let target: AnyObject? }
    private static var saved: [Saved] = []

    /// Пульт стал передним окном: «Новое окно» → «Новый профиль», «Открыть файл…» → «Открыть профиль».
    static func install(on w: ControlCenterWindow) {
        restore()
        guard let main = NSApp.mainMenu else { return }
        for top in main.items {
            guard let sub = top.submenu, sub.delegate == nil else { continue }   // меню, которые собираются заново, не трогаем
            // «Левое меню вкладок» в «Виде» — пока впереди пульт, это его левое меню.
            for item in sub.items where item.submenu?.items.first?.action == #selector(BrowserWindowController.setTabSidebarState(_:)) {
                retitle(item, String(localized: "Левое меню пульта"))
            }
            for item in sub.items where item.target === AppActions.shared {
                switch item.action {
                case #selector(AppActions.newWindow(_:)):
                    swap(item, String(localized: "Новый профиль"), #selector(ControlCenterWindow.kabanNewProfile(_:)), w)
                case #selector(AppActions.openFile(_:)):
                    swap(item, String(localized: "Открыть профиль"), #selector(ControlCenterWindow.kabanOpenProfiles(_:)), w)
                default: break
                }
            }
        }
    }

    private static func swap(_ item: NSMenuItem, _ title: String, _ action: Selector, _ target: AnyObject) {
        saved.append(Saved(item: item, title: item.title, action: item.action, target: item.target))
        item.title = title
        item.action = action
        item.target = target
    }

    /// Вернуть меню браузера (пульт ушёл с переднего плана).
    static func restore() {
        for s in saved.reversed() {
            s.item.title = s.title
            s.item.action = s.action
            s.item.target = s.target
        }
        saved = []
    }

    /// Только переименовать пункт, пока пульт впереди (действие придёт в окно пульта по цепочке ответчиков).
    private static func retitle(_ item: NSMenuItem, _ title: String) {
        if !saved.contains(where: { $0.item === item }) {
            saved.append(Saved(item: item, title: item.title, action: item.action, target: item.target))
        }
        item.title = title
    }

    /// К кому относится команда: плитка «Главной» под рамкой, иначе выделенное в таблице.
    private static var targets: [UUID] { HomeCursor.shared.tile.map { [$0] } ?? ProfilesWindow.model.selectedVisible }

    /// nil — пункт не наш, пусть решает окно.
    static func validate(_ item: NSMenuItem) -> Bool? {
        let m = ProfilesWindow.model
        let inProfiles = ControlCenter.model.showsProfilesTable
        switch item.action {
        case #selector(ControlCenterWindow.toggleTabSidebar(_:)):
            retitle(item, PultSidebar.shared.state == .hidden ? String(localized: "Показать левое меню") : String(localized: "Скрыть левое меню"))
            return true
        case #selector(ControlCenterWindow.toggleTabRail(_:)):
            retitle(item, PultSidebar.shared.state == .icons ? String(localized: "Развернуть левое меню") : String(localized: "Сжать левое меню до значков"))
            return true
        case #selector(ControlCenterWindow.setTabSidebarState(_:)):
            item.state = (item.representedObject as? String) == PultSidebar.shared.state.rawValue ? .on : .off
            return true
        case #selector(ControlCenterWindow.toggleSidePanelStrip(_:)):
            item.state = PultSidePanel.isShown ? .on : .off
            return true
        case #selector(ControlCenterWindow.toggleProfileCard(_:)):
            item.state = inProfiles && m.inspectorShown ? .on : .off
            return inProfiles
        case #selector(ControlCenterWindow.goBackAction(_:)):
            return PultHistory.shared.canGoBack || DocumentsModel.shared.openedHere != nil
        case #selector(ControlCenterWindow.goForwardAction(_:)): return PultHistory.shared.canGoForward
        case #selector(ControlCenterWindow.kabanNewProfile(_:)):
            return true
        case #selector(ControlCenterWindow.kabanOpenProfiles(_:)):
            return inProfiles && m.section != .archived && !targets.isEmpty
        case #selector(ControlCenterWindow.addBookmark(_:)):
            retitle(item, String(localized: "Дублировать профиль"))
            return inProfiles && targets.count == 1
        case #selector(ControlCenterWindow.showFind(_:)):
            retitle(item, inProfiles ? String(localized: "Найти профиль") : String(localized: "Найти…"))
            return true
        case #selector(ControlCenterWindow.importBookmarks(_:)), #selector(ControlCenterWindow.exportBookmarks(_:)):
            return BookmarkScope.shared.sharedOnScreen || bookmarksProfile() != nil
        default:
            return PultKeys.validate(item)   // ⌘1…⌘9 — разделы пульта
        }
    }

    static func newProfile() {
        if !ControlCenter.model.showsProfilesTable { ControlCenter.show(.profiles()) }
        guard ControlCenter.model.showsProfilesTable else { return }
        ProfilesWindow.model.quickCreate()   // сразу, без листа; лист — «Новый профиль с прокси…»
    }

    static func openSelected() {
        let m = ProfilesWindow.model
        guard ControlCenter.model.showsProfilesTable, m.section != .archived else { return }
        m.openAsking(targets)   // больше 10 окон — с вопросом
    }

    /// ⌘D — копия профиля. false — нечего дублировать.
    @discardableResult
    static func duplicateSelected() -> Bool {
        let m = ProfilesWindow.model
        guard ControlCenter.model.showsProfilesTable, targets.count == 1, let id = targets.first else { return false }
        m.duplicate(id)
        return true
    }

    /// Чьи закладки читать и писать пунктами «Импорт…» и «Экспорт закладок…», пока впереди пульт: в разделе
    /// «Закладки и история» — профиль, выбранный там; в «Профилях» — единственный выделенный. Иначе пункты серые:
    /// непонятно, о каком профиле речь.
    static func bookmarksProfile() -> Profile? {
        let store = BrowserApp.shared.profiles
        let found: Profile?
        switch ControlCenter.model.pane {
        // Архивный профиль в «Закладках и истории» не показан (там «Выберите профиль») — и пункты меню его не трогают.
        case .library: found = store.profile(ControlCenter.model.libraryRef.profileID).flatMap { $0.state == .active ? $0 : nil }
        case .profiles,
             .today where ControlCenter.model.showsProfilesTable:
            let picked = targets
            found = picked.count == 1 ? store.profile(picked.first) : nil
        default: found = nil
        }
        // Профиль уже удаляется: импортировать в него нечего, пункты серые.
        return found?.state == .pendingDeletion ? nil : found
    }

    // MARK: Клавиши таблицы профилей

    /// Набранное подряд начало названия и время последней буквы (от запуска системы). Пауза дольше `typePause` —
    /// набор начинается заново, как в Finder.
    private static var typed = ""
    private static var typedAt: TimeInterval = 0
    static let typePause: TimeInterval = 1
    static func forgetTyped() { typed = "" }

    /// Нажатие в таблице профилей, которое таблица SwiftUI сама не обрабатывает:
    /// буква или цифра — перейти к первому профилю, чьё название начинается с набранного; пробел — показать или
    /// скрыть карточку выделенного профиля (внутри набора пробел — часть названия). true — нажатие обработано.
    static func tableKey(_ event: NSEvent, in w: NSWindow) -> Bool {
        guard ControlCenter.model.showsProfilesTable,
              let table = w.firstResponder as? NSTableView, table.tableColumns.count > 1,   // не боковое меню
              event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty,
              let chars = event.characters, chars.count == 1, let ch = chars.first else { forgetTyped(); return false }
        let m = ProfilesWindow.model
        let typing = !typed.isEmpty && event.timestamp - typedAt <= typePause
        if ch == " ", !typing {
            guard !m.selectedVisible.isEmpty else { return false }
            m.inspectorShown.toggle()
            return true
        }
        guard ch.isLetter || ch.isNumber || (ch == " " && typing) else { forgetTyped(); return false }
        typed = (typing ? typed : "") + chars
        typedAt = event.timestamp
        if let id = m.typeSelect(typed), let row = m.rows.firstIndex(where: { $0.id == id }) { table.scrollRowToVisible(row) }
        return true
    }

    /// Поставить курсор в поле поиска на панели пульта.
    @discardableResult
    static func focusSearch(in w: NSWindow) -> Bool {
        // При смене вида «Главной» старая панель могла ещё не получить поле от общей таблицы.
        // В этом случае ⌘F всё равно ищет профиль, не открывая второе окно с общим поиском.
        if let window = w as? ControlCenterWindow, window === ControlCenter.window,
           ControlCenter.model.showsFullTable, KabanLock.shared.isOpen {
            window.pultBar?.ensureTableSearch(in: window)
        }
        if let item = w.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first {
            w.layoutIfNeeded()
            item.beginSearchInteraction()
            // Сразу после установки поля AppKit ещё может раскрывать его из лупы.
            // Не переводим фокус, если за это время открыли другой раздел или редактор.
            let pane = ControlCenter.model.pane
            DispatchQueue.main.async { [weak w, weak item] in
                guard let w, let item, ControlCenter.model.pane == pane, w.toolbar?.items.contains(item) == true,
                      item.searchField.window === w, item.searchField.currentEditor() == nil,
                      !(w.firstResponder is NSTextView) else { return }
                w.makeFirstResponder(item.searchField)
            }
            return true
        }
        if let field = searchField(in: w.contentView) { return w.makeFirstResponder(field) }
        return false
    }

    private static func searchField(in view: NSView?) -> NSSearchField? {
        // Спрятанное (страница «Главной» под другим разделом) не в счёт: курсор ушёл бы в невидимое поле.
        guard let view, !view.isHidden else { return nil }
        if let f = view as? NSSearchField { return f }
        for v in view.subviews { if let f = searchField(in: v) { return f } }
        return nil
    }
}

/// Перед закрытием пульта — вопрос о несохранённых правках карточки.
@MainActor
final class ControlCenterCloseGuard: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { ProfilesWindow.model.resolvePending(); return true }
}
