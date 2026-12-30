// Сводка куки: по каким сайтам, сколько, примеры и предпросмотр файла перед импортом.
import Foundation

/// Сайт, которому принадлежит кука: «facebook.com» у «.www.facebook.com», «bbc.co.uk» у «news.bbc.co.uk».
enum CookieSites {
    /// Двойные окончания адресов, у которых сайт — три последние части имени. Список короткий и не полный:
    /// для незнакомого окончания сайт назовётся короче (например «com.xx»), на запись куки это не влияет.
    private static let twoLevel: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.jp", "ne.jp", "or.jp", "com.br", "com.mx", "com.ar",
        "com.co", "com.tr", "com.ua", "co.ua", "in.ua", "kiev.ua", "com.ru", "org.ru", "net.ru", "msk.ru", "spb.ru", "co.in", "net.in",
        "org.in", "co.kr", "or.kr", "co.za", "co.nz", "com.cn", "net.cn", "org.cn", "com.hk", "com.tw", "com.sg", "com.my", "co.id",
        "co.th", "com.vn", "com.ph", "com.pl", "com.pt", "com.es", "com.gr", "co.il", "com.eg", "com.sa", "com.ng", "com.pk", "com.bd",
        "com.kz", "co.at", "or.at",
    ]

    static func site(of domain: String) -> String {
        let d = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let parts = d.split(separator: ".").map(String.init)
        // Адрес числами (192.0.2.1) или одно слово (localhost) — как есть.
        guard parts.count > 2, !parts.allSatisfy({ Int($0) != nil }) else { return d }
        let tail2 = parts.suffix(2).joined(separator: ".")
        return twoLevel.contains(tail2) ? parts.suffix(3).joined(separator: ".") : tail2
    }
}

/// Известные сайты: по каким куки видно, что в аккаунт вошли. Нужны для двух вещей: узнать сайт у строки Cookie
/// (в ней нет адреса) и сказать, до какого числа жив именно вход, а не случайная долгая кука.
enum CookieSiteGuess {
    struct Known: Sendable {
        let site: String
        /// Куки входа: без любой из них сайт попросит войти заново.
        let login: [String]
        /// Другие куки этого сайта с редкими именами. Нужны, когда кука входа одна: одного имени мало, чтобы
        /// узнать сайт у строки Cookie (`auth-token` и `user_session` встречаются и на чужих сайтах).
        var companions: [String] = []
        /// Куки входа, которые сам сайт ставит с пометкой HttpOnly (скриптам страницы не видны). У строки Cookie
        /// пометок нет — этим кукам она возвращается при разборе.
        var httpOnly: [String] = []
    }

    /// Порядок важен: сайт с более точным набором куки — раньше.
    static let known: [Known] = [
        Known(site: "facebook.com", login: ["c_user", "xs"], httpOnly: ["xs"]),
        Known(site: "instagram.com", login: ["sessionid", "ds_user_id"], httpOnly: ["sessionid"]),
        Known(site: "x.com", login: ["auth_token", "ct0"], httpOnly: ["auth_token"]),
        Known(site: "twitter.com", login: ["auth_token", "ct0"], httpOnly: ["auth_token"]),
        Known(site: "linkedin.com", login: ["li_at"], companions: ["JSESSIONID", "bcookie", "lidc", "liap"], httpOnly: ["li_at"]),
        Known(site: "tiktok.com", login: ["sid_tt"], companions: ["sessionid", "uid_tt", "sid_guard"], httpOnly: ["sid_tt", "sessionid"]),
        Known(site: "vk.com", login: ["remixsid"], companions: ["remixlang", "remixstid", "remixnsid"], httpOnly: ["remixsid"]),
        Known(site: "yandex.ru", login: ["Session_id"], companions: ["sessionid2", "yandexuid"], httpOnly: ["Session_id"]),
        Known(site: "google.com", login: ["SID", "HSID", "SSID"], httpOnly: ["HSID", "SSID"]),
        Known(site: "reddit.com", login: ["reddit_session"], companions: ["token_v2", "loid"], httpOnly: ["reddit_session"]),
        Known(site: "github.com", login: ["user_session"], companions: ["__Host-user_session_same_site", "dotcom_user"],
              httpOnly: ["user_session"]),
        Known(site: "twitch.tv", login: ["auth-token"], companions: ["twilight-user", "unique_id_durable", "server_session_id"]),
        Known(site: "pinterest.com", login: ["_pinterest_sess"], companions: ["_auth", "_b"], httpOnly: ["_pinterest_sess"]),
        Known(site: "ok.ru", login: ["AUTHCODE"], companions: ["bci", "JSESSIONID"]),
        Known(site: "steamcommunity.com", login: ["steamLoginSecure"], companions: ["sessionid", "steamCountry"], httpOnly: ["steamLoginSecure"]),
        Known(site: "amazon.com", login: ["at-main"], companions: ["sess-at-main", "x-main", "session-id"], httpOnly: ["at-main"]),
    ]

