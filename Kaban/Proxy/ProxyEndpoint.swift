// Адрес прокси и разбор строки в любом формате (host:port:login:pass, URL и другие).
import Foundation
import Network

enum ProxyProtocol: String, CaseIterable, Codable, Sendable {
    case http, https, socks5
    var title: String { switch self { case .http: "HTTP"; case .https: "HTTPS"; case .socks5: "SOCKS5" } }
}

/// Готовый к применению прокси (с паролем). Пароль хранится в Keychain, сюда попадает в момент применения.
struct ProxyEndpoint: Equatable, Sendable {
    var proto: ProxyProtocol
    var host: String
    var port: Int
    var username: String = ""
    var password: String = ""
    var excludedDomains: [String] = []
    /// Из какой записи раздела «Прокси» (для ссылок «Проверить/Изменить прокси» со страницы ошибки).
    var proxyID: UUID?
    /// Пароль у прокси сохранён, но Связка ключей его не отдала (например, после пересборки без подписи).
    var passwordMissing = false

    /// Сменились исключения (`DirectSites`) — хранилищу нужна новая настройка, поэтому они входят в ключ.
    var cacheKey: String {
        "\(proto.rawValue)://\(username)@\(host):\(port)#\(password.hashValue)" + (excludedDomains.isEmpty ? "" : "!" + excludedDomains.joined(separator: ","))
    }
    var display: String { "\(proto.title) \(host):\(port)" }

    func makeConfiguration() -> ProxyConfiguration {
        let ep = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 8080)
        var cfg: ProxyConfiguration
        switch proto {
        case .http: cfg = ProxyConfiguration(httpCONNECTProxy: ep)
        case .https: cfg = ProxyConfiguration(httpCONNECTProxy: ep, tlsOptions: NWProtocolTLS.Options())
        case .socks5: cfg = ProxyConfiguration(socksv5Proxy: ep)
        }
        if !username.isEmpty { cfg.applyCredential(username: username, password: password) }
        cfg.allowFailover = false          // прокси упал → без интернета, а не напрямую
        cfg.excludedDomains = excludedDomains
        return cfg
    }
}

/// Разбор строк прокси во всех распространённых форматах (план 5.3).
enum ProxyParser {
    struct Parsed: Equatable, Sendable {
        var proto: ProxyProtocol
        var host: String
        var port: Int
        var username: String
        var password: String
        var changeIPURL: String = ""
        /// Тип в строке не написан — взят по умолчанию. Такой строке подходит сохранённый прокси любого типа (`ProxyMatcher`).
        var typeGuessed = false
        /// Тип не написан и не выбран человеком: его определит проверка (`ProxyAutoType`).
        var autoType = false
        var endpoint: ProxyEndpoint { ProxyEndpoint(proto: proto, host: host, port: port, username: username, password: password) }
    }

