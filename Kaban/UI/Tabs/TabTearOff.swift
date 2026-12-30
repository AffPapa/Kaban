import AppKit

/// Вкладку из верхней полосы можно унести мышью: в полосу другого окна того же профиля (или в его список слева) —
/// страница переезжает живая; на пустое место экрана — в новое окно. Между разными профилями перенос не принимается:
/// `TabMove.move` сверяет профиль, а полоса и список слева — ещё раз при приёме (`TabDragPayload.accepted`).
@MainActor
final class TabTearOff: NSObject, NSDraggingSource {
    /// Как далеко от полосы надо увести курсор, чтобы вкладка «оторвалась» от неё и пошла перетаскиванием.
    static let distance: CGFloat = 28
    /// Сессия перетаскивания живёт дольше вида вкладки (окно могло закрыться, пока её несли): держим источник сами.
    private static var active: TabTearOff?

    private weak var controller: BrowserWindowController?
    private let tab: BrowserTab

    private init(_ tab: BrowserTab, _ controller: BrowserWindowController) {
        self.tab = tab
        self.controller = controller
    }

    /// Начать перетаскивание вкладки `item` из полосы. false — этой вкладке так нельзя (останется обычное движение по полосе).
    @discardableResult
    static func begin(_ item: TabItemView, event: NSEvent) -> Bool {
        guard let c = item.strip?.controller, c.canTearOff(item.tab), active == nil else { return false }
        let source = TabTearOff(item.tab, c)
        let pb = NSPasteboardItem()
        pb.setString(TabDragPayload.write(item.tab, from: c), forType: TabDragPayload.type)
        let drag = NSDraggingItem(pasteboardWriter: pb)
        drag.setDraggingFrame(item.bounds, contents: item.snapshotImage())
        active = source
        item.beginDraggingSession(with: [drag], event: event, source: source)
        return true
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []   // в чужие программы вкладку не отдаём
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated { finish(at: screenPoint, operation: operation) }
    }

    /// Окно Kaban, над которым отпущенная вкладка — «передумали»: окно браузера, пульт, настройки и любое обычное окно
    /// с заголовком. Плашки, подсказки и картинка самого перетаскивания — без заголовка или выше обычных — не в счёт.
    static func isOwnWindow(_ w: NSWindow) -> Bool {
        w.windowController is BrowserWindowController || w.styleMask.contains(.titled) && w.level == .normal
    }

    /// Никто не принял: над окном Kaban — ничего не делаем (передумали), на пустом месте — новое окно.
    private func finish(at point: NSPoint, operation: NSDragOperation) {
        defer { Self.active = nil }
        guard operation.isEmpty, let c = controller, c.tabs.contains(where: { $0 === tab }), c.tabs.count > 1 else { return }
        let overOwn = NSApp.windows.contains { $0.isVisible && $0.frame.contains(point) && Self.isOwnWindow($0) }
        guard !overOwn else { return }
        c.moveToNewWindow(tab, near: point)
    }
}

extension BrowserWindowController {
    /// Вкладку можно уносить из полосы. Единственную без соседних окон — нет: окно только закроется и откроется такое же.
    func canTearOff(_ tab: BrowserTab) -> Bool {
        syncRole == .none && !tab.isSettings && !Self.isInElementFullscreen(tab) && tabs.contains { $0 === tab } && (tabs.count > 1 || !siblings.isEmpty)
    }

    /// «Перенести в новое окно», окно ставится так, чтобы курсор был над его полосой вкладок.
    func moveToNewWindow(_ tab: BrowserTab, near point: NSPoint) {
        let before = Set(BrowserApp.shared.windows.controllers.map(ObjectIdentifier.init))
        moveToNewWindow(tab)
        guard let wc = BrowserApp.shared.windows.controllers.first(where: { !before.contains(ObjectIdentifier($0)) }), let w = wc.window else { return }
        var origin = NSPoint(x: point.x - w.frame.width / 2, y: point.y - w.frame.height + 24)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let v = screen.visibleFrame
            origin.x = max(v.minX, min(origin.x, v.maxX - w.frame.width))
            origin.y = max(v.minY, min(origin.y, v.maxY - w.frame.height))
        }
        w.setFrameOrigin(origin)
    }
}

extension TabItemView {
    /// Картинка вкладки для перетаскивания.
    func snapshotImage() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }
}
