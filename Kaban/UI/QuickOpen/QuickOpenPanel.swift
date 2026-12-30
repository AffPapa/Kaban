import AppKit
import SwiftUI

/// Быстрый поиск ⌘K: одно окно, чтобы найти и открыть вкладку, профиль, закладку, страницу истории или команду.
/// Открывается из окна браузера и из пульта (меню «Вид» → «Быстрый поиск…»).
@MainActor
enum QuickOpen {
    private(set) static var panel: QuickOpenPanel?
    private(set) static var model: QuickOpenModel?

    static var isVisible: Bool { panel?.isVisible == true }

    /// Открыть для окна, которое сейчас впереди (повторное ⌘K — закрыть).
    static func toggle() {
        guard KabanLock.shared.isOpen else { return }   // запертый Kaban быстрый поиск не открывает
        if isVisible { close(); return }
        let (scope, origin, anchor) = frontContext()
        show(scope: scope, origin: origin, anchor: anchor)
    }

    /// Чей поиск: пульт впереди — пульта; окно браузера — его профиля; иначе — переднего окна браузера.
    static func frontContext() -> (QuickOpenScope, BrowserWindowController?, NSWindow?) {
        let key = NSApp.keyWindow
        if let key, key === ControlCenter.window { return (.controlCenter, nil, key) }
        if let wc = key?.windowController as? BrowserWindowController { return (.browser(wc.ref), wc, wc.window) }
        if let wc = BrowserApp.shared.windows.frontmost { return (.browser(wc.ref), wc, wc.window) }
        return (.controlCenter, nil, ControlCenter.window)
    }

    @discardableResult
    static func show(scope: QuickOpenScope, origin: BrowserWindowController?, anchor: NSWindow?, makeKey: Bool = true, linkURL: URL? = nil) -> QuickOpenPanel {
        close()
        // Выбор профиля для ссылки: в поиске одни профили (`LinkInProfile`).
        let index = linkURL.map { QuickOpenIndex(items: QuickOpenSources.linkTargets(for: $0)) } ?? QuickOpenSources.build(scope: scope, origin: origin)
        let m = QuickOpenModel(scope: scope, index: index, linkURL: linkURL) { [weak origin] item, alternate in
            QuickOpenRunner.run(item, alternate: alternate, scope: scope, origin: origin)
        }
        m.beginLocal()
        let p = QuickOpenPanel(model: m)
        m.dismiss = { [weak p] in p?.close() }
        p.place(over: anchor)
        model = m
        panel = p
        if makeKey {
            p.makeKeyAndOrderFront(nil)
            AppFocus.activate()
        } else {
            p.orderFront(nil)
        }
        p.focusField()
        return p
    }

    static func close() {
        let p = panel
        model?.endLocal()
        panel = nil
        model = nil
        p?.close()
    }

    fileprivate static func panelClosed(_ p: QuickOpenPanel) {
        if panel === p { panel = nil; model = nil }
    }
}

extension AppActions {
    /// Меню «Вид» → «Быстрый поиск…» (⌘K): работает из окна браузера, из пульта и без окон.
    @objc func showQuickOpen(_ sender: Any?) { QuickOpen.toggle() }
}

/// Окно быстрого поиска: без заголовка, закрывается по Esc, щелчку мимо и после выбора.
@MainActor
final class QuickOpenPanel: NSPanel, NSWindowDelegate {
    static let size = NSSize(width: 640, height: 440)
    let model: QuickOpenModel
    /// Закрываться, когда окно перестаёт быть главным (щелчок мимо). В тестах снимков выключается.
    var closesOnResignKey = true

    init(model: QuickOpenModel) {
        self.model = model
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        level = .floating
        animationBehavior = .utilityWindow
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }
        title = String(localized: "Быстрый поиск")
        setAccessibilityIdentifier("quickopen.panel")
        contentView = NSHostingView(rootView: QuickOpenView(model: model))
        setContentSize(Self.size)
        delegate = self
        for event in [Notification.Name.kabanProfilesChanged, .kabanLockChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(scopeChanged(_:)), name: event, object: nil)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// По центру окна-источника, ближе к верху; без окна — по центру экрана.
    func place(over anchor: NSWindow?) {
        let screen = anchor?.screen ?? NSScreen.main
        guard let vis = screen?.visibleFrame else { center(); return }
        let s = frame.size
        var origin: NSPoint
        if let f = anchor?.frame, anchor?.isVisible == true {
            origin = NSPoint(x: f.midX - s.width / 2, y: f.maxY - min(150, f.height * 0.18) - s.height)
        } else {
            origin = NSPoint(x: vis.midX - s.width / 2, y: vis.maxY - vis.height * 0.2 - s.height)
        }
        origin.x = min(max(origin.x, vis.minX), vis.maxX - s.width)
        origin.y = min(max(origin.y, vis.minY), vis.maxY - s.height)
        setFrameOrigin(origin)
    }

    var field: QuickOpenTextField? { Self.find(in: contentView) }

    func focusField() {
        layoutIfNeeded()
        if let f = field { makeFirstResponder(f) }
    }

    private static func find(in view: NSView?) -> QuickOpenTextField? {
        guard let view else { return nil }
        if let f = view as? QuickOpenTextField { return f }
        for s in view.subviews { if let f = find(in: s) { return f } }
        return nil
    }

    /// ⌘Ввод — второе действие (в новой вкладке, показать в пульте).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 36 || event.keyCode == 76 {
            model.activate(alternate: true)
            return true
        }
        // ⌘1…⌘9 — строка по номеру (в окне поиска эти клавиши не «вкладка по номеру»).
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let n = QuickOpenModel.number(forKey: event.charactersIgnoringModifiers) {
            if !model.pick(n) { AppFocus.beep() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    func windowDidResignKey(_ notification: Notification) {
        if closesOnResignKey && isVisible { close() }
    }

    @objc private func scopeChanged(_ note: Notification) {
        if note.name == .kabanLockChanged || model.filter != .all { close() }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .kabanLockChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .kabanProfilesChanged, object: nil)
        model.endLocal()
        QuickOpen.panelClosed(self)
    }
}

/// Поле запроса. Стрелки, Ввод и Esc идут в модель, а не в редактор текста.
final class QuickOpenTextField: NSTextField {}

struct QuickOpenField: NSViewRepresentable {
    @ObservedObject var model: QuickOpenModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> QuickOpenTextField {
        let f = QuickOpenTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 20)
        f.cell?.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.lineBreakMode = .byTruncatingTail
        f.placeholderString = model.linkURL != nil ? String(localized: "Профиль для ссылки…") : model.scope.isControlCenter
            ? String(localized: "Профиль, вкладка, письмо, документ, команда…")
            : String(localized: "Вкладка, профиль, #номер, история…")
        f.setAccessibilityLabel(String(localized: "Быстрый поиск"))
        f.setAccessibilityIdentifier("quickopen.field")
        f.delegate = context.coordinator
        f.stringValue = model.query
        return f
    }

    func updateNSView(_ f: QuickOpenTextField, context: Context) {
        guard f.stringValue != model.query else { return }
        f.stringValue = model.query
        // Курсор — в конец, без выделения (запрос мог прийти не с клавиатуры).
        if let editor = f.currentEditor() { editor.selectedRange = NSRange(location: (model.query as NSString).length, length: 0) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: QuickOpenModel
        init(model: QuickOpenModel) { self.model = model }

        func controlTextDidChange(_ obj: Notification) {
            guard let f = obj.object as? NSTextField else { return }
            model.query = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            model.handle(commandSelector, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
        }
    }
}
