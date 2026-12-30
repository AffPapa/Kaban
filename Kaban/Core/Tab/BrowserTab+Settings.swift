// Вкладка без страницы: «Настройки». Вместо WKWebView в окне лежит свой вид (`SettingsPageView`), сети у вкладки нет.
import AppKit
import WebKit

/// Из чего сделана вкладка. Новый вид вкладки без страницы — сюда и в `BrowserTab.kind`-проверки (их немного: загрузка, сон, сеанс).
enum TabKind: Equatable {
    case page
    case settings
}

/// Как вкладка настроек выглядит в полосе и в адресной строке.
enum SettingsTabInfo {
    static var title: String { String(localized: "Настройки") }
    static let symbol = "gearshape"
}

extension BrowserTab {
    var isSettings: Bool { kind == .settings }

    /// Сколько раз у вкладки без страницы всё-таки попросили WKWebView (для проверок: должно оставаться 0).
    static var inertRequests = 0
    private static var inert: KabanWebView?

    /// Запасная пустая страница на случай, если действие окна, не знающее про вкладки без страницы, спросило `webView`:
    /// своё хранилище в памяти, ни профиль, ни прокси, ни сеть не задеты, в окно она не встаёт.
    static func inertWebView() -> KabanWebView {
        inertRequests += 1
        if let inert { return inert }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = KabanWebView(frame: .zero, configuration: cfg)
        inert = wv
        return wv
    }

    /// Вкладке без страницы загрузить адрес нечем: он открывается новой вкладкой рядом.
    func openInNewTab(_ url: URL, byUser: Bool) {
        (owner as? BrowserWindowController)?.newTab(url: url, select: true, after: self, byUser: byUser)
    }
}
