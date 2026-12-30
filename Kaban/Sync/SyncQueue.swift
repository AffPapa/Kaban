// Порядок повтора в окнах синхронизатора: всем сразу или по очереди, ход повтора.
import Foundation

/// Как повторять в остальных окнах: всем вместе или окно за окном.
enum SyncOrder: String, CaseIterable {
    case together, inTurn

    var title: String {
        switch self {
        case .together: String(localized: "Сразу")
        case .inTurn: String(localized: "По очереди")
        }
    }

    private static let key = "sync.order"
    /// Выбор помнится между запусками; незнакомое значение — «Сразу».
    @MainActor static var saved: SyncOrder {
        get { BrowserApp.shared.database.setting(key).flatMap(SyncOrder.init) ?? .together }
        set { BrowserApp.shared.database.setSetting(key, newValue == .together ? nil : newValue.rawValue) }
    }
}

/// Сколько окон уже сделано.
struct SyncProgress: Equatable {
    var done: Int
    var total: Int
}

/// Одно действие на все окна: общее или у каждого окна своё (свой текст).
struct SyncRound {
    var same: SyncAction?
    var own: [ObjectIdentifier: SyncAction] = [:]
    /// Вкладка главного окна, в которой сделано действие: у повторяющих оно идёт только в её пару (`SyncTabLinks.twin`).
    /// nil — действие к вкладке не привязано (сами вкладки) или его повторяют напрямую.
    var tab: UUID?

    func action(for id: ObjectIdentifier) -> SyncAction? { own[id] ?? same }
    var isTyping: Bool { same == nil }
}

extension SyncAction {
    /// Ждущее действие, которое новое делает ненужным: набор в то же поле и прокрутка — важно только последнее значение.
    /// Действие делается в определённой вкладке: щелчок, ввод, клавиша, прокрутка и переход по адресу.
    var boundToTab: Bool { if case .navigate = self { true } else { touchesPage } }

    func isReplaced(by new: SyncAction) -> Bool {
        switch (self, new) {
        case (.input(let a, _), .input(let b, _)): a.isSame(b)
        case (.scroll, .scroll): true
        default: false
        }
    }
}
