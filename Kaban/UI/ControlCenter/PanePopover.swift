// Окошко под кнопкой строки окна (K6). Кнопки раздела объявлены данными (`PaneTop`) и идут одной группой, поэтому
// своё `.popover` повесить им не на что. Окошко показывается под тем местом строки окна, куда нажали; нажатия не было
// (клавиша, проверка) — у правого верхнего угла раздела. Пользуются «Профили» (фильтр, столбцы) и «Куки» (копия в профиль).
import AppKit
import SwiftUI

@MainActor
enum PanePopover {
    private(set) static var current: NSPopover?
    private static var currentID = ""

    /// Показ готового окошка. В проверках подменяется: окно на экране владельца не нужно.
    static var present: @MainActor (NSPopover) -> Void = { p in
        guard let (view, rect, edge) = anchor() else { return }
        p.show(relativeTo: rect, of: view, preferredEdge: edge)
    }

    /// Показать `content` окошком; повторное нажатие той же кнопки закрывает. `close` — для кнопки «Готово» внутри.
    static func toggle<V: View>(_ id: String, @ViewBuilder _ content: (_ close: @escaping @MainActor () -> Void) -> V) {
        if let c = current, c.isShown, currentID == id { return close() }
        close()
        let host = NSHostingController(rootView: content { PanePopover.close() })
        host.sizingOptions = .preferredContentSize
        let p = NSPopover()
        currentID = id
        p.behavior = .transient
        p.contentViewController = host
        current = p
        present(p)
    }

    static func close() {
        current?.close()
        current = nil
    }

    /// Место под нажатой кнопкой: вид строки окна под мышью и узкая полоска в нём.
    private static func anchor() -> (NSView, NSRect, NSRectEdge)? {
        let event = NSApp.currentEvent
        guard let w = event?.window ?? ControlCenter.window, let content = w.contentView else { return nil }
        let mouse: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp]
        if let event, mouse.contains(event.type), let frame = content.superview, let hit = frame.hitTest(event.locationInWindow), !hit.isDescendant(of: content) {
            let at = hit.convert(event.locationInWindow, from: nil)
            return (hit, NSRect(x: at.x - 8, y: hit.bounds.minY, width: 16, height: hit.bounds.height), hit.isFlipped ? .maxY : .minY)
        }
        let top = content.isFlipped ? content.bounds.minY : content.bounds.maxY - 1
        let safe = w.contentLayoutRect.height < content.bounds.height ? content.bounds.height - w.contentLayoutRect.height : 0
        let y = content.isFlipped ? top + safe : top - safe
        return (content, NSRect(x: content.bounds.maxX - 120, y: y, width: 16, height: 1), content.isFlipped ? .maxY : .minY)
    }
}
