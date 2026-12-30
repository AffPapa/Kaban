// Почта, экран: строка списка писем — ячейка системной таблицы (`MailTable.swift`). Рисуется родными средствами AppKit
// и переиспользуется при прокрутке: на длинном списке строится только то, что видно.
// Два вида: «Подробно» (как в Kaban Desk: звезда, отправитель и время, тема, метка ящика, начало текста)
// и «Одна строка» (плотная лента; вид «Коды» — всегда она).
import AppKit

/// Как рисовать строки: настройки вида и ширина списка.
struct MailRowLook: Equatable {
    var settings = MailViewSettings()
    /// Узкий список (письмо стоит рядом): в одну строку метка ящика не помещается, отправитель уже.
    var compact = false

    /// Уже этой ширины список считается узким.
    static let compactBelow: CGFloat = 560
    /// Отступ содержимого строки от края списка (включая поля подсветки выбранной строки).
    static let inset: CGFloat = 15
    static let boxWidth: CGFloat = 132
    static let senderWidth: CGFloat = 150
    static let senderCompact: CGFloat = 112
    static let timeWidth: CGFloat = 58
    static let groupHeight: CGFloat = 24
    static let tailHeight: CGFloat = 40

    var detailed: Bool { settings.density == .twoLines }

    /// Высота строки письма: у всех строк списка одна — таблице не нужно мерить каждую.
    var height: CGFloat {
        guard detailed else { return 30 }
        return 10 + 17 + 3 + 17 + (settings.showsBoxLabel ? 17 : 0) + (settings.showsPreview ? 19 : 0) + 10
    }
}

/// Код подтверждения «пилюлей»: нажатие копирует.
final class MailPillButton: NSButton {
    private(set) var code = ""
    private(set) var isCopied = false

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)

    func show(_ code: String, copied: Bool) {
        (self.code, isCopied) = (code, copied)
        isBordered = false
        attributedTitle = NSAttributedString(string: copied ? MailWords.copied : code,
                                             attributes: [.font: copied ? NSFont.systemFont(ofSize: 11, weight: .semibold) : Self.font,
                                                          .foregroundColor: NSColor.controlAccentColor])
        toolTip = MailWords.copyCodeHelp
        setAccessibilityLabel(MailWords.copyCode(code))
        needsDisplay = true
    }

    var wanted: CGFloat { ceil(attributedTitle.size().width) + 18 }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(isCopied ? 0.3 : 0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        // Тонкая обводка: плашка кода видна и на подсвеченной строке, и в светлой теме.
        NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        edge.lineWidth = 1
        edge.stroke()
        super.draw(dirtyRect)
    }
}

/// Строка письма.
final class MailRowCell: NSView {
    static let reuse = NSUserInterfaceItemIdentifier("mail.letter")

    private let star = NSButton()
    private let dot = NSView()
    private let sender = MailRowCell.label(13)
    private let time = MailRowCell.label(11, color: .secondaryLabelColor)
    private let clip = NSImageView()
    private let subject = MailRowCell.label(13)
    private let pill = MailPillButton()
    private let boxIcon = NSImageView()
    private let boxName = MailRowCell.label(11, color: .secondaryLabelColor)
    private let preview = MailRowCell.label(12, color: .secondaryLabelColor)

    private var look = MailRowLook()
    private(set) var header: MailHeader?
    private var starred = false
    /// Нажатия звезды и пилюли: «отметить важным» и «скопировать код».
    var onStar: (MailHeader) -> Void = { _ in }
    var onCode: (MailHeader) -> Void = { _ in }

    override var isFlipped: Bool { true }

    /// Строка с оформлением обрезается многоточием только с таким абзацем.
    private static let cutTail: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private static func label(_ size: CGFloat, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityElement(false)   // строку читает сама ячейка, одной подписью
        return field
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuse
        star.isBordered = false
        star.imagePosition = .imageOnly
        star.target = self
        star.action = #selector(starPressed)
        pill.target = self
        pill.action = #selector(pillPressed)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        time.alignment = .right
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        boxName.lineBreakMode = .byTruncatingMiddle
        clip.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: MailWords.attachments)
        clip.contentTintColor = .secondaryLabelColor
        clip.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        boxIcon.image = NSImage(systemSymbolName: "tray", accessibilityDescription: nil)
        boxIcon.contentTintColor = .secondaryLabelColor
        boxIcon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        boxIcon.setAccessibilityElement(false)
        for view in [star, dot, sender, time, clip, subject, pill, boxIcon, boxName, preview] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func starPressed() { if let header { onStar(header) } }
    @objc private func pillPressed() { if let header { onCode(header) } }

