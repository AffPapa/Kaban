// Обзор вкладок плитками с поиском.
import AppKit
import WebKit

// MARK: - Обзор вкладок сеткой (⇧⌘\)

@MainActor
enum TabOverview {
    static func show(for wc: BrowserWindowController) {
        guard let content = wc.window?.contentView else { return }
        if let existing = content.subviews.first(where: { $0 is OverviewView }) { existing.removeFromSuperview(); return }
        let v = OverviewView(controller: wc)
        v.frame = content.bounds
        v.autoresizingMask = [.width, .height]
        content.addSubview(v)
        v.load()
        v.appear()
    }
}

@MainActor
final class OverviewView: NSVisualEffectView, NSSearchFieldDelegate {
    weak var controller: BrowserWindowController?
    /// Поиск по заголовку и адресу; при открытии в нём стоит курсор.
    let searchField = NSSearchField()
    private let emptyLabel = NSTextField.label(String(localized: "Ничего не найдено"), .systemFont(ofSize: 14), cut: .byTruncatingTail)
    private static let searchHeight: CGFloat = 52
    private let scroll = OverlayScrollView()   // без постоянной дорожки прокрутки, как у Safari
    private let grid = NSView()
    private(set) var cards: [OverviewCard] = []
    private var columns = 2
    private var loadedOnce = false
    /// Выбранная клавишами карточка (стрелки, Ввод — открыть, ⌫ — закрыть вкладку, Esc — выйти).
    private(set) var focusIndex = 0 { didSet { updateFocus() } }

    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        material = .underWindowBackground
        blendingMode = .withinWindow
        state = .active
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.frame = scrollFrame
        scroll.autoresizingMask = [.width, .height]
        addSubview(scroll)
        searchField.placeholderString = String(localized: "Поиск по вкладкам")
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel(String(localized: "Поиск по вкладкам"))
        searchField.frame = NSRect(x: (bounds.width - 320) / 2, y: bounds.height - 40, width: 320, height: 28)
        searchField.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        addSubview(searchField)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.frame = NSRect(x: 0, y: bounds.height / 2, width: bounds.width, height: 24)
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        addSubview(emptyLabel)
        wantsLayer = true
        grid.wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var scrollFrame: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - Self.searchHeight)) }

    /// Подходит ли вкладка под запрос: каждое слово есть в заголовке или адресе (без учёта регистра).
    static func matches(_ tab: BrowserTab, query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let hay = (tab.displayTitle + " " + tab.title + " " + (tab.url?.absoluteString ?? "")).lowercased()
        return words.allSatisfy { hay.contains($0) }
    }

    /// Что сейчас показано.
    private var shownTabs: [BrowserTab] { (controller?.tabs ?? []).filter { Self.matches($0, query: searchField.stringValue) } }

    func controlTextDidChange(_ obj: Notification) {
        reloadCards()
        focusIndex = 0
    }

    /// Esc: сначала стирает запрос, потом закрывает обзор. Ввод — открыть первую найденную. ↓ и Tab — к карточкам.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): escape(); return true
        case #selector(NSResponder.insertNewline(_:)): openFirstMatch(); return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): window?.makeFirstResponder(self); return true
        default: return false
        }
    }

    func escape() {
        if searchField.stringValue.isEmpty { removeFromSuperview() } else { searchField.stringValue = ""; controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }
    }

    /// Ввод в поле: при запросе — первая найденная, без запроса — выбранная карточка.
    func openFirstMatch() {
        if searchField.stringValue.isEmpty { activateFocused() } else if let first = cards.first { first.activate() } else { AppFocus.beep() }
    }

    /// Появление: обзор проявляется, сетка карточек чуть «подрастает» к своему размеру. Сами свойства видов не меняются —
    /// анимируется только картинка; при «Уменьшить движение» и в невидимом окне — сразу.
    func appear() {
        guard Motion.allowed(in: window), let layer, let g = grid.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1
        let c = CGPoint(x: grid.bounds.midX, y: scroll.documentVisibleRect.midY)
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(0.94, 0.94, 1)),
                                             CATransform3DMakeTranslation(c.x, c.y, 0))
        grow.toValue = CATransform3DIdentity
        for a in [fade, grow] { a.duration = Motion.overview; a.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        layer.add(fade, forKey: "appear")
        g.add(grow, forKey: "appear")
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: escape()                                                // Esc
        case 36, 76, 49: activateFocused()                               // Ввод, Enter, пробел
        case 51, 117: closeFocused()                                     // ⌫, ⌦
        case 123: moveFocus(-1)                                          // ←
        case 124: moveFocus(1)                                           // →
        case 126: moveFocus(-columns)                                    // ↑
        case 125: moveFocus(columns)                                     // ↓
        default:
            // Печатают прямо на карточках — слова уходят в поиск.
            if let text = event.characters, event.modifierFlags.isDisjoint(with: [.command, .control]),
               let c = text.unicodeScalars.first, !CharacterSet.controlCharacters.contains(c), !(0xF700...0xF8FF).contains(c.value) {
                window?.makeFirstResponder(searchField)
                searchField.currentEditor()?.insertText(text)
                controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            } else { super.keyDown(with: event) }
        }
    }
    override var acceptsFirstResponder: Bool { true }

    func moveFocus(_ d: Int) {
        guard !cards.isEmpty else { return }
        focusIndex = max(0, min(cards.count - 1, focusIndex + d))
        cards[focusIndex].scrollToVisible(cards[focusIndex].bounds)
    }
    func activateFocused() { if cards.indices.contains(focusIndex) { cards[focusIndex].activate() } }
    func closeFocused() { if cards.indices.contains(focusIndex) { cards[focusIndex].closeTab() } }

    private func updateFocus() {
        for (i, c) in cards.enumerated() { c.isFocused = i == focusIndex }
        if cards.indices.contains(focusIndex) { NSAccessibility.post(element: cards[focusIndex], notification: .focusedUIElementChanged) }
    }

    func load() {
        if !loadedOnce { window?.makeFirstResponder(searchField) }
        guard let c = controller else { return }
        let tabsShown = shownTabs
        emptyLabel.isHidden = !tabsShown.isEmpty || c.tabs.isEmpty
        let cols = max(2, Int(bounds.width / 300))
        columns = cols
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Обзор вкладок"))
        let w = (bounds.width - CGFloat(cols + 1) * 24) / CGFloat(cols)
        let h = w * 0.68 + 26
        let rows = Int(ceil(Double(tabsShown.count) / Double(cols)))
        grid.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(scrollFrame.height, CGFloat(rows) * (h + 24) + 40))
        for (i, tab) in tabsShown.enumerated() {
            let col = i % cols, row = i / cols
            // Вкладку могли закрыть не отсюда (команда, робот), пока обзор открыт: её карточка тогда не выбирает и не
            // закрывает ничего, обзор собирается заново. Вкладку обработчики не держат.
            let card = made[tab.id] ?? OverviewCard(tab: tab) { [weak self, weak tab] in
                guard let self, let tab, self.holds(tab) else { self?.reloadCards(); return }
                self.controller?.select(tab)
                self.removeFromSuperview()
            } onClose: { [weak self, weak tab] in
                if let self, let tab, self.holds(tab) { self.controller?.close(tab) }
                self?.reloadCards()
            }
            card.frame = NSRect(x: 24 + CGFloat(col) * (w + 24), y: grid.frame.height - 40 - CGFloat(row + 1) * (h + 24) + 24, width: w, height: h)
            made[tab.id] = card
            grid.addSubview(card)
            cards.append(card)
        }
        let sel = c.selectedTab.flatMap { s in tabsShown.firstIndex { $0 === s } } ?? 0
        focusIndex = min(loadedOnce ? focusIndex : sel, max(0, cards.count - 1))
        loadedOnce = true
        updateFocus()
    }

    /// Готовые карточки вкладок: поиск их прячет и возвращает, а не собирает заново со снимком страницы на каждую букву.
    private var made: [UUID: OverviewCard] = [:]

    private func holds(_ tab: BrowserTab) -> Bool { controller?.tabs.contains { $0 === tab } ?? false }

    private func reloadCards() {
        cards.forEach { $0.removeFromSuperview() }
        cards.removeAll()
        let open = Set((controller?.tabs ?? []).map(\.id))
        made = made.filter { open.contains($0.key) }
        if controller?.tabs.isEmpty ?? true { removeFromSuperview() } else { load() }
    }
}

