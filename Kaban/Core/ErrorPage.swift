// Страница ошибки вместо сайта: слова для ошибок сети и прокси и её кнопки. Показывает `BrowserTab+ErrorPage`.
import Foundation

enum ErrorPage {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Понятное объяснение частых ошибок вместо «ошибка -1013».
    static func explain(_ e: NSError, proxy: Bool) -> String {
        explain(e, endpoint: proxy ? ProxyEndpoint(proto: .http, host: "", port: 0) : nil)
    }

    /// То же, но с самим прокси: отличает «пароль не задан» от «Связка ключей не отдала пароль».
    static func explain(_ e: NSError, endpoint: ProxyEndpoint?) -> String {
        let proxy = endpoint != nil
        guard e.domain == NSURLErrorDomain else { return e.localizedDescription }
        switch e.code {
        case NSURLErrorUserAuthenticationRequired where proxy, 310 /* kCFErrorHTTPProxyConnectionFailure */:
            if endpoint?.passwordMissing == true {
                return String(localized: "Пароль прокси не найден в Связке ключей — введите его заново: «Изменить прокси».")
            }
            if let ep = endpoint, !ep.username.isEmpty, ep.password.isEmpty {
                return String(localized: "Прокси просит пароль, а он не задан. Нажмите «Изменить прокси» и введите пароль.")
            }
            return String(localized: "Прокси не принял логин или пароль. Нажмите «Изменить прокси» и введите пароль заново.")
        case NSURLErrorTimedOut:
            return proxy ? String(localized: "Прокси или сайт не ответили вовремя. Медленный прокси иногда отвечает со второго раза — нажмите «Попробовать снова».")
                         : String(localized: "Сайт не ответил вовремя.")
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return proxy ? String(localized: "Не удалось подключиться через прокси: он выключен или адрес неверный. Нажмите «Проверить прокси».")
                         : e.localizedDescription
        case NSURLErrorCannotFindHost where proxy, NSURLErrorDNSLookupFailed where proxy:
            // Адрес сайта через прокси ищет сам прокси: «не найден» бывает и тогда, когда не отвечает он.
            return String(localized: "Адрес сайта не найден. Проверьте, нет ли опечатки. Если адрес верный, дело может быть в прокси — нажмите «Проверить прокси».")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorBadURL:
            return String(localized: "Адрес сайта не найден. Проверьте, нет ли опечатки.")
        case NSURLErrorNotConnectedToInternet:
            return String(localized: "Нет подключения к интернету.")
        case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid:
            return String(localized: "Срок сертификата сайта не подходит. Проверьте дату и время на этом Mac; если они верны, ошибка на стороне сайта.")
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot:
            return proxy ? String(localized: "Сертификат сайта не прошёл проверку: соединение может подменять прокси. Не вводите здесь пароли и попробуйте другой прокси.")
                         : String(localized: "Сертификат сайта не прошёл проверку: соединение может быть подменено. Не вводите здесь пароли.")
        case NSURLErrorSecureConnectionFailed:
            return String(localized: "Не удалось установить защищённое соединение с сайтом.")
        default:
            return e.localizedDescription
        }
    }

