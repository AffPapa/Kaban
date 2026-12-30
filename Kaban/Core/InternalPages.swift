import Foundation
import WebKit

/// Встроенные страницы kaban://start, kaban://smoke, kaban://leaks, kaban://whoami, kaban://error …
/// Файлы лежат в бандле (Resources/Pages), динамика — через шаблоны.
@MainActor
final class InternalPages: NSObject, WKURLSchemeHandler {
    static let shared = InternalPages()

    /// Поставщик динамических страниц (стартовая страница знает профиль и избранное).
    var dynamicProvider: ((URL, WKWebView) -> String?)?

    /// Сколько запросов kaban:// от чужих страниц осталось без ответа (для проверок).
    private(set) var refusedCount = 0

    /// Отдавать ли страницу на этот запрос. kaban:// открывается только как сама страница вкладки или как запрос
    /// нашей же страницы (kaban://start шлёт kaban://do/…). Чужая страница, которая просит kaban:// картинкой,
    /// скриптом, стилем или запросом, ответа не получает: иначе сайт узнаёт Kaban по тому, что такой адрес «загрузился».
    /// `mainDocument` — адрес верхней страницы, для которой идёт запрос (`URLRequest.mainDocumentURL`);
    /// у перехода самой вкладки это сам адрес kaban://.
    /// Адрес верхней страницы неизвестен (WebKit его не сообщил) — отвечаем, только если во вкладке точно не чужой сайт:
    /// она ещё пустая (`committed == nil`), показывает нашу страницу или сама идёт на kaban:// (`heading` — куда вкладку
    /// направило приложение). Иначе отказ: лучше не открыть свою страницу, чем дать сайту узнать Kaban.
    nonisolated static func serves(mainDocument: URL?, committed: URL? = nil, heading: URL? = nil) -> Bool {
        if let scheme = mainDocument?.scheme?.lowercased() { return scheme == "kaban" }
        if heading?.scheme?.lowercased() == "kaban" { return true }
        guard let shown = committed?.scheme?.lowercased() else { return true }
        return shown == "kaban"
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        guard Self.serves(mainDocument: task.request.mainDocumentURL, committed: webView.url,
                          heading: (webView as? KabanWebView)?.tab?.pendingURL) else {
            // Тот же итог, что у адреса с незнакомой схемой: ошибка загрузки, без единого байта ответа.
            refusedCount += 1
            task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnsupportedURL,
                                          userInfo: [NSURLErrorFailingURLErrorKey: url, NSURLErrorFailingURLStringErrorKey: url.absoluteString]))
            return
        }
        let name = (url.host ?? "start").lowercased()
        if name == ErrorPage.host {
            // Страница ошибки — только для своей вкладки и только с её текущим номером; иначе общий текст без кнопок.
            let page = (webView as? KabanWebView)?.tab?.errorPageHTML(for: url)
                ?? ErrorPage.html(title: ErrorPage.title(for: nil), message: "", url: "", viaProxy: false)
            respond(task, url: url, html: themed(page, webView), status: 200, policy: ErrorPage.securityPolicy)
            return
        }
        var html: String?
        if let dyn = dynamicProvider?(url, webView) { html = dyn }
        if html == nil, let file = Self.pageFile(name) {
            let en = Self.isEnglish
            html = (try? String(contentsOf: file, encoding: .utf8))?
                .replacingOccurrences(of: "__KABAN_LANG__", with: en ? "en" : "ru")
                .replacingOccurrences(of: "__T_TITLE__", with: en ? "What Websites See" : "Что видит сайт")
                .replacingOccurrences(of: "__KABAN_ACCEPT_LANG__", with: Self.acceptLanguage(task.request))
        }
        respond(task, url: url, html: html.map { themed($0, webView) } ?? String(localized: "<!doctype html><meta charset=utf-8><title>Не найдено</title><p>Страница не найдена"),
                status: html == nil ? 404 : 200, policy: Self.securityPolicy)
    }

    private func themed(_ html: String, _ webView: WKWebView) -> String {
        SitePagesLook.themed(html, isPrivate: (webView as? KabanWebView)?.tab?.ref.isPrivate == true)
    }

    /// Встроенные страницы не встраиваются во фреймы чужих сайтов (frame-ancestors 'none').
    static let securityPolicy = "default-src 'self' kaban: data: 'unsafe-inline'; img-src * data:; connect-src https: kaban:; frame-ancestors 'none'"

    private func respond(_ task: any WKURLSchemeTask, url: URL, html: String, status: Int, policy: String) {
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy,
                                                  "X-Frame-Options": "DENY", "Cache-Control": "no-store"])!
        task.didReceive(resp)
        task.didReceive(Data(html.utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    /// Заголовок Accept-Language, который WebKit шлёт сайтам (для «Что видит сайт»): из запроса, иначе из языков macOS.
    static func acceptLanguage(_ r: URLRequest) -> String {
        let h = r.value(forHTTPHeaderField: "Accept-Language").flatMap { $0.isEmpty ? nil : $0 }
            ?? Locale.preferredLanguages.prefix(3).joined(separator: ",")
        return h.filter { $0.isASCII && ($0.isLetter || $0.isNumber || ",;=.- ".contains($0)) }
    }

    static var isEnglish: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true }

    /// Файл страницы: в английском интерфейсе сначала ищем «имя-en.html» (help-en.html), потом общий.
    static func pageFile(_ name: String, english: Bool = isEnglish) -> URL? {
        if english, let en = Bundle.main.url(forResource: name + "-en", withExtension: "html") { return en }
        return Bundle.main.url(forResource: name, withExtension: "html")
    }
}