/// Очередь снимков страниц для обзора: сотня вкладок не заказывает у WebKit сотню снимков разом — идут по `limit`,
/// остальные ждут; карточка, которой уже нет на экране, свой снимок не заказывает.
@MainActor
enum OverviewShots {
    static let limit = 3
    private static var waiting: [@MainActor (_ done: @escaping @MainActor () -> Void) -> Void] = []
    private(set) static var running = 0
    /// Наибольшее число одновременных снимков (для проверок).
    private(set) static var peak = 0
    /// Подмена для проверок: ход заданий без WebKit.
    static func resetPeak() { peak = running }

    static func enqueue(_ shot: @escaping @MainActor (_ done: @escaping @MainActor () -> Void) -> Void) {
        waiting.append(shot)
        // Карточки создаются пачкой ещё без окна: начинаем со следующего витка, когда обзор уже стоит в окне.
        Task { @MainActor in pump() }
    }

    private static func pump() {
        while running < limit, !waiting.isEmpty {
            let shot = waiting.removeFirst()
            running += 1
            peak = max(peak, running)
            var finished = false
            let finish: @MainActor () -> Void = {
                guard !finished else { return }
                finished = true
                running -= 1
                pump()
            }
            shot(finish)
            // Страницу закрыли посреди снимка — WebKit может не ответить вовсе: место в очереди освобождается само.
            Task { @MainActor in try? await Task.sleep(for: .seconds(5)); finish() }
        }
    }
}

