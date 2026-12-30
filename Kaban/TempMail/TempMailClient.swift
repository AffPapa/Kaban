// Запросы к апи долгой временной почты (`/api/mailbox/v1/*`, договор — `docs/redesign/записки/SV1.md`).
// Идут обычным соединением программы, не через прокси профилей (решение проекта: сайты этих запросов не видят).
// Сессия своя: без куки, без кэша, заголовки одинаковые у всех установок — ни версии программы, ни сведений о Mac.
// Ключ установки уходит только в заголовке `Authorization`; в ошибки и журналы он не попадает: ошибка — это только её вид.
import Foundation
import Security

/// Что пошло не так. У каждого случая свой текст для человека (`text`).
enum TempMailError: Error, Equatable, Sendable {
    enum Often: Equatable, Sendable { case requests, daily, installs }

    case unauthorized, notFound, nameTaken
    case addressLimit(Int?), badName, reservedName, unknownDomain, tooEarly(Date?), badFields
    /// Адрес уже живёт до конца оплаты своего домена: продлить дальше нельзя.
    case domainExpiring
    case tooOften(Often, retryAfter: TimeInterval)
    case notStarted, tryAgain
    /// Ответ не JSON: страница nginx вместо ответа апи.
    case notJSON(status: Int)
    case offline
    /// Связка ключей не приняла ключ установки.
    case keyNotSaved
    case locked, disk

    var text: String {
        switch self {
        case .unauthorized: String(localized: "Сервер не узнал ключ этой установки. Если адреса заводили на другом Mac — введите ключ переноса в настройках раздела.")
        case .notFound: String(localized: "На сервере такого адреса или письма уже нет.")
        case .nameTaken: String(localized: "Это имя уже занято или было занято раньше. Выберите другое.")
        case .addressLimit(let n): n.map { String(localized: "Больше адресов завести нельзя: предел — \($0). Удалите ненужный адрес.") }
            ?? String(localized: "Больше адресов завести нельзя. Удалите ненужный адрес.")
        case .badName: String(localized: "Имя адреса: от 3 до 30 знаков — латинские буквы, цифры, точка, дефис и подчёркивание; в начале и в конце — буква или цифра.")
        case .reservedName: String(localized: "Это имя служебное, его выдать нельзя. Выберите другое.")
        case .unknownDomain: String(localized: "Такого домена в списке уже нет. Выберите другой.")
        case .tooEarly(let date): date.map { String(localized: "Продлить можно за 30 дней до конца срока — с \(TempMailDates.day($0))") }
            ?? String(localized: "Продлить можно за 30 дней до конца срока.")
        case .domainExpiring: String(localized: "Продлить нельзя: адрес живёт до конца оплаты своего домена.")
        case .badFields: String(localized: "Сервер не принял запрос. Обновите Kaban и попробуйте снова.")
        case .tooOften(.requests, let wait): String(localized: "Слишком частые запросы. Kaban подождёт \(TempMailDates.wait(wait)) и продолжит сам.")
        case .tooOften(.daily, _): String(localized: "Сегодня новых адресов больше не выдают. Попробуйте завтра.")
        case .tooOften(.installs, _): String(localized: "С вашего адреса сети сегодня уже завели слишком много установок. Попробуйте завтра.")
        case .notStarted: String(localized: "Сервис ещё не запущен.")
        case .tryAgain: String(localized: "Сервер временно не отвечает. Попробуйте чуть позже.")
        case .notJSON(let status): String(localized: "Сервер ответил не так, как ожидалось (код \(status)). Попробуйте чуть позже.")
        case .offline: String(localized: "Нет связи с сервером временной почты. Проверьте сеть.")
        case .keyNotSaved: String(localized: "Связка ключей не приняла ключ этой установки, адрес не заведён.")
        case .locked: String(localized: "Kaban заперт.")
        case .disk: String(localized: "Не удалось записать на диск.")
        }
    }
}

enum TempMailDates {
    static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

    private static let utc = TimeZone(identifier: "UTC") ?? .gmt

    /// День, до которого оплачен домен: сервер называет его по UTC (`ГГГГ-ММ-ДД`). Всё другое — срок неизвестен.
    static func paidDay(_ text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.utf8.count == 10, parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let c = DateComponents(year: y, month: m, day: d)
        return c.isValidDate(in: cal) ? cal.date(from: c) : nil
    }