    /// Заполнить ячейку письмом. `pinned` — отправитель из «всегда важных».
    func fill(_ h: MailHeader, look: MailRowLook, boxName name: String, pinned: Bool, copied: Bool) {
        (header, self.look) = (h, look)
        let unread = !h.isRead
        starred = h.isImportant || pinned
        star.image = NSImage(systemSymbolName: starred ? "star.fill" : "star", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: look.detailed ? 13 : 10, weight: .regular))
        star.contentTintColor = starred ? .systemYellow : .tertiaryLabelColor
        star.toolTip = h.isImportant ? MailWords.unmarkImportant : MailWords.markImportant
        star.setAccessibilityLabel(star.toolTip)
        dot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dot.isHidden = !unread
        sender.stringValue = h.from.shown
        sender.font = .systemFont(ofSize: 13, weight: unread ? .semibold : .regular)
        time.stringValue = MailWords.time(h.date)
        time.isHidden = !look.settings.showsTime
        clip.isHidden = !h.hasAttachments
        let title = h.subject.isEmpty ? MailWords.noSubject : h.subject
        let cut = Self.cutTail
        if look.detailed {
            subject.attributedStringValue = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: unread ? .semibold : .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: cut])
        } else {
            let line = NSMutableAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: unread ? .medium : .regular), .foregroundColor: NSColor.labelColor, .paragraphStyle: cut])
            if look.settings.showsPreview, !h.preview.isEmpty {
                line.append(NSAttributedString(string: "  " + h.preview, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: cut]))
            }
            subject.attributedStringValue = line
        }
        subject.lineBreakMode = .byTruncatingTail
        if let code = h.found.code, !code.isEmpty { pill.show(code, copied: copied); pill.isHidden = false } else { pill.isHidden = true }
        boxName.stringValue = name
        preview.stringValue = h.preview
        let showsBox = look.settings.showsBoxLabel && (look.detailed || !look.compact)
        boxName.isHidden = !showsBox
        boxIcon.isHidden = !(showsBox && look.detailed)
        preview.isHidden = !(look.detailed && look.settings.showsPreview)
        star.isHidden = !look.detailed && !starred
        setAccessibilityLabel(MailRowCell.spoken(h, starred: starred))
        needsLayout = true
        needsDisplay = true
    }

    /// Что читает VoiceOver: отправитель и тема, затем состояние и время.
    static func spoken(_ h: MailHeader, starred: Bool) -> String {
        var parts = [MailWords.rowLabel(h)]
        if !h.isRead { parts.append(MailWords.quick(.unread)) }
        if starred { parts.append(MailWords.title(.view(.important))) }
        if let code = h.found.code, !code.isEmpty { parts.append(MailWords.codeIs(code)) }
        if h.hasAttachments { parts.append(MailWords.attachments) }
        parts.append(MailWords.time(h.date))
        return parts.joined(separator: ", ")
    }

    override func layout() {
        super.layout()
        if look.detailed { layoutDetailed() } else { layoutOneLine() }
    }

    private func layoutDetailed() {
        let left = MailRowLook.inset, right = bounds.width - MailRowLook.inset
        star.frame = NSRect(x: left - 3, y: 8, width: 22, height: 22)
        var x = left + 24
        var y: CGFloat = 10
        // Первая строка: точка «не прочитано», отправитель, справа время.
        let timeWidth = time.isHidden ? 0 : ceil((time.stringValue as NSString).size(withAttributes: [.font: time.font ?? .systemFont(ofSize: 11)]).width) + 6
        time.frame = NSRect(x: right - timeWidth, y: y + 2, width: timeWidth, height: 14)
        if !dot.isHidden { dot.frame = NSRect(x: x, y: y + 5, width: 7, height: 7); x += 12 }
        sender.frame = NSRect(x: x, y: y, width: max(0, right - timeWidth - 8 - x), height: 17)
        // Вторая: скрепка, тема, справа код.
        x = left + 24
        y += 20
        var end = right
        if !pill.isHidden {
            let w = min(pill.wanted, max(60, (right - x) * 0.5))
            pill.frame = NSRect(x: right - w, y: y - 2, width: w, height: 20)
            end = right - w - 8
        }
        if !clip.isHidden { clip.frame = NSRect(x: x, y: y + 1, width: 14, height: 14); x += 17 }
        subject.frame = NSRect(x: x, y: y, width: max(0, end - x), height: 17)
        x = left + 24
        y += 20
        if !boxName.isHidden {
            boxIcon.frame = NSRect(x: x, y: y, width: 14, height: 14)
            boxName.frame = NSRect(x: x + 18, y: y, width: max(0, right - x - 18), height: 14)
            y += 17
        }
        if !preview.isHidden { preview.frame = NSRect(x: x, y: y, width: max(0, right - x), height: 16) }
    }

    private func layoutOneLine() {
        let left = MailRowLook.inset, h = bounds.height
        var right = bounds.width - MailRowLook.inset
        dot.frame = NSRect(x: left, y: (h - 7) / 2, width: 7, height: 7)
        var x = left + 14
        if !boxName.isHidden {
            boxName.frame = NSRect(x: x, y: (h - 14) / 2, width: MailRowLook.boxWidth, height: 14)
            x += MailRowLook.boxWidth + 8
        }
        let senderWidth = look.compact ? MailRowLook.senderCompact : MailRowLook.senderWidth
        sender.frame = NSRect(x: x, y: (h - 17) / 2, width: senderWidth, height: 17)
        x += senderWidth + 8
        if !time.isHidden {
            let w = max(MailRowLook.timeWidth, ceil((time.stringValue as NSString).size(withAttributes: [.font: time.font ?? .systemFont(ofSize: 11)]).width) + 6)
            time.frame = NSRect(x: right - w, y: (h - 14) / 2, width: w, height: 14)
            right -= w + 8
        }
        if !pill.isHidden {
            let w = pill.wanted
            pill.frame = NSRect(x: right - w, y: (h - 20) / 2, width: w, height: 20)
            right -= w + 8
        }
        if !star.isHidden { star.frame = NSRect(x: right - 22, y: (h - 22) / 2, width: 22, height: 22); right -= 24 }
        if !clip.isHidden { clip.frame = NSRect(x: right - 14, y: (h - 14) / 2, width: 14, height: 14); right -= 18 }
        subject.frame = NSRect(x: x, y: (h - 17) / 2, width: max(0, right - x), height: 17)
    }

    /// Тонкая черта под строкой.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: MailRowLook.inset, y: bounds.height - 1, width: max(0, bounds.width - MailRowLook.inset * 2), height: 1).fill()
    }
}

