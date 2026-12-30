import AppKit

/// Пункт меню и кнопка с замыканием вместо селектора — ими пользуются панели, меню и окна по всему приложению.

/// Пункт меню с замыканием вместо селектора.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private var handler: (@MainActor () -> Void)?

    init(title: String.LocalizationValue, action handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: String(localized: title), action: #selector(fire), keyEquivalent: "")
        target = self
    }

    /// Готовый текст (имя профиля, адрес) — без перевода.
    init(plain title: String, action handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler?() }
}

extension NSMenuItem {
    /// Строка-заголовок: видна, но не нажимается.
    static func header(_ text: String) -> NSMenuItem {
        let it = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    /// Пункт с подменю.
    static func parent(_ title: String, _ menu: NSMenu, symbol: String? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.submenu = menu
        if let symbol { it.image = .symbol(symbol) }
        return it
    }
}

@MainActor
final class ClosureButton: NSButton {
    private var handler: (@MainActor (NSButton) -> Void)?
    init(title: String, handler: @escaping @MainActor (NSButton) -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .recessed
        isBordered = false
        font = .systemFont(ofSize: 12)
        lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler?(self) }
}

/// Прокрутка без постоянной серой дорожки, как в боковой панели и обзоре вкладок Safari: ползунок поверх содержимого,
/// виден только во время прокрутки. Обычный NSScrollView при подключённой мыши (и при «Показывать полосы прокрутки:
/// всегда») сам возвращает дорожку — здесь стиль всегда «поверх».
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        super.scrollerStyle = .overlay
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }
}
