// Действия раздела «Закладки» пульта: какой набор на экране, правка с отменой (⌘Z), открытие в профиле, файлы.
import AppKit
import SwiftUI

/// Что показывает раздел «Закладки и история»: общие закладки или закладки выбранного профиля, и в каком профиле
/// открывать общие. Раздел открывается на «Общих».
@MainActor
final class BookmarkScope: ObservableObject {
    static let shared = BookmarkScope()
    static let targetKey = "bookmarks.openProfile"

    enum Command: Equatable { case newBookmark, newFolder, importFile, exportFile, moveUp, moveDown }

    /// На экране общие закладки, а не профиль из `ControlCenterModel.libraryRef`.
    @Published var showsShared = true
    /// Кнопка панели раздела просит дерево о действии; дерево выполняет и сбрасывает.
    @Published var command: Command?
    @Published private var targetStamp = 0

    /// Общие закладки на экране пульта (для пунктов «Импорт…» и «Экспорт закладок…» меню «Файл»).
    var sharedOnScreen: Bool { showsShared && ControlCenter.model.pane == .library && ControlCenter.model.libraryPage == 0 }

    /// Профиль, в котором открываются общие закладки: выбранный в прошлый раз, иначе последний, где работали, иначе
    /// первый рабочий.
    var target: UUID {
        get {
            let app = BrowserApp.shared
            let saved = UserDefaults.standard.string(forKey: Self.targetKey).flatMap(UUID.init(uuidString:))
            return saved.flatMap { app.workingProfile($0)?.id }
                ?? app.windows.lastActiveProfileID.flatMap { app.workingProfile($0)?.id } ?? app.defaultProfile.id
        }
        set {
            UserDefaults.standard.set(newValue.uuidString, forKey: Self.targetKey)
            targetStamp += 1
        }
    }
}

/// Цель записей отмены: живёт всю работу программы, поэтому ⌘Z после закрытия раздела не обращается к ушедшему объекту.
@MainActor
final class BookmarkUndoAnchor {
    static let shared = BookmarkUndoAnchor()
}

@MainActor
enum BookmarkActions {
    static var store: BookmarkStore { BrowserApp.shared.bookmarks }

    /// Записать правку и положить обратную в отмену окна. false — база не приняла, в ней всё по-старому.
    @discardableResult
    static func run(_ edit: BookmarkEdit?, name: String, undo: UndoManager?) -> Bool {
        guard let edit, !edit.isEmpty else { return false }
        guard let back = store.perform(edit) else {
            AppFocus.beep()
            Toast.show(verbatim: QuickBookmark.notSaved, in: Toast.controlCenterWindow, isError: true)
            return false
        }
        if let undo, !back.isEmpty {
            undo.registerUndo(withTarget: BookmarkUndoAnchor.shared) { _ in
                MainActor.assumeIsolated { _ = run(back, name: name, undo: undo) }
            }
            undo.setActionName(name)
        }
        return true
    }

    /// Сколько вкладок открыть и спрашивать ли: больше `openAsk` — вопрос, больше `openLimit` — только первые.
    nonisolated static func openPlan(_ count: Int) -> (open: Int, ask: Bool) {
        (min(count, BookmarkTree.openLimit), count > BookmarkTree.openAsk)
    }

    /// Открыть закладки в окне профиля — через его прокси и со всеми его настройками. Сам пульт в сеть не ходит.
    static func open(_ marks: [Bookmark], in profile: UUID, confirm: @MainActor (Int, Int) -> Bool = askOpen) {
        let urls = marks.compactMap { URL(string: $0.url) }
        guard !urls.isEmpty else { AppFocus.beep(); return }
        let plan = openPlan(urls.count)
        if plan.ask, !confirm(plan.open, urls.count) { return }
        BrowserApp.shared.windows.open(urls: Array(urls.prefix(plan.open)), in: .persistent(profile))
    }

    static func askOpen(_ open: Int, _ all: Int) -> Bool {
        let text = open < all ? String(localized: "В папке закладок: \(all). Откроются первые \(open) — каждая своей вкладкой.")
                              : String(localized: "Каждая закладка откроется своей вкладкой.")
        return NSAlert.ask(String(localized: "Открыть вкладок: \(open)?"), text, yes: String(localized: "Открыть"))
    }

    static func copyAddress(_ urls: [String]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urls.joined(separator: "\n"), forType: .string)
    }

    /// Название набора для подписей: «Общие» или имя профиля.
    static func setName(_ set: UUID?) -> String {
        set.map { BrowserApp.shared.profileName(.persistent($0)) } ?? BookmarkMenus.sharedTitle
    }
}

/// Файл закладок HTML для одного набора пульта: общие (nil) или профиль. Импорт — только из файла, выбранного человеком.
extension BookmarkFiles {
    static func importSet(_ set: UUID?, window: NSWindow?) {
        if let set { importHTML(profileID: set, named: BookmarkActions.setName(set), window: window); return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.html]
        p.message = String(localized: "Закладки добавятся в общие — их увидят все профили.") + " "
            + String(localized: "Выберите файл закладок (Safari: Файл → Экспорт → Закладки; Chrome/Arc: Менеджер закладок → Экспорт)")
        guard p.runModal() == .OK, let url = p.url else { return }
        var encoding = String.Encoding.utf8
        guard let html = try? String(contentsOf: url, usedEncoding: &encoding) else {
            Toast.showError(String(localized: "Файл закладок не прочитан"), details: url.lastPathComponent, in: window); return
        }
        guard let n = try? BrowserApp.shared.bookmarks.importHTML(html, profileID: nil) else {
            Toast.show("Закладки не сохранились. Проверьте свободное место на диске", in: window, isError: true); return
        }
        Toast.show(verbatim: importedText(n), in: window, isError: n == .init())
    }

    static func exportSet(_ set: UUID?) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Kaban Bookmarks.html"
        p.allowedContentTypes = [.html]
        p.message = set == nil ? String(localized: "Общие закладки") : String(localized: "Закладки профиля «\(BookmarkActions.setName(set))»")
        guard p.runModal() == .OK, let url = p.url else { return }
        BrowserWindowController.report(Result { try BrowserApp.shared.bookmarks.exportHTML(set: set).write(to: url, atomically: true, encoding: .utf8) },
                                       saved: url, in: Toast.controlCenterWindow)
    }
}
