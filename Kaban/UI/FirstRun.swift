import AppKit
import SwiftUI

/// Первый запуск: окно «Личный» не открывается — сразу пульт на «Профилях», а поверх него один раз
/// лист приветствия с логотипом и тремя пунктами (решение владельца: оно объясняет главное «по-старому»).
/// Под листом — пустое состояние раздела (`ProfilesWelcome`) с полем для прокси.
@MainActor
enum FirstRun {
    private(set) static var sheet: NSWindow?
    /// После листа приветствия — мастер «Чем будете пользоваться?» (`UseWizard`): только у нового человека и один раз.
    private(set) static var wizardNext = false

    /// Самый первый запуск ещё не отмечен (окно «Личный» в этот раз не открываем).
    static var isPending: Bool { !BrowserApp.shared.settings.firstRunDone && !SmokeTest.isActive }

    /// Отметить первый запуск, показать пульт на «Главной» и лист приветствия. `force` (кнопка «Как это работает»
    /// в настройках) — показать лист ещё раз. `withSheet: false` — только пульт (запуск под автотестами: лист поверх
    /// пульта мешал бы проверкам других листов; сами тесты приветствия зовут `show()` с листом).
    static func show(force: Bool = false, withSheet: Bool = true) {
        let s = BrowserApp.shared.settings
        guard force || !s.firstRunDone, !SmokeTest.isActive else { return }
        let fresh = !s.firstRunDone
        if fresh { SettingsMoved.markSeen(); WhatsNew.markSeen() }   // новому человеку сравнивать не с чем
        s.firstRunDone = true
        ControlCenter.show(withSheet ? .today : .profiles())
        if withSheet, !force { FirstSteps.begin() }
        if withSheet, !force, fresh, UseWizard.startsWithFirstRun, UseWizard.isNewPerson { wizardNext = true }
        guard withSheet, let host = ControlCenter.window else { return }
        if let sheet, sheet.sheetParent === host || sheet.isVisible { return }
        // Если на пульте уже открыт другой лист (например, карточка профиля), AppKit покажет приветствие после него.
        let w = FirstRunSheetWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = String(localized: "Добро пожаловать в Kaban")
        let hc = NSHostingController(rootView: FirstRunView { then in close(then: then) })
        hc.sizingOptions = []
        w.contentViewController = hc
        w.setContentSize(NSSize(width: 560, height: 380))
        sheet = w
        host.beginSheet(w)
    }

    /// Закрыть лист; `then` выполняется после того, как лист ушёл (например, открыть создание профиля).
    static func close(then: (@MainActor () -> Void)? = nil) {
        guard let w = sheet else { then?(); return }
        sheet = nil
        if let parent = w.sheetParent { parent.endSheet(w) } else { w.orderOut(nil) }
        // Сам лист приветствия прежний; следующим шагом — мастер, а действие кнопки («Создать первый профиль») — после него.
        let wizard = wizardNext
        wizardNext = false
        if wizard { DispatchQueue.main.async { MainActor.assumeIsolated { UseWizard.show(then: then) } } }
        else if let then { DispatchQueue.main.async { MainActor.assumeIsolated { then() } } }
    }
}

/// Лист приветствия: Esc закрывает его, как «Позже».
final class FirstRunSheetWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated { FirstRun.close() }
    }
}

struct FirstRunView: View {
    /// Закрыть лист и, если нужно, выполнить действие после закрытия.
    let close: @MainActor (_ then: (@MainActor () -> Void)?) -> Void

    /// Три коротких пункта: главное, чего не видно из меню.
    static var points: [(icon: String, title: String, text: String)] {
        [
            ("person.2", String(localized: "Окно = профиль"),
             String(localized: "У каждого профиля свои куки, входы, история и пароли. Профили не видят друг друга.")),
            ("network", String(localized: "Прокси — при создании профиля"),
             String(localized: "Вставьте строку прокси, когда создаёте профиль, — Kaban проверит его и поставит часовой пояс и место как у прокси. Если прокси не отвечает, страницы не открываются напрямую — настоящий адрес не утечёт.")),
            (BrowserToolbar.controlCenterSymbol, String(localized: "Всё в пульте — ⇧⌘P"),
             String(localized: "Профили, прокси, куки, пароли, прогрев и синхронизатор — в одном окне.")),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppLogo.view(52)
                VStack(alignment: .leading) {
                    Text(verbatim: AppName.full).font(.title2.bold())
                    Text("Браузер на движке Safari с отдельными профилями").foregroundStyle(.secondary)
                }
            }
            ForEach(Self.points, id: \.title) { p in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: p.icon).frame(width: 22).foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) { Text(p.title).fontWeight(.semibold); Text(p.text).font(.callout).foregroundStyle(.secondary) }
                }
            }
            Spacer()
            HStack {
                Button("Справка") { close { AppActions.shared.showHelp(nil) } }
                Spacer()
                Button("Позже") { close(nil) }
                // Первому запуску нужнее всего профиль с прокси — это главная кнопка (Ввод).
                Button("Создать первый профиль") { close { ProfileCreator.show() } }.keyboardShortcut(.defaultAction)
            }
        }.padding(22)
    }
}