    static func known(site: String) -> Known? { known.first { $0.site == site } }

    /// Сайт строки Cookie по именам куки. Нужны не меньше двух точных имён: все куки входа сайта, а если кука входа
    /// у него одна — ещё хотя бы одна его кука с редким именем. По одному имени сайт не угадывается: иначе строка
    /// Cookie чужого сайта с кукой `auth-token` целиком ушла бы на twitch.tv.
    static func site(names: [String]) -> String? {
        let have = Set(names)
        return known.first { k in
            k.login.allSatisfy(have.contains) && (k.login.count >= 2 || k.companions.contains(where: have.contains))
        }?.site
    }

    /// Сайт, который Kaban сам узнал у вставленной строки Cookie (в том числе в Base64); nil — это не строка Cookie
    /// или сайт по именам не узнаётся. Его вписывают в поле «Сайт» с пометкой «проверьте».
    static func headerSite(_ text: String, format: CookieFormat? = nil) -> String? {
        let plain = CookieCodec.unwrapBase64(text) ?? text
        guard (format ?? CookieCodec.detect(text)) == .header else { return nil }
        return site(names: headerNames(plain))
    }

    static var guessedNote: String { String(localized: "Сайт определён по именам куки — проверьте, что это он.") }

    /// Ставить ли куке из строки Cookie пометку HttpOnly: только известным кукам входа известного сайта.
    static func isHttpOnly(name: String, domain: String) -> Bool {
        known(site: CookieSites.site(of: domain))?.httpOnly.contains(name) ?? false
    }

    /// Имена куки строки Cookie («a=1; b=2» → a, b).
    static func headerNames(_ text: String) -> [String] {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("cookie:") { t = String(t.dropFirst(7)) }
        return t.split(separator: ";").compactMap { pair in
            let name = pair.split(separator: "=", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return name.isEmpty ? nil : name
        }
    }
}

/// Что лежит в наборе куки, одной строкой: «34 куки · facebook.com, instagram.com · живут до 12.03.2027 · просрочено 3».
/// Считается по самим куки, без сети и без хранилища профиля — поэтому итог виден ещё до записи и до запуска профиля.
/// Значений куки в итоге нет: только число, сайты и сроки.
struct CookieSummary: Equatable, Sendable {
    /// Вход на известном сайте: по его куки входа (`CookieSiteGuess`).
    enum Login: Equatable, Sendable {
        /// Сайт не из известных — про вход сказать нечего.
        case unknown
        /// Куки входа на месте. `until` — до какого числа (nil — у них нет срока).
        case alive(site: String, until: Date?)
        /// Куки входа есть, но срок вышел.
        case expired(site: String, at: Date)
        /// Куки сайта есть, а куки входа среди них нет: в аккаунт не вошли.
        case missing(site: String)
    }

