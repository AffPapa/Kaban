import AppKit
import WebKit

/// Стартовая страница kaban://start: строка прокси, избранное, закладки, часто посещаемые. Как в Safari, но с профилем.
/// Какие блоки видны, выбирает человек (`StartPageLayout`).
/// Служебные действия страницы идут запросами kaban://do/… (только со стартовой страницы).
@MainActor
enum StartPage {
    static func html(for url: URL, webView: WKWebView) -> String? {
        let page = (url.host ?? "").lowercased()
        if page == "do" { return action(url, webView: webView) }
        guard page == "start" else { return nil }
        let tab = (webView as? KabanWebView)?.tab
        let ref = tab?.ref ?? .persistent(BrowserApp.shared.defaultProfile.id)
        let app = BrowserApp.shared
        let pid = ref.profileID
        let look = StartPageLayout.current
        let favs = app.bookmarks.favorites(in: pid)
        let marks = look.shows(.bookmarks) ? Array(app.bookmarks.children(of: nil, in: pid).bookmarks.prefix(24)) : []
        let hidden = pid.map { app.settings.hiddenTopSites($0) } ?? []
        let top = pid.map { app.history.topSites($0, limit: 12 + hidden.count) }?.filter { !hidden.contains($0.host) }.prefix(12) ?? []
        let profile = pid.flatMap { app.profiles.profile($0) }
        let proxy = profile.flatMap { app.proxies.proxy($0.proxyID) }
        // Значки — только для сайтов этой страницы и только из вкладок этого же профиля.
        let needed = look.blank ? [] : Set((favs.prefix(24).map(\.url) + marks.map(\.url) + top.map { "https://\($0.host)/" }).compactMap(Self.bareHost))
        let icons = openTabIcons(ref: ref, hosts: needed)

        func tile(_ title: String, _ link: String, hideHost: String? = nil) -> String {
            guard Self.isTileLink(link) else { return "" }   // `javascript:` из правленой закладки на служебной странице не выполняется
            let host = URL(string: link)?.host ?? link
            let bare = Self.bareHost(link) ?? host
            let letter = String(bare.first ?? "•").uppercased()
            var img = ""
            // Только сохранённые значки открытых вкладок: в сеть за значками не ходим —
            // иначе каждая новая вкладка «посещала» бы сайты через прокси профиля.
            if let data = icons[bare] {
                img = "<img src=\"\(data)\" alt=\"\">"
            }
            let close = hideHost.map { "<button class=x title=\"\(String(localized: "Скрыть"))\" aria-label=\"\(ErrorPage.esc(String(localized: "Скрыть \($0)")))\" data-host=\"\(ErrorPage.esc($0))\">✕</button>" } ?? ""
            return "<div class=c><a class=t href=\"\(ErrorPage.esc(link))\"><span class=i>\(ErrorPage.esc(letter))\(img)</span><span class=n>\(ErrorPage.esc(title.isEmpty ? host : title))</span></a>\(close)</div>"
        }
        let favHTML = favs.prefix(24).map { tile($0.title, $0.url) }.joined()
        let marksHTML = marks.map { tile($0.title, $0.url) }.joined()
        let topHTML = top.map { tile($0.host, "https://\($0.host)/", hideHost: $0.host) }.joined()
        // Одноразовый номер этой страницы: с ним приходит её ссылка «Добавить прокси…» (см. `action`).
        let token = UUID().uuidString
        tab?.startPageToken = token
        let status = look.shows(.proxy) ? statusLine(ref: ref, proxy: proxy, token: pid == app.database.personalProfileID ? nil : token) : ""
        var empty = ""
        if favHTML.isEmpty && topHTML.isEmpty && marksHTML.isEmpty && !ref.isPrivate && !look.blank {
            // Новый профиль (ни закладок, ни истории): чьё это окно и что дальше — следующий профиль и пульт первыми.
            let who = profile.map { "<p class=who>" + ErrorPage.esc(Self.whoLine(ProfileNameMask.name(.persistent($0.id)))) + "</p>" } ?? ""
            empty = """
            <h2>\(String(localized: "С чего начать"))</h2>\(who)<div class=acts>
            <a class=act href="#" data-do="new-profile"><b>\(String(localized: "Новый профиль"))</b><span>\(String(localized: "Ещё один отдельный браузер — под другого клиента или аккаунт"))</span></a>
            <a class=act href="#" data-do="control-center"><b>\(String(localized: "Все профили"))</b><span>\(String(localized: "Пульт Kaban: профили, прокси, куки — ⇧⌘P"))</span></a>
            <a class=act href="kaban://leaktest"><b>\(String(localized: "Что видит сайт"))</b><span>\(String(localized: "IP, страна, часовой пояс и устройство этого профиля"))</span></a>
            <a class=act href="#" data-do="import-bookmarks"><b>\(String(localized: "Импорт закладок"))</b><span>\(String(localized: "Из файла Safari, Chrome или Arc"))</span></a>
            </div>
            """
        }

        return """
        <!doctype html><html lang=\(String(localized: "ru"))><head><meta charset=utf-8><title>\(String(localized: "Новая вкладка"))</title>
        <style>
        :root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--mut:#86868b;--ok:#28a745;--bad:#d93025;--warn:#b58105}
        @media(prefers-color-scheme:dark){:root{--bg:#1e1e20;--card:#2c2c2e;--fg:#f5f5f7;--mut:#98989d;--ok:#32d74b;--bad:#ff453a;--warn:#ffd60a}}
        body{margin:0;background:var(--bg);color:var(--fg);font:14px -apple-system,BlinkMacSystemFont,sans-serif}
        main{max-width:860px;margin:0 auto;padding:56px 24px}
        h2{font-size:19px;font-weight:700;margin:28px 0 14px}
        .g{display:grid;grid-template-columns:repeat(auto-fill,minmax(92px,1fr));gap:18px}
        .c{position:relative}
        .t{display:flex;flex-direction:column;align-items:center;gap:8px;text-decoration:none;color:var(--fg)}
        .i{position:relative;width:64px;height:64px;border-radius:14px;background:var(--card);display:flex;align-items:center;justify-content:center;
           font-size:26px;font-weight:600;box-shadow:0 1px 3px #0002;overflow:hidden}
        .i img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;background:var(--card)}
        .t:hover .i{transform:scale(1.04)}
        .n{font-size:12px;max-width:92px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:var(--mut)}
        .x{position:absolute;top:-6px;left:calc(50% - 40px);width:20px;height:20px;border-radius:10px;border:0;background:var(--mut);color:var(--bg);
           font-size:10px;line-height:20px;padding:0;cursor:default;opacity:0}
        .c:hover .x,.x:focus{opacity:1}
        .st{display:inline-flex;align-items:center;gap:8px;padding:6px 12px;border-radius:20px;background:var(--card);color:var(--mut);font-size:13px}
        .dot{width:8px;height:8px;border-radius:4px;background:var(--mut)}
        .st a{color:-webkit-link}
        .dot.ok{background:var(--ok)}.dot.bad{background:var(--bad)}.dot.warn{background:var(--warn)}
        .acts{display:grid;grid-template-columns:repeat(auto-fill,minmax(220px,1fr));gap:12px}
        .act{display:flex;flex-direction:column;gap:4px;padding:14px 16px;border-radius:12px;background:var(--card);color:var(--fg);text-decoration:none;box-shadow:0 1px 3px #0001}
        .act span{color:var(--mut);font-size:12px}
        .act:hover{box-shadow:0 2px 8px #0002}
        .who{color:var(--mut);margin:-6px 0 16px}
        </style></head><body><main>
        \(status)
        \(favHTML.isEmpty || !look.shows(.favorites) ? "" : "<h2>" + String(localized: "Избранное") + "</h2><div class=g>\(favHTML)</div>")
        \(marksHTML.isEmpty ? "" : "<h2>" + String(localized: "Закладки") + "</h2><div class=g>\(marksHTML)</div>")
        \(topHTML.isEmpty || !look.shows(.top) ? "" : "<h2>" + String(localized: "Часто посещаемые") + "</h2><div class=g>\(topHTML)</div>")
        \(empty)
        </main>
        <script>
        const go=a=>fetch('kaban://do/'+a,{mode:'no-cors'}).catch(()=>{});
        document.querySelectorAll('[data-do]').forEach(e=>e.addEventListener('click',ev=>{ev.preventDefault();go(e.dataset.do)}));
        document.querySelectorAll('.x').forEach(b=>b.addEventListener('click',ev=>{ev.preventDefault();go('hide-top?host='+encodeURIComponent(b.dataset.host));
          const c=b.closest('.c'),g=c.parentElement;c.remove();if(!g.children.length){g.previousElementSibling.remove();g.remove()}}));
        </script></body></html>
        """
    }