/// Строка таблицы: мягкая скруглённая подсветка выбранного письма; текст при выборе не белеет.
final class MailRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 9, yRadius: 9).fill()
    }
}

/// Заголовок группы («Сегодня», адрес ящика) со счётчиком.
final class MailGroupCell: NSView {
    static let reuse = NSUserInterfaceItemIdentifier("mail.group")
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuse
        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingMiddle
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        count.textColor = .tertiaryLabelColor
        addSubview(title)
        addSubview(count)
    }

    required init?(coder: NSCoder) { fatalError() }

    func fill(_ text: String, _ number: Int) {
        title.stringValue = text
        count.stringValue = "\(number)"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let countWidth = ceil(count.intrinsicContentSize.width)
        let width = min(ceil(title.intrinsicContentSize.width), max(0, bounds.width - MailRowLook.inset * 2 - countWidth - 6))
        title.frame = NSRect(x: MailRowLook.inset, y: (bounds.height - 14) / 2, width: width, height: 14)
        count.frame = NSRect(x: MailRowLook.inset + width + 6, y: (bounds.height - 14) / 2, width: countWidth, height: 14)
    }
}

/// Хвост списка: «догружается» или «показано N, уточните поиск».
final class MailTailCell: NSView {
    static let reuse = NSUserInterfaceItemIdentifier("mail.tail")
    private let note = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuse
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(note)
        addSubview(spinner)
    }

    required init?(coder: NSCoder) { fatalError() }

    func fill(note text: String?) {
        note.stringValue = text ?? ""
        note.isHidden = text == nil
        if text == nil { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        note.frame = NSRect(x: MailRowLook.inset, y: (bounds.height - 16) / 2, width: max(0, bounds.width - MailRowLook.inset * 2), height: 16)
        spinner.frame = NSRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }
}
