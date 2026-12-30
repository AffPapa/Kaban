// Почта: через что идёт ящик. Главное правило безопасности раздела: ящик профиля ходит ТОЛЬКО через прокси профиля;
// прокси не отвечает — связи нет; напрямую, с настоящего адреса сети, — только по явному согласию человека на этот ящик.
// Решение принимает одна чистая функция `MailProxy.route` — её читают судья по безопасности и экран.
import Foundation

/// Каким путём пойдёт соединение ящика.
enum MailRoute: Equatable, Sendable {
    /// Только через прокси профиля; имя сервера разрешает прокси, запасного прямого пути нет.
    case viaProxy
    /// Напрямую, с адреса сети этого Mac: человек разрешил это для ящика.
    case direct
    /// Соединения не будет; сеть не трогается вовсе (имя сервера тоже не разрешается).
    case refused(MailError.Reason)
}

/// Что известно о профиле ящика и его прокси в момент соединения. Паролей и адресов здесь нет.
struct MailRouteFacts: Equatable, Sendable {
    enum Profile: Equatable, Sendable {
        /// Ящик «Без профиля».
        case none
        /// Профиль назначен, но его больше нет (удалён или удаляется).
        case gone
        /// Профиль на месте.
        case present
    }
    enum Proxy: Equatable, Sendable {
        /// У профиля прокси нет, и он не «только через прокси».
        case none
        /// Прокси есть, ворота прокси не закрыты.
        case ready
        /// Через прокси идти нельзя: ворота закрыты, прокси не отвечает, удалён, нет его пароля, нет интернета.
        case down
    }
    var profile: Profile
    var proxy: Proxy

    init(profile: Profile, proxy: Proxy = .none) { (self.profile, self.proxy) = (profile, proxy) }
}

enum MailProxy {
    /// Сведения и готовый прокси на момент соединения.
    struct Resolved: Sendable {
        var facts: MailRouteFacts
        /// Прокси профиля с паролем; нужен только при `facts.proxy == .ready`.
        var endpoint: ProxyEndpoint?

        init(_ facts: MailRouteFacts, endpoint: ProxyEndpoint? = nil) { (self.facts, self.endpoint) = (facts, endpoint) }
    }

    // MARK: Правило

    /// Через что идёт ящик. Чистая функция: вход — ящик и сведения о профиле и прокси, выход — путь или отказ с причиной.
    ///
    /// 1. Порт не 993 — отказ (`other`).
    /// 2. Профиль назначен, но его больше нет — отказ (`directNotAllowed`): ящик надо привязать заново.
    /// 3. У профиля есть прокси, но идти через него нельзя — отказ (`proxyUnreachable`). Согласие «напрямую» здесь не помогает:
    ///    напрямую такой ящик не идёт никогда.
    /// 4. У профиля рабочий прокси — только через него. Адрес этого Mac или домашней сети macOS открывает мимо любого прокси,
    ///    поэтому такой сервер у ящика с прокси — отказ (`directNotAllowed`).
    /// 5. Прокси нет (ящик без профиля или профиль без прокси) — напрямую только при согласии `allowsDirect`,
    ///    иначе отказ (`directNotAllowed`).
    static func route(for box: MailBox, facts: MailRouteFacts) -> MailRoute {
        guard MailNetTransport.allowsPort(host: box.host, port: box.port) else { return .refused(.other) }
        switch (facts.profile, facts.proxy) {
        case (.gone, _): return .refused(.directNotAllowed)
        case (.present, .down): return .refused(.proxyUnreachable)
        case (.present, .ready): return isLocalAddress(box.host) ? .refused(.directNotAllowed) : .viaProxy
        case (.present, .none), (.none, _): return box.allowsDirect ? .direct : .refused(.directNotAllowed)
        }
    }

    /// Пояснение к отказу — для журнала и состояния ящика (слова для человека даёт экран по причине).
    static func refusalDetail(_ reason: MailError.Reason, box: MailBox, facts: MailRouteFacts) -> String {
        switch reason {
        case .proxyUnreachable: "profile proxy is not available"
        case .directNotAllowed:
            facts.profile == .gone ? "profile of this mailbox is gone"
                : facts.proxy == .ready ? "local server address cannot go through proxy" : "no proxy and no consent to connect directly"
        default: "only port \(MailRules.port) is allowed"
        }
    }

