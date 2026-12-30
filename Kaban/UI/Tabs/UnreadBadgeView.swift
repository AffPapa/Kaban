import AppKit

/// Значок-число непрочитанного на вкладке: спокойная серая капсула, как счётчики в боковых списках macOS.
/// Число берётся из заголовка страницы (`UnreadTitle`); при нуле значка нет. Цвета и размеры — в `TabStripStyle.swift`.
@MainActor
final class UnreadBadgeView: NSView {
    /// По этой метке значок находят проверки.
    static let viewID = NSUserInterfaceItemIdentifier("kaban.tab.unread")

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            isHidden = count <= 0
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    /// Мелкий значок — на углу значка сайта у закреплённой вкладки.
    var compact = false {
        didSet { if compact != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }

    /// Что написано на значке: «3», «99+» (у закреплённой — «9+»); nil — значка нет.
    var text: String? { compact ? UnreadCenter.pinnedText(count) : UnreadCenter.tabText(count) }

    init(count: Int = 0) {
        super.init(frame: .zero)
        identifier = Self.viewID
        isHidden = true
        self.count = count
        isHidden = count <= 0
        // В строке вертикальных вкладок значок не сжимается и не растягивается — место уступает заголовок.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            setContentHuggingPriority(.required, for: axis)
            setContentCompressionResistancePriority(.required, for: axis)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var font: NSFont { compact ? TabStripMetrics.unreadPinnedFont : TabStripMetrics.unreadFont }
    private var height: CGFloat { compact ? TabStripMetrics.unreadPinnedHeight : TabStripMetrics.unreadHeight }

    /// Размер значка под его число: круг для одной цифры, капсула для нескольких.
    var badgeSize: NSSize {
        guard let text else { return .zero }
        let pad = compact ? TabStripMetrics.unreadPinnedPadX : TabStripMetrics.unreadPadX
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2 * pad
        return NSSize(width: max(height, w), height: height)
    }

    override var intrinsicContentSize: NSSize { badgeSize }

    override func draw(_ dirtyRect: NSRect) {
        guard let text else { return }
        let r = bounds
        TabStripColors.unreadFill.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: TabStripColors.unreadText]
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: attrs)
    }
}