    /// «Это профиль «Клиент А»…» — первая строка блока «С чего начать» в новом профиле.
    static func whoLine(_ name: String) -> String {
        String(localized: "Это профиль «\(name)». Входы на сайты, куки и история хранятся только в нём.")
    }

    /// Действия, которые страница может попросить запросом kaban://do/… (для проверок).
    static let actions = ["hide-top", "import-bookmarks", "control-center", "new-profile", "add-proxy"]

    /// Строка над избранным: состояние прокси профиля (страна, отвечает ли), в частном окне — напоминание.
    /// `token` — номер страницы для ссылки «Добавить прокси…» у профиля без прокси; nil — ссылки нет (профиль «Личный»).
    static func statusLine(ref: ProfileRef, proxy: ProxyRecord?, token: String? = nil) -> String {
        if ref.isPrivate {
            return "<div class=st>" + ErrorPage.esc(String(localized: "Частное окно — история и данные сайтов не сохраняются")) + "</div>"
        }
        guard let proxy else {
            let link = ref.profileID != nil ? token.map { " <a href=\"#\" data-do=\"add-proxy?k=\($0)\">\(ErrorPage.esc(String(localized: "Добавить прокси…")))</a>" } ?? "" : ""
            return "<div class=st><span class=dot></span>" + ErrorPage.esc(String(localized: "Без прокси — сайты видят ваш настоящий адрес")) + link + "</div>"
        }
        let place = proxy.countryName.isEmpty ? proxy.display : proxy.countryName
        let (cls, text): (String, String) = switch proxy.lastStatus {
        case "ok": (proxy.lastLatencyMs.map { ProxyLatency.cssClass(ProxyLatency.level($0)) } ?? "ok",
                    proxy.latencyText.map { String(localized: "прокси отвечает, \($0)") } ?? String(localized: "прокси отвечает"))
        case "fail": ("bad", String(localized: "прокси не отвечает — страницы не откроются"))
        default: ("warn", String(localized: "прокси ещё не проверен"))
        }
        return "<div class=st><span class=\"dot \(cls)\"></span>\(proxy.flag) \(ErrorPage.esc(place)) · \(ErrorPage.esc(text))</div>"
    }

