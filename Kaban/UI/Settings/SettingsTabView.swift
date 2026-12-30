// Содержимое вкладок окна настроек.
import AppKit
import SwiftUI

/// Значения настроек, прочитанные прямо из хранилища: окно живёт долго, а то же самое меняют и в других местах
/// («Входящие», меню, замок). Перерисовка — после своей правки и когда окно настроек снова впереди.
@MainActor
final class SettingsLive: ObservableObject {
    static let shared = SettingsLive()
    private var watch: NSObjectProtocol?

    init() {
        watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] n in
            let id = ObjectIdentifier(n.object as AnyObject)
            MainActor.assumeIsolated { if let w = SettingsPlace.window, ObjectIdentifier(w) == id { self?.changed() } }
        }
    }

    func changed() { objectWillChange.send() }

    /// Строка, к которой привёл ⌘K (`SettingsSearch`): подсвечена, пока не выйдет время.
    @Published private(set) var highlighted: SettingsRow?
    private var fade: Task<Void, Never>?

    func highlight(_ row: SettingsRow) {
        highlighted = row
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(SettingsRow.highlightTime))
            if !Task.isCancelled { self?.highlighted = nil }
        }
    }

    func binding<V>(_ get: @escaping @MainActor () -> V, _ set: @escaping @MainActor (V) -> Void) -> Binding<V> {
        Binding(get: { get() }, set: { [weak self] v in set(v); self?.changed() })
    }

    /// Настройка программы (`AppSettings`); `then` — что сделать после записи.
    func setting<V>(_ path: ReferenceWritableKeyPath<AppSettings, V>, then: @escaping @MainActor (V) -> Void = { _ in }) -> Binding<V> {
        binding({ BrowserApp.shared.settings[keyPath: path] }, { BrowserApp.shared.settings[keyPath: path] = $0; then($0) })
    }
}

