import Foundation

/// Куки в переносимом виде (между форматами и профилями).
struct CookieItem: Equatable, Codable, Hashable, Sendable, Identifiable {
    var id: CookieItem { self }
    var name: String
    var value: String
    var domain: String          // ".example.com" — для всех поддоменов, "example.com" — только этот хост
    var path: String = "/"
    var expires: Date?          // nil — сеансовая
    var secure = false
    var httpOnly = false
    var sameSite: String = ""   // "", "lax", "strict", "none"

    var hostOnly: Bool { !domain.hasPrefix(".") }
    var bareDomain: String { domain.hasPrefix(".") ? String(domain.dropFirst()) : domain }

    init(name: String, value: String, domain: String, path: String = "/", expires: Date? = nil,
         secure: Bool = false, httpOnly: Bool = false, sameSite: String = "") {
        self.name = name; self.value = value; self.domain = domain; self.path = path.isEmpty ? "/" : path
        self.expires = expires; self.secure = secure; self.httpOnly = httpOnly; self.sameSite = sameSite.lowercased()
    }

    init(_ c: HTTPCookie) {
        self.init(name: c.name, value: c.value, domain: c.domain, path: c.path, expires: c.expiresDate,
                  secure: c.isSecure, httpOnly: c.isHTTPOnly, sameSite: c.sameSitePolicy?.rawValue ?? "")
    }

    /// Set-Cookie: так WebKit сохраняет HttpOnly и SameSite надёжнее, чем через словарь свойств.
    var setCookieHeader: String {
        var parts = ["\(name)=\(value)", "Path=\(path)"]
        if !hostOnly { parts.append("Domain=\(bareDomain)") }
        if let expires {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            parts.append("Expires=\(f.string(from: expires))")
        }
        if secure { parts.append("Secure") }
        if httpOnly { parts.append("HttpOnly") }
        // SameSite=None без Secure браузеры отбрасывают — такую куку пишем без SameSite (поведение то же).
        switch sameSite { case "lax": parts.append("SameSite=Lax"); case "strict": parts.append("SameSite=Strict"); case "none" where secure: parts.append("SameSite=None"); default: break }
        return parts.joined(separator: "; ")
    }

    var originURL: URL? { URL(string: "\(secure ? "https" : "http")://\(bareDomain)\(path.hasPrefix("/") ? path : "/" + path)") }

    func makeHTTPCookie() -> HTTPCookie? {
        guard let url = originURL else { return nil }
        // Разбор заголовка теряет значения не из латиницы (кириллица, эмодзи) — для них собираем куку из свойств.
        if value.unicodeScalars.allSatisfy({ $0.value < 128 }) {
            return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": setCookieHeader], for: url).first
        }
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path, .version: "0"]
        if let expires { p[.expires] = expires } else { p[.discard] = "TRUE" }
        if secure { p[.secure] = "TRUE" }
        if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        switch sameSite {
        case "lax": p[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
        case "strict": p[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
        default: break
        }
        return HTTPCookie(properties: p)
    }
}

enum CookieFormat: String, CaseIterable, Sendable {
    case json, netscape, header, setCookie
    var title: String {
        switch self { case .json: "JSON"; case .netscape: "Netscape (cookies.txt)"; case .header: String(localized: "Строка Cookie"); case .setCookie: String(localized: "Строки Set-Cookie") }
    }
}

enum CookieCodecError: LocalizedError {
    case unknownFormat, needDomain, empty
    var errorDescription: String? {
        switch self {
        case .unknownFormat: String(localized: "Это не куки")
        case .needDomain: String(localized: "Для строки Cookie укажите сайт")
        case .empty: String(localized: "Куки не найдены")
        }
    }
}

/// Кодек: JSON (Cookie-Editor, EditThisCookie, Puppeteer, свой), Netscape, строка Cookie, Set-Cookie.
/// Любой из видов может прийти закодированным Base64 (так куки часто продают) — распознаётся сам.
enum CookieCodec {
    static func detect(_ text: String) -> CookieFormat? { detectPlain(unwrapBase64(text) ?? text) }

    /// Куки, закодированные Base64: раскодированный текст, если внутри узнаваемые куки; иначе nil.
    /// Обычная строка Cookie сюда не попадает: в ней «=» стоит в середине, а в Base64 — только в конце.
    static func unwrapBase64(_ text: String) -> String? {
        var t = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard t.count >= 16, t.utf8.allSatisfy({ c in
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 43 || c == 47 || c == 45 || c == 95 || c == 61
        }) else { return nil }
        let body = t.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        guard !body.contains("="), t.count - body.count <= 2, t.hasPrefix(body) else { return nil }
        t = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard t.count % 4 != 1 else { return nil }
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        guard let data = Data(base64Encoded: t), let inner = String(data: data, encoding: .utf8) else { return nil }
        let clean = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        // Внутри должен быть читаемый текст, а не случайные байты, и в нём — узнаваемые куки.
        guard clean.unicodeScalars.allSatisfy({ $0.value >= 32 || $0 == "\t" || $0 == "\n" || $0 == "\r" }), detectPlain(clean) != nil else { return nil }
        return clean
    }