    /// Тот же день в местном формате («18.02.2027»). Число — как у сервера, в каком бы поясе ни стоял Mac.
    static func paidDay(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .omitted, timeZone: utc).day(.twoDigits).month(.twoDigits).year(.defaultDigits))
    }
    /// «40 с», «5 мин».
    static func wait(_ seconds: TimeInterval) -> String {
        if seconds < 90 {
            let n = Int(max(1, seconds.rounded(.up)))
            return String(localized: "\(n) с")
        }
        let n = Int((seconds / 60).rounded(.up))
        return String(localized: "\(n) мин")
    }
}

/// Ключ установки: 32 случайных байта, 64 шестнадцатеричных знака строчными. Лежит только в Связке ключей.
enum TempMailKey {
    static let secretName = "tempmail.install"

    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var g = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255, using: &g) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Ключ переноса, который ввёл человек: тот же вид, что выдаёт `make`.
    static func parse(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.utf8.count == 64 && t.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) } ? t : nil
    }
}

/// Ответы сервера.
enum TempMailAPI {
    /// Домен долгих адресов. `expires_at` — день по UTC, до которого домен оплачен; поля может не быть (старый сервер).
    struct Domain: Decodable, Sendable {
        var domain: String
        var until: Date?

        private enum Keys: String, CodingKey { case domain, expiresAt }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            domain = try c.decode(String.self, forKey: .domain)
            // Срок, который не разобрался (не строка, не день), — «неизвестен», а не отказ от всего списка.
            until = (try? c.decodeIfPresent(String.self, forKey: .expiresAt)).flatMap { $0 }.flatMap(TempMailDates.paidDay)
        }
    }

    struct Address: Decodable, Sendable, Equatable {
        var id: Int
        var address: String
        var createdAt: Date?
        var expiresAt: Date
        var graceUntil: Date?
        var extendAfter: Date?
        var state: String?
        var lastMessageAt: Date?
        var unread: Int?
    }

    struct Extended: Decodable, Sendable { var expiresAt: Date; var graceUntil: Date?; var extendAfter: Date? }

    struct Attachment: Codable, Sendable, Equatable { var name: String; var size: Int }

    /// Письмо: строка списка; у открытого письма ещё `text`, `html`, `attachments`, `truncated`.
    struct Message: Decodable, Sendable, Equatable {
        var id: Int
        var addressId: Int
        var from: String?
        var subject: String?
        var receivedAt: Date
        var code: String?
        var link: String?
        var size: Int?
        var unread: Bool?
        var attachmentsCount: Int?
        var text: String?
        var html: String?
        var attachments: [Attachment]?
        var truncated: Bool?
    }

    fileprivate struct Failure: Decodable { var error: String; var extendAfter: Date?; var limit: Int? }
}

struct TempMailClient: Sendable {
    /// Адрес сервера — одна константа.
    static let production = URL(string: "https://aff.top/api/mailbox/v1")!

    /// Куда ходит программа. В отладочной сборке под стендом проверок — на поддельное апи стенда (`scripts/testsite_mailbox.py`).
    static var defaultBase: URL {
        #if DEBUG
        if let port = ProcessInfo.processInfo.environment["KABAN_TESTSITE_PORT"].flatMap(Int.init),
           let url = URL(string: "http://127.0.0.1:\(port)/api/mailbox/v1") { return url }
        #endif
        return production
    }

    /// Заголовки каждого запроса — одинаковые у всех: по ним установку, версию и Mac не различить.
    static let headers = ["User-Agent": "Kaban", "Accept": "application/json", "Accept-Language": "en"]

    let base: URL
    private let session: URLSession

    init(base: URL = TempMailClient.defaultBase) {
        self.base = base
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.httpAdditionalHeaders = Self.headers
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 40
        session = URLSession(configuration: c, delegate: StayHere(), delegateQueue: nil)
    }

    /// Перенаправления не исполняются: ключ уходит только на наш адрес.
    private final class StayHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    // MARK: Маршруты

    /// Домены долгих адресов. Ключ не нужен и не посылается.
    func domains() async throws -> [TempDomain] {
        try Self.domains(from: await send("GET", "domains", key: nil))
    }

