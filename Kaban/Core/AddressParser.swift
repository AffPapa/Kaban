import Foundation

/// Что пользователь ввёл в адресную строку: адрес или поисковый запрос.
enum AddressInput: Equatable {
    case url(URL)
    case search(String)
    /// Адрес `data:…` (страница, записанная прямо в адресе). Из адресной строки не открывается и поисковику
    /// не отправляется: внутри может быть целый документ или чужая страница-ловушка.
    case dataAddress
    /// Строка прокси с логином или типом SOCKS: в поисковик ушли бы адрес и пароль.
    case proxyLine
}

enum SearchEngine: String, CaseIterable, Codable, Sendable {
    case google, duckduckgo, yandex, bing, kagi

    /// Название, страница поиска и подсказки (у Kagi их нет), имена поля запроса в обеих.
    private var site: (title: String, search: String, suggest: String?, field: String, suggestField: String) {
        switch self {
        case .google: ("Google", "https://www.google.com/search", "https://suggestqueries.google.com/complete/search?client=firefox", "q", "q")
        case .duckduckgo: ("DuckDuckGo", "https://duckduckgo.com/", "https://duckduckgo.com/ac/?type=list", "q", "q")
        case .yandex: (String(localized: "Яндекс"), "https://yandex.ru/search/", "https://suggest.yandex.ru/suggest-ff.cgi", "text", "part")
        case .bing: ("Bing", "https://www.bing.com/search", "https://api.bing.com/osjson.aspx", "q", "q")
        case .kagi: ("Kagi", "https://kagi.com/search", nil, "q", "q")
        }
    }

    var title: String { site.title }
    func searchURL(_ query: String) -> URL { Self.address(site.search, site.field, query)! }
    func suggestURL(_ query: String) -> URL? { site.suggest.flatMap { Self.address($0, site.suggestField, query) } }

    private static func address(_ page: String, _ field: String, _ query: String) -> URL? {
        guard var c = URLComponents(string: page) else { return nil }
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: field, value: query)]
        return c.url
    }
}

enum AddressParser {
    static let localHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]"]

    static func parse(_ raw: String) -> AddressInput? {
        let input = read(raw)
        if case .search(let q)? = input, ProxyParser.isSocksLine(q) || ProxyParser.recognize(q)?.sure == true { return .proxyLine }
        return input
    }

    private static func read(_ raw: String) -> AddressInput? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if isDataAddress(text) { return .dataAddress }

        // Явная схема
        if let url = URL(string: text), let scheme = url.scheme?.lowercased() {
            if ["http", "https", "file", "about", "kaban"].contains(scheme), url.host != nil || scheme != "http" && scheme != "https" {
                return .url(url)
            }
        }
        if text.contains(" ") { return .search(text) }

        // localhost:8080/path, 192.168.0.1, example.com/path
        // Имя сервера кончается на первом «/», «?» или «#»: «shop.example?token=…» — адрес, а не запрос поисковику.
        let hostPart = text.split(maxSplits: 1, omittingEmptySubsequences: false) { "/?#".contains($0) }.first.map(String.init) ?? text
        let hostOnly = hostName(hostPart)
        let looksLikeHost = localHosts.contains(hostOnly)
            || isIPv4(hostOnly)
            || (hostOnly.contains(".") && !hostOnly.hasPrefix(".") && !hostOnly.hasSuffix(".") && hasPlausibleTLD(hostOnly))
        if looksLikeHost {
            let scheme = (localHosts.contains(hostOnly) || isIPv4(hostOnly)) ? "http" : "https"
            if let url = URL(string: "\(scheme)://\(text)") { return .url(url) }
        }
        return .search(text)
    }

    /// Имя сервера без порта: «localhost:8080» → «localhost», «[::1]:8080» → «[::1]».
    private static func hostName(_ hostPart: String) -> String {
        if hostPart.hasPrefix("["), let end = hostPart.firstIndex(of: "]") { return hostPart[...end].lowercased() }
        return hostPart.split(separator: ":").first.map(String.init)?.lowercased() ?? hostPart
    }

    /// Набранное без пробелов несёт параметр после «?» или «#» («кабинет?token=…»): похоже на ссылку со входом,
    /// даже если имя сервера не разобрано. Подсказки поисковика по такому тексту не спрашиваем.
    static func carriesParameters(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let mark = text.firstIndex(where: { "?#".contains($0) }), mark != text.startIndex else { return false }
        return text[mark...].dropFirst().contains("=")
    }

    static func resolve(_ raw: String, engine: SearchEngine) -> URL? {
        switch parse(raw) {
        case .url(let u): return u
        case .search(let q): return engine.searchURL(q)
        case .dataAddress, .proxyLine, nil: return nil
        }
    }

    /// Набрано ли `data:…` как адрес: после «data:» идёт описание содержимого без пробелов («text/html», «;base64»
    /// или пусто) и запятая. «data: science, big data» — обычный поисковый запрос.
    static func isDataAddress(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 6, text.prefix(5).lowercased() == "data:" else { return false }
        let rest = text.dropFirst(5)
        guard let comma = rest.firstIndex(of: ",") else { return false }
        let kind = rest[..<comma]
        return kind.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/;=+-.*_\"'".contains($0)) }
    }

    /// Что сказать человеку, когда набранное не открываем и не ищем; nil — обычный адрес или запрос.
    static func refusal(_ raw: String) -> String? {
        switch parse(raw) {
        case .dataAddress: String(localized: "Адрес «data:» из адресной строки не открывается и в поисковик не отправляется")
        case .proxyLine: String(localized: "Это строка прокси — в поисковик не отправлена. Добавить прокси можно в быстром поиске (⌘K)")
        default: nil
        }
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    private static func hasPlausibleTLD(_ host: String) -> Bool {
        guard let tld = host.split(separator: ".").last else { return false }
        return tld.count >= 2 && tld.allSatisfy { $0.isLetter || $0 == "-" } || tld.hasPrefix("xn--")
    }

    /// Как показывать адрес в строке, когда она не в фокусе (как Safari: только домен).
    static func displayHost(_ url: URL?) -> String {
        guard let url else { return "" }
        if url.isFileURL { return url.lastPathComponent }
        return SiteHost.withoutWWW(url.host ?? url.absoluteString)
    }
}
