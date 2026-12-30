// Рисование ячеек таблицы профилей: значки, плашки, цвета, запас готовых кусков.
import AppKit
import SwiftUI

/// Всё, от чего зависит вид одной строки своей таблицы профилей. Строка перерисовывается, только когда это поменялось.
struct ProfileGridRowState: Equatable {
    var row: ProfileRow
    /// Сколько окон у профиля (0 — закрыт).
    var windows = 0
    var launching = false
    var selected = false
    /// Мышь над строкой (кнопка «Открыть» становится ярче).
    var hovered = false
    /// Строка выделена одна: щелчок по заметке начинает правку.
    var onlySelected = false
    /// Столбец «Заметка» на экране (иначе правка заметки идёт рядом с названием).
    var noteColumnShown = false
    /// «Личный» с припиской «обычный браузер» (пока профилей мало).
    var personal = false
    var renaming = false
    var editingNote = false
    var unread = 0
    /// «Скрывать логины» включено: имена входов показаны с точками.
    var maskLogins = false

    var id: UUID { row.id }
}

/// Краски и шрифты своей таблицы — те же, что давала таблица SwiftUI: обычный текст 13, подписи 10.
@MainActor
enum GridPaint {
    static let body = NSFont.systemFont(ofSize: 13)
    static let medium = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let digits = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let caption = NSFont.systemFont(ofSize: 10)
    static let captionDigits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let heading = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let captionMedium = NSFont.systemFont(ofSize: 10, weight: .medium)

    /// Чем нарисовано: основной текст, второстепенный, едва заметный или свой цвет.
    enum Ink: Equatable {
        case primary, secondary, tertiary
        case tint(NSColor)
    }

    /// Цвет краски. `emphasized` — строка выделена, и таблица в работе (синяя подсветка): текст светлый.
    static func color(_ ink: Ink, emphasized: Bool) -> NSColor {
        switch ink {
        case .primary: emphasized ? .alternateSelectedControlTextColor : .labelColor
        case .secondary: emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.75) : .secondaryLabelColor
        case .tertiary: emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.5) : .tertiaryLabelColor
        case .tint(let c): c
        }
    }

    /// Цвет, ставший прозрачнее в `k` раз (цвет берётся таким, каков он в нынешнем оформлении — светлом или тёмном).
    static func faded(_ color: NSColor, _ k: CGFloat) -> NSColor {
        guard k < 1 else { return color }
        let c = color.usingColorSpace(.sRGB) ?? color
        return c.withAlphaComponent(c.alphaComponent * k)
    }

    private static func paragraph(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = mode
        // Не сжимать буквы ради пары лишних знаков: SwiftUI этого не делает, и длинное название обрезалось бы иначе.
        p.allowsDefaultTighteningForTruncation = false
        return p
    }

    /// Размер одной точки экрана в пунктах (0,5 на Retina): до неё выравниваются куски ячейки по высоте.
    static var pixel: CGFloat = 0.5

    static let tail = paragraph(.byTruncatingTail)
    static let middle = paragraph(.byTruncatingMiddle)

    private static var heights: [NSFont: CGFloat] = [:]

    /// Высота строки текста этим шрифтом.
    static func lineHeight(_ font: NSFont) -> CGFloat {
        if let h = heights[font] { return h }
        // Как у строки текста SwiftUI: 16 у основного шрифта, 13 у мелкого (сумма выносных у мелкого дала бы 12).
        let h = ceil(("Щ" as NSString).size(withAttributes: [.font: font]).height)
        heights[font] = h
        return h
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Значок SF Symbols нужного размера и цвета. Готовые значки хранятся: их в таблице десяток разных.
    private static var symbols: [String: (image: NSImage, alpha: CGFloat)] = [:]

    /// Значок и прозрачность, с которой его рисовать. Сам значок красится непрозрачным цветом: полупрозрачный цвет
    /// (а «вторичный» цвет надписей именно такой) система применила бы к значку дважды, и он вышел бы бледнее текста.
    static func symbol(_ name: String, size: CGFloat, color: NSColor, key: String) -> (image: NSImage, alpha: CGFloat)? {
        // Оформление — то, в котором сейчас идёт рисование (у окна оно может отличаться от оформления программы).
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let k = "\(name)|\(size)|\(key)|\(dark)"
        if let i = symbols[k] { return i }
        let c = color.usingColorSpace(.sRGB) ?? color
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [c.withAlphaComponent(1)]))
        guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
        symbols[k] = (i, c.alphaComponent)
        return symbols[k]
    }

    static func symbolSize(_ name: String, size: CGFloat) -> NSSize {
        symbol(name, size: size, color: .labelColor, key: "measure")?.image.size ?? NSSize(width: size, height: size)
    }
}

/// Кусок ячейки: текст, кружок, значок, плашка — со своим местом, подсказкой и подписью для чтения с экрана.
struct GridPiece {
    enum Kind {
        case text(String, NSFont, GridPaint.Ink, NSParagraphStyle)
        /// Кружок: цвет, поперечник, непрозрачность.
        case dot(NSColor, CGFloat, CGFloat)
        /// Значок профиля в мягком кружке его цвета.
        case icon(String, NSColor)
        /// Значок SF Symbols: имя, размер шрифта.
        case symbol(String, CGFloat, GridPaint.Ink)
        /// Число непрочитанного — серая капсула.
        case badge(String)
        /// Плашка статуса: текст и цвет.
        case pill(String, NSColor?)
        /// Место под поле правки (название, заметка): само поле — отдельный вид поверх ячейки.
        case slot(GridEditor)
    }