    /// Всего куки в наборе.
    var total = 0
    /// Годных: срок не вышел (или срока нет).
    var usable = 0
    /// Срок вышел — WebKit такие не примет.
    var expired = 0
    /// Сайты по убыванию числа куки (сначала с годными).
    var sites: [String] = []
    /// До какого числа живут: у известного сайта — куки входа, иначе — самая долгая годная кука. nil — сроков нет.
    var until: Date?
    /// Когда истекла последняя (для набора, где просрочено всё).
    var lastExpired: Date?
    var login: Login = .unknown
    /// Сроков в источнике не было вовсе (строка Cookie). Срок, который разбор ставит таким куки для записи,
    /// здесь не учитывается и человеку не показывается: жив ли вход, по такой строке сказать нельзя.
    var expiryUnknown = false

    init() {}

    init(_ source: [CookieItem], now: Date = Date(), expiryUnknown: Bool = false) {
        self.expiryUnknown = expiryUnknown
        let items = expiryUnknown ? source.map { var c = $0; c.expires = nil; return c } : source
        total = items.count
        var live: [String: Int] = [:], dead: [String: Int] = [:]
        var longest: Date?
        for c in items {
            let site = CookieSites.site(of: c.domain)
            if let e = c.expires, e <= now {
                expired += 1
                dead[site, default: 0] += 1
                lastExpired = max(lastExpired ?? e, e)
            } else {
                usable += 1
                live[site, default: 0] += 1
                if let e = c.expires { longest = max(longest ?? e, e) }
            }
        }
        let order = { (a: (key: String, value: Int), b: (key: String, value: Int)) in (b.value, a.key) < (a.value, b.key) }
        sites = live.sorted(by: order).map(\.key) + dead.filter { live[$0.key] == nil }.sorted(by: order).map(\.key)
        login = Self.login(items, sites: sites, now: now)
        if case .alive(_, let d) = login, d != nil { until = d } else { until = longest }
    }

    /// Вход на первом известном сайте набора (в порядке `sites` — у кого больше куки).
    private static func login(_ items: [CookieItem], sites: [String], now: Date) -> Login {
        for site in sites {
            guard let known = CookieSiteGuess.known(site: site) else { continue }
            let mine = items.filter { CookieSites.site(of: $0.domain) == site }
            var until: Date?, expiredAt: Date?
            var missing = false
            for name in known.login {
                // Одна и та же кука бывает записана дважды (для сайта и поддомена) — берём ту, что живёт дольше.
                let same = mine.filter { $0.name == name }
                guard !same.isEmpty else { missing = true; continue }
                if same.contains(where: { $0.expires == nil }) { continue }
                let best = same.compactMap(\.expires).max() ?? now
                if best <= now { expiredAt = max(expiredAt ?? best, best) } else { until = min(until ?? best, best) }
            }
            if missing { return .missing(site: site) }
            if let expiredAt { return .expired(site: site, at: expiredAt) }
            return .alive(site: site, until: until)
        }
        return .unknown
    }

    /// Число: «12.03.2027» (в другом языке — как принято там).
    static func dateText(_ d: Date) -> String { d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year()) }

    /// Сайты для строки: первые `limit` и «и ещё N».
    static func sitesText(_ sites: [String], limit: Int = 3) -> String {
        let shown = sites.prefix(limit).joined(separator: ", ")
        return sites.count > limit ? String(localized: "\(shown) и ещё \(sites.count - limit)") : shown
    }

    /// Живые ли куки: есть годные и вход (если о нём можно судить) не просрочен и не потерян.
    var looksAlive: Bool {
        guard usable > 0 else { return false }
        switch login {
        case .unknown, .alive: return true
        case .expired, .missing: return false
        }
    }

    /// Слова про срок, когда его в источнике нет.
    static var noExpiryInHeader: String { String(localized: "срок неизвестен: в строке Cookie его нет") }

