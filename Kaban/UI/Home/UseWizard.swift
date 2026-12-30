// Мастер «Чем будете пользоваться?»: какие разделы левого меню и блоки «Главной» показывать
import AppKit
import SwiftUI

/// Мастер «Чем будете пользоваться?» (H9). Отдельный шаг после листа приветствия у нового человека и пункт
/// «Настройки → Вид → Что показывать…» у всех. Выбор только прячет и показывает строки левого меню (`SidebarLayout.hidden`)
/// и блоки «Главной» (`HomeLayout.hidden`): ничего не удаляется и не выключается, скрытое открывается через ⌘K и верхнее меню.
/// Своей записи у мастера нет: галочки читаются из тех же двух настроек, поэтому сброс — `LookReset` (обе там есть),
/// а порядок, названия и прочая ручная настройка меню и «Главной» при повторном проходе остаются.
@MainActor
enum UseWizard {
    /// Чем пользуются. Порядок — порядок галочек на листе.
    enum Part: String, CaseIterable, Identifiable {
        case browser, proxies, documents, sheets, notes, mail, tempMail, passwords, automation, sync
        var id: String { rawValue }

        /// «Профили и браузер» выключить нельзя: без них программы нет.
        var isFixed: Bool { self == .browser }

        var title: String {
            switch self {
            case .browser: String(localized: "Профили и браузер")
            case .sheets: String(localized: "Таблицы")
            case .automation: String(localized: "Прогрев и сценарии")
            default: panes.first?.title ?? ""
            }
        }

        var detail: String {
            switch self {
            case .browser: String(localized: "Профили, вкладки, закладки, куки и загрузки. Всегда на месте.")
            case .proxies: String(localized: "Свой адрес в сети для каждого профиля.")
            case .documents: String(localized: "Тексты и файлы с этого Mac.")
            case .sheets: String(localized: "Свои таблицы — в разделе «Документы», включаются вместе с ним.")
            case .notes: String(localized: "Быстрые записи со списками и заголовками.")
            case .mail: String(localized: "Свои почтовые ящики в одном месте.")
            case .tempMail: String(localized: "Одноразовые адреса для регистраций.")
            case .passwords: String(localized: "Сохранённые входы, у каждого профиля свои.")
            case .automation: String(localized: "Kaban сам ходит по сайтам и повторяет записанные действия.")
            case .sync: String(localized: "Одно действие сразу в нескольких окнах.")
            }
        }

        var symbol: String {
            switch self {
            case .browser: "person.2"
            case .sheets: "tablecells"
            default: panes.first?.systemImage ?? "circle"
            }
        }

        /// Строки левого меню этой части. «Таблицы» живут в «Документах»: строка видна, пока отмечено хоть одно из двух.
        var panes: [ControlPane] {
            switch self {
            case .browser: []
            case .proxies: [.proxies]
            case .documents, .sheets: [.documents]
            case .notes: [.notes]
            case .mail: [.mail]
            case .tempMail: [.tempMail]
            case .passwords: [.passwords]
            case .automation: [.robot, .scenarios]
            case .sync: [.sync]
            }
        }

        /// Блоки «Главной» этой части.
        var blocks: [HomeBlock] {
            switch self {
            case .documents: [.docs]
            case .sheets: [.sheets]
            case .notes: [.notes]
            case .mail: [.mail]
            default: []
            }
        }
    }

    /// Готовые наборы одной кнопкой.
    enum Preset: String, CaseIterable, Identifiable {
        case browser, office, all
        var id: String { rawValue }

        var title: String {
            switch self {
            case .browser: String(localized: "Только браузер")
            case .office: String(localized: "Браузер и офис")
            case .all: String(localized: "Показать всё")
            }
        }

        /// Что останется на виду — одной строкой под наборами (U9).
        var note: String {
            switch self {
            case .browser: String(localized: "Останутся: профили, прокси, пароли.")
            case .office: String(localized: "Останутся: профили, прокси, пароли, документы, таблицы, заметки, почта.")
            case .all: String(localized: "Все разделы на виду.")
            }
        }

        var parts: Set<Part> {
            switch self {
            case .browser: [.browser, .proxies, .passwords]
            case .office: [.browser, .proxies, .passwords, .documents, .sheets, .notes, .mail]
            case .all: Set(Part.allCases)
            }
        }
    }

    // MARK: Состав

    /// Что отмечено сейчас — по настройкам меню и «Главной».
    static func parts(sidebar: SidebarLayout, home: HomeLayout) -> Set<Part> {
        Set(Part.allCases.filter { p in
            p.isFixed || (p.panes.allSatisfy { !sidebar.hidden.contains($0.rawValue) } && p.blocks.allSatisfy(home.shows))
        })
    }

    /// Настройки меню и «Главной» после выбора. Трогается только видимость строк и блоков из списка мастера, и только
    /// та, что действительно меняется: «Показать всё» у нового человека не меняет ничего.
    static func applied(_ picked: Set<Part>, sidebar: SidebarLayout, home: HomeLayout) -> (sidebar: SidebarLayout, home: HomeLayout) {
        var s = sidebar, h = home
        let on = picked.union(Part.allCases.filter(\.isFixed))
        var panes: [ControlPane] = [], blocks: [HomeBlock] = []
        for p in Part.allCases {
            for x in p.panes where !panes.contains(x) { panes.append(x) }
            for x in p.blocks where !blocks.contains(x) { blocks.append(x) }
        }
        for pane in panes {
            let shown = Part.allCases.contains { $0.panes.contains(pane) && on.contains($0) }
            if s.hidden.contains(pane.rawValue) == shown { s.set(.pane(pane), shown: shown) }
        }
        for b in blocks {
            let shown = Part.allCases.contains { $0.blocks.contains(b) && on.contains($0) }
            if h.shows(b) != shown { h.set(b, shown: shown) }
        }
        return (s, h)
    }

