import AppKit

/// Политика приватности: публичная страница на сайте и её копия внутри браузера.
@MainActor
enum Legal {
    /// Встроенная копия (открывается вкладкой Kaban: схема kaban:// системе не известна).
    static let privacyURL = URL(string: "kaban://privacy")!
    static func openPrivacy() {
        let app = BrowserApp.shared
        if let wc = app.windows.frontmost { wc.newTab(url: privacyURL, select: true); KabanLock.shared.front(wc.window, key: true) }
        else { app.windows.openWindow(profile: nil, urls: [privacyURL]) }
    }
}
