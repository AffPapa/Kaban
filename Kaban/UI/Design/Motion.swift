import AppKit

/// Плавность окна браузера: одна длительность и одна кривая на все свои анимации (как в Safari — коротко,
/// «плавно в начале и в конце»). При системной настройке «Уменьшить движение» и в невидимом окне — без анимации.
@MainActor
enum Motion {
    /// Вкладки: открытие, закрытие, перестановка.
    static let tabs: TimeInterval = 0.2
    /// Полосы под панелью (поиск, вопросы, избранное), боковой список вкладок.
    static let bars: TimeInterval = 0.2
    /// Обзор вкладок.
    static let overview: TimeInterval = 0.25
    /// Проявление списка подсказок и угасание полоски загрузки.
    static let fade: TimeInterval = 0.15

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Можно ли анимировать в этом окне: окно на экране и движение не уменьшено.
    static func allowed(in window: NSWindow?) -> Bool {
        guard let window, window.isVisible, !reduced else { return false }
        return true
    }

    /// Выполнить изменения плавно (если можно) или сразу. Внутри достаточно просто менять рамки и прозрачность
    /// видов со слоем — они анимируются сами; значения свойств при этом меняются сразу.
    static func run(_ duration: TimeInterval, in window: NSWindow?, _ changes: () -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard allowed(in: window) else { changes(); completion?(); return }
        let done: @Sendable () -> Void = { Task { @MainActor in completion?() } }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            changes()
        }, completionHandler: done)
    }
}

/// Плитка с первой буквой сайта — вместо одинакового глобуса у сайтов без своего значка (как в Safari).
@MainActor
enum LetterTile {
    private static var cache: [String: NSImage] = [:]

    /// Буква и цвет берутся из имени сайта: у одного сайта плитка всегда одна и та же.
    static func image(for url: URL?, title: String) -> NSImage? {
        let host = SiteHost.bare(url?.host ?? "")
        let source = host.isEmpty ? title : host
        guard let first = source.first(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let letter = String(first).uppercased()
        let seed = source.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        let index = Int(seed % UInt32(TabStripMetrics.tileColors.count))
        let key = "\(letter)|\(index)"
        if let img = cache[key] { return img }
        let size = NSSize(width: TabStripMetrics.iconSize, height: TabStripMetrics.iconSize)
        let img = NSImage(size: size, flipped: false) { rect in
            TabStripMetrics.tileColors[index].setFill()
            NSBezierPath(roundedRect: rect, xRadius: TabStripMetrics.tileRadius, yRadius: TabStripMetrics.tileRadius).fill()
            let text = NSAttributedString(string: letter, attributes: [.font: TabStripMetrics.tileFont, .foregroundColor: NSColor.white])
            let s = text.size()
            text.draw(at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2))
            return true
        }
        cache[key] = img
        return img
    }
}
