// Одна вкладка в полосе: значок, название, крестик, перетаскивание.
import AppKit

/// Крестик закрытия вкладки: маленький, с круглой подложкой под курсором — как в Safari.
/// Нажимается шире, чем нарисован (`HitAreaButton`): 24×24 точки вместо 16×16; подложка появляется во всей области нажатия.
@MainActor
final class TabCloseButton: HitAreaButton {
    private var hot = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Закрыть вкладку"))?.withSymbolConfiguration(TabStripMetrics.closeSymbol)
        contentTintColor = TabStripMetrics.closeTint
        setAccessibilityLabel(String(localized: "Закрыть вкладку"))
        let out = max(0, (HitArea.side - TabStripMetrics.closeSize) / 2)
        hitOutset = NSEdgeInsets(top: out, left: out, bottom: out, right: out)
    }

    required init?(coder: NSCoder) { fatalError() }


    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { hot = true }
    override func mouseExited(with event: NSEvent) { hot = false }
    override func viewDidHide() { super.viewDidHide(); hot = false }

    override func draw(_ dirtyRect: NSRect) {
        if hot || isHighlighted {
            (isHighlighted ? TabStripMetrics.closePressedFill : TabStripMetrics.closeHoverFill).setFill()
            NSBezierPath(roundedRect: visualRect, xRadius: TabStripMetrics.closeRadius, yRadius: TabStripMetrics.closeRadius).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Одна вкладка на полосе: значок, заголовок, крестик, число непрочитанного, отметка справа. Размеры и цвета — в `TabStripMetrics`.
/// Крестик виден только под курсором и встаёт на место значка сайта (как в Safari); у сайта без значка — плитка с буквой.
@MainActor
final class TabItemView: NSView {
    let tab: BrowserTab
    weak var strip: TabStripView?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let close = TabCloseButton()
    private let audio = NSImageView()
    private let unread = UnreadBadgeView()
    private var dragStart: NSPoint?
    private var didDrag = false
    private(set) var isSelected = false
    private var shownPinned: Bool?
    private var shownWaiting: Bool?

    // Значки-символы одни на все вкладки: создавать их при каждом обновлении каждой вкладки — заметная доля смены вкладки.
    private static let globeIcon = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
    private static let settingsIcon = NSImage(systemSymbolName: SettingsTabInfo.symbol, accessibilityDescription: nil)
    private static let loadingIcon = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
    private static let waitingMark = NSImage(systemSymbolName: "exclamationmark.bubble.fill", accessibilityDescription: String(localized: "Сайт ждёт ответа"))
    private static let mutedMark = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: String(localized: "Звук выключен"))
    var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true; updateCloseVisibility() } }
    }
    /// Вкладка — вторая половина окна: подложка слабее, чем у рабочей.
    var isBeside = false { didSet { if isBeside != oldValue { needsDisplay = true } } }
    var showsDivider = false {
        didSet { if showsDivider != oldValue { needsDisplay = true } }
    }
    /// Вкладку тащат мышью: она приподнята над соседями и едет за курсором (место ей держит полоса).
    var isDragged = false {
        didSet {
            guard isDragged != oldValue else { return }
            layer?.zPosition = isDragged ? 1 : 0
            alphaValue = isDragged ? TabStripMetrics.draggedAlpha : 1
            needsDisplay = true
        }
    }

    init(tab: BrowserTab, strip: TabStripView) {
        self.tab = tab
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        title.font = TabStripMetrics.titleFont
        title.lineBreakMode = .byTruncatingTail
        title.cell?.truncatesLastVisibleLine = true
        icon.imageScaling = .scaleProportionallyDown
        close.target = self
        close.action = #selector(closeTab)
        close.toolTip = String(localized: "Закрыть вкладку (⌘W)")
        close.isHidden = true
        [icon, title, audio, close, unread].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Значок вкладки: свой значок сайта; пока страница грузится — стрелки; у сайта без значка — плитка с буквой;
    /// у стартовой страницы значка нет (у закреплённой — глобус, иначе вкладка была бы пустой).
    static func iconImage(for tab: BrowserTab) -> NSImage? {
        // Закреплённой вкладке дали имя — вместо значка плитка с его буквой: шесть одинаковых кабинетов различимы.
        if tab.pinned, let name = tab.customName, let tile = LetterTile.image(for: nil, title: name) { return tile }
        if tab.isSettings { return settingsIcon }
        if let f = tab.favicon { return f }
        if tab.isStartPage { return tab.pinned ? globeIcon : nil }
        if tab.isLoading { return loadingIcon }
        return LetterTile.image(for: tab.url, title: tab.displayTitle) ?? globeIcon
    }

    /// Обновить вкладку по её состоянию. Меняется только то, что изменилось: раскладка — если сменились заголовок,
    /// отметка или закрепление; перерисовка — если сменился выбор.
    func refresh(selected: Bool) {
        let selectionChanged = isSelected != selected
        isSelected = selected
        // Число из начала заголовка показано значком — в названии вкладки его не повторяем; в подсказке заголовок целиком.
        let text = tab.reloadMark + UnreadCenter.shared.shownTitle(for: tab)
        if title.stringValue != text { title.stringValue = text; needsLayout = true }
        let tip = tab.displayTitle + (tab.url.map { "\n" + $0.absoluteString } ?? "")
            + (tab.reloadHint.map { "\n" + $0 } ?? "")
        if toolTip != tip { toolTip = tip }
        let image = Self.iconImage(for: tab)
        if icon.image !== image { icon.image = image }
        if icon.contentTintColor != TabStripMetrics.iconTint { icon.contentTintColor = TabStripMetrics.iconTint }
        let alpha = TabStripMetrics.iconAlpha(selected: selected, hibernated: tab.isHibernated)
        if icon.alphaValue != alpha { icon.alphaValue = alpha }
        let color = TabStripMetrics.titleColor(selected: selected, hibernated: tab.isHibernated)
        if title.textColor != color { title.textColor = color }
        // Отметка справа: вопрос сайта ждёт, пока вкладку откроют (важнее), или выключенный звук.
        let waiting = tab.pendingQuestionCount > 0
        if shownWaiting != waiting {
            shownWaiting = waiting
            audio.image = waiting ? Self.waitingMark : Self.mutedMark
            audio.contentTintColor = waiting ? TabStripMetrics.markWaitingTint : TabStripMetrics.markMutedTint
            audio.toolTip = waiting ? String(localized: "Сайт задал вопрос — откройте вкладку, чтобы ответить") : nil
        }
        if audio.isHidden != !showsMark { audio.isHidden = !showsMark; needsLayout = true }
        if shownPinned != tab.pinned { shownPinned = tab.pinned; unread.compact = tab.pinned; needsLayout = true }
        // Число непрочитанного из заголовка страницы («(3) Telegram»): после заголовка, у закреплённой — на значке сайта.
        let n = UnreadCenter.shared.shownCount(for: tab)
        if unread.count != n { unread.count = n; needsLayout = true }
        updateCloseVisibility()
        if selectionChanged { needsDisplay = true }
    }

    /// Показана ли отметка справа (вопрос сайта или выключенный звук).
    var showsMark: Bool { tab.isSilenced || tab.pendingQuestionCount > 0 }

    /// Что написано на значке непрочитанного («3», «99+»); nil — значка нет.
    var unreadText: String? { unread.isHidden ? nil : unread.text }
    /// Название, написанное на вкладке (без счётчика в начале, если он показан значком).
    var shownTitle: String { title.stringValue }
    /// Место значка непрочитанного во вкладке (для проверок).
    var unreadFrame: NSRect { unread.frame }

    /// Крестик — только под курсором и не у закреплённой; пока он виден, значок сайта скрыт (крестик на его месте).
    private func updateCloseVisibility() {
        let hide = tab.pinned || !hovering || isDragged
        if close.isHidden != hide { close.isHidden = hide }
        if icon.isHidden != !hide { icon.isHidden = !hide }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: TabStripMetrics.pillInsetX, dy: TabStripMetrics.pillInsetY)
        let r = pill.height / 2
        if isSelected || isDragged {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = TabStripColors.activeShadow
            shadow.shadowBlurRadius = TabStripMetrics.activeShadowBlur
            shadow.shadowOffset = NSSize(width: 0, height: -TabStripMetrics.activeShadowOffset)
            shadow.set()
            (isSelected ? TabStripColors.active : TabStripColors.hover).setFill()
            NSBezierPath(roundedRect: pill, xRadius: r, yRadius: r).fill()
            NSGraphicsContext.restoreGraphicsState()
        } else if hovering || isBeside {
            TabStripColors.hover.setFill()
            NSBezierPath(roundedRect: pill, xRadius: r, yRadius: r).fill()
        }
        if showsDivider {
            let inset = TabStripMetrics.dividerInsetY, dw = TabStripMetrics.dividerWidth
            TabStripMetrics.dividerColor.setFill()
            NSRect(x: bounds.maxX - dw / 2, y: inset, width: dw, height: max(0, bounds.height - 2 * inset)).fill()
        }
    }

    override func layout() {
        super.layout()
        let m = TabStripMetrics.self
        let h = bounds.height
        let mid = (h - m.iconSize) / 2
        if tab.pinned {
            icon.frame = NSRect(x: (bounds.width - m.iconSize) / 2, y: mid, width: m.iconSize, height: m.iconSize)
            title.isHidden = true
            audio.isHidden = true
            // Мелкий значок — на верхнем правом углу значка сайта, не вылезая из вкладки.
            let b = unread.badgeSize, out = m.unreadPinnedOutset
            unread.frame = NSRect(x: min(icon.frame.maxX + out - b.width, bounds.width - m.pillInsetX - b.width),
                                  y: min(icon.frame.maxY + out - b.height, h - m.pillInsetY - b.height), width: b.width, height: b.height)
            return
        }
        title.isHidden = false
        // Значок и заголовок — по центру вкладки; место значка есть всегда (под курсором в нём крестик),
        // поэтому при наведении заголовок не сдвигается.
        let pad = m.contentLeading, rightPad = m.contentTrailing
        let iconW = m.iconSize + m.iconToTitle   // значок вместе с зазором до заголовка
        let audioW: CGFloat = showsMark ? m.markSlot : 0
        let badge = unread.badgeSize
        let badgeW: CGFloat = unread.isHidden ? 0 : badge.width + m.unreadGap
        let font = title.font ?? m.titleFont
        let textW = ceil((title.stringValue as NSString).size(withAttributes: [.font: font]).width) + m.titleCellPadding
        let titleW = min(max(textW, ceil(title.intrinsicContentSize.width)), max(0, bounds.width - pad - rightPad - iconW - badgeW - audioW))
        let groupW = iconW + titleW + badgeW + audioW
        var gx = floor((bounds.width - groupW) / 2)   // по центру, если влезает
        gx = max(pad, min(gx, bounds.width - rightPad - groupW))
        icon.frame = NSRect(x: gx, y: mid, width: m.iconSize, height: m.iconSize)
        close.setVisualFrame(NSRect(x: gx + (m.iconSize - m.closeSize) / 2, y: (h - m.closeSize) / 2, width: m.closeSize, height: m.closeSize))
        let th = ceil(title.intrinsicContentSize.height)
        title.frame = NSRect(x: gx + iconW, y: floor((h - th) / 2), width: titleW, height: th)
        unread.frame = NSRect(x: gx + iconW + titleW + m.unreadGap, y: floor((h - badge.height) / 2), width: badge.width, height: badge.height)
        audio.frame = NSRect(x: gx + iconW + titleW + badgeW + m.markGap, y: (h - m.markSize) / 2, width: m.markSize, height: m.markSize)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
        didDrag = false
        strip?.controller?.select(tab)
    }

    /// Вкладка едет за курсором; соседи расступаются, когда её край проходит середину соседа.
    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let dx = event.locationInWindow.x - s.x
        let far = strip?.isFarOut(event.locationInWindow) ?? false   // вверх или вниз вкладку тянут без движения вбок
        if !didDrag, !far, abs(dx) < TabStripMetrics.dragThreshold { return }
        // Курсор ушёл далеко от полосы — вкладку несут в другое окно того же профиля или в новое окно.
        if far, let strip, TabTearOff.begin(self, event: event) {
            if didDrag { strip.dragEnded(self) }
            dragStart = nil
            didDrag = false
            return
        }
        if !didDrag, abs(dx) < TabStripMetrics.dragThreshold { return }
        didDrag = true
        strip?.dragMoved(self, deltaX: dx)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        if didDrag { strip?.dragEnded(self) }
        didDrag = false
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { closeTab() }
    }

    @objc private func closeTab() { if let strip { strip.closeByPointer(tab) } else { tab.owner?.tabRequestsClose(tab) } }

    override func menu(for event: NSEvent) -> NSMenu? { TabMenu.build(for: tab, controller: strip?.controller) }

    // MARK: Доступность (VoiceOver)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { NSAccessibility.Subrole(rawValue: "AXTabButton") }
    override func accessibilityLabel() -> String? {
        var label = tab.pinned ? String(localized: "Закреплённая вкладка: \(tab.displayTitle)") : tab.displayTitle
        let n = UnreadCenter.shared.shownCount(for: tab)
        if isBeside { label += ", " + String(localized: "рядом") }
        if n > 0 { label += ", " + String(localized: "непрочитанных: \(n)") }
        return tab.pendingQuestionCount > 0 ? label + ", " + String(localized: "сайт ждёт ответа") : label
    }
    override func accessibilityValue() -> Any? { NSNumber(value: isSelected) }
    override func accessibilityPerformPress() -> Bool { strip?.controller?.select(tab); return true }
}
