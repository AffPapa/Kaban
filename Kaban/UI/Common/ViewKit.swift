// Сборка видов AppKit и вопросов человеку без повторов: значок, подпись, ряд, привязка к краям, «Да / Отмена».
import AppKit
import SwiftUI

extension NSImage {
    /// Системный значок; незнакомое имя — пустая картинка, а не падение.
    static func symbol(_ name: String, _ label: String? = nil, _ look: SymbolConfiguration? = nil) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        return look.flatMap { image?.withSymbolConfiguration($0) } ?? image ?? NSImage()
    }
}

extension NSImageView {
    static func symbol(_ name: String, _ label: String? = nil, _ look: NSImage.SymbolConfiguration? = nil, tint: NSColor? = nil) -> NSImageView {
        let v = NSImageView(image: .symbol(name, label, look))
        v.contentTintColor = tint
        return v
    }
}

extension NSTextField {
    /// Подпись. `cut` — где обрезать длинную; `wraps` — переносить по словам.
    static func label(_ text: String = "", _ font: NSFont? = nil, _ color: NSColor? = nil, cut: NSLineBreakMode? = nil, wraps: Bool = false) -> NSTextField {
        let f = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        if let font { f.font = font }
        if let color { f.textColor = color }
        if let cut { f.lineBreakMode = cut }
        return f
    }
}

extension NSControl {
    func on(_ target: AnyObject?, _ action: Selector) {
        self.target = target
        self.action = action
    }
}

extension NSView {
    /// Подсказка и подпись для VoiceOver — одни и те же слова.
    func name(_ words: String) {
        toolTip = words
        setAccessibilityLabel(words)
    }

    /// Следить за мышью на всём видимом месте; звать из `updateTrackingAreas`.
    func trackMouse(_ when: NSTrackingArea.Options, moves: Bool = false) {
        let options = when.union([.mouseEnteredAndExited, .inVisibleRect]).union(moves ? .mouseMoved : [])
        trackingAreas.filter { $0.owner === self && $0.options == options }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    /// Насколько вид уступает место соседям по ширине.
    func squeeze(_ p: Float) { setContentCompressionResistancePriority(.init(p), for: .horizontal) }
    func squeeze(_ p: NSLayoutConstraint.Priority) { setContentCompressionResistancePriority(p, for: .horizontal) }

    /// Положить вид внутрь и привязать названные края и середину; отступы — внутрь, неназванное не привязывается.
    func place(_ v: NSView, below: Bool = false, top: CGFloat? = nil, leading: CGFloat? = nil, bottom: CGFloat? = nil, trailing: CGFloat? = nil,
               centerX: CGFloat? = nil, centerY: CGFloat? = nil, width: CGFloat? = nil, height: CGFloat? = nil) {
        v.translatesAutoresizingMaskIntoConstraints = false
        if below { addSubview(v, positioned: .below, relativeTo: nil) } else { addSubview(v) }
        NSLayoutConstraint.activate([
            top.map { v.topAnchor.constraint(equalTo: topAnchor, constant: $0) },
            leading.map { v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: $0) },
            bottom.map { v.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -$0) },
            trailing.map { v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -$0) },
            centerX.map { v.centerXAnchor.constraint(equalTo: centerXAnchor, constant: $0) },
            centerY.map { v.centerYAnchor.constraint(equalTo: centerYAnchor, constant: $0) },
        ].compactMap { $0 })
        v.fix(width: width, height: height)
    }

    /// Положить вид внутрь и растянуть на всё место.
    func fill(with v: NSView, below: Bool = false) { place(v, below: below, top: 0, leading: 0, bottom: 0, trailing: 0) }

    func fix(width: CGFloat? = nil, height: CGFloat? = nil) {
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
    }
}

extension NSStackView {
    static func row(_ views: [NSView], spacing: CGFloat = 8, insets: NSEdgeInsets? = nil) -> Self {
        make(views, .horizontal, .centerY, spacing, insets)
    }

    static func column(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading, insets: NSEdgeInsets? = nil) -> Self {
        make(views, .vertical, alignment, spacing, insets)
    }

    private static func make(_ views: [NSView], _ way: NSUserInterfaceLayoutOrientation, _ alignment: NSLayoutConstraint.Attribute,
                             _ spacing: CGFloat, _ insets: NSEdgeInsets?) -> Self {
        let s = Self(views: views)
        s.orientation = way
        s.alignment = alignment
        s.spacing = spacing
        if let insets { s.edgeInsets = insets }
        return s
    }
}

extension NSAlert {
    /// Вопрос или сообщение. Первая кнопка — главная; без кнопок система ставит «ОК».
    convenience init(_ title: String, _ text: String, buttons: [String] = [], destructive: Bool = false) {
        self.init()
        messageText = title
        informativeText = text
        for title in buttons {
            let button = addButton(withTitle: title)
            if title == String(localized: "Отмена") { button.keyEquivalent = "\u{1b}" }
        }
        if destructive { self.buttons.first?.hasDestructiveAction = true }
    }

    /// Нажата ли первая кнопка.
    func confirmed() -> Bool { runModal() == .alertFirstButtonReturn }

    /// Листом окна, а без видимого окна — отдельным окошком; `then` — только после первой кнопки.
    func whenConfirmed(in window: NSWindow?, _ then: @escaping @MainActor () -> Void) {
        guard let window, window.isVisible else { if confirmed() { then() }; return }
        beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn { MainActor.assumeIsolated { then() } }
        }
    }

    static func ask(_ title: String, _ text: String, yes: String, no: String = String(localized: "Отмена"), destructive: Bool = false) -> Bool {
        NSAlert(title, text, buttons: [yes, no], destructive: destructive).confirmed()
    }
}

/// Меню AppKit из пунктов SwiftUI (меню строки таблиц). У `NSHostingMenu` язык окружения пустой, и подписи
/// `Button("…")`, `Menu("…")` берутся из английского перевода при любом языке программы: в русском Kaban меню
/// строки выходило английским, кроме строк через `String(localized:)`. Поэтому язык задаётся явно — тот же, что у окон.
/// Другим путём (`NSHostingMenu(rootView:)` напрямую) меню не собирать — за этим следит `scripts/check_l10n.py`.
@MainActor
enum HostedMenu {
    /// Язык программы: системный, если программа идёт на нём; иначе — язык выбранного перевода.
    static var locale: Locale {
        let lang = Bundle.main.preferredLocalizations.first ?? "ru"
        return Locale.current.language.languageCode?.identifier == lang ? .current : Locale(identifier: lang)
    }

    static func make<V: View>(_ view: V) -> NSMenu { NSHostingMenu(rootView: view.environment(\.locale, locale)) }
}
