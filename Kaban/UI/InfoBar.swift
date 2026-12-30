// Полоска с вопросом или сообщением под панелью окна браузера.
import AppKit

// MARK: - Полоска под адресной строкой (вместо вопроса поверх страницы)

/// Кнопка полоски. Главная — одна (синяя), остальные — обычные.
struct InfoBarAction {
    let title: String
    var primary = false
    let handler: @MainActor () -> Void
}

/// Неблокирующая полоска над страницей: «Сохранить пароль?», «Прокси сменил страну», «Добавлено в избранное».
/// Страница под ней работает дальше; ✕ или срок — закрыть без действия (`onDismiss`).
@MainActor
final class InfoBarView: NSView {
    let key: String
    /// Полоска вкладки видна, только пока открыта эта вкладка; nil — полоска всего окна.
    weak var tab: BrowserTab?
    let tabID: UUID?
    let text: String
    var onDismiss: (() -> Void)?
    private(set) var buttons: [NSButton] = []
    /// Меню «Ещё» с кнопками, которые не поместились в полоску (nil — все кнопки на виду).
    private(set) var moreButton: NSPopUpButton?
    /// Текст полоски (для проверок: перенос и приоритет сжатия).
    private(set) var label: NSTextField?
    /// Больше стольких кнопок в ряд не ставим: лишние — в меню «Ещё».
    static let maxButtons = 3
    /// Меньше этой ширины текст не сжимается, пока есть что переносить.
    static let minTextWidth: CGFloat = 150
    private var actions: [InfoBarAction] = []
    private var hovering = false
    private var expiresAt: Date?

    init(key: String, symbol: String, tint: NSColor, text: String, detail: String? = nil, actions: [InfoBarAction], tab: BrowserTab? = nil) {
        self.key = key
        self.tab = tab
        self.tabID = tab?.id
        self.text = text
        self.actions = actions
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(detail.map { text + ". " + $0 } ?? text)

        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        icon.contentTintColor = tint
        // Текст важнее второстепенных кнопок: в узком окне (сетка синхронизатора, половина экрана) он переносится
        // на вторую строку, а не сжимается до «Прок…». Полностью он же — в подсказке.
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.isSelectable = false
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let minWidth = label.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minTextWidth)
        minWidth.priority = .defaultHigh
        minWidth.isActive = true
        self.label = label
        var views: [NSView] = [icon, label]
        if let detail, !detail.isEmpty {
            let d = NSTextField.label(detail, .systemFont(ofSize: 12), .secondaryLabelColor, cut: .byTruncatingTail)
            d.squeeze(240)
            views.append(d)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        views.append(spacer)
        // Кнопок четыре и больше — в полоске остаётся первая (главная), остальные уходят в меню «Ещё».
        let shown = actions.count > Self.maxButtons ? 1 : actions.count
        for (i, a) in actions.enumerated().prefix(shown) {
            let b = NSButton(title: a.title, target: self, action: #selector(pressed(_:)))
            b.tag = i
            b.bezelStyle = .push
            b.controlSize = .small
            b.font = .systemFont(ofSize: 12, weight: a.primary ? .semibold : .regular)
            // Без клавиши Ввод: она нужна странице. Главная — цветом, как в Safari.
            if a.primary { b.bezelColor = .controlAccentColor }
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            buttons.append(b)
            views.append(b)
        }
        if shown < actions.count {
            let more = NSPopUpButton(frame: .zero, pullsDown: true)
            more.bezelStyle = .push
            more.controlSize = .small
            more.font = .systemFont(ofSize: 12)
            more.addItem(withTitle: String(localized: "Ещё"))
            for (i, a) in actions.enumerated().dropFirst(shown) {
                let item = NSMenuItem(title: a.title, action: #selector(menuPressed(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                more.menu?.addItem(item)
            }
            more.setContentCompressionResistancePriority(.required, for: .horizontal)
            moreButton = more
            views.append(more)
        }
        let close = HitAreaButton(image: .symbol("xmark", String(localized: "Закрыть")), target: self, action: #selector(closePressed))
        close.isBordered = false
        // Крестик нарисован как раньше, а нажимается шире: половина промежутка до соседа слева и всё поле до края полосы справа.
        close.hitOutset = NSEdgeInsets(top: 6, left: 4, bottom: 6, right: 10)
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = String(localized: "Закрыть")
        views.append(close)

        let row = HitAreaStack.row(views)
        row.hitOutset = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 10)   // иначе рамка ряда обрезала бы область нажатия крестика
        row.setCustomSpacing(6, after: icon)
        place(row, leading: 14, trailing: 10, centerY: 0)
        // Полоска не выше своего текста: без этого раскладка могла отдать ей место страницы.
        let snug = heightAnchor.constraint(equalToConstant: 36)
        snug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            snug,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 5),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderWidth = 0
        // Тонкая черта снизу отделяет полоску от страницы.
        let line = layer?.sublayers?.first { $0.name == "sep" } ?? {
            let l = CALayer(); l.name = "sep"; layer?.addSublayer(l); return l
        }()
        line.backgroundColor = NSColor.separatorColor.cgColor
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
    }
    override func layout() { super.layout(); needsDisplay = true; updateLayer() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeAlways)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Названия всех действий полоски — и кнопок, и пунктов меню «Ещё» (для проверок).
    var buttonTitles: [String] { actions.map(\.title) }
    /// Названия действий, убранных в меню «Ещё» (для проверок).
    var menuTitles: [String] { (moreButton?.menu?.items.dropFirst().map(\.title)) ?? [] }

    /// Нажать кнопку по названию (для проверок и VoiceOver-действий).
    func press(_ title: String) {
        guard let i = actions.firstIndex(where: { $0.title == title }) else { return }
        fire(i)
    }

    @objc private func pressed(_ sender: NSButton) { fire(sender.tag) }
    @objc private func menuPressed(_ sender: NSMenuItem) { fire(sender.tag) }

    private func fire(_ i: Int) {
        guard actions.indices.contains(i) else { return }
        let a = actions[i]
        onDismiss = nil
        removeBar()
        a.handler()
    }

    @objc private func closePressed() { dismiss() }

    /// Закрыть без действия (✕, срок вышел, вкладка закрыта).
    func dismiss() {
        let d = onDismiss
        onDismiss = nil
        removeBar()
        d?()
    }

    private func removeBar() {
        let wc = window?.windowController as? BrowserWindowController
        removeFromSuperview()
        wc?.infoBarsChanged()
    }

    /// Уйти самой через `seconds`; пока над полоской мышь — ждём.
    func expire(after seconds: TimeInterval) {
        expiresAt = Date().addingTimeInterval(seconds)
        scheduleCheck(seconds)
    }

    private func scheduleCheck(_ s: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.superview != nil, let at = self.expiresAt else { return }
                if self.hovering || Date() < at { self.scheduleCheck(2); return }
                self.dismiss()
            }
        }
    }
}