    /// Состояние прокси профиля по данным профиля, записи прокси и ворот прокси. Чистая функция.
    /// - Parameters:
    ///   - proxyOnly: профиль «только через прокси» (`Profile.proxyOnly`).
    ///   - hasProxyID: у профиля назначен прокси.
    ///   - hasRecord: запись этого прокси существует (не удалена).
    ///   - passwordMissing: пароль прокси сохранён, но Связка ключей его не отдала.
    ///   - lastStatus: итог последней проверки прокси (`ok`, `fail`, `unchecked`).
    ///   - gate: почему закрыты ворота прокси профиля (`ProxyGate.windowBlock`); `nil` — открыты.
    static func proxyState(proxyOnly: Bool, hasProxyID: Bool, hasRecord: Bool, passwordMissing: Bool, lastStatus: String, gate: ProxyGateBlock?) -> MailRouteFacts.Proxy {
        guard hasProxyID else { return proxyOnly ? .down : .none }   // «только через прокси» без прокси — жёсткий запрет профиля
        guard hasRecord, !passwordMissing, lastStatus != "fail" else { return .down }
        switch gate {
        case .down, .noProxy, .offline: return .down
        // Прокси ещё не проверен в этом запуске: идём через него — соединение само станет проверкой, прямого пути у него нет.
        case .checking, .slow, nil: return .ready
        }
    }

    /// Адрес этого Mac или местной сети, записанный прямо в ящике: такие macOS открывает мимо прокси.
    static func isLocalAddress(_ host: String) -> Bool {
        var h = host.lowercased().trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty || h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || !h.contains(".") && !h.contains(":") { return true }
        if h.contains(":") {   // IPv6: этот Mac, адреса одной сети, частные
            return h == "::1" || h == "::" || h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
                || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("::ffff:")
        }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 0 || a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }

    // MARK: Соединение

    /// Готовая функция соединения для синхронизации: сведения берёт из профилей, прокси и ворот прокси программы.
    static let connect: MailConnect = connector { box in await MainActor.run { resolve(box) } }

    /// Функция соединения с подставленным источником сведений (тесты, проверка ящика до сохранения).
    /// Отказ бросается до любого сетевого действия: транспорт даже не создаётся.
    static func connector(resolving resolve: @escaping @Sendable (MailBox) async -> Resolved) -> MailConnect {
        { box in
            let resolved = await resolve(box)
            switch route(for: box, facts: resolved.facts) {
            case .refused(let reason):
                throw MailError(reason, detail: refusalDetail(reason, box: box, facts: resolved.facts))
            case .viaProxy:
                guard let endpoint = resolved.endpoint, !endpoint.passwordMissing else { throw MailError(.proxyUnreachable, detail: "profile proxy is not available") }
                return MailNetTransport(host: box.host, port: box.port, proxy: endpoint)
            case .direct:
                return MailNetTransport(host: box.host, port: box.port, proxy: nil)
            }
        }
    }

    /// Отметка пути ящика прямо сейчас: чем кончилось бы правило `route` и через какой именно прокси. Сменилась отметка —
    /// очередь рвёт соединения ящика и открывает заново (`MailScheduler.routesChanged`). Живёт только в памяти: в ней
    /// адрес прокси и отпечаток его пароля этого запуска — в журнал, на диск и в ошибки её не класть.
    @MainActor static func routeMark(_ box: MailBox) -> String {
        let resolved = resolve(box)
        switch route(for: box, facts: resolved.facts) {
        case .viaProxy: return "proxy|" + (resolved.endpoint?.cacheKey ?? "-")
        case .direct: return "direct"
        case .refused(let reason): return "refused|" + reason.rawValue
        }
    }

    /// Сведения о профиле ящика и его прокси прямо сейчас.
    @MainActor static func resolve(_ box: MailBox) -> Resolved {
        guard let profileID = box.profileID else { return Resolved(MailRouteFacts(profile: .none)) }
        let app = BrowserApp.shared
        guard let profile = app.usableProfile(profileID) else { return Resolved(MailRouteFacts(profile: .gone)) }
        let record = app.proxies.proxy(profile.proxyID)
        let endpoint = record == nil ? nil : app.proxies.endpoint(profile.proxyID)
        let state = proxyState(proxyOnly: profile.proxyOnly, hasProxyID: profile.proxyID != nil, hasRecord: record != nil && endpoint != nil,
                               passwordMissing: endpoint?.passwordMissing ?? false, lastStatus: record?.lastStatus ?? "unchecked",
                               gate: ProxyGate.shared.windowBlock(profile))
        return Resolved(MailRouteFacts(profile: .present, proxy: state), endpoint: state == .ready ? endpoint : nil)
    }
}