    /// Сайт без «www.» — ключ значка.
    static func bareHost(_ link: String) -> String? {
        guard let h = URL(string: link)?.host?.lowercased(), !h.isEmpty else { return nil }
        return SiteHost.withoutWWW(h)
    }

    /// Сколько значков кладём на одну страницу (избранное 24 + часто посещаемые 12).
    static let iconLimit = 36

    /// Значки уже открытых вкладок этого профиля (домен → data: PNG) — чтобы не ходить за ними в сеть.
    /// Только этого профиля: иначе на его странице могли бы оказаться значки из вкладок другого.
    static func openTabIcons(ref: ProfileRef, hosts: Set<String>) -> [String: String] {
        guard !hosts.isEmpty else { return [:] }
        let tabs = BrowserApp.shared.windows.controllers.lazy.filter { $0.ref == ref }.flatMap(\.tabs)
        return pickIcons(tabs.lazy.map { ($0.host, $0.favicon) }, hosts: hosts, limit: iconLimit)
    }

    /// Выбрать значки нужных сайтов: первый значок на сайт, не больше `limit`, перебор кончается, как только всё нашлось.
    static func pickIcons<S: Sequence>(_ tabs: S, hosts: Set<String>, limit: Int) -> [String: String] where S.Element == (String?, NSImage?) {
        var out: [String: String] = [:]
        let want = min(limit, hosts.count)
        for (host, icon) in tabs {
            if out.count >= want { break }
            guard let raw = host else { continue }
            let h = SiteHost.bare(raw)
            guard hosts.contains(h), out[h] == nil, let icon, let data = dataURL(icon) else { continue }
            out[h] = data
        }
        return out
    }

