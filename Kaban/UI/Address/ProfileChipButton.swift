import AppKit

/// Плашка профиля в адресной строке. У рабочего профиля — капсула цвета профиля с именем и номером («🦊 Магазин А · #37 🇩🇪»):
/// по ней окна отличают друг от друга раньше, чем прочитают имя. У «Личного» и частного окна заливки нет —
/// обычная серая кнопка.
/// Длинное имя обрезается, а номер и флаг прокси остаются на виду. Размеры — в `AddressBarStyle`.
@MainActor
final class ProfileChipButton: NSButton {
    /// Что показывает цветная плашка.
    struct Content: Equatable {
        /// Отметка синхронизатора, значок и имя профиля — обрезается, если не влезает.
        var head: String
        /// Номер профиля и флаг прокси — не обрезаются.
        var tail: String
        var color: ProfileColor
        /// Точка состояния слева от имени — тот же светофор, что в строке профиля в пульте (`ProfileHealth`):
        /// зелёная — прокси в порядке, жёлтая — стоит проверить, красная — профиль не сможет работать. nil — точки нет.
        var dot: ProfileHealth.Level?
    }

    /// Точка состояния: размер, зазор до имени и толщина ободка (ободок цвета текста — точку видно на плашке любого цвета).
    static let dotSize: CGFloat = 7
    static let dotGap: CGFloat = 5
    static let dotRing: CGFloat = 1

    static func dotColor(_ level: ProfileHealth.Level) -> NSColor {
        switch level {
        case .ok: .systemGreen
        case .warn: .systemYellow
        case .bad: .systemRed
        }
    }

    /// Какую точку показать на плашке профиля. Прокси есть — светофор профиля как он есть (зелёный тоже: видно, что
    /// прокси проверен и работает). Прокси нет — точка только когда что-то не так (профиль ходит только через прокси,
    /// а прокси нет; чужой часовой пояс): зелёная точка без прокси говорила бы «прокси в порядке». Профиля нет — nil.
    static func dot(for id: UUID) -> ProfileHealth.Level? {
        guard let p = BrowserApp.shared.profiles.profile(id), p.state == .active else { return nil }
        let health = ProfileHealthBook.shared.health(of: id)
        if p.proxyID == nil, health.level == .ok { return nil }
        return health.level
    }

    /// Что точка значит словами — для подсказки и чтения с экрана. nil — точки нет.
    static func dotHealth(for id: UUID) -> ProfileHealth? {
        dot(for: id) == nil ? nil : ProfileHealthBook.shared.health(of: id)
    }

    /// Прокси проверили, сменили или удалили — плашку пора перерисовать (точка и подсказка). Назначает адресная строка.
    var onProxiesChanged: (@MainActor () -> Void)? { didSet { watchProxies() } }
    private var proxyObserver: ProxyWatch?

    /// Подписка, которая снимает себя сама, когда её отпускают. Плашку могут разрушить вместе с окном, не сообщив ей
    /// «тебя убрали из окна» (этот шаг система гарантирует не всегда) — тогда подписка уходит вместе с плашкой,
    /// а не остаётся лишним слушателем на каждое закрытое окно.
    private final class ProxyWatch {
        private let token: NSObjectProtocol
        @MainActor init(_ fire: @escaping @MainActor () -> Void) {
            token = NotificationCenter.watch(.kabanProxiesChanged, fire)
        }
        deinit { NotificationCenter.default.removeObserver(token) }
    }

