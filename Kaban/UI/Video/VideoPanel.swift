import AppKit
import WebKit

/// Плавающее окно видео: без заголовка, поверх других окон и на всех рабочих столах, приложение не активирует.
/// Внутри — тот же WKWebView вкладки (в `VideoHostView`) и полоска кнопок, которая видна, пока курсор над окном.
@MainActor
final class VideoPanel: NSPanel {
    static let identifier = NSUserInterfaceItemIdentifier("KabanVideoPanel")
    static let minWidth: CGFloat = 240
    static let defaultWidth: CGFloat = 480

    let host = VideoHostView()
    let controls = VideoControlsBar()

    init(ratio: CGFloat) {
        let size = NSSize(width: Self.defaultWidth, height: (Self.defaultWidth / ratio).rounded())
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: true)
        identifier = Self.identifier
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true      // пробел и стрелки идут странице, только когда человек щёлкнул в окно видео
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        let root = VideoPanelRootView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        root.controls = controls
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        root.place(controls, top: 0, leading: 0, trailing: 0, height: VideoControlsBar.height)
        contentView = root
        apply(ratio: ratio)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Пропорции видео: окно меняет размер только с ними; ширина остаётся, высота подстраивается, верхний левый угол на месте.
    func apply(ratio: CGFloat) {
        contentAspectRatio = NSSize(width: ratio * 1000, height: 1000)
        contentMinSize = NSSize(width: Self.minWidth, height: (Self.minWidth / ratio).rounded())
        let w = max(frame.width, Self.minWidth), h = (w / ratio).rounded()
        guard abs(h - frame.height) > 1 || abs(w - frame.width) > 1 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - h, width: w, height: h), display: true)
    }

    // MARK: - Положение и размер запоминаются

    private static let frameKey = "videoPanel.frame"

    func saveFrame() {
        BrowserApp.shared.database.setSetting(Self.frameKey, NSStringFromRect(frame))
    }

    /// Поставить окно туда, где оно было в прошлый раз (ширина и верхний левый угол); первый раз — в правый нижний угол экрана.
    func restoreFrame(ratio: CGFloat) {
        let saved = BrowserApp.shared.database.setting(Self.frameKey).map(NSRectFromString)
        let screens = NSScreen.screens.map(\.visibleFrame)
        var w = Self.defaultWidth
        var topLeft: NSPoint?
        if let saved, saved.width >= Self.minWidth {
            w = saved.width
            topLeft = NSPoint(x: saved.minX, y: saved.maxY)
        }
        let area = topLeft.flatMap { p in screens.first { $0.insetBy(dx: -1, dy: -1).contains(NSPoint(x: p.x + 40, y: p.y - 20)) } }
            ?? NSScreen.main?.visibleFrame ?? screens.first ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        w = min(w, area.width * 0.9)
        var h = (w / ratio).rounded()
        if h > area.height * 0.9 { h = (area.height * 0.9).rounded(); w = (h * ratio).rounded() }
        var origin = topLeft.map { NSPoint(x: $0.x, y: $0.y - h) } ?? NSPoint(x: area.maxX - w - 20, y: area.minY + 20)
        origin.x = min(max(origin.x, area.minX), area.maxX - w)
        origin.y = min(max(origin.y, area.minY), area.maxY - h)
        setFrame(NSRect(origin: origin, size: NSSize(width: w, height: h)), display: false)
    }
}

/// Место WKWebView в окне видео. Если WKWebView отсюда забрали не мы (окно браузера показало вкладку и забрало страницу
/// себе) — сообщаем, и хозяин возвращает его обратно.
@MainActor
final class VideoHostView: NSView {
    var onLost: (@MainActor () -> Void)?
    /// Мы сами отдаём WKWebView (возврат во вкладку, закрытие) — сообщать не нужно.
    var releasing = false

    func take(_ wv: WKWebView) {
        guard wv.superview !== self else { return }
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = true
        wv.frame = bounds
        wv.autoresizingMask = [.width, .height]
        addSubview(wv)
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard !releasing, subview is WKWebView else { return }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onLost?() } }
    }
}

/// Корень окна видео: следит за курсором и показывает кнопки, пока он над окном.
@MainActor
final class VideoPanelRootView: NSView {
    weak var controls: VideoControlsBar?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeAlways)
    }

    override func mouseEntered(with event: NSEvent) { controls?.setShown(true) }
    override func mouseExited(with event: NSEvent) { controls?.setShown(false) }
}

/// Кнопки окна видео: «Закрыть», «Вернуть во вкладку», «Поставить на паузу / Продолжить видео». За свободное место полоски окно перетаскивается.
@MainActor
final class VideoControlsBar: NSView {
    static let height: CGFloat = 34

    var onClose: (@MainActor () -> Void)?
    var onReturn: (@MainActor () -> Void)?
    var onPlayPause: (@MainActor () -> Void)?
    let closeButton = NSButton()
    let returnButton = NSButton()
    let playButton = NSButton()
    private(set) var isShown = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        alphaValue = 0
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Управление видео"))
        configure(closeButton, "xmark", String(localized: "Закрыть окно видео"), #selector(closeTapped))
        configure(returnButton, "arrow.down.left.square", String(localized: "Вернуть во вкладку"), #selector(returnTapped))
        configure(playButton, "pause.fill", String(localized: "Поставить на паузу"), #selector(playTapped))
        place(NSStackView.row([closeButton, returnButton], spacing: 6), leading: 8, centerY: 0)
        place(playButton, trailing: 8, centerY: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    private func configure(_ b: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        b.image = .symbol(symbol, label)
        b.imagePosition = .imageOnly
        b.isBordered = false
        b.contentTintColor = .white
        b.name(label)
        b.on(self, action)
        b.fix(width: 26, height: 24)
    }

    /// Показать, что видео на паузе (кнопка «Продолжить видео») или играет (кнопка «Поставить на паузу»).
    func setPaused(_ paused: Bool) {
        let label = paused ? String(localized: "Продолжить видео") : String(localized: "Поставить на паузу")
        guard playButton.toolTip != label else { return }
        playButton.image = .symbol(paused ? "play.fill" : "pause.fill", label)
        playButton.name(label)
    }

    /// Кнопки появляются под курсором; при «Уменьшить движение» — сразу, без проявления.
    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = shown ? 1 : 0
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                animator().alphaValue = shown ? 1 : 0
            }
        }
    }

    @objc private func closeTapped() { onClose?() }
    @objc private func returnTapped() { onReturn?() }
    @objc private func playTapped() { onPlayPause?() }
}