    var kind: Kind
    /// Ширина «как хочется».
    var natural: CGFloat
    var height: CGFloat
    /// Можно ужать (текст обрежется многоточием).
    var flexible = false
    /// Расстояние до следующего куска.
    var gap: CGFloat = 7
    var rect = NSRect.zero
    var tip: String?
    /// Подпись для чтения с экрана; nil — кусок не читается.
    var spoken: String?
    var spokenValue: String?
    var role: NSAccessibility.Role = .staticText
    /// Область нажатия (в координатах ячейки) и что делать по щелчку.
    var hit: NSRect?
    var press: (@MainActor () -> Void)?
    /// Подсветка под указателем (кнопка-значок).
    var glows = false
    /// Насколько значок бледнее своей краски, пока не нажат.
    var dim: CGFloat = 1
    /// Кнопка ▶ в строке без указателя и выделения: видна, но не спорит с названиями.
    static let restingDim: CGFloat = 0.45
}

@MainActor
extension GridPiece {
    static func text(_ s: String, _ font: NSFont? = nil, _ ink: GridPaint.Ink = .primary, flexible: Bool = true,
                     style: NSParagraphStyle? = nil) -> GridPiece {
        let font = font ?? GridPaint.body
        return GridPiece(kind: .text(s, font, ink, style ?? GridPaint.tail), natural: GridPaint.width(s, font),
                         height: GridPaint.lineHeight(font), flexible: flexible)
    }

    /// Разложить куски слева направо в ширину `width`: жёсткие берут своё, гибкие делят остаток (кому надо меньше — берёт меньше).
    static func layout(_ pieces: inout [GridPiece], width: CGFloat, height: CGFloat, centered: Bool = false) {
        guard !pieces.isEmpty else { return }
        let gaps = pieces.dropLast().reduce(CGFloat(0)) { $0 + $1.gap }
        var widths = pieces.map { $0.flexible ? 0 : $0.natural }
        var left = max(0, width - gaps - widths.reduce(0, +))
        let flex = pieces.indices.filter { pieces[$0].flexible }.sorted { pieces[$0].natural < pieces[$1].natural }
        for (k, i) in flex.enumerated() {
            let share = left / CGFloat(flex.count - k)
            let w = min(pieces[i].natural, share).rounded(.down)
            widths[i] = max(0, w)
            left -= widths[i]
        }
        var x: CGFloat = centered ? max(0, ((width - gaps - widths.reduce(0, +)) / 2).rounded(.down)) : 0
        for i in pieces.indices {
            let h = min(pieces[i].height, height)
            // По высоте — посередине с точностью до точки экрана (полпункта на экранах Retina), как ставит SwiftUI.
            let y = ((height - h) / 2 / GridPaint.pixel).rounded(.down) * GridPaint.pixel
            pieces[i].rect = NSRect(x: x, y: y, width: widths[i], height: h)
            x += widths[i] + pieces[i].gap
        }
    }

    /// Нарисовать кусок. Координаты — перевёрнутые (начало сверху слева), как у ячейки.
    func draw(emphasized: Bool, pressed: Bool, hovering: Bool) {
        guard rect.width > 0 else { return }
        switch kind {
        case let .text(s, font, ink, style):
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: GridPaint.color(ink, emphasized: emphasized), .paragraphStyle: style]
            (s as NSString).draw(in: rect, withAttributes: attrs)
        case let .dot(color, d, opacity):
            let r = NSRect(x: rect.minX, y: rect.midY - d / 2, width: d, height: d)
            GridPaint.faded(color, opacity).setFill()
            NSBezierPath(ovalIn: r).fill()
        case let .icon(emoji, color):
            GridPaint.faded(color, 0.18).setFill()
            NSBezierPath(ovalIn: rect).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: GridPaint.body]
            let size = (emoji as NSString).size(withAttributes: attrs)
            (emoji as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
        case let .symbol(name, size, ink):
            if glows, hovering {
                let side = max(HitArea.glowSide, max(rect.width, rect.height) + 2 * HitArea.glowOutset)
                let g = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
                GridPaint.faded(.labelColor, 0.09).setFill()
                NSBezierPath(roundedRect: g, xRadius: HitArea.glowRadius, yRadius: HitArea.glowRadius).fill()
            }
            let shade: GridPaint.Ink = pressed ? .primary : ink
            let key = "\(shade)|\(emphasized)"
            guard let symbol = GridPaint.symbol(name, size: size, color: GridPaint.color(shade, emphasized: emphasized), key: key) else { return }
            let s = symbol.image.size
            symbol.image.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height),
                              from: .zero, operation: .sourceOver, fraction: symbol.alpha * (pressed ? 1 : dim), respectFlipped: true, hints: nil)
        case let .badge(text):
            TabStripColors.unreadFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: TabStripMetrics.unreadFont, .foregroundColor: TabStripColors.unreadText]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
        case let .pill(text, color):
            let ink = color ?? GridPaint.color(.secondary, emphasized: emphasized)
            GridPaint.faded(ink, 0.16).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: GridPaint.captionMedium, .foregroundColor: ink, .paragraphStyle: GridPaint.tail]
            let h = GridPaint.lineHeight(GridPaint.captionMedium)
            (text as NSString).draw(in: NSRect(x: rect.minX + 7, y: rect.midY - h / 2, width: rect.width - 14, height: h), withAttributes: attrs)
        case .slot:
            break
        }
    }
}
