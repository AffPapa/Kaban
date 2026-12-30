import AppKit
import WebKit

/// Место страницы, разделённое на две половины с подвижной границей. Есть в окне, только пока половины показаны.
/// Ширины держит раскладка сама: доля или узкая колонка — желаемые, наименьшие ширины важнее, поэтому окно можно
/// сжимать до предела и половины не пропадают.
@MainActor
final class SplitView: NSView {
    private(set) var leading = SplitPaneView()
    private(set) var trailing = SplitPaneView()
    let divider = SplitDivider()
    private weak var split: SplitPages?
    private var arranged: [NSLayoutConstraint] = []
    /// Осталась одна половина, а её страница на весь экран: перекладывать страницу нельзя — она просто занимает всё место.
    private(set) var solo: SplitPaneView?

    init(split: SplitPages) {
        self.split = split
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        divider.split = split
        for v in [leading, trailing, divider] as [NSView] { place(v) }
        leading.connect(split); trailing.connect(split)
    }

    required init?(coder: NSCoder) { fatalError() }

    var panes: [SplitPaneView] { solo.map { [$0] } ?? [leading, trailing] }
    subscript(side: SplitSide) -> SplitPaneView { side == .leading ? leading : trailing }

    /// Поменять половины местами: сами страницы из своих половин не вынимаются (видео и ввод не прерываются).
    func swapPanes() { swap(&leading, &trailing) }

    func arrange(_ pair: SplitPair) {
        solo = nil
        leading.isHidden = false; trailing.isHidden = false; divider.isHidden = false
        leading.showsHeader = true; trailing.showsHeader = true
        NSLayoutConstraint.deactivate(arranged)
        var cs = edges(leading) + edges(trailing) + edges(divider) + [
            leading.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.leadingAnchor.constraint(equalTo: leading.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: SplitMetrics.dividerWidth),
            trailing.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        func soft(_ c: NSLayoutConstraint, _ p: Float) { c.priority = NSLayoutConstraint.Priority(p); cs.append(c) }
        if let side = pair.narrow {
            let column = self[side], page = self[side.other]
            soft(column.widthAnchor.constraint(equalToConstant: pair.narrowWidth), 740)
            soft(page.widthAnchor.constraint(greaterThanOrEqualToConstant: SplitMetrics.minBesideNarrow), 745)
        } else {
            soft(leading.widthAnchor.constraint(equalTo: widthAnchor, multiplier: pair.fraction, constant: -SplitMetrics.dividerWidth / 2), 740)
            soft(leading.widthAnchor.constraint(greaterThanOrEqualToConstant: SplitMetrics.minHalf), 745)
            soft(trailing.widthAnchor.constraint(greaterThanOrEqualToConstant: SplitMetrics.minHalf), 745)
        }
        NSLayoutConstraint.activate(cs)
        arranged = cs
        window?.invalidateCursorRects(for: divider)
    }

    func showOnly(_ pane: SplitPaneView) {
        guard solo !== pane else { return }
        solo = pane
        for v in [leading, trailing] where v !== pane { v.clear(); v.isHidden = true }
        divider.isHidden = true
        pane.showsHeader = false
        NSLayoutConstraint.deactivate(arranged)
        arranged = edges(pane) + [pane.leadingAnchor.constraint(equalTo: leadingAnchor), pane.trailingAnchor.constraint(equalTo: trailingAnchor)]
        NSLayoutConstraint.activate(arranged)
    }

    private func edges(_ v: NSView) -> [NSLayoutConstraint] {
        [v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor)]
    }
}

/// Одна половина: заголовок (чья это страница) и место страницы. Вопрос сайта, режим чтения и заглушка видео
/// ложатся в `content` этой же половины и на соседнюю не заходят.
@MainActor
final class SplitPaneView: NSView {
    let header = SplitPaneHeader()
    let content = NSView()
    private(set) weak var tab: BrowserTab?
    private var headerHeight: NSLayoutConstraint!
    var showsHeader = true { didSet { header.isHidden = !showsHeader; headerHeight.constant = showsHeader ? SplitMetrics.headerHeight : 0 } }

