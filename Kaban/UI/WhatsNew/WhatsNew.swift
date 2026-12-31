import AppKit
import SwiftUI

/// «Что нового» — один раз после обновления тем, кто уже работал в прежней версии; потом — в меню «Справка» и в ⌘K.
/// Выпуская версию с новым текстом: поменять `version` и `items`. Не поменяли — окно само не появится.
@MainActor
enum WhatsNew {
    static let version = "1.2.1"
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
        [Item(id: "search", symbol: "magnifyingglass", title: String(localized: "Поиск по письмам и документам"),
              text: String(localized: "⌘K находит письма, тексты и таблицы по словам внутри. Ищет только на этом Mac.")) { QuickOpen.toggle() },
         Item(id: "trash", symbol: "trash", title: String(localized: "Корзина и прежние версии"),
              text: String(localized: "Удалённый документ можно вернуть 30 дней. Прежняя версия открывается отдельной копией.")) { ControlCenter.show(.documents) },
         Item(id: "sheets", symbol: "tablecells", title: String(localized: "Таблицы — отдельным разделом"),
              text: String(localized: "В левом меню теперь два раздела: «Документы» для текстов и «Таблицы» для таблиц. Сами файлы никуда не переносились.")) { ControlCenter.show(.sheets) },
         Item(id: "backup", symbol: "externaldrive", title: String(localized: "Копия базы в своей папке"),
              text: String(localized: "Копию по расписанию можно класть в выбранную папку. Один профиль возвращается из копии как новый.")) { SettingsWindow.show(row: .backupNow) }]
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
