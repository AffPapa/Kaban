import WebKit

/// Один обработчик сообщений на контроллер скриптов; раздаёт сообщения вкладкам по webView.
@MainActor
final class BridgeRouter: NSObject, WKScriptMessageHandler {
    static let shared = BridgeRouter()
    private let tabs = NSMapTable<WKWebView, BrowserTab>(keyOptions: .weakMemory, valueOptions: .weakMemory)

    func register(_ tab: BrowserTab) { if let wv = tab.webViewIfLoaded { tabs.setObject(tab, forKey: wv) } }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let wv = message.webView, let tab = tabs.object(forKey: wv) else { return }
        // Уведомления сайта (запрос разрешения, показ, закрытие) — в `SiteNotifications`; остальное разбирает вкладка.
        if let m = message.body as? [String: Any], m["type"] as? String == "ntf" {
            SiteNotifications.shared.received(m, tab: tab, frame: message.frameInfo)
            return
        }
        tab.handleBridge(message.body, frame: message.frameInfo)
    }
}