    private static func detectPlain(_ text: String) -> CookieFormat? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if t.hasPrefix("[") || t.hasPrefix("{") { return .json }
        let lines = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.contains(where: { $0.hasPrefix("# Netscape") || $0.hasPrefix("#HttpOnly_") || $0.split(separator: "\t", omittingEmptySubsequences: false).count >= 7 }) { return .netscape }
        if lines.allSatisfy({ $0.lowercased().hasPrefix("set-cookie:") }) { return .setCookie }
        if lines.count > 1, lines.allSatisfy({ $0.contains("=") && ($0.lowercased().contains("path=") || $0.lowercased().contains("domain=")) }) { return .setCookie }
        if lines.count == 1, lines[0].contains("=") {
            let l = lines[0].lowercased()
            if l.hasPrefix("cookie:") { return .header }
            if l.contains("path=") || l.contains("expires=") || l.contains("httponly") || l.contains("domain=") || l.contains("max-age=") { return .setCookie }
            // Одиночная строка только с атрибутами защиты — тоже Set-Cookie: иначе «SameSite» стал бы отдельной кукой.
            let attrs = l.split(separator: ";").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            if attrs.contains("secure") || attrs.contains(where: { $0.hasPrefix("samesite=") }) { return .setCookie }
            return .header
        }
        return nil
    }

    /// domain нужен для строки Cookie и Set-Cookie без Domain.
    /// У строки Cookie без сайта сайт узнаётся по именам куки известных сайтов (`CookieSiteGuess`).
    static func decode(_ text: String, format: CookieFormat? = nil, domain: String? = nil) throws -> [CookieItem] {
        let text = unwrapBase64(text) ?? text
        guard let f = format ?? detectPlain(text) else { throw CookieCodecError.unknownFormat }
        let items: [CookieItem]
        switch f {
        case .json: items = try decodeJSON(text)
        case .netscape: items = decodeNetscape(text)
        case .header:
            let given = domain?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let d = given.isEmpty ? CookieSiteGuess.site(names: CookieSiteGuess.headerNames(text)) : given else { throw CookieCodecError.needDomain }
            items = decodeHeader(text, domain: hostOf(d))
        case .setCookie: items = try decodeSetCookie(text, domain: domain.map(hostOf))
        }
        guard !items.isEmpty else { throw CookieCodecError.empty }
        return items
    }

    static func hostOf(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let u = URL(string: t), let h = u.host { return h }
        if let u = URL(string: "https://" + t), let h = u.host { return h }
        return t
    }

    // MARK: JSON