    /// Подписка живёт, пока плашка стоит в окне: окно закрыли — подписки нет.
    private func watchProxies() {
        if window != nil, onProxiesChanged != nil {
            guard proxyObserver == nil else { return }
            proxyObserver = ProxyWatch { [weak self] in self?.onProxiesChanged?() }
        } else {
            proxyObserver = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchProxies()
    }

    /// Место точки на плашке (для рисования и проверок). nil — точки нет.
    func dotRect() -> NSRect? {
        guard let c = content, c.dot != nil else { return nil }
        let s = AddressBarStyle.self
        let h = min(bounds.height, s.chipHeight)
        let midY = floor((bounds.height - h) / 2) + h / 2
        return NSRect(x: s.chipPadLeading, y: midY - Self.dotSize / 2, width: Self.dotSize, height: Self.dotSize)
    }

    /// nil — плашка без заливки (обычная кнопка со своим `title`).
    var content: Content? {
        didSet {
            guard content != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    private func text(_ s: String, _ color: NSColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: s, attributes: [.font: AddressBarStyle.chipFont, .foregroundColor: color, .paragraphStyle: p])
    }

    /// Ширина всего, кроме имени: поля, номер с флагом, стрелка.
    private func fixedWidth(_ c: Content) -> CGFloat {
        let s = AddressBarStyle.self
        let dot = c.dot == nil ? 0 : Self.dotSize + Self.dotGap
        return s.chipPadLeading + dot + ceil(text(c.tail, .white).size().width) + s.chipTextToChevron + s.chipChevronWidth + s.chipPadTrailing
    }

    override var intrinsicContentSize: NSSize {
        guard let c = content else { return super.intrinsicContentSize }
        return NSSize(width: fixedWidth(c) + ceil(text(c.head, .white).size().width), height: AddressBarStyle.chipHeight)
    }

    /// Заливка и цвет текста в теме этого окна (для проверок: читаемость в светлой и тёмной теме).
    func resolvedColors() -> (fill: NSColor, text: NSColor)? {
        guard let c = content else { return nil }
        var out: (NSColor, NSColor)?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = ProfileColorPalette.color(c.color).usingColorSpace(.sRGB) ?? .systemGray
            out = (fill, ProfileChipColors.text(on: fill))
        }
        return out
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = content, let colors = resolvedColors() else { super.draw(dirtyRect); return }
        let s = AddressBarStyle.self
        let h = min(bounds.height, s.chipHeight)
        let pill = NSRect(x: 0, y: floor((bounds.height - h) / 2), width: bounds.width, height: h)
        // Нажатая плашка чуть темнее. В неактивном окне цвет не бледнеет: именно по нему ищут нужное окно среди остальных.
        let fill = isHighlighted ? (colors.fill.blended(withFraction: s.chipPressedShade, of: .black) ?? colors.fill) : colors.fill
        fill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: h / 2, yRadius: h / 2).fill()

        let tail = text(c.tail, colors.text)
        let tailW = ceil(tail.size().width)
        let headRoom = max(0, bounds.width - fixedWidth(c))
        let head = text(c.head, colors.text)
        let lineH = ceil(head.size().height)
        let y = pill.minY + floor((h - lineH) / 2)
        var x = s.chipPadLeading
        if let level = c.dot, let r = dotRect() {
            // Ободок цветом текста: зелёную точку видно и на зелёной плашке.
            colors.text.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: -Self.dotRing, dy: -Self.dotRing)).fill()
            Self.dotColor(level).setFill()
            NSBezierPath(ovalIn: r).fill()
            x += Self.dotSize + Self.dotGap
        }
        let headW = min(ceil(head.size().width), headRoom)
        head.draw(with: NSRect(x: x, y: y, width: headW, height: lineH), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        x += headW
        tail.draw(at: NSPoint(x: x, y: y))
        x += tailW + s.chipTextToChevron
        // Стрелка — тем же цветом, что и текст.
        if let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(s.chipChevron.applying(.init(paletteColors: [colors.text]))) {
            let size = chevron.size
            chevron.draw(in: NSRect(x: x + (s.chipChevronWidth - size.width) / 2, y: pill.midY - size.height / 2, width: size.width, height: size.height))
        }
    }

    /// Цветная плашка рисуется здесь, а не слоем кнопки.
    override var wantsUpdateLayer: Bool { content == nil ? super.wantsUpdateLayer : false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
