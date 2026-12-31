// Режим чтения: текст статьи без оформления сайта.
import AppKit
import WebKit

// MARK: - Режим чтения

@MainActor
enum ReaderMode {
    /// Строка «≈ N мин чтения» под заголовком — на языке программы (страница собирается из разметки, сама не переводится).
    static func readingTime(words: Int) -> String { String(localized: "≈ \(max(1, words / 200)) мин чтения") }

    private static let script = """
    (function(){
      const pick=()=>{const c=[...document.querySelectorAll('article, main, [role=main], .post, .article, .entry-content, #content, .content')];
        let best=null,score=0;for(const el of (c.length?c:[document.body])){const s=(el.innerText||'').length;if(s>score){score=s;best=el;}}return best||document.body;};
      const root=pick().cloneNode(true);
      root.querySelectorAll('script,style,noscript,iframe,form,nav,aside,footer,header,button,svg,[aria-hidden=true],.ad,.ads,.share,.comments').forEach(n=>n.remove());
      root.querySelectorAll('*').forEach(n=>{[...n.attributes].forEach(a=>{if(!['href','src','alt','title'].includes(a.name))n.removeAttribute(a.name);});});
      return {title:document.title, html:root.innerHTML, words:(root.innerText||'').split(/\\s+/).length};
    })()
    """

    /// Настройки страницы чтения: без куки профиля, без скриптов, через прокси профиля и с тем же запретом
    /// «местные адреса», что у вкладок профиля с прокси (`LocalNetGuard`): картинка статьи с адресом этого Mac
    /// или домашней сети не запрашивается — такие адреса WebKit открывает мимо прокси.
    /// `tab` — вкладка статьи: при включённой экономии трафика её правило «без картинок и видео» действует и здесь
    /// (с теми же исключениями для сайта и страницы), иначе чтение загружало бы картинки, которые вкладка не грузила.
    static func configuration(for context: TabContext, tab: BrowserTab? = nil) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()      // режим чтения ничего не пишет и не ходит мимо прокси за скриптами
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        if let proxy = context.proxy { cfg.websiteDataStore.proxyConfigurations = [proxy.makeConfiguration()] }
        if LocalNetGuard.applies(to: context) { LocalNetGuard.shared.install(on: cfg.userContentController) }
        if let tab, let saving = TrafficSaver.shared.rules(for: tab, host: tab.host) { cfg.userContentController.add(saving) }
        return cfg
    }

    /// Вкладки, у которых статья ещё извлекается (ответ страницы в пути).
    private static let pending = NSHashTable<BrowserTab>.weakObjects()

    /// Слой чтения этой вкладки, если он на экране.
    static func page(of tab: BrowserTab, in wc: BrowserWindowController) -> WKWebView? {
        wc.pageArea(for: tab)?.subviews.lazy.compactMap { $0 as? WKWebView }.first { ($0.navigationDelegate as? ReaderLinks)?.tab === tab }
    }

    /// Под этим ключом страница чтения держит свой обработчик ссылок (`navigationDelegate` сам его не удерживает).
    private static var linksKey: UInt8 = 0

    /// Вкладка ушла на другую страницу: слой чтения прежней статьи снимается, ответ в пути больше не нужен.
    static func close(tab: BrowserTab, in wc: BrowserWindowController) {
        pending.remove(tab)
        page(of: tab, in: wc)?.removeFromSuperview()
    }

    static func toggle(tab: BrowserTab, in wc: BrowserWindowController) {
        guard wc.pageArea(for: tab) != nil else { return }
        if let existing = page(of: tab, in: wc) {
            existing.removeFromSuperview()
            return
        }
        if pending.contains(tab) { pending.remove(tab); return }   // второе нажатие, пока страница отвечает: отмена, а не второй слой
        pending.add(tab)
        let article = tab.webView.url
        tab.webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            MainActor.assumeIsolated {
                // Ответ опоздал: режим уже выключили или вкладка ушла на другую страницу — чужую статью под новым адресом не показываем.
                guard pending.contains(tab) else { return }
                pending.remove(tab)
                guard let content = wc.pageArea(for: tab) else { return }   // пока страница отвечала, вкладку убрали с экрана
                guard tab.webViewIfLoaded?.url == article, page(of: tab, in: wc) == nil else { return }
                guard case .success(let v) = result, let d = v as? [String: Any], let html = d["html"] as? String else { AppFocus.beep(); return }
                let words = d["words"] as? Int ?? 0
                let title = ErrorPage.esc(d["title"] as? String ?? "")
                let page = """
                <!doctype html><html><head><meta charset=utf-8><base href="\(ErrorPage.esc(tab.url?.absoluteString ?? ""))"><style>
                :root{color-scheme:light dark}body{max-width:680px;margin:40px auto;padding:0 24px;font:19px/1.6 "New York",Georgia,serif;color:#222;background:#fbf8f1}
                @media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#ddd}a{color:#8ab4ff}}
                img{max-width:100%;height:auto;border-radius:6px}h1{font:700 32px/1.2 -apple-system}.m{font:13px -apple-system;color:#888}
                </style></head><body><h1>\(title)</h1><p class=m>\(Self.readingTime(words: words))</p>\(html)</body></html>
                """
                let rv = PageWebView(frame: content.bounds, configuration: configuration(for: tab.context, tab: tab))
                let links = ReaderLinks(tab: tab, article: article)
                objc_setAssociatedObject(rv, &linksKey, links, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                rv.navigationDelegate = links
                rv.allowsLinkPreview = tab.context.allowsLinkPreview   // как у вкладки: с прокси предпросмотра ссылок нет
                SitePagesLook.register(rv, isPrivate: tab.ref.isPrivate)
                rv.setAccessibilityIdentifier("reader")
                rv.autoresizingMask = [.width, .height]
                rv.loadHTMLString(SitePagesLook.themed(page, isPrivate: tab.ref.isPrivate), baseURL: tab.url)
                content.addSubview(rv)
            }
        }
    }
}

/// Ссылки страницы режима чтения. Ссылку статьи открывает сама вкладка (со своими куки, прокси и адресной строкой),
/// а слой чтения при этом снимается: под адресом одной страницы не остаётся текст другой.
final class ReaderLinks: NSObject, WKNavigationDelegate {
    private(set) weak var tab: BrowserTab?
    let article: URL?

    init(tab: BrowserTab, article: URL?) {
        self.tab = tab
        self.article = article
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
        if Self.isSameDocument(url, article) { return .allow }   // оглавление статьи: переход внутри того же текста
        if action.targetFrame?.isMainFrame != false, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            tab?.load(url, byUser: true)
            webView.removeFromSuperview()
        }
        return .cancel
    }

    /// Тот же документ: адреса отличаются только якорем.
    static func isSameDocument(_ a: URL, _ b: URL?) -> Bool {
        func bare(_ u: URL) -> String { u.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
        return b.map { bare(a) == bare($0) } ?? false
    }
}