    /// Итог одной строкой. `count` — сколько показать первым числом (после записи — сколько легло в профиль);
    /// по умолчанию — годные. `keptForYear` — куки без срока при записи получат срок на год (список аккаунтов).
    func line(count: Int? = nil, keptForYear: Bool = false) -> String {
        guard total > 0 else { return String(localized: "Куки не найдены") }
        if usable == 0 {
            var parts = [String(localized: "Все куки просрочены: \(total)")]
            if !sites.isEmpty { parts.append(Self.sitesText(sites)) }
            if let lastExpired { parts.append(String(localized: "последняя истекла \(Self.dateText(lastExpired))")) }
            return parts.joined(separator: " · ")
        }
        var parts = [String(localized: "\(count ?? usable) куки")]
        if !sites.isEmpty { parts.append(Self.sitesText(sites)) }
        switch login {
        case .alive(_, let d):
            if expiryUnknown {
                parts.append(String(localized: "куки входа есть"))
                parts.append(Self.noExpiryInHeader)
            } else {
                parts.append(d.map { String(localized: "вход жив до \(Self.dateText($0))") } ?? String(localized: "вход есть, срок не указан"))
            }
        case .expired(_, let at):
            parts.append(String(localized: "вход просрочен \(Self.dateText(at))"))
        case .missing(let site):
            parts.append(String(localized: "куки входа на \(site) нет"))
        case .unknown:
            if expiryUnknown {
                parts.append(Self.noExpiryInHeader)
            } else if let until {
                parts.append(String(localized: "живут до \(Self.dateText(until))"))
            } else {
                parts.append(keptForYear ? String(localized: "без срока — Kaban сохранит их на год") : String(localized: "без срока, до закрытия Kaban"))
            }
        }
        if expired > 0 { parts.append(String(localized: "просрочено \(expired)")) }
        return parts.joined(separator: " · ")
    }
}

/// Примеры каждого вида куки — для ошибки «Это не куки»: человек видит, что именно можно вставить.
enum CookieExamples {
    struct Example: Identifiable, Equatable {
        var id: String { title }
        let title: String
        let sample: String
    }

    static var all: [Example] {
        [
            Example(title: "JSON", sample: #"[{"domain":".example.com","name":"sid","value":"abc123","expirationDate":1790000000}]"#),
            Example(title: "Netscape (cookies.txt)", sample: ".example.com\tTRUE\t/\tTRUE\t1790000000\tsid\tabc123"),
            Example(title: String(localized: "Строка Cookie"), sample: "sid=abc123; lang=ru"),
            Example(title: String(localized: "Строки Set-Cookie"), sample: "Set-Cookie: sid=abc123; Domain=example.com; Path=/; Secure"),
            Example(title: "Base64", sample: String(localized: "любой из видов выше, закодированный Base64: W3siZG9tYWluIjoi…")),
        ]
    }

    /// Все примеры текстом: по примеру на строку.
    static var text: String { all.map { "\($0.title): \($0.sample)" }.joined(separator: "\n") }
}

/// Что показать под полем, куда вставляют куки: итог, вопрос о сайте или «Это не куки» с примерами.
enum CookieImportPreview: Equatable {
    case empty
    case summary(CookieSummary, format: CookieFormat)
    /// Строке Cookie нужен сайт, и по именам куки он не узнался.
    case needsSite
    case notCookies

    static func make(_ text: String, format: CookieFormat? = nil, domain: String? = nil, now: Date = Date()) -> CookieImportPreview {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        let site = domain?.trimmingCharacters(in: .whitespaces)
        do {
            let items = try CookieCodec.decode(text, format: format, domain: (site ?? "").isEmpty ? nil : site)
            let kind = format ?? CookieCodec.detect(text) ?? .json
            return .summary(CookieSummary(items, now: now, expiryUnknown: kind == .header), format: kind)
        } catch CookieCodecError.needDomain {
            return .needsSite
        } catch {
            return .notCookies
        }
    }
}