    /// Ошибка загрузки, в которой может быть виноват прокси: нет связи, отказ соединения, обрыв, тайм-аут, «адрес не найден»,
    /// ошибки самого прокси (HTTP и SOCKS). По ней вкладка профиля с прокси сразу проверяет прокси (`ProxyGate.pageFailed`).
    /// Сертификаты, отмена, неверный адрес, ответы сайта — не сюда: это не про связь.
    static func blamesProxy(_ e: NSError) -> Bool {
        if e.domain == kCFErrorDomainCFNetwork as String {
            // 100…199 — ошибки SOCKS, 300…399 — ошибки HTTP-прокси, 1, 2 — имя не найдено.
            return (100...199).contains(e.code) || (300...399).contains(e.code) || [1, 2].contains(e.code)
        }
        guard e.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                    NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet, NSURLErrorSecureConnectionFailed,
                    NSURLErrorUserAuthenticationRequired, NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed,
                    NSURLErrorCannotLoadFromNetwork].contains(e.code) || (306...311).contains(e.code)
    }

    /// Заголовок: «github.com — не открылась» (или общий, если адреса нет).
    static func title(for url: URL?) -> String {
        guard let host = url?.host, !host.isEmpty else { return String(localized: "Не удалось открыть страницу") }
        let h = SiteHost.withoutWWW(host)
        return String(localized: "\(h) — не открылась")
    }

    /// Ссылка со страницы ошибки о прокси: kaban://proxy?do=check|edit|rotate|replace|choose. Без адреса и номера прокси —
    /// страница не должна ничего о нём сообщать; какой прокси, вкладка знает сама.
    /// rotate — «Сменить адрес и повторить» (`ProxyRotation`): срабатывает, как и остальные, только нажатием
    /// на нашей же странице ошибки; сайт вызвать её не может.
    /// replace, choose — «Заменить на свободный» и «Выбрать другой…» страницы ворот прокси (`ProxyGatePage`).
    ///
    /// `token` — одноразовый номер страницы, на которой стоит кнопка (тот же, что в её адресе `kaban://error?id=…`).
    /// Вкладка выполняет ссылку, только если номер в ней совпал с номером показанной сейчас страницы (`linkToken`):
    /// сайту номер неизвестен (он есть только в адресе нашей страницы, у которой нет ни скриптов, ни внешних запросов),
    /// поэтому «нажатие», посланное ещё живой страницей сайта, не пройдёт при любом порядке событий.
    static func proxyLink(action: String, token: String = "") -> String {
        "kaban://proxy?do=\(action)" + (token.isEmpty ? "" : "&id=\(token)")
    }

    /// Номер страницы из адреса её кнопки (`kaban://retry?id=…`, `kaban://proxy?do=…&id=…`); nil — номера нет.
    static func linkToken(_ url: URL) -> String? {
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
        return (id?.isEmpty ?? true) ? nil : id
    }

    /// Разбор такой ссылки: действие или nil.
    static func parseProxyLink(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "kaban", url.host == "proxy" else { return nil }
        let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "do" })?.value ?? "show"
        return ["check", "edit", "rotate", "replace", "choose"].contains(action) ? action : "show"
    }

    /// «Повторить» — тоже ссылка на kaban://: срабатывает только со своей страницы ошибки.
    static let retryLink = "kaban://retry"
    /// «Повторить» с номером страницы (см. `proxyLink`).
    static func retryLink(token: String) -> String { token.isEmpty ? retryLink : "\(retryLink)?id=\(token)" }
    static func isRetryLink(_ url: URL) -> Bool { url.scheme?.lowercased() == "kaban" && url.host == "retry" }

    /// Своя страница ошибки: kaban://error?id=<одноразовый номер>&u=<адрес, который не открылся>.
    /// Отдельное происхождение: ни сайт, открывший окно, ни любой другой не может её прочитать или подменить.
    static let host = "error"

    static func pageURL(token: String, failing: URL?) -> URL {
        var c = URLComponents()
        c.scheme = "kaban"; c.host = host
        c.queryItems = [URLQueryItem(name: "id", value: token)] + (failing.map { [URLQueryItem(name: "u", value: $0.absoluteString)] } ?? [])
        return c.url ?? URL(string: "kaban://error")!
    }

    static func parsePage(_ url: URL) -> (token: String, failing: URL?)? {
        guard url.scheme?.lowercased() == "kaban", url.host?.lowercased() == host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let token = items.first { $0.name == "id" }?.value ?? ""
        let failing = items.first { $0.name == "u" }?.value.flatMap(URL.init(string:))
        return (token, failing)
    }

    /// Кнопка «Сменить адрес и повторить» страницы ошибки — второй, с рамкой.
    static func rotateButton(token: String) -> String {
        "<a class=\"btn alt\" href=\"\(esc(proxyLink(action: "rotate", token: token)))\">\(esc(String(localized: "Сменить адрес и повторить")))</a>"
    }

    /// Вид второй кнопки: рамка вместо заливки.
    static let alternateButtonStyle = ".btn.alt{background:transparent;color:var(--acc);box-shadow:inset 0 0 0 1px var(--acc)}"

    /// Заголовки страницы ошибки: без скриптов, не встраивается во фреймы.
    static let securityPolicy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; frame-ancestors 'none'; form-action 'none'"

    /// Какую кнопку прокси показать: ошибка логина или пароля — «Изменить прокси», иначе — «Проверить прокси»
    /// (внутри проверки есть и правка).
    static func proxyAction(for e: NSError) -> String {
        e.domain == NSURLErrorDomain && [NSURLErrorUserAuthenticationRequired, 310].contains(e.code) ? "edit" : "check"
    }

    /// Цвета стартовой страницы: переход «стартовая → ошибка» не мигает белым.
    static let palette = ":root{color-scheme:light dark;--bg:#f5f5f7;--card:#fff;--fg:#1d1d1f;--mut:#86868b;--acc:#0071e3}"
        + "@media(prefers-color-scheme:dark){:root{--bg:#1e1e20;--card:#2c2c2e;--fg:#f5f5f7;--mut:#98989d;--acc:#0a84ff}}"

    /// Страница ошибки. Отдаётся схемой kaban://error, у неё своё происхождение, скриптов нет: кнопки — ссылки,
    /// которые вкладка выполняет, только если нажаты на этой самой странице.
    /// Главная кнопка одна — «Попробовать снова»; прокси — ссылкой под ней; технический текст WebKit (`detail`) —
    /// мелко под «Подробнее» (тег details работает без скриптов).
    /// `rotate` — у прокси есть ссылка смены адреса: вторая кнопка «Сменить адрес и повторить».
    /// `token` — одноразовый номер этой страницы: он же стоит в адресах её кнопок (см. `proxyLink`).
    static func html(title: String, message: String, url: String, viaProxy: Bool, detail: String = "", proxyAction: String = "check",
                     rotate: Bool = false, token: String = "") -> String {
        let proxyLine = viaProxy ? String(localized: "<p class=hint>Профиль работает через прокси. Если прокси не отвечает, страницы не открываются — напрямую браузер не ходит.</p>") : ""
        let proxyTitle = proxyAction == "edit" ? String(localized: "Изменить прокси") : String(localized: "Проверить прокси")
        let proxyButton = viaProxy
            ? "<a class=link href=\"\(esc(proxyLink(action: proxyAction == "edit" ? "edit" : "check", token: token)))\">\(esc(proxyTitle))</a>"
            : ""
        let rotateButton = viaProxy && rotate ? ErrorPage.rotateButton(token: token) : ""
        let tech = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = tech.isEmpty || tech == message ? ""
            : "<details><summary>\(esc(String(localized: "Подробнее")))</summary><p class=tech>\(esc(tech))</p></details>"
        return """
        <!doctype html><html><head><meta charset=utf-8><title>\(esc(title))</title>
        <style>\(palette)
        body{margin:0;background:var(--bg);color:var(--fg);font:14px -apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;min-height:90vh}
        .b{max-width:480px;padding:32px 28px;text-align:center}h1{font-size:22px;font-weight:600;margin:0 0 10px}
        p{color:var(--mut);margin:8px 0;line-height:1.45}.u{word-break:break-all;font-size:12px}.hint{font-size:13px}
        .row{display:flex;flex-direction:column;gap:12px;align-items:center;margin-top:20px}
        .btn{display:inline-flex;align-items:center;height:30px;padding:0 18px;border-radius:999px;background:var(--acc);color:#fff;
        font-weight:500;text-decoration:none}.btn:active{opacity:.85}\(alternateButtonStyle)
        .link{color:var(--acc);text-decoration:none;font-size:13px}.link:hover{text-decoration:underline}
        details{margin-top:22px;font-size:12px;color:var(--mut)}summary{cursor:default;list-style-position:inside}.tech{font-size:12px}</style></head>
        <body><div class=b><h1>\(esc(title))</h1><p>\(esc(message))</p><p class=u>\(esc(url))</p>\(proxyLine)
        <div class=row><a class=btn href="\(esc(retryLink(token: token)))">\(esc(String(localized: "Попробовать снова")))</a>\(rotateButton)\(proxyButton)</div>\(details)</div></body></html>
        """
    }
}