@MainActor
final class OverviewCard: NSView {
    private let onSelect: () -> Void
    private let onClose: () -> Void
    var isFocused = false {
        didSet {
            layer?.borderWidth = isFocused ? 3 : 0
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    init(tab: BrowserTab, onSelect: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onClose = onClose
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 6
        // Значок сайта лежит под снимком страницы: если снимка нет или он пустой (страница ещё не рисовалась) — виден значок.
        let fallback = NSImageView()
        fallback.imageScaling = .scaleNone
        fallback.image = Self.placeholder(for: tab)
        fallback.contentTintColor = .tertiaryLabelColor
        fallback.identifier = Self.fallbackID
        place(fallback)
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 8
        image.layer?.masksToBounds = true
        let title = NSTextField.label(tab.displayTitle, .systemFont(ofSize: 12, weight: .medium), cut: .byTruncatingTail)
        let close = HitAreaButton(image: .symbol("xmark.circle.fill", String(localized: "Закрыть")), target: self, action: #selector(closeTapped))
        close.isBordered = false
        // Нарисован как раньше, нажимается шире: промежуток до подписи слева, поле до края карточки справа и снизу.
        close.hitOutset = NSEdgeInsets(top: 5, left: 4, bottom: 5, right: 6)
        place(image, top: 4, leading: 4, trailing: 4)
        place(title, leading: 10, bottom: 6)
        place(close, trailing: 6)
        NSLayoutConstraint.activate([
            image.bottomAnchor.constraint(equalTo: title.topAnchor, constant: -4),
            title.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -4), close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            fallback.centerXAnchor.constraint(equalTo: image.centerXAnchor), fallback.centerYAnchor.constraint(equalTo: image.centerYAnchor),
        ])
        // Подпись своей высоты и во всю ширину; крестик — всегда у правого края.
        title.setContentHuggingPriority(.required, for: .vertical)
        title.setContentCompressionResistancePriority(.required, for: .vertical)
        title.setContentHuggingPriority(.init(1), for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.setContentCompressionResistancePriority(.required, for: .horizontal)
        image.setContentHuggingPriority(.init(1), for: .vertical)
        image.setContentCompressionResistancePriority(.init(1), for: .vertical)
        image.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tab.displayTitle)
        setAccessibilityHelp(String(localized: "Ввод — открыть вкладку, ⌫ — закрыть"))
        close.setAccessibilityLabel(String(localized: "Закрыть вкладку \(tab.displayTitle)"))
        // Пока снимка страницы нет (и у спящей вкладки, где его не будет) — крупный значок сайта по центру, а не белое поле.
        if tab.webViewIfLoaded != nil {
            OverviewShots.enqueue { [weak self, weak tab, weak image] done in
                // Обзор успели закрыть или карточку убрал поиск — снимок уже не нужен.
                guard let self, self.window != nil, let image, let wv = tab?.webViewIfLoaded else { done(); return }
                let cfg = WKSnapshotConfiguration()
                cfg.snapshotWidth = 480
                wv.takeSnapshot(with: cfg) { [weak image] img, _ in MainActor.assumeIsolated { image?.image = img; done() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    static let fallbackID = NSUserInterfaceItemIdentifier("kaban.overview.fallback")

    /// Цвета слоя берутся при перерисовке — карточка следует светлой и тёмной теме окна, а не теме системы.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    /// Крупный значок сайта (свой, плитка с буквой или луна у спящей стартовой страницы) для карточки без снимка.
    static func placeholder(for tab: BrowserTab, side: CGFloat = 56) -> NSImage? {
        guard let icon = TabItemView.iconImage(for: tab) else {
            return NSImage(systemSymbolName: tab.isHibernated ? "moon.zzz" : "square.grid.2x2", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: side * 0.6, weight: .regular))
        }
        if icon.isTemplate { return icon.withSymbolConfiguration(.init(pointSize: side * 0.6, weight: .regular)) ?? icon }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            icon.draw(in: rect)
            return true
        }
    }

    override func mouseUp(with event: NSEvent) { onSelect() }
    @objc private func closeTapped() { onClose() }
    func activate() { onSelect() }
    func closeTab() { onClose() }
    override func accessibilityPerformPress() -> Bool { onSelect(); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: String(localized: "Закрыть вкладку")) { [weak self] in self?.onClose(); return true }]
    }
}