extension BrowserWindowController {
    /// Показать полоску; полоска с тем же ключом заменяется (старая закрывается без действия).
    @discardableResult
    func showInfoBar(_ bar: InfoBarView, expireAfter seconds: TimeInterval? = nil) -> InfoBarView {
        infoBar(bar.key)?.dismiss()
        infoBarStack.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: infoBarStack.widthAnchor).isActive = true
        bar.layoutSubtreeIfNeeded()   // до плавного появления: разложенная впервые внутри анимации, первая полоска съезжала вниз и влево
        if let seconds { bar.expire(after: seconds) }
        infoBarsChanged()
        if !bar.isHidden { VoiceNote.say(bar.accessibilityLabel() ?? bar.text) }
        return bar
    }

    func infoBar(_ key: String) -> InfoBarView? {
        infoBarStack.arrangedSubviews.compactMap { $0 as? InfoBarView }.first { $0.key == key }
    }

    /// Все полоски окна (для проверок).
    var infoBars: [InfoBarView] { infoBarStack.arrangedSubviews.compactMap { $0 as? InfoBarView } }

    /// Видимые сейчас полоски (полоски фоновых вкладок спрятаны).
    var visibleInfoBars: [InfoBarView] { infoBars.filter { !$0.isHidden } }

    /// Полоски вкладки видны только на своей вкладке; полоски закрытых вкладок уходят.
    func infoBarsChanged() {
        for bar in infoBars {
            guard let id = bar.tabID else { bar.isHidden = false; continue }
            if !tabs.contains(where: { $0.id == id }) { bar.dismiss(); continue }
            bar.isHidden = selectedTab?.id != id
        }
        split.refresh()   // полоска второй половины ждёт, пока в неё перейдут, — на её заголовке отметка
        let hide = visibleInfoBars.isEmpty
        if infoBarStack.isHidden != hide { animateBars { infoBarStack.isHidden = hide } }
    }
}
