// Документы в главном меню: «Сохранить документ» (⌘S) и «Сохранить документ как…» (⌥⇧⌘S) в «Файле» и меню «Таблица»,
// которое стоит в главном меню, только пока в разделе «Документы» открыта таблица.
import AppKit

/// Пункты «Файла» для открытого документа. В окне профиля они погашены: там ⌘S, как и раньше, достаётся странице.
@MainActor
final class DocMenuActions: NSObject, NSMenuItemValidation {
    static let shared = DocMenuActions()

    /// Перед человеком раздел «Документы» или «Таблицы» пульта (в проверках подменяется).
    static var isFront: @MainActor () -> Bool = { ControlCenter.window?.isKeyWindow == true && DocumentsModel.shared.openedHere != nil }

    private var model: DocumentsModel { .shared }

    static var fileItems: [NSMenuItem] {
        [MainMenuBuilder.item("Сохранить документ", #selector(save(_:)), "s", target: shared),
         MainMenuBuilder.item("Сохранить документ как…", #selector(saveAs(_:)), "s", [.command, .option, .shift], target: shared)]
    }

    @objc func save(_ sender: Any?) { model.saveNow() }
    @objc func saveAs(_ sender: Any?) { model.saveAs() }

    /// «Сохранить» — для таблицы и текста; «Сохранить как…» — ещё и для файла в просмотре (отдаёт исходник).
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard Self.isFront(), let c = model.openCard else { return false }
        // Повреждённую копию «Сохранить» не берёт: записывать нечего.
        return item.action == #selector(saveAs(_:)) || (c.kind != .file && model.opened?.isBroken != true)
    }
}

/// Меню «Таблица»: те же команды, что по правой кнопке в сетке (`DocGridMenu.fill`), только без буфера — он в «Правке».
/// Пункты собираются при показе меню: постоянное меню, которое следит за таблицей, пересобиралось бы на каждую правку.
@MainActor
final class DocTableMenu: NSObject, NSMenuDelegate {
    static let shared = DocTableMenu()
    static let id = NSUserInterfaceItemIdentifier("app.kaban.menu.table")

    /// Таблица, открытая в разделе: её сетка и выполняет команды.
    static var controller: DocSheetController? {
        guard case .sheet(let m)? = DocumentsModel.shared.opened?.content else { return nil }
        return m.editor as? DocSheetController
    }

    /// Поставить меню перед «Окном» или убрать его. Зовёт раздел, когда таблица открылась или закрылась.
    static func set(shown: Bool, in main: NSMenu? = NSApp.mainMenu) {
        guard let main else { return }
        let now = main.items.first { $0.identifier == id }
        guard shown else {
            if let now { main.removeItem(now) }
            return
        }
        guard now == nil else { return }
        let menu = NSMenu(title: String(localized: "Таблица"))
        menu.autoenablesItems = false
        menu.delegate = shared
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.identifier = id
        item.submenu = menu
        main.insertItem(item, at: main.items.firstIndex { $0.submenu != nil && $0.submenu === NSApp.windowsMenu } ?? main.numberOfItems)
        shared.menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard DocMenuActions.isFront(), let c = Self.controller else {
            let stub = NSMenuItem(title: String(localized: "Перейдите к таблице в разделе «Таблицы»"), action: nil, keyEquivalent: "")
            stub.isEnabled = false
            menu.addItem(stub)
            return
        }
        DocGridMenu.fill(menu, c, clipboard: false)
    }
}