extension Text {
    /// Пояснение под названием строки настроек: 12 пунктов — мельче в настройках ничего нет.
    func settingNote() -> some View {
        font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Строка настроек: название и справа от него кнопка или другое управление, под ними пояснение на всю ширину строки —
/// так же, как у строки с выключателем (иначе широкая кнопка сжимала пояснение в столбик на 3–4 строки).
struct SettingRow<Control: View>: View {
    private let title: LocalizedStringKey
    private let note: Text
    private let control: Control

    init(_ title: LocalizedStringKey, _ note: LocalizedStringKey, @ViewBuilder control: () -> Control) {
        self.title = title; self.note = Text(note); self.control = control()
    }

    init(_ title: LocalizedStringKey, note: String, @ViewBuilder control: () -> Control) {
        self.title = title; self.note = Text(verbatim: note); self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.noteGap) {
            HStack(alignment: .center, spacing: 12) {
                Text(title)
                Spacer(minLength: 8)
                control
            }
            note.settingNote().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Между названием с кнопкой и пояснением.
    static var noteGap: CGFloat { 4 }
}

/// Строка настроек с переключателем.
struct SettingToggle: View {
    private let title: LocalizedStringKey
    private let note: LocalizedStringKey
    private let isOn: Binding<Bool>

    init(_ title: LocalizedStringKey, _ note: LocalizedStringKey, isOn: Binding<Bool>) {
        self.title = title; self.note = note; self.isOn = isOn
    }

    var body: some View {
        Toggle(isOn: isOn) {
            Text(title)
            Text(note).settingNote()
        }
    }
}

/// Содержимое одной вкладки настроек.
struct SettingsTabView: View {
    /// Старое окно: вкладка сама меряет высоту и просит окно подстроиться. Страница: занимает всё место вкладки окна браузера.
    enum Style { case window, page }

    let tab: SettingsTab
    var style: Style = .window
    /// Вкладке нужна другая высота (только в старом окне).
    var resized: @MainActor () -> Void = {}
    @ObservedObject private var live = SettingsLive.shared
    @State private var isDefault = SettingsTabView.kabanIsDefaultBrowser()

    var body: some View {
        Group {
            if style == .window {
                CappedHeight(width: SettingsWindow.width, cap: SettingsWindow.maxHeight) { form }
            } else {
                form
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { _ in if style == .window { resized() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefault = Self.kabanIsDefaultBrowser()
        }
    }

    private var form: some View {
        ScrollViewReader { proxy in
            Form {
                ForEach(sections, id: \.self) { rows in
                    Section {
                        ForEach(rows, id: \.self) { r in
                            row(r).frame(minHeight: 24)   // с полями формы строка — от 44 точек
                                .background {   // `listRowBackground` в такой форме на macOS не рисуется
                                    if live.highlighted == r { RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.3)).padding(-6) }
                                }
                        }
                    }
                }
                if style == .page, SettingsSectionReset.canReset(tab) {
                    Section { SettingsSectionResetRow(tab: tab) }
                }
            }
            .formStyle(.grouped)
            .font(.system(size: 13))
            .modifier(SettingsRowFinder(proxy: proxy))
        }
    }

    /// Кнопку «браузер по умолчанию» показываем, только пока Kaban им не стал.
    private var sections: [[SettingsRow]] {
        tab.sections.map { $0.filter { $0 != .defaultBrowser || !isDefault } }.filter { !$0.isEmpty }
    }

    @ViewBuilder private func row(_ r: SettingsRow) -> some View {
        switch r {
        // Основные
        case .defaultBrowser:
            LabeledContent("Браузер по умолчанию") {
                Button("Сделать по умолчанию") {   // коротко: длинная кнопка уезжала на вторую строку под названием
                    NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { _ in
                        Task { @MainActor in isDefault = Self.kabanIsDefaultBrowser() }
                    }
                }
            }
        case .restore:
            SettingToggle("Открывать окна и вкладки прошлого сеанса", "Выключено — Kaban стартует с пустого места.", isOn: live.setting(\.restoreSession))
        case .startsClean:
            SettingToggle("Начинать профиль с чистого окна", "Выключено — закрытый профиль открывается с теми же вкладками.", isOn: live.setting(\.startsClean))
        case .macStart: MacStartRow()
        case .search:
            Picker("Поисковая система", selection: live.setting(\.searchEngine)) {
                ForEach(SearchEngine.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        case .suggestions:
            SettingToggle("Подсказки поисковика в адресной строке", "Пока вы печатаете, поисковик видит набранное.", isOn: live.setting(\.searchSuggestions))
        case .downloadFolders:
            SettingToggle("Раскладывать загрузки по профилям", "Файл ложится в «Загрузки» → Kaban → папка с именем профиля. При «Скрывать имя профиля в окне» папка называется номером профиля. Скачанное раньше остаётся на месте.",
                          isOn: live.setting(\.downloadsByProfile))
        case .howItWorks:
            LabeledContent("Знакомство с Kaban") { Button("Как это работает") { FirstRun.show(force: true) } }
        // Вид
        case .launch: LaunchStartRow()
        case .menuBarIcon: MenuBarIconRow()
        case .homeLook: HomeLookRows()
        case .browserLook: BrowserLookRows()
        case .theme: ThemeRow()
        case .sidebar:
            UseWizardRow()
            SettingRow("Боковое меню", "Порядок, группы, названия и значки строк левого меню пульта.") {
                Button("Настроить меню…") { ControlCenter.show(); ControlCenter.model.customizing = true }
            }
            SettingRow("Левое меню пульта", "Каким меню открывается: целиком, узкой полосой значков или скрытым.") {
                Picker("Левое меню пульта", selection: live.binding({ PultSidebarMemory.state }, {
                    PultSidebar.shared.set($0)
                })) { ForEach(TabSidebarState.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            }
            SettingToggle("Запоминать открытые разделы", "«Главная», «Прокси» и «Загрузки» остаются в памяти и открываются сразу. Выключите, если Mac не хватает памяти.",
                          isOn: live.binding({ PaneShelf.enabled }, { PaneShelf.enabled = $0 }))
        case .tabs:
            Picker("Полоса вкладок", selection: live.binding({ BrowserApp.shared.settings.tabLayout.shown }, {
                BrowserApp.shared.settings.tabLayout = $0
                Self.updateChrome()
            })) { ForEach(TabLayout.offered, id: \.self) { Text($0.title).tag($0) } }
            SettingToggle("Прятать полосу при одной вкладке", "Как в Safari: пока вкладка одна, её название видно в адресной строке, а полосы нет.",
                          isOn: live.setting(\.hideLoneTabStrip) { _ in Self.updateChrome() })
            Picker("Левое меню вкладок", selection: live.binding({ TabSidebarMemory.usual }, {
                TabSidebarMemory.setForAll($0)
                Self.updateChrome()
            })) { ForEach(TabSidebarState.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker("Переключение вкладок клавишами", selection: live.binding({ TabSwitchOrder.current }, { TabSwitchOrder.current = $0 })) {
                ForEach(TabSwitchOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("⌃Tab и ⌃⇧Tab: по порядку на полосе или сначала недавние")
        case .resetLook: LookResetRow()
        // Сайты
        case .blocker:
            SettingToggle("Блокировать рекламу и трекеры", "Для одного сайта выключается щитом в адресной строке.",
                          isOn: live.setting(\.blockerEnabled) { _ in SettingsSectionReset.applyBlocker(); Self.updateChrome() })
        case .consent:
            SettingToggle("Закрывать окна согласия на куки", "Нажимает «Только необходимые» в новых вкладках.", isOn: live.setting(\.cookieBannerAutoClose))
        case .externalLinks:
            externalLinks
        case .linkRules:
            LinkRulesSettingsRows()
        // Уведомления
        case .unread:
            Toggle(isOn: live.setting(\.showUnread) { _ in
                UnreadCenter.shared.settingChanged()
                Self.updateChrome()
            }) {
                Text("Показывать число непрочитанного")
                Text("На вкладках, в таблице профилей и на значке Kaban в Dock.").settingNote()
            }
        case .siteNotifications:
            SiteNotificationSettingsRows()
        // Защита
        case .lock:
            LockSettingsRows()
        case .hideLogins:
            HideLoginsSettingsRow()
        case .hideProfileNames: ProfileNameMaskRow()
        case .passwords:
            SettingRow("Настройки паролей", "Touch ID перед показом пароля и предложение сохранить — в разделе «Пароли», кнопка «Ещё».") {
                Button("Открыть «Пароли»") { ControlCenter.show(.passwords()) }
            }
        case .privacy:
            SettingRow("Приватность", "Предупреждение о мошеннических сайтах всегда включено. Kaban не собирает данные о вас и ничего не отправляет на свои серверы.") {
                Button("Политика приватности") { Legal.openPrivacy() }
            }
        // Прогрев
        case .autoWarm:
            AutoWarmSettingsRow()
        case .warmTraffic:
            WarmTrafficToggle()
        case .warmLists:
            LabeledContent("Маршруты и время прогрева") {
                Button("Списки сайтов и расписание…") { RobotWindow.openSection(profiles: []) }
            }
        // Копия базы
        case .backupNow:
            BackupNowSettingsRow()
        case .backupSchedule:
            BackupScheduleSettingsRows()
        case .backupRestore:
            SettingRow("Возврат из копии", "Можно добавить один профиль или заменить всю базу. Перед заменой Kaban сохранит нынешнюю базу.") {
                Button("Вернуть из копии…") { BackupFlow.restore() }
            }
        // Дополнительно
        case .separateWindow:
            SettingToggle("Настройки — отдельным окном", "Выключено — настройки открываются вкладкой в окне браузера.",
                          isOn: live.binding({ SettingsPlace.opensSeparately }, { SettingsPlace.opensSeparately = $0 }))
        case .developer:
            Toggle(isOn: live.setting(\.developerMode) { on in
                LivePages.applyInspector()
            }) {
                Text("Режим разработчика")
                Text("Страницы видны в Safari → Разработка.").settingNote()
            }
        case .sleep:
            TabSleepSettingsRow()
        case .cleanup:
            CleanupSettingsRows()
        }
    }

    @ViewBuilder private var externalLinks: some View {
        let app = BrowserApp.shared
        let choice = ExternalLinkChoice(mode: app.settings.externalLinkMode, profile: app.settings.externalLinkProfile)
        HStack {
            Picker("Ссылки из других приложений", selection: live.binding({ choice }, { $0.apply(to: app.settings) })) {
                ForEach(ExternalLinkChoice.menu(fixed: choice.profileID ?? app.settings.externalLinkProfile ?? app.defaultProfile.id), id: \.self) {
                    Text(verbatim: $0.title).tag($0)
                }
            }
            if let id = choice.profileID {
                SettingsProfilePick(selected: id) {
                    ExternalLinkChoice.profile($0).apply(to: app.settings)
                    live.changed()
                }
            }
        }
    }

    static func updateChrome() { BrowserApp.shared.windows.controllers.forEach { $0.updateChrome() } }

    /// Kaban открывает ссылки http по умолчанию.
    static func kabanIsDefaultBrowser() -> Bool {
        guard let url = URL(string: "http://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }
}

/// Выбор профиля в строке настроек: список с поиском. Меню из всех профилей на тысячах строится секундами,
/// и найти в нём нужный нельзя.
struct SettingsProfilePick: View {
    let selected: UUID?
    let onSelect: (UUID) -> Void

    var body: some View {
        ProfilePickButton(selected: selected, onSelect: onSelect) {
            Label { Text(verbatim: title).lineLimit(1) } icon: {
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .labelStyle(TitleThenIconLabelStyle())
        }
    }

    private var title: String {
        guard let selected else { return String(localized: "Выберите профиль") }
        guard let p = BrowserApp.shared.profiles.profile(selected), p.state == .active else { return String(localized: "Профиль в архиве") }
        return "\(p.icon) \(p.name)"
    }
}

/// Куда открывать ссылки из других приложений — один выбор вместо двух (режим + профиль).
enum ExternalLinkChoice: Hashable {
    case ask, lastActive, profile(UUID)

    /// Пункты меню — всегда три, сколько бы ни было профилей; сам профиль выбирают рядом, списком с поиском.
    static func menu(fixed id: UUID) -> [Self] { [.lastActive, .ask, .profile(id)] }

    var title: String {
        switch self {
        case .ask: String(localized: "Спрашивать профиль")
        case .lastActive: String(localized: "В последнем активном окне")
        case .profile: String(localized: "Всегда в одном профиле")
        }
    }

    init(mode: ExternalLinkMode, profile: UUID?) {
        switch mode {
        case .ask: self = .ask
        case .lastActive: self = .lastActive
        case .fixed: self = profile.map { .profile($0) } ?? .lastActive
        }
    }

    var mode: ExternalLinkMode {
        switch self { case .ask: .ask; case .lastActive: .lastActive; case .profile: .fixed }
    }

    var profileID: UUID? { if case .profile(let id) = self { id } else { nil } }

    @MainActor func apply(to s: AppSettings) {
        s.externalLinkMode = mode
        if let id = profileID { s.externalLinkProfile = id }
    }
}

/// Высота — сколько нужно содержимому, но не больше `cap`: выше форма прокручивается сама.
private struct CappedHeight: Layout {
    let width: CGFloat
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: min(ideal, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
