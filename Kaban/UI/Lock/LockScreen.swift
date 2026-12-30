import AppKit

/// Окно-заставка замка: единственное окно Kaban на экране, пока он заперт. В нём нет ни имён профилей, ни страниц —
/// только «Kaban заперт» и кнопка «Отпереть». Его заголовок — «Kaban».
final class LockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    /// Кнопка «Отпереть» работает, даже если под замком остался открытым вопрос программы (модальное окно).
    override var worksWhenModal: Bool { get { true } set {} }
}

/// Заставка и строка меню запертого Kaban.
@MainActor
final class LockScreen {
    private(set) var window: LockPanel?
    private let message = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var savedMenu: NSMenu?
    private(set) var lockedMenu: NSMenu?

    var isShown: Bool { window?.isVisible == true }
    /// Что написано под кнопкой (для проверок): пусто или «Не удалось подтвердить…».
    var messageText: String { message.stringValue }

    // MARK: Окно

    /// Окно заставки (создаётся при первом запирании), ещё не на экране.
    @discardableResult
    func prepare() -> LockPanel { window ?? makeWindow() }

    func show(activate: Bool) {
        let w = prepare()
        if !w.isVisible { w.center() }
        w.makeKeyAndOrderFront(nil)
        if activate { AppFocus.activate() }
    }

    func hide() {
        window?.orderOut(nil)
        setMessage(nil)
        setBusy(false)
    }

    func setMessage(_ text: String?) {
        message.stringValue = text ?? ""
        message.isHidden = text == nil
    }

    /// Запрос подтверждения на экране — кнопку второй раз не нажать.
    func setBusy(_ busy: Bool) { button.isEnabled = !busy }

    private func makeWindow() -> LockPanel {
        let w = LockPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
                          styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = WindowVault.maskTitle
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.isExcludedFromWindowsMenu = true
        w.hidesOnDeactivate = false
        w.isFloatingPanel = false
        w.becomesKeyOnlyIfNeeded = false
        w.isMovableByWindowBackground = true
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.identifier = NSUserInterfaceItemIdentifier("KabanLockScreen")

        let icon = NSImageView(image: AppLogo.image)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        icon.fix(width: 72, height: 72)
        let title = NSTextField.label(String(localized: "Kaban заперт"), .systemFont(ofSize: 20, weight: .semibold))
        let detail = NSTextField(wrappingLabelWithString: String(localized: "Окна и профили скрыты. Подтвердите, что это вы: Touch ID или пароль этого Mac."))
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        button.title = String(localized: "Отпереть")
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.on(LockActions.shared, #selector(LockActions.unlock(_:)))
        message.font = .systemFont(ofSize: 12)
        message.textColor = .systemRed
        message.alignment = .center
        message.isHidden = true

        let stack = NSStackView.column([icon, title, detail, button, message], spacing: 12, alignment: .centerX,
                                       insets: NSEdgeInsets(top: 36, left: 28, bottom: 24, right: 28))
        stack.setCustomSpacing(18, after: detail)
        let root = NSView()
        root.fill(with: stack)
        root.fix(width: 360)
        for l in [detail, message] { l.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true }
        w.contentView = root
        w.center()
        window = w
        return w
    }

    // MARK: Строка меню

    /// Пока Kaban заперт, в строке меню — только «Отпереть», «Скрыть» и «Завершить»: ни ⌘K, ни «Профили», ни «Окно»
    /// (а с ними и все сочетания клавиш) недоступны. Обычное меню целиком возвращается при отпирании.
    func installMenu() {
        guard savedMenu == nil else { return }
        NSApp.mainMenu?.cancelTrackingWithoutAnimation()
        savedMenu = NSApp.mainMenu
        let menu = Self.buildLockedMenu()
        lockedMenu = menu
        NSApp.mainMenu = menu
    }

    func restoreMenu() {
        guard let saved = savedMenu else { return }
        savedMenu = nil
        lockedMenu = nil
        NSApp.mainMenu = saved
    }

    static func buildLockedMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu(title: "Kaban")
        app.addItem(MainMenuBuilder.item("Отпереть Kaban…", #selector(LockActions.unlock(_:)), target: LockActions.shared))
        app.addItem(.separator())
        app.addItem(MainMenuBuilder.item("Скрыть Kaban", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(.separator())
        app.addItem(MainMenuBuilder.item("Завершить Kaban", #selector(NSApplication.terminate(_:)), "q"))
        let top = NSMenuItem(title: "Kaban", action: nil, keyEquivalent: "")
        top.submenu = app
        main.addItem(top)
        return main
    }
}
