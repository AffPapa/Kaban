import AppKit

/// Заглушка на месте страницы, пока её видео играет в отдельном окне: надпись и кнопка «Вернуть сюда».
@MainActor
final class VideoPlaceholderView: NSView {
    static let title = String(localized: "Видео играет в отдельном окне")
    let button = NSButton(title: String(localized: "Вернуть сюда"), target: nil, action: nil)
    var onReturn: (@MainActor () -> Void)?
    /// Ввод нажимает «Вернуть сюда», только пока вкладка рабочая (в соседней половине человек печатает своё).
    var takesKeys = true { didSet { button.keyEquivalent = takesKeys ? "\r" : "" } }
    private let hint = NSTextField(wrappingLabelWithString: String(localized: "Страница никуда не делась: она целиком переехала в окно видео. Верните её, чтобы читать и листать."))

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let icon = NSImageView.symbol("rectangle.on.rectangle", nil, .init(pointSize: 40, weight: .light), tint: .secondaryLabelColor)
        let label = NSTextField.label(Self.title, .systemFont(ofSize: 17, weight: .semibold))
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.preferredMaxLayoutWidth = 380
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        button.on(self, #selector(tapped))
        let stack = NSStackView.column([icon, label, hint, button], spacing: 10, alignment: .centerX)
        stack.setCustomSpacing(16, after: hint)
        place(stack, centerX: 0, centerY: 0)
        stack.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let w = min(380, max(160, bounds.width - 32))   // в узкой половине текст переносится, а не обрезается
        if hint.preferredMaxLayoutWidth != w { hint.preferredMaxLayoutWidth = w }
        super.layout()
    }

    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    @objc private func tapped() { onReturn?() }

    /// Встать на место страницы в окне браузера (под вопросами сайта и режимом чтения).
    func attach(to container: NSView) {
        guard superview !== container else { return }
        removeFromSuperview()
        container.fill(with: self, below: true)
    }
}