    /// Галочка поставлена или снята. «Таблицы» живут в разделе «Документы» (U9): без «Документов» их нет,
    /// а «Таблицы» включают и «Документы».
    static func toggled(_ p: Part, _ on: Bool, in set: Set<Part>) -> Set<Part> {
        guard !p.isFixed else { return set }
        var out = set
        if on { out.insert(p) } else { out.remove(p) }
        if p == .documents, !on { out.remove(.sheets) }
        if p == .sheets, on { out.insert(.documents) }
        return out
    }

    static var current: Set<Part> { parts(sidebar: .current, home: .current) }

    static func apply(_ picked: Set<Part>) {
        let s = SidebarLayout.current, h = HomeLayout.current
        let new = applied(picked, sidebar: s, home: h)
        if new.sidebar != s { SidebarLayout.current = new.sidebar }
        if new.home != h { HomeLayout.current = new.home }
        SettingsLive.shared.changed()
    }

    // MARK: Кому показывать

    /// Под автотестами первый запуск случается в каждом прогоне: мастер не должен вставать поверх чужих проверок.
    static var startsWithFirstRun = NSClassFromString("XCTestCase") == nil

    /// Новый человек: своих профилей нет, меню и «Главную» ещё не настраивали. У того, у кого программа уже стояла,
    /// мастер сам не появляется — у него ничего не меняется.
    static var isNewPerson: Bool {
        let db = BrowserApp.shared.database
        return FirstSteps.ownProfiles.isEmpty && db.setting(SidebarLayout.key) == nil && db.setting(HomeLayout.key) == nil
    }

    // MARK: Лист

    private(set) static var sheet: NSWindow?
    private static var after: (@MainActor () -> Void)?

    /// Показать лист на пульте. `then` — что сделать, когда лист ушёл (после приветствия — «Создать первый профиль»).
    static func show(then: (@MainActor () -> Void)? = nil) {
        if sheet != nil { then?(); return }
        if ControlCenter.window == nil { ControlCenter.show() }
        guard let host = ControlCenter.window else { then?(); return }
        let hc = NSHostingController(rootView: UseWizardView(on: current) { picked in close(picked) })
        hc.sizingOptions = []
        let size = NSSize(width: UseWizardView.width, height: max(380, hc.view.fittingSize.height))
        let w = UseWizardSheetWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = String(localized: "Чем будете пользоваться?")
        w.contentViewController = hc
        w.setContentSize(size)
        sheet = w
        after = then
        host.beginSheet(w)
    }

    /// Закрыть лист. `picked` — выбор по «Готово»; nil — Esc: ничего не меняется (у нового человека это «показать всё»).
    static func close(_ picked: Set<Part>?) {
        guard let w = sheet else { return }
        sheet = nil
        if let picked { apply(picked) }
        if let parent = w.sheetParent { parent.endSheet(w) } else { w.orderOut(nil) }
        if let then = after {
            after = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { then() } }
        }
    }
}

/// Лист мастера: Esc закрывает его без перемен.
final class UseWizardSheetWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated { UseWizard.close(nil) }
    }
}

struct UseWizardView: View {
    @State var on: Set<UseWizard.Part>
    /// Выбор; nil — закрыть без перемен.
    let done: @MainActor (Set<UseWizard.Part>?) -> Void

    static let width: CGFloat = 620

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Чем будете пользоваться?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("В левом меню и на «Главной» останется только отмеченное. Ничего не удаляется и не выключается: скрытый раздел открывается через ⌘K и верхнее меню, а изменить выбор можно в «Настройки → Вид».")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Готовый набор", selection: Binding(get: { UseWizard.Preset.allCases.first { $0.parts == on } }, set: { p in if let p { on = p.parts } })) {
                ForEach(UseWizard.Preset.allCases) { Text(verbatim: $0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .help("Готовые наборы: отметить всё нужное одним нажатием")
            Text(verbatim: UseWizard.Preset.allCases.first { $0.parts == on }?.note ?? String(localized: "Свой набор: останется отмеченное ниже."))
                .font(.callout).foregroundStyle(.secondary).padding(.top, -6)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 18, alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], alignment: .leading, spacing: 10) {
                ForEach(UseWizard.Part.allCases) { row($0) }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Пропустить") { done(nil) }
                    .help("Показать всё, ничего не менять")
                Spacer()
                Button("Готово") { done(on) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: Self.width)
    }

    private func row(_ p: UseWizard.Part) -> some View {
        Toggle(isOn: Binding(get: { p.isFixed || on.contains(p) }, set: { v in on = UseWizard.toggled(p, v, in: on) })) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: p.symbol).frame(width: 20).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: p.title)
                    Text(verbatim: p.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(p.isFixed)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Строка вкладки «Вид»: пройти мастер заново.
struct UseWizardRow: View {
    @ObservedObject private var pult = ControlCenter.model

    var body: some View {
        let _ = pult.tick
        let hidden = UseWizard.Part.allCases.count - UseWizard.current.count
        SettingRow("Разделы Kaban", note: hidden == 0
                   ? String(localized: "Какие разделы видны в левом меню и на «Главной». Сейчас показано всё.")
                   : String(localized: "Какие разделы видны в левом меню и на «Главной». Скрыто: \(hidden) — они остаются в ⌘K и верхнем меню.")) {
            Button("Что показывать…") { ControlCenter.show(); UseWizard.show() }
                .help("Пройти настройку заново: выбрать, чем вы пользуетесь")
        }
    }
}
