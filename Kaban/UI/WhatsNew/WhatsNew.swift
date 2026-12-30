import AppKit
import SwiftUI

/// «Что нового» — один раз после обновления тем, кто уже работал в прежней версии; потом — в меню «Справка» и в ⌘K.
/// Выпуская версию с новым текстом: поменять `version` и `items`. Не поменяли — окно само не появится.
@MainActor
enum WhatsNew {
    static let version = "1.1"
    static let key = "whatsNew.seen"
    /// Под автотестами — только по просьбе самого теста.
    static var enabled = !KabanLock.isUnderChecks
    private(set) static var window: NSWindow?

    struct Item: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let text: String
        let open: @MainActor () -> Void
    }

    static var items: [Item] {
        [Item(id: "home", symbol: ControlPane.today.systemImage, title: String(localized: "«Главная»"),
              text: String(localized: "Закреплённые профили, дела на сегодня и таблица всех профилей — на одном экране.")) { ControlCenter.show(.today) },
         Item(id: "inbox", symbol: ControlPane.inbox.systemImage, title: String(localized: "«Входящие»"),
              text: String(localized: "Новое со всех открытых профилей одним списком. Мешает — включите «Не беспокоить».")) { ControlCenter.show(.inbox) },
         Item(id: "telegram", symbol: ControlPane.workChats.systemImage, title: String(localized: "Telegram сбоку"),
              text: String(localized: "Ваши чаты рядом с любой страницей. С профилями они не связаны.")) { ControlCenter.show(.workChats()) },
         Item(id: "backup", symbol: "externaldrive", title: String(localized: "Копия базы"),
              text: String(localized: "Профили, прокси, пароли и настройки — в одном файле под паролем. Можно делать по расписанию.")) { SettingsWindow.show(row: .backupNow) },
         Item(id: "lock", symbol: "lock", title: String(localized: "Замок Kaban"),
              text: String(localized: "Окна скрыты, пока вы не приложите палец или не введёте пароль Mac.")) { SettingsWindow.show(row: .lock) },
         Item(id: "scenarios", symbol: ControlPane.scenarios.systemImage, title: String(localized: "Сценарии"),
              text: String(localized: "Покажите действия один раз — Kaban повторит их в выбранных профилях.")) { ControlCenter.show(.scenarios()) }]
    }

    static func markSeen() { BrowserApp.shared.database.setSetting(key, version) }

    /// Запуск программы, после окон прошлого сеанса.
    static func launched() {
        let app = BrowserApp.shared
        guard enabled, app.settings.firstRunDone, app.database.setting(key) != version else { return }
        markSeen()
        show()
    }

    static func show() {
        guard KabanLock.shared.gate("whatsNew", ask: false, later: { show() }) else { return }
        let w = window ?? makeWindow()
        KabanLock.shared.front(w, key: true)
        AppFocus.activate()
    }

    private static func makeWindow() -> NSWindow {
        let w = SettingsPanelWindow(contentViewController: NSHostingController(rootView: WhatsNewView()))   // ⌘W закрывает
        w.styleMask = [.titled, .closable]
        w.title = String(localized: "Что нового в Kaban")
        w.identifier = NSUserInterfaceItemIdentifier("KabanWhatsNew")
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.center()
        window = w
        return w
    }

    /// Строка ведёт на место; окно уходит, чтобы его не закрывать.
    static func open(_ item: Item) {
        window?.close()
        item.open()
    }
}

struct WhatsNewView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Что нового в версии \(WhatsNew.version)").font(.title2.bold()).padding(.horizontal, 8).padding(.bottom, 8)
            ForEach(WhatsNew.items) { item in
                Button { WhatsNew.open(item) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.symbol).font(.title3).frame(width: 28).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.title).fontWeight(.semibold)
                            Text(verbatim: item.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                }
                .buttonStyle(.hitPlain)
            }
            HStack {
                Spacer()
                Button("Готово") { WhatsNew.window?.close() }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 10).padding(.horizontal, 8)
        }
        .padding(16)
        .frame(width: 460)
    }
}
