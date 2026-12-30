// Документы в ⌘K: по названию — из пульта и из окна профиля. Документы общие, как общие заметки; запертый Kaban
// списка не отдаёт (`DocStore.list` пуст). Выбранный документ открывается в разделе «Документы» пульта.
import AppKit

@MainActor
enum DocQuickOpen {
    static let commandPrefix = "documents.open."

    static func items(limit: Int = 500) -> [QuickOpenItem] {
        DocStore.shared.list().prefix(limit).map { c in
            QuickOpenItem(id: "doc:\(c.id.uuidString)", group: .materials, symbol: DocWords.symbol(c), title: c.title,
                          subtitle: DocShelf.quickSubtitle(c),
                          action: .command(commandPrefix + c.id.uuidString),
                          keywords: (DocGroup.of(c) == .sheets ? ["таблица", "table", "sheet"] : []) + ["документ", "document", "файл", c.ext], searchSubtitle: false, modified: c.modified)
        }
    }

    /// Выбран документ в ⌘K. false — это не документ, а обычная команда.
    static func run(_ id: String) -> Bool {
        guard id.hasPrefix(commandPrefix) else { return false }
        guard let doc = UUID(uuidString: String(id.dropFirst(commandPrefix.count))), DocStore.shared.card(doc) != nil else { AppFocus.beep(); return true }
        ControlCenter.show(.documents)
        DocumentsModel.shared.open(doc)
        return true
    }
}

extension DocumentsModel {
    /// ⌘[ при открытом документе — назад к списку, а не в прошлый раздел. false — документ не открыт.
    @discardableResult
    func backToList() -> Bool {
        guard ControlCenter.model.pane == .documents, opened != nil else { return false }
        close()
        return true
    }
}
