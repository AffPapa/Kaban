import AppKit

/// Плашка внизу окна: текст и, если нужно, одна кнопка («Вернуть», «Показать в Finder», «Подробнее»).
/// Материал как у всплывающих окон системы — в светлой и тёмной теме выглядит своим. Пока курсор над плашкой,
/// она не исчезает (чтобы успеть нажать кнопку).
@MainActor
final class ToastView: NSVisualEffectView {
    let text: String
    let actionTitle: String?
    private let handler: (@MainActor () -> Void)?
    private var hideWork: DispatchWorkItem?
    private let duration: TimeInterval
    /// Вызывается, когда плашка ушла (сама, кнопкой или заменой другой плашкой).
    var onDismiss: (@MainActor () -> Void)?
    /// Плашка с «Вернуть»: «да» — возврат ещё можно сделать, и следующая плашка эту не гасит (`Toast.show`).
    var keepWhile: (@MainActor () -> Bool)?

    init(text: String, action: Toast.Action?, isError: Bool, duration: TimeInterval) {
        self.text = text
        actionTitle = action?.title
        handler = action?.handler
        self.duration = duration
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        translatesAutoresizingMaskIntoConstraints = false

        var views: [NSView] = []
        if isError {
            let icon = NSImageView.symbol("exclamationmark.triangle.fill", tint: .systemOrange)
            icon.setContentHuggingPriority(.required, for: .horizontal)
            views.append(icon)
        }
        let label = NSTextField.label(text, .systemFont(ofSize: 13, weight: .medium), cut: .byTruncatingMiddle)
        label.maximumNumberOfLines = 2
        label.cell?.wraps = true
        label.preferredMaxLayoutWidth = 460
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(label)
        if let action {
            let b = ClosureButton(title: action.title) { [weak self] _ in self?.performAction() }
            b.font = .systemFont(ofSize: 13, weight: .semibold)
            b.contentTintColor = .controlAccentColor
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.setAccessibilityLabel(action.title)
            views.append(b)
        }
        place(NSStackView.row(views, spacing: 12), top: 9, leading: 16, bottom: 9, trailing: 16)
        widthAnchor.constraint(lessThanOrEqualToConstant: 620).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Окно плашки: без рамки, прозрачное, не делает себя главным; дочернее к окну — двигается вместе с ним.
    private(set) var panel: NSPanel?
    /// Окно, над которым плашка.
    private(set) weak var owner: NSWindow?

    /// `below` — плашка с «Вернуть», которая остаётся на экране: эта встаёт над ней (если окно то же).
    func attach(to window: NSWindow, above below: ToastView? = nil) {
        owner = window
        blendingMode = .behindWindow
        let size = fittingSize
        let width = min(max(size.width, 160), max(window.frame.width - 40, 160))
        var y = window.frame.minY + 40
        if let below, below.owner === window, let f = below.panel?.frame { y = f.maxY + 8 }
        let p = NSPanel(contentRect: NSRect(x: window.frame.midX - width / 2, y: y, width: width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.level = window.level
        p.appearance = window.effectiveAppearance   // светлое окно — светлая плашка, тёмное — тёмная
        p.contentView = self
        panel = p
        // Окно на экране — показать; окно вне экрана (тесты) — плашка есть, но никуда не выходит.
        if window.isVisible {
            window.addChildWindow(p, ordered: .above)
            p.invalidateShadow()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Нажать кнопку плашки (и из тестов).
    func performAction() {
        let h = handler
        dismiss(animated: false)
        h?()
    }

    func scheduleHide(after seconds: TimeInterval? = nil) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dismiss(animated: true) } }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (seconds ?? duration), execute: w)
    }

    func dismiss(animated: Bool) {
        hideWork?.cancel()
        hideWork = nil
        guard let p = panel else { return }
        panel = nil
        let done = onDismiss
        onDismiss = nil
        if animated, p.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { Self.close(p) }
            }
        } else {
            Self.close(p)
        }
        done?()
    }

    private static func close(_ p: NSPanel) {
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        p.contentView = nil
    }

    // Пока курсор над плашкой — не прятать; ушёл — дать ещё пару секунд.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeAlways)
    }

    override func mouseEntered(with event: NSEvent) {
        hideWork?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        scheduleHide(after: 2.5)
    }
}