    static func decodeJSON(_ text: String) throws -> [CookieItem] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw CookieCodecError.unknownFormat }
        var arr: [[String: Any]] = []
        if let a = obj as? [[String: Any]] { arr = a }
        else if let o = obj as? [String: Any] {
            if let a = o["cookies"] as? [[String: Any]] ?? o["data"] as? [[String: Any]] { arr = a } else { arr = [o] }   // data — ответ Vision
        }
        return arr.compactMap { o in
            if o["Name raw"] != nil { return decodeRaw(o) }
            guard let name = o["name"] as? String ?? o["Name"] as? String,
                  let rawDomain = o["domain"] as? String ?? o["host"] as? String ?? o["Domain"] as? String, !rawDomain.isEmpty else { return nil }
            let value = (o["value"] as? String) ?? (o["Value"] as? String) ?? ((o["value"] as? NSNumber)?.stringValue ?? "")
            var domain = rawDomain
            if let hostOnly = o["hostOnly"] as? Bool {
                if hostOnly, domain.hasPrefix(".") { domain.removeFirst() }
                if !hostOnly, !domain.hasPrefix(".") { domain = "." + domain }
            }
            var expires: Date?
            let session = (o["session"] as? Bool) ?? false
            if !session {
                for k in ["expirationDate", "expires", "expiry", "Expires"] {
                    if let n = o[k] as? NSNumber, n.doubleValue > 0 {
                        var v = n.doubleValue
                        if v > 1e12 { v /= 1000 }   // миллисекунды
                        expires = expiry(v); break
                    }
                    if let s = o[k] as? String, let d = ISO8601DateFormatter().date(from: s) { expires = d; break }
                }
            }
            let same = ((o["sameSite"] as? String) ?? "").lowercased()
            let sameSite: String = switch same {
            case "lax": "lax"; case "strict": "strict"; case "none", "no_restriction": "none"; default: ""
            }
            return CookieItem(name: name, value: value, domain: domain, path: (o["path"] as? String) ?? "/", expires: expires,
                              secure: (o["secure"] as? Bool) ?? false, httpOnly: (o["httpOnly"] as? Bool) ?? (o["httponly"] as? Bool) ?? false,
                              sameSite: sameSite)
        }
    }

    /// Вид «… raw» из Firefox (его же принимает и даёт в образце Octo Browser): все значения — строки, сайт — адресом.
    private static func decodeRaw(_ o: [String: Any]) -> CookieItem? {
        func s(_ k: String) -> String { o[k] as? String ?? (o[k] as? NSNumber)?.stringValue ?? "" }
        func yes(_ k: String) -> Bool { s(k).lowercased() == "true" || s(k) == "1" }
        var host = s("Host raw")
        if let r = host.range(of: "://") { host = String(host[r.upperBound...]) }
        host = String(host.prefix { $0 != "/" && $0 != ":" })
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !s("Name raw").isEmpty, !bare.isEmpty else { return nil }
        let hostOnly = o["This domain only raw"] == nil ? !host.hasPrefix(".") : yes("This domain only raw")
        let exp = Double(s("Expires raw")) ?? 0
        let same = s("SameSite raw").lowercased()
        return CookieItem(name: s("Name raw"), value: s("Content raw"), domain: hostOnly ? bare : "." + bare, path: s("Path raw"),
                          expires: expiry(exp), secure: yes("Send for raw"), httpOnly: yes("HTTP only raw"),
                          sameSite: same == "no_restriction" ? "none" : ["lax", "strict", "none"].contains(same) ? same : "")
    }

    /// Срок из чужого файла: только конечное число секунд, не дальше 9999 года. Бесконечность и `1e20` из файла иначе
    /// роняли выгрузку (`Int(...)` и `JSONSerialization` на таком числе падают). Ноль и меньше — куки сеанса.
    static let lastExpiry: Double = 253_402_300_799
    static func expiry(_ seconds: Double) -> Date? {
        guard !seconds.isNaN, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: min(seconds, lastExpiry))
    }

    static func encodeJSON(_ items: [CookieItem]) -> String {
        let arr: [[String: Any]] = items.map { c in
            var o: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
                                    "secure": c.secure, "httpOnly": c.httpOnly, "hostOnly": c.hostOnly,
                                    "session": c.expires == nil,
                                    "sameSite": c.sameSite.isEmpty ? "unspecified" : (c.sameSite == "none" ? "no_restriction" : c.sameSite)]
            if let e = c.expires.flatMap({ expiry($0.timeIntervalSince1970) }) { o["expirationDate"] = e.timeIntervalSince1970.rounded() }
            return o
        }
        let data = (try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys])) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    // MARK: Netscape

    static func decodeNetscape(_ text: String) -> [CookieItem] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "\r "))
            var httpOnly = false
            if line.hasPrefix("#HttpOnly_") { httpOnly = true; line.removeFirst("#HttpOnly_".count) }
            if line.hasPrefix("#") || line.isEmpty { return nil }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 7 else { return nil }
            var domain = f[0]
            let includeSub = f[1].uppercased() == "TRUE"
            if includeSub, !domain.hasPrefix(".") { domain = "." + domain }
            if !includeSub, domain.hasPrefix(".") { domain.removeFirst() }
            let exp = Double(f[4]) ?? 0
            return CookieItem(name: f[5], value: f[6...].joined(separator: "\t"), domain: domain, path: f[2],
                              expires: expiry(exp),
                              secure: f[3].uppercased() == "TRUE", httpOnly: httpOnly)
        }
    }

    static func encodeNetscape(_ items: [CookieItem]) -> String {
        var out = ["# Netscape HTTP Cookie File", String(localized: "# Экспорт Kaban"), ""]
        for c in items {
            let prefix = c.httpOnly ? "#HttpOnly_" : ""
            let exp = c.expires.flatMap { expiry($0.timeIntervalSince1970) }.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
            out.append([prefix + c.domain, c.hostOnly ? "FALSE" : "TRUE", c.path, c.secure ? "TRUE" : "FALSE", exp, c.name, c.value].joined(separator: "\t"))
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: Cookie / Set-Cookie

    /// Срок, который получает кука без срока, чтобы пережить закрытие Kaban (у строки Cookie сроков нет вовсе).
    /// Это срок для записи, а не сведение о куке: в итогах он не показывается (`CookieSummary.expiryUnknown`).
    static let assumedLifetime: TimeInterval = 365 * 86400

    /// В строке Cookie нет ни сроков, ни пометок. Срок ставится на год (иначе куки не переживут закрытие Kaban).
    /// Пометка Secure — всем: куки не уйдут по незащищённому адресу (исключение — сайт по числовому адресу или
    /// из одного слова, там защищённого адреса обычно нет). HttpOnly — только известным кукам входа, которым
    /// её ставит сам сайт: скрипты страницы такую куку не прочтут.
    static func decodeHeader(_ text: String, domain: String) -> [CookieItem] {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("cookie:") { t = String(t.dropFirst(7)) }
        let host = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let secure = !isPlainHost(host)
        return t.split(separator: ";").compactMap { pair in
            let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, !kv[0].isEmpty else { return nil }
            return CookieItem(name: kv[0], value: kv[1], domain: "." + host, expires: Date().addingTimeInterval(assumedLifetime),
                              secure: secure, httpOnly: secure && CookieSiteGuess.isHttpOnly(name: kv[0], domain: host))
        }
    }

    /// Числовой адрес (192.0.2.1, [::1]) или имя из одного слова (localhost): у таких сайтов защищённого адреса обычно нет.
    static func isPlainHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if !h.contains(".") || h.contains(":") { return true }
        return h.split(separator: ".").allSatisfy { Int($0) != nil }
    }

    /// Куки без срока (сеансовые) получают срок на год. Нужно там, где профиль не открыт и его хранилище сразу
    /// отпускается (список аккаунтов): сеансовая кука живёт только в памяти хранилища и до первого открытия
    /// профиля не дожила бы.
    static func keepingSessionCookies(_ items: [CookieItem], now: Date = Date()) -> [CookieItem] {
        items.map { c in
            guard c.expires == nil else { return c }
            var c = c
            c.expires = now.addingTimeInterval(assumedLifetime)
            return c
        }
    }

    /// Сроков в тексте нет вовсе: это строка Cookie (в том числе в Base64).
    static func expiryUnknown(_ text: String, format: CookieFormat? = nil) -> Bool { (format ?? detect(text)) == .header }

    static func encodeHeader(_ items: [CookieItem]) -> String { items.map { "\($0.name)=\($0.value)" }.joined(separator: "; ") }

    static func decodeSetCookie(_ text: String, domain: String?) throws -> [CookieItem] {
        var out: [CookieItem] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("set-cookie:") { line = String(line.dropFirst(11)).trimmingCharacters(in: .whitespaces) }
            guard !line.isEmpty else { continue }
            let attrs = line.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = attrs.first, let eq = first.firstIndex(of: "=") else { continue }
            var c = CookieItem(name: String(first[..<eq]), value: String(first[first.index(after: eq)...]), domain: domain ?? "")
            var hasDomain = false
            // Max-Age главнее Expires в любом порядке (RFC 6265, 01-Н49): «Max-Age=0; Expires=<будущее>» — кука истекла.
            var maxAge: Double?
            for a in attrs.dropFirst() {
                let kv = a.split(separator: "=", maxSplits: 1).map(String.init)
                guard let name = kv.first else { continue }   // пустой атрибут «; ;»
                switch name.lowercased() {
                case "domain" where kv.count == 2: c.domain = "." + kv[1].trimmingCharacters(in: CharacterSet(charactersIn: ".")); hasDomain = true
                case "path" where kv.count == 2: c.path = kv[1]
                case "expires" where kv.count == 2:
                    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
                    for fmt in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd-MMM-yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz"] {
                        f.dateFormat = fmt
                        if let d = f.date(from: kv[1]) { c.expires = d; break }
                    }
                case "max-age" where kv.count == 2: if let s = Double(kv[1].trimmingCharacters(in: .whitespaces)), s.isFinite { maxAge = s }
                case "secure": c.secure = true
                case "httponly": c.httpOnly = true
                case "samesite" where kv.count == 2: c.sameSite = kv[1].lowercased()
                default: break
                }
            }
            if let maxAge { c.expires = expiry(Date().timeIntervalSince1970 + maxAge) ?? Date(timeIntervalSince1970: 0) }   // «inf» и 1e300 — не дальше 9999 года
            if !hasDomain {
                guard let d = domain, !d.isEmpty else { throw CookieCodecError.needDomain }
                c.domain = d
            }
            out.append(c)
        }
        return out
    }

    static func encodeSetCookie(_ items: [CookieItem]) -> String { items.map { "Set-Cookie: " + $0.setCookieHeader }.joined(separator: "\n") }

    static func encode(_ items: [CookieItem], as f: CookieFormat) -> String {
        switch f {
        case .json: encodeJSON(items)
        case .netscape: encodeNetscape(items)
        case .header: encodeHeader(items)
        case .setCookie: encodeSetCookie(items)
        }
    }
}