    /// Поддержано (в одном списке — любые вперемешку):
    /// scheme://user:pass@host:port, scheme://host:port, host:port, host:port:user:pass,
    /// user:pass@host:port, user:pass:host:port, host:port@user:pass, [scheme] host port user pass;
    /// поля через пробел, табуляцию, `;`, `|` или запятую; адрес IPv6 в скобках; имя вместо адреса;
    /// в конце строки через `|`, `;` или `[` — ссылка смены адреса.
    /// `defaultProtocol` — тип для строки, где он не назван; nil — «определить самому»: в запись идёт HTTP с пометкой
    /// `autoType`, а настоящий тип находит проверка (`ProxyAutoType`).
    /// `loose` — понимать и разделители `;`, `|`, запятую: в списке — да, в адресной строке — нет (там это поиск).
    static func parse(_ raw: String, defaultProtocol: ProxyProtocol? = nil, loose: Bool = true) -> Parsed? {
        var line = clean(raw)
        guard !line.isEmpty, !isComment(line) else { return nil }
        if var p = parseClean(line, defaultProtocol ?? .http, loose) {
            p.autoType = p.typeGuessed && defaultProtocol == nil
            return p
        }
        // «1. адрес:порт…», «12) адрес:порт…» — номер строки из чужой таблицы.
        guard loose, let r = line.range(of: #"^\d{1,5}[.)]\s+"#, options: .regularExpression) else { return nil }
        line.removeSubrange(r)
        guard var p = parseClean(line, defaultProtocol ?? .http, loose) else { return nil }
        p.autoType = p.typeGuessed && defaultProtocol == nil
        return p
    }

    /// Строка без невидимых знаков и без кавычек вокруг.
    private static func clean(_ raw: String) -> String {
        var s = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !["\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}"].contains($0) }))
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 2, let q = s.first, "\"'`".contains(q), s.last == q { s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        return s
    }

    /// Строка-комментарий: «# …», «// …», «-- …».
    static func isComment(_ line: String) -> Bool { line.hasPrefix("#") || line.hasPrefix("//") || line.hasPrefix("--") }

    /// Заголовок таблицы («host,port,login,password», «адрес;порт;логин;пароль»): цифр нет, а слова — названия столбцов.
    static func isHeader(_ line: String) -> Bool {
        guard !line.contains(where: \.isNumber) else { return false }
        let words = line.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let known: Set<String> = ["host", "ip", "address", "server", "port", "user", "username", "login", "pass", "password", "type", "protocol", "proxy",
                                  "адрес", "сервер", "хост", "порт", "логин", "пароль", "тип", "прокси", "пользователь"]
        return words.count >= 2 && words.allSatisfy(known.contains)
    }

    private static func parseClean(_ cleaned: String, _ defaultProtocol: ProxyProtocol, _ loose: Bool) -> Parsed? {
        var line = cleaned
        var changeURL = ""
        for sep in ["|", ";", "["] {
            if let r = line.range(of: sep), line[r.upperBound...].contains("http") {
                changeURL = String(line[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ]"))
                line = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        var proto = defaultProtocol, guessed = true
        if let r = line.range(of: "://") {
            guessed = false
            let s = line[..<r.lowerBound].lowercased()
            switch s {
            case "http": proto = .http
            case "https": proto = .https
            case "socks5", "socks5h", "socks": proto = .socks5
            default: return nil
            }
            line = String(line[r.upperBound...])
        }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // Поля через пробел, табуляцию, а в списке — и через «;», «|», запятую: [тип] и дальше те же виды, что через двоеточие
        // («адрес порт логин пароль», «логин пароль адрес порт», «адрес:порт логин:пароль»).
        // «;», «|» и запятая делят поля, только когда двоеточий в строке нет: иначе это знаки пароля.
        let marks = loose && !line.contains(":")
        let isGap: (Character) -> Bool = { $0 == " " || $0 == "\t" || (marks && ($0 == ";" || $0 == "|" || $0 == ",")) }
        // Вид с «@» (логин:пароль@адрес:порт) пробелами не делится: пробел внутри него — знак пароля или ошибка,
        // а склейка через «:» молча меняла бы пароль («pa ss» → «pa:ss»). Допускается только заметка «… # текст» в хвосте.
        if line.contains("@"), line.contains(where: { $0 == " " || $0 == "\t" }) {
            if let r = line.range(of: " #") ?? line.range(of: "\t#") { line = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
            // «socks5 логин:пароль@адрес:порт» — тип первым словом.
            if let i = line.firstIndex(where: { $0 == " " || $0 == "\t" }), let p = protoWord(String(line[..<i])) {
                proto = p; guessed = false
                line = String(line[i...]).trimmingCharacters(in: .whitespaces)
            }
            if line.contains(where: { $0 == " " || $0 == "\t" }) { return nil }
        }
        if line.contains(where: isGap) {
            var parts = line.split(whereSeparator: isGap).map(String.init)
            if let first = parts.first, let p = protoWord(first) { proto = p; guessed = false; parts.removeFirst() }
            if let note = parts.firstIndex(where: { $0.hasPrefix("#") }) { parts.removeSubrange(note...) }   // «… # заметка»
            guard parts.count >= 2 || (parts.count == 1 && !guessed) else { return nil }
            line = parts.joined(separator: ":")
        } else if let i = line.firstIndex(of: ":"), let p = protoWord(String(line[..<i])), line[i...].count > 1 {
            // «socks5:адрес:порт:логин:пароль» — тип первым полем.
            proto = p; guessed = false
            line = String(line[line.index(after: i)...])
        }
        return fields(line).flatMap { finish(proto, $0.host, $0.port, $0.user, $0.pass, changeURL, guessed) }
    }

    /// Похоже на адрес сервера, а не на логин: IP-адрес или имя с точкой.
    private static func addressLike(_ s: String?) -> Bool { isIPv4(s) || (s?.contains(".") == true && validHost(s ?? "")) }

    /// Адрес, порт, логин и пароль из строки без типа и без ссылки смены адреса.
    private static func fields(_ line: String) -> (host: String, port: Int, user: String, pass: String)? {
        // user:pass@host:port  или  host:port@user:pass
        if let at = line.lastIndex(of: "@") {
            let left = String(line[..<at]), right = String(line[line.index(after: at)...])
            // «адрес:порт:логин@почта:пароль»: логин — почта. Первое поле — адрес, второе — порт: дальше логин и пароль.
            // Иначе «почта» читалась как адрес прокси, а числовой пароль — как порт, и сохранялся неверный прокси.
            // Имя (не IP) первым полем уступает прежнему виду, только когда после «@» стоит IP: «логин.имя:1234:x@IP:порт».
            let head = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            if head.count == 4, !head[0].contains("@"), !head[2].isEmpty, let (h, p) = hostPort(head[0] + ":" + head[1]), addressLike(h),
               isIPv4(h) || !isIPv4(hostPort(right)?.0) {
                return (h, p, head[2], head[3])
            }
            // «адрес:порт@логин:пароль» с числовым паролем читается и наоборот («логин» как адрес, пароль как порт).
            // Слева настоящий адрес, справа нет — адрес слева.
            if let (h, p) = hostPort(right), !(addressLike(hostPort(left)?.0) && !addressLike(h)) {
                let (u, pw) = userPass(left)
                return (h, p, u, pw)
            }
            if let (h, p) = hostPort(left) {
                let (u, pw) = userPass(right)
                return (h, p, u, pw)
            }
            // «адрес:порт@логин:па@роль»: знак «@» есть и в пароле — адрес до первого «@».
            if let first = line.firstIndex(of: "@"), first != at, let (h, p) = hostPort(String(line[..<first])) {
                let (u, pw) = userPass(String(line[line.index(after: first)...]))
                return (h, p, u, pw)
            }
            return nil
        }

        // «[2001:db8::1]:8080» и «[2001:db8::1]:8080:логин:пароль»: адрес IPv6 в скобках — одно целое, а не куски между двоеточиями.
        if line.hasPrefix("["), let close = line.range(of: "]:") {
            let host = String(line[..<close.lowerBound]) + "]"
            let rest = line[close.upperBound...].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let p = rest.first.flatMap({ Int($0) }), validHost(host), rest.count != 2 else { return nil }
            return (host, p, rest.count > 1 ? rest[1] : "", rest.count > 2 ? rest[2...].joined(separator: ":") : "")
        }
        // «логин:пароль:[2001:db8::1]:8080»
        if let open = line.range(of: ":["), line.hasSuffix("]") == false, let (h, p) = hostPort(String(line[line.index(after: open.lowerBound)...])) {
            let (u, pw) = userPass(String(line[..<open.lowerBound]))
            return (h, p, u, pw)
        }

        let c = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch c.count {
        case 2:
            guard let p = Int(c[1]), validHost(c[0]) else { return nil }
            return (c[0], p, "", "")
        case 4:
            // «логин:пароль:адрес:порт» с числовым паролем: «логин» сошёл бы за адрес, а пароль — за порт. Третье поле —
            // настоящий адрес, первое нет — адрес там.
            let swapped = addressLike(c[2]) && !addressLike(c[0]) && Int(c[3]) != nil
            if !swapped, let p = Int(c[1]), validHost(c[0]) { return (c[0], p, c[2], c[3]) }   // host:port:user:pass
            if let p = Int(c[3]), validHost(c[2]) { return (c[2], p, c[0], c[1]) }   // user:pass:host:port
            return nil
        default:
            guard c.count > 4 else { return nil }
            // «логин:па:роль:адрес:порт»: в конце настоящий адрес и порт, в начале — нет.
            let n = c.count
            if addressLike(c[n - 2]), !addressLike(c[0]), let p = Int(c[n - 1]) { return (c[n - 2], p, c[0], c[1..<(n - 2)].joined(separator: ":")) }
            if let p = Int(c[1]), validHost(c[0]) { return (c[0], p, c[2], c[3...].joined(separator: ":")) }   // пароль с двоеточиями
            return nil
        }
    }

    /// Неразобранная строка для показа человеку: адреса, порты и слова типа остаются, всё прочее (там может быть
    /// логин и пароль) — точками.
    static func masked(_ line: String) -> String {
        var out = "", word = ""
        func flush() {
            guard !word.isEmpty else { return }
            let w = word.hasPrefix("//") ? String(word.dropFirst(2)) : word
            let open = w.isEmpty || Int(w) != nil || addressLike(w) || protoWord(w) != nil || w.hasPrefix("[")
            out += open ? word : "•••"
            word = ""
        }
        for ch in clean(line).prefix(120) {
            if ":@;|, \t".contains(ch) { flush(); out.append(ch) } else { word.append(ch) }
        }
        flush()
        return out
    }

    /// Набранная строка — прокси? `sure` — точно он, а не адрес сайта: есть логин или тип SOCKS. «1.2.3.4:8000» может быть и сайтом.
    static func recognize(_ query: String, defaultProtocol: ProxyProtocol? = nil) -> (proxy: Parsed, sure: Bool)? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let p = parse(q, defaultProtocol: defaultProtocol, loose: false) else { return nil }
        // Явный SOCKS или «логин:пароль@сервер:порт» — прокси и без точки в имени: «localhost», IPv6. Иначе пароль ушёл бы поисковику.
        if !q.contains(where: \.isWhitespace), isSocksLine(q) || q.contains("@") && !p.username.isEmpty && !p.password.isEmpty { return (p, true) }
        let isIP = AddressParser.isIPv4(p.host)
        // Слова через пробел («iphone 15 pro max») разбираются как «адрес порт логин пароль» — это поиск, а не прокси.
        guard p.host.contains("."), isIP || !q.contains(where: \.isWhitespace) else { return nil }
        if !p.username.isEmpty || q.lowercased().hasPrefix("socks") { return (p, true) }
        return isIP && q == "\(p.host):\(p.port)" ? (p, false) : nil
    }

    /// Строка начинается со схемы SOCKS. Адресом сайта она не бывает, даже если дальше опечатка (нет порта).
    static func isSocksLine(_ s: String) -> Bool {
        let l = s.lowercased()
        return ["socks5://", "socks5h://", "socks://", "socks4://"].contains { l.hasPrefix($0) }
    }

    /// Вставка списком: каждая строка — прокси; неразобранные строки возвращаются отдельно (показывать — через `masked`).
    /// Пустые строки, комментарии и заголовок таблицы пропускаются молча.
    static func parseList(_ text: String, defaultProtocol: ProxyProtocol? = nil) -> (ok: [Parsed], bad: [String]) {
        var ok: [Parsed] = [], bad: [String] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let t = clean(line)
            if t.isEmpty || isComment(t) || isHeader(t) { continue }
            if let p = parse(t, defaultProtocol: defaultProtocol) { ok.append(p) } else { bad.append(t) }
        }
        return (ok, bad)
    }

    private static func protoWord(_ s: String) -> ProxyProtocol? {
        switch s.lowercased() { case "http": .http; case "https": .https; case "socks5", "socks", "socks5h": .socks5; default: nil }
    }

    private static func hostPort(_ s: String) -> (String, Int)? {
        guard let i = s.lastIndex(of: ":") else { return nil }
        let h = String(s[..<i]), p = String(s[s.index(after: i)...])
        guard let port = Int(p), validHost(h) else { return nil }
        return (h, port)
    }

    /// Четыре числа через точку, каждое до 255.
    private static func isIPv4(_ s: String?) -> Bool {
        guard let parts = s?.split(separator: ".", omittingEmptySubsequences: false), parts.count == 4 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && UInt8($0) != nil }
    }

    private static func userPass(_ s: String) -> (String, String) {
        guard let i = s.firstIndex(of: ":") else { return (s, "") }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    /// Адрес для строки «адрес:порт»: IPv6 хранится без скобок, а в строке без них порт не отделить.
    static func withBrackets(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") && isBareHost(host) ? "[\(host)]" : host
    }

    static func validHost(_ h: String) -> Bool {
        guard !h.isEmpty, h.count < 254 else { return false }
        if h.hasPrefix("[") && h.hasSuffix("]") { return true }
        return h.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" } && h.contains(where: { $0.isLetter || $0 == "." })
    }

    /// В поле «Адрес» — только имя или IP, без порта, логина и пароля. Адрес IPv6 хранится без скобок, поэтому
    /// двоеточия сами по себе не беда: сверяем, что это действительно адрес.
    static func isBareHost(_ raw: String) -> Bool {
        var h = raw
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) } else if validHost(h) { return true }
        var a = in6_addr()
        return inet_pton(AF_INET6, h, &a) == 1
    }

    /// В поле «Адрес» вписана целая строка подключения («адрес:порт:логин:пароль», «логин:пароль@адрес»…) — что в ней.
    /// nil — там обычный адрес или то, что строкой прокси не является.
    static func pastedLine(host raw: String, port: Int, proto: ProxyProtocol) -> Parsed? {
        let h = raw.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, !isBareHost(h) else { return nil }
        guard let p = parse(h, defaultProtocol: proto) ?? parse("\(h):\(port)", defaultProtocol: proto), isBareHost(p.host) else { return nil }
        return p
    }

    private static func finish(_ proto: ProxyProtocol, _ host: String, _ port: Int, _ user: String, _ pass: String, _ change: String, _ guessed: Bool) -> Parsed? {
        guard (1...65535).contains(port) else { return nil }
        let h = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
        return Parsed(proto: proto, host: h, port: port, username: user, password: pass, changeIPURL: change, typeGuessed: guessed)
    }
}