    /// Разбор списка доменов: и прежнего (`[{"domain": …}]`), и со сроком оплаты (`expires_at`).
    static func domains(from data: Data) throws -> [TempDomain] {
        do { return try decoder().decode([TempMailAPI.Domain].self, from: data).map { TempDomain(name: $0.domain, until: $0.until) } }
        catch { throw TempMailError.notJSON(status: 200) }
    }

    /// Новый адрес. На сервер уходят только домен и желаемое имя.
    func create(domain: String?, local: String?, key: String) async throws -> TempMailAPI.Address {
        var body: [String: String] = [:]
        if let domain { body["domain"] = domain }
        if let local { body["local"] = local }
        return try decode(TempMailAPI.Address.self, await send("POST", "addresses", key: key, body: body))
    }

    func addresses(key: String) async throws -> [TempMailAPI.Address] {
        try decode([TempMailAPI.Address].self, await send("GET", "addresses", key: key))
    }

    func extend(_ id: Int, key: String) async throws -> TempMailAPI.Extended {
        try decode(TempMailAPI.Extended.self, await send("POST", "addresses/\(id)/extend", key: key))
    }

    func delete(address id: Int, key: String) async throws { _ = try await send("DELETE", "addresses/\(id)", key: key) }

    /// Новые письма по всем адресам одним запросом, от старых к новым.
    func messages(after id: Int, limit: Int = 200, key: String) async throws -> [TempMailAPI.Message] {
        try decode([TempMailAPI.Message].self, await send("GET", "messages", query: "after_id=\(id)&limit=\(limit)", key: key))
    }

    func message(_ id: Int, address: Int, key: String) async throws -> TempMailAPI.Message {
        try decode(TempMailAPI.Message.self, await send("GET", "addresses/\(address)/messages/\(id)", key: key))
    }

    func delete(message id: Int, address: Int, key: String) async throws {
        _ = try await send("DELETE", "addresses/\(address)/messages/\(id)", key: key)
    }

    /// «Забыть меня»: сервер стирает владельца, адреса и письма.
    func forget(key: String) async throws { _ = try await send("DELETE", "owner", key: key) }

    // MARK: Запрос и разбор ответа

    private func send(_ method: String, _ path: String, query: String? = nil, key: String?, body: [String: String]? = nil) async throws -> Data {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        parts?.percentEncodedQuery = query
        guard let url = parts?.url else { throw TempMailError.badFields }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.httpShouldHandleCookies = false
        if let key { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        let data: Data, answer: URLResponse
        do { (data, answer) = try await session.data(for: r) } catch { throw TempMailError.offline }
        guard let http = answer as? HTTPURLResponse else { throw TempMailError.offline }
        if (200..<300).contains(http.statusCode) { return data }
        throw Self.failure(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try Self.decoder().decode(type, from: data) } catch { throw TempMailError.notJSON(status: 200) }
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Вид ошибки по коду ответа и телу. Тело может быть страницей nginx — тогда решает один код.
    static func failure(status: Int, retryAfter: String?, body: Data) -> TempMailError {
        let wait = max(1, min(86_400, retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) } ?? 60))
        let told = try? decoder().decode(TempMailAPI.Failure.self, from: body)
        switch told?.error {
        case "unauthorized": return .unauthorized
        case "not_found": return .notFound
        case "name_taken": return .nameTaken
        case "address_limit": return .addressLimit(told?.limit)
        case "bad_name": return .badName
        case "reserved_name": return .reservedName
        case "unknown_domain": return .unknownDomain
        case "domain_expiring": return .domainExpiring
        case "too_early": return .tooEarly(told?.extendAfter)
        case "bad_fields": return .badFields
        case "too_many_requests": return .tooOften(.requests, retryAfter: wait)
        case "daily_limit": return .tooOften(.daily, retryAfter: wait)
        case "too_many_installs": return .tooOften(.installs, retryAfter: wait)
        case "service_not_started": return .notStarted
        case "try_again": return .tryAgain
        default: break
        }
        switch status {
        case 429: return .tooOften(.requests, retryAfter: wait)
        case _ where told == nil: return .notJSON(status: status)
        case 401: return .unauthorized
        case 404: return .notFound
        case 409: return .nameTaken
        case 422: return .badFields
        default: return .tryAgain
        }
    }
}