    /// Готовые строки значков: перекодируем каждый значок один раз, а не на каждую новую вкладку. Предел — 200 штук.
    private static let encoded: NSCache<NSImage, NSString> = {
        let c = NSCache<NSImage, NSString>()
        c.countLimit = 200
        return c
    }()

    /// Значок → data:image/png (уменьшенный до 64 точек — больше плитке не нужно).
    static func dataURL(_ img: NSImage) -> String? {
        if let s = encoded.object(forKey: img) { return s as String }
        let side = 64
        guard img.size.width > 0, img.size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        img.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]), png.count < 200_000 else { return nil }
        let s = "data:image/png;base64," + png.base64EncodedString()
        encoded.setObject(s as NSString, forKey: img)
        return s
    }

    /// Что делает плитка «Новый профиль». Подменяется в тестах (там лист не нужен).
    static var newProfile: @MainActor () -> Void = { ProfileCreator.show() }
    /// Что делает «Добавить прокси…»: лист вставки прокси сразу для этого профиля. Подменяется в тестах.
    static var addProxy: @MainActor (UUID) -> Void = { ProxyAddSheet.show(for: [$0]) }

    /// Действия стартовой страницы. Только со страницы kaban://start этой же вкладки — другие страницы не могут их вызвать.
    static func action(_ url: URL, webView: WKWebView) -> String? {
        guard webView.url?.scheme == "kaban", webView.url?.host?.lowercased() == "start" else { return "" }
        let tab = (webView as? KabanWebView)?.tab
        let pid = tab?.ref.profileID
        let name = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch name {
        case "hide-top":
            if let pid, let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "host" })?.value, !host.isEmpty {
                BrowserApp.shared.settings.setTopSite(host, hidden: true, profileID: pid)
            }
        case "import-bookmarks":
            DispatchQueue.main.async { MainActor.assumeIsolated { (tab?.owner as? BrowserWindowController)?.importBookmarks(nil) } }
        case "control-center":
            DispatchQueue.main.async { MainActor.assumeIsolated { ControlCenter.show(.profiles(select: pid)) } }
        case "add-proxy":
            // Меняет прокси профиля, поэтому строже остальных: только с номером показанной сейчас страницы (сайту он
            // неизвестен, а запрос с чужой страницы отсеян выше) и только пока прокси у профиля и правда нет.
            let k = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "k" }?.value
            guard let pid, let k, !k.isEmpty, k == tab?.startPageToken, pid != BrowserApp.shared.database.personalProfileID,
                  let p = BrowserApp.shared.workingProfile(pid), p.proxyID == nil else { break }
            DispatchQueue.main.async { MainActor.assumeIsolated { addProxy(pid) } }
        case "new-profile":   // пульт на «Профилях» с листом «Новый профиль»
            DispatchQueue.main.async { MainActor.assumeIsolated { newProfile() } }
        default: break
        }
        return ""
    }
}

extension StartPage {
    /// Адрес годится в плитку служебной страницы: обычная страница, файл или своя страница Kaban.
    static func isTileLink(_ link: String) -> Bool {
        guard let scheme = URL(string: link)?.scheme?.lowercased() else { return false }
        return ["http", "https", "file", WebViewFactory.internalScheme].contains(scheme)
    }
}