    init() {
        super.init(frame: .zero)
        content.clipsToBounds = true
        place(header, top: 0, leading: 0, trailing: 0)
        place(content, leading: 0, bottom: 0, trailing: 0)
        headerHeight = header.heightAnchor.constraint(equalToConstant: SplitMetrics.headerHeight)
        NSLayoutConstraint.activate([headerHeight, content.topAnchor.constraint(equalTo: header.bottomAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }

    func connect(_ split: SplitPages) { header.split = split }

    /// Половина теперь этой вкладки: от прежней на месте страницы ничего не остаётся.
    func take(_ t: BrowserTab) {
        guard tab !== t else { return }
        clear()
        tab = t
        header.tab = t
    }

    func clear() {
        content.subviews.forEach { $0.removeFromSuperview() }
        tab = nil
        header.tab = nil
    }

    func refresh(focused: Bool, waits: Bool) {
        header.refresh(focused: focused, waits: waits)
        // Ввод и Esc нажимают кнопки только той половины, где человек работает.
        for v in content.subviews {
            (v as? TabQuestionView)?.takesKeys = focused
            (v as? VideoPlaceholderView)?.takesKeys = focused
        }
    }
}

/// Заголовок половины: значок и сайт страницы, у рабочей половины — цветная черта сверху и яркий текст.
/// Первым стоит адрес сайта, а не название: название пишет сама страница.
@MainActor
final class SplitPaneHeader: NSView {
    weak var split: SplitPages?
    weak var tab: BrowserTab?
    private let icon = NSImageView()
    private let site = NSTextField.label("", .systemFont(ofSize: 11, weight: .semibold), cut: .byTruncatingTail)
    private let title = NSTextField.label("", .systemFont(ofSize: 11), .secondaryLabelColor, cut: .byTruncatingTail)
    private let mark = NSImageView()
    let swapButton = HitAreaButton()
    let removeButton = HitAreaButton()
    private(set) var isFocused = false
    private(set) var isWaiting = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = .secondaryLabelColor
        icon.fix(width: 14, height: 14)
        site.squeeze(300)
        title.squeeze(200)
        title.setContentHuggingPriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        mark.image = .symbol("exclamationmark.bubble.fill", String(localized: "Сайт ждёт ответа"))
        mark.contentTintColor = .systemOrange
        mark.toolTip = String(localized: "Эта половина ждёт ответа — щёлкните по ней")
        mark.isHidden = true
        set(swapButton, "arrow.left.arrow.right", SplitText.swap, #selector(swapHalves))
        set(removeButton, "xmark", SplitText.remove, #selector(removeHalf))
        removeButton.toolTip = String(localized: "Убрать половину: вкладка останется в окне")
        let row = HitAreaStack.row([icon, site, title, mark, swapButton, removeButton], spacing: 6)
        row.setCustomSpacing(16, after: swapButton)   // области нажатия соседних кнопок не заходят друг на друга
        row.hitOutset = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 8)   // иначе рамка ряда обрезала бы области нажатия
        place(row, leading: 10, trailing: 8, centerY: 1)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func set(_ b: HitAreaButton, _ symbol: String, _ label: String, _ action: Selector) {
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.image = .symbol(symbol, label, .init(pointSize: 10, weight: .semibold))
        b.contentTintColor = .secondaryLabelColor
        b.name(label)
        b.on(self, action)
        let s = b.naturalSize
        let w = max(4, ceil((HitArea.side - s.width) / 2)), h = max(4, ceil((HitArea.side - s.height) / 2))
        b.hitOutset = NSEdgeInsets(top: h, left: w, bottom: h, right: w)
    }

    /// Сайт страницы словами; у своей страницы Kaban — её название.
    static func siteText(_ tab: BrowserTab) -> String {
        if tab.isStartPage || tab.url?.scheme == "kaban" { return tab.isStartPage ? String(localized: "Новая вкладка") : tab.displayTitle }
        return AddressParser.displayHost(tab.url)
    }

    var siteShown: String { site.stringValue }

    func refresh(focused: Bool, waits: Bool) {
        if let tab {
            let s = Self.siteText(tab), t = tab.displayTitle
            if site.stringValue != s { site.stringValue = s }
            let shown = t == s || tab.isStartPage ? "" : t
            if title.stringValue != shown { title.stringValue = shown }
            let img = TabItemView.iconImage(for: tab)
            if icon.image !== img { icon.image = img }
            icon.isHidden = img == nil
            toolTip = tab.url?.absoluteString
            var spoken = focused ? String(localized: "Рабочая половина: \(s)") : String(localized: "Вторая половина: \(s)")
            if waits { spoken += ", " + String(localized: "сайт ждёт ответа") }
            setAccessibilityLabel(spoken)
        }
        mark.isHidden = !waits
        isWaiting = waits
        site.textColor = focused ? .labelColor : .secondaryLabelColor
        // Пустое название не прячем: оно занимает свободное место, иначе кнопки прилипают к сайту, а не стоят справа.
        title.setAccessibilityElement(!title.stringValue.isEmpty)
        isFocused = focused
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        (isFocused ? NSColor.controlBackgroundColor : NSColor.windowBackgroundColor).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        if isFocused {
            NSColor.controlAccentColor.setFill()
            NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill()
        }
    }

    override func mouseDown(with event: NSEvent) { if let tab { split?.focus(tab) } }
    override func accessibilityPerformPress() -> Bool { if let tab { split?.focus(tab) }; return true }
    override func menu(for event: NSEvent) -> NSMenu? { tab.flatMap { split?.menu(for: $0) } }

    @objc private func swapHalves() { split?.swapHalves() }
    @objc private func removeHalf() { if let tab { split?.removeHalf(tab) } }
}

/// Подвижная граница. Двойной щелчок — ширина по умолчанию.
@MainActor
final class SplitDivider: NSView {
    weak var split: SplitPages?
    private var grab: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { split?.resetWidths(); return }
        grab = convert(event.locationInWindow, from: nil).x
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = superview else { return }
        split?.dragDivider(to: s.convert(event.locationInWindow, from: nil).x - grab)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { String(localized: "Граница половин") }
    override func accessibilityValue() -> Any? { split?.leadingShare.map { NSNumber(value: Int(($0 * 100).rounded())) } }
    override func accessibilityPerformIncrement() -> Bool { split?.nudge(40); return true }
    override func accessibilityPerformDecrement() -> Bool { split?.nudge(-40); return true }
}
