import Foundation

/// «Сменить адрес» у мобильного прокси: запрос ссылки поставщика → ожидание → перепроверка прокси → «было → стало».
///
/// Каким путём идёт запрос ссылки и почему (решение Н3, 25.12.2026):
/// - НАПРЯМУЮ, с адреса этого Mac, мимо прокси. Через сам прокси нельзя: кнопку нажимают как раз тогда, когда прокси
///   не отвечает, а во время смены адреса модем рвёт соединение — ответ потерялся бы.
/// - Поставщик при этом узнаёт то же, что знает и так: настоящий адрес этого Mac он видит при каждом подключении
///   к прокси. Сайты не узнают ничего: запрос идёт не из профиля — без его куки, хранилища и страниц.
/// - Запрос — только по нажатию человека (страница kaban://, полоска окна, раздел «Прокси»); сам Kaban и страницы
///   сайтов смену адреса не вызывают.
/// - Тело ответа не читается вовсе, перенаправление на чужой сайт не выполняется, куки и кэш не используются.
/// - Ссылка, ответ поставщика и адреса никуда не записываются: ни в журнал «сделано само», ни в системный журнал,
///   ни в тексты ошибок. Человеку показывается только итог.
///
/// Прокси профиля при этом не трогается: ни при каком исходе у профиля не меняются прокси и режим сети. Неудачная
/// перепроверка = «прокси не отвечает», ворота профиля закрыты — напрямую профиль не выходит.
@MainActor
final class ProxyRotation {
    static let shared = ProxyRotation()

    /// Адрес и страна прокси — для строки «было → стало».
    struct Place: Equatable, Sendable {
        var ip = ""
        var country = ""
        var isEmpty: Bool { ip.isEmpty }
        /// «198.51.100.7 (Германия)».
        var text: String { country.isEmpty ? ip : "\(ip) (\(country))" }
    }

    /// Почему ссылка поставщика не сработала. Текста ответа здесь нет — только вид отказа.
    enum Refusal: Equatable, Sendable {
        /// Слишком часто (ответ 429).
        case wait
        /// Ключ не принят (401, 403).
        case denied
        /// Такой ссылки нет (404, 410).
        case notFound
        /// Сбой у поставщика (5xx).
        case server
        /// Ссылка уводит на другой сайт — туда не ходим.
        case redirect
        /// Поставщик не ответил (сеть, имя не найдено, время вышло).
        case unreachable
        case http(Int)
    }

    enum Outcome: Equatable, Sendable {
        /// Адрес сменился: было → стало.
        case changed(before: Place, after: Place)
        /// Прежний адрес не был известен — показываем только новый.
        case fresh(Place)
        /// Прокси отвечает, но адрес прежний.
        case same(Place)
        /// Меняли только что: подождать столько секунд.
        case tooSoon(Int)
        case noLink
        case refused(Refusal)
        /// После смены адреса прокси не отвечает (причина — текст проверки, без адреса и пароля).
        case proxyDown(String)
        case offline
        case proxyGone
        /// Человек не согласился отправить запрос напрямую на сайт из ссылки (`agree`): запрос не уходил.
        case declined

        /// Прокси после этого отвечает: загрузку можно повторять.
        var proxyWorks: Bool {
            switch self {
            case .changed, .fresh, .same: true
            default: false
            }
        }

        /// Адрес действительно новый.
        var isSuccess: Bool {
            switch self {
            case .changed, .fresh: true
            default: false
            }
        }
    }

    /// Чаще, чем раз в столько секунд, ссылку одного прокси не дёргаем (защита от частых нажатий).
    static var minInterval: TimeInterval = 30
    /// Паузы перед перепроверками: модем меняет адрес от нескольких секунд до полуминуты.
    static var waits: [TimeInterval] = [3, 4, 6, 8, 10]
    /// Дольше этого новых перепроверок не начинаем.
    static var deadline: TimeInterval = 45
    /// Для тестов: 1 — паузы как есть; меньше — быстрее.
    static var timeScale: Double = 1

    var clock: () -> Date = Date.init
    /// Чем дёргать ссылку (в тестах подменяется). nil — поставщик принял запрос.
    var requester: @Sendable (URL) async -> Refusal? = { await ProxyRotation.request($0) }
    /// Смена началась или закончилась — страницы ворот этого прокси перерисовываются (ставит интерфейс).
    var onStateChange: (UUID) -> Void = { ProxyRotation.redrawGatePages($0) }

    private var running: [UUID: Task<Outcome, Never>] = [:]
    private var lastRequest: [UUID: Date] = [:]

    // MARK: Что можно

    /// Ссылка смены адреса у прокси: только http/https с именем сайта в интернете. Иначе — nil (кнопки нет).
    /// Ссылка на этот Mac или домашнюю сеть (`isLocalTarget`) не годится: она приходит и из чужих списков прокси
    /// и таблиц, а запрос идёт напрямую — так «кнопка» дёргала бы роутер или службу на этом Mac мимо запрета местных
    /// адресов, который действует у профиля с прокси (находка 6 судьи, отчёт 29).
    static func link(_ r: ProxyRecord?) -> URL? {
        guard let raw = r?.changeIPURL.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return nil }
        if !allowsLocalLinks, isLocalTarget(host) { return nil }
        return url
    }

    #if DEBUG
    /// Только для проверок: стенд «поставщика» живёт на этом Mac (127.0.0.1). В сборке для людей — всегда false.
    static var allowsLocalLinks = false
    #else
    static let allowsLocalLinks = false
    #endif

    /// Имя или адрес ведёт на этот Mac или в местную сеть: localhost, имена без точки и местные зоны (.local, .lan,
    /// .home.arpa, .internal), частные и служебные адреса IPv4 (10, 127, 169.254, 172.16–31, 192.168, 100.64–127, 0)
    /// и IPv6 (::1, fc00::/7, fe80::/10), а также адреса, записанные одним числом, с «0x» или с нулём впереди (так прячут 127.0.0.1).
    /// Имя из интернета, которое поставщик направил на частный адрес, так не поймать — это остаётся.
    nonisolated static func isLocalTarget(_ rawHost: String) -> Bool {
        var h = rawHost.lowercased()
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        while h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty { return true }
        if h.contains(":") {   // IPv6 — по самим байтам: один адрес пишется многими способами
            var a = in6_addr()
            guard inet_pton(AF_INET6, String(h.prefix { $0 != "%" }), &a) == 1 else { return true }
            let b = withUnsafeBytes(of: a) { Array($0) }
            let v4 = b[12...].map(String.init).joined(separator: ".")
            if b[..<10].allSatisfy({ $0 == 0 }) { return b[10] == 0xFF && b[11] == 0xFF ? isLocalTarget(v4) : true }   // ::, ::1; ::ffff:127.0.0.1
            if b.starts(with: [0, 0x64, 0xFF, 0x9B]) { return isLocalTarget(v4) }   // IPv4 через шлюз NAT64
            return b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80) || b[0] == 0xFF
        }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let numbers = parts.map { Int($0) }
        if parts.contains(where: { $0.count > 1 && $0.hasPrefix("0") && Int($0) != nil }), numbers.allSatisfy({ $0 != nil }) { return true }   // «0177.0.0.1» система читает как 127.0.0.1
        if numbers.allSatisfy({ $0 != nil }) {
            let n = numbers.compactMap { $0 }
            guard n.count == 4, n.allSatisfy({ (0...255).contains($0) }) else { return true }   // «2130706433», «127.1» — не обычная запись
            switch (n[0], n[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168): return true
            case (172, 16...31), (100, 64...127): return true
            default: return n[0] >= 224   // групповые и служебные
            }
        }
        if parts.contains(where: { $0.hasPrefix("0x") }) { return true }
        if parts.count == 1 { return true }   // «localhost», «router»
        return ["localhost", "local", "lan", "home", "internal", "intranet", "arpa"].contains(parts.last ?? "")
    }

    // MARK: Согласие на прямой запрос

    /// Ссылка смены адреса приходит и из чужих списков прокси, а запрос по ней идёт напрямую: сайт из ссылки увидит
    /// настоящий адрес этого Mac. Поэтому до первого запроса человек видит, на какой сайт он уйдёт, и соглашается.
    /// Согласие помнится на прокси и сайт ссылки: сменился сайт в ссылке — вопрос заново. Ссылку, вписанную в карточке
    /// прокси, человек уже видел рядом с пояснением (`approveLink`).
    /// Под XCTest и в проверочном запуске вопроса нет, пока тест не включит: окно владельцу не показывается.
    var asksConsent: Bool {
        get { forcedConsent ?? (NSClassFromString("XCTestCase") == nil && !SmokeTest.isActive) }
        set { forcedConsent = newValue }
    }
    private var forcedConsent: Bool?

    /// Вопрос «отправить запрос напрямую на эти сайты?». Подменяется в тестах.
    var ask: @MainActor (_ hosts: [String]) -> Bool = { ProxyRotation.askDirect($0) }

    private static func consentKey(_ id: UUID) -> String { "proxy.rotateOK.\(id.uuidString)" }
    private static func linkHost(_ r: ProxyRecord?) -> String? { link(r)?.host?.lowercased() }

    /// Сайт нынешней ссылки этого прокси человеком уже одобрен.
    static func isApproved(_ r: ProxyRecord) -> Bool {
        guard let host = linkHost(r) else { return false }
        return BrowserApp.shared.database.setting(consentKey(r.id)) == host
    }

    /// Запомнить согласие на сайт нынешней ссылки (ссылки нет — согласие забывается).
    static func approveLink(_ r: ProxyRecord) { BrowserApp.shared.database.setSetting(consentKey(r.id), linkHost(r)) }

    /// Прокси удалён — согласие вместе с ним.
    static func forgetConsent(_ id: UUID) { BrowserApp.shared.database.setSetting(consentKey(id), nil) }

    /// Согласие на прямой запрос для этих прокси: один вопрос со списком ещё не одобренных сайтов. true — можно менять.
    func agree(_ ids: [UUID], in store: ProxyStore? = nil) -> Bool {
        guard asksConsent else { return true }
        let store = store ?? BrowserApp.shared.proxies
        let pending = ids.compactMap(store.proxy).filter { Self.link($0) != nil && !Self.isApproved($0) }
        guard !pending.isEmpty else { return true }
        var hosts: [String] = []
        for h in pending.compactMap(Self.linkHost) where !hosts.contains(h) { hosts.append(h) }
        guard ask(hosts) else { return false }
        pending.forEach(Self.approveLink)
        return true
    }

    /// Есть ли у прокси ссылка смены адреса (показывать ли кнопку).
    static func canRotate(_ proxyID: UUID?) -> Bool { link(BrowserApp.shared.proxies.proxy(proxyID)) != nil }

    /// Идёт ли смена адреса этого прокси прямо сейчас.
    func isRunning(_ proxyID: UUID) -> Bool { running[proxyID] != nil }

    // MARK: Смена

    /// Сменить адрес прокси и сказать, что вышло. Повторный вызов, пока смена идёт, ждёт её итог (второй раз ссылку не дёргает).
    func rotate(_ id: UUID, in store: ProxyStore? = nil) async -> Outcome {
        if let t = running[id] { return await t.value }
        let store = store ?? BrowserApp.shared.proxies
        guard let r = store.proxy(id) else { return .proxyGone }
        guard let url = Self.link(r) else { return .noLink }
        // Подтверждение и уведомление о старте могут дать интерфейсу время изменить запись.
        guard let origin = store.endpoint(id) else { return .proxyGone }
        guard agree([id], in: store) else { return .declined }
        if let last = lastRequest[id] {
            let left = Self.minInterval - clock().timeIntervalSince(last)
            if left > 0 { return .tooSoon(max(1, Int(left.rounded(.up)))) }
        }
        lastRequest[id] = clock()
        let before = Place(ip: r.lastIP, country: r.countryName)
        let task = Task { @MainActor [weak self] () -> Outcome in
            guard let self else { return .proxyGone }
            return await self.run(id, url: url, origin: origin, before: before, store: store)
        }
        running[id] = task
        onStateChange(id)
        let outcome = await task.value
        running[id] = nil
        onStateChange(id)
        return outcome
    }

    private func run(_ id: UUID, url: URL, origin: ProxyEndpoint, before: Place, store: ProxyStore) async -> Outcome {
        // Подключение, адрес которого меняем: поправили его за время ожидания — ответ другого сервера за смену
        // адреса этого не засчитывается.
        let edited = Outcome.proxyDown(String(localized: "Прокси изменили, пока менялся адрес. Проверьте его ещё раз."))
        guard let current = store.proxy(id) else { return .proxyGone }
        guard Self.link(current) == url, store.endpoint(id) == origin else {
            lastRequest[id] = nil
            return edited
        }
        if let refusal = await requester(url) {
            // До поставщика не дошли — поправив ссылку, можно пробовать сразу.
            if refusal == .unreachable { lastRequest[id] = nil }
            return .refused(refusal)
        }
        let begun = Date()
        var last: (started: Date, result: Result<ProxyCheckResult, Error>, checked: ProxyEndpoint)?
        for wait in Self.waits {
            try? await Task.sleep(nanoseconds: UInt64(max(0, wait * Self.timeScale) * 1_000_000_000))
            // Перепроверка — только через сам прокси (`ProxyChecker.check` без прокси не ходит).
            guard let ep = store.endpoint(id) else { return .proxyGone }
            guard ep == origin else { return edited }
            let started = Date()
            do {
                let res = try await store.checker(ep)
                last = (started, .success(res), ep)
                if before.isEmpty || res.ip != before.ip { break }   // новый адрес — дальше ждать нечего
            } catch ProxyCheckError.offline {
                return .offline   // интернета нет у этого Mac: состояние прокси не трогаем
            } catch let error where ProxyChecker.isCancellation(error) {
                break   // смену адреса сняли: отменённая проверка итогом не считается
            } catch {
                last = (started, .failure(error), ep)
            }
            if Date().timeIntervalSince(begun) > Self.deadline * Self.timeScale { break }
        }
        guard let last else { return .proxyDown(String(localized: "Прокси не ответил вовремя")) }
        // Итог записывается как обычная проверка: ворота профилей с этим прокси откроются или останутся закрытыми.
        guard store.proxy(id) != nil else { return .proxyGone }
        // Подключение поправили, пока менялся адрес: ответ прежнего подключения новому не записывается.
        guard let after = store.recordCheck(id, started: last.started, outcome: last.result, of: last.checked) else {
            // Подключение то же — значит, итог не принял диск: по прежней записи страницы не перезагружаем.
            return store.endpoint(id) == last.checked ? .proxyDown(String(localized: "Итог проверки не записался. Проверьте прокси ещё раз.")) : edited
        }
        guard after.lastStatus == "ok" else { return .proxyDown(after.lastError) }
        let now = Place(ip: after.lastIP, country: after.countryName)
        if before.isEmpty { return .fresh(now) }
        return before.ip == now.ip ? .same(now) : .changed(before: before, after: now)
    }

    // MARK: Запрос ссылки поставщика

    /// Дёрнуть ссылку смены адреса (сам запрос — `ProxyChecker.requestAddressChange`: напрямую, без куки и кэша,
    /// не читая тело ответа). nil — поставщик принял запрос.
    nonisolated static func request(_ url: URL) async -> Refusal? {
        guard let code = await ProxyChecker.requestAddressChange(url) else { return .unreachable }
        return refusal(forStatus: code)
    }

    /// Что значит код ответа поставщика. nil — запрос принят.
    nonisolated static func refusal(forStatus code: Int) -> Refusal? {
        switch code {
        case 200..<300: nil
        case 300..<400: .redirect   // своё перенаправление мы выполнили бы; осталось — значит, вело на чужой сайт
        case 429: .wait
        case 401, 403: .denied
        case 404, 410: .notFound
        case 500..<600: .server
        default: .http(code)
        }
    }

    /// Перенаправление остаётся у того же поставщика: то же имя сайта или его поддомен — в любую сторону и с точностью
    /// до «www.» (`provider.com` ↔ `api.provider.com`, `www.provider.com` → `api.provider.com`). Общее имя должно быть
    /// чьим-то своим сайтом (`SiteMatch.isOwnSite`): под общим хвостом (`co.uk`, площадки с чужими поддоменами) соседи —
    /// посторонние, и «два последних слова имени» тут не довод (`panel.co.uk` → `other.co.uk`, `a.ddns.net` → `b.ddns.net` —
    /// находка 5 судьи, отчёт 29). С защищённого соединения на незащищённое — нельзя; адреса цифрами — только тот же;
    /// на этот Mac и в местную сеть — никогда.
    nonisolated static func sameSite(_ from: URL?, _ to: URL?) -> Bool {
        guard let a = from?.host?.lowercased(), let b = to?.host?.lowercased(), !a.isEmpty, !b.isEmpty else { return false }
        if from?.scheme?.lowercased() == "https", to?.scheme?.lowercased() != "https" { return false }
        if a == b { return true }
        let numeric = CharacterSet(charactersIn: "0123456789.:[]abcdef")
        if a.unicodeScalars.allSatisfy(numeric.contains) || b.unicodeScalars.allSatisfy(numeric.contains) { return false }
        if isLocalTarget(b) { return false }
        let x = SiteHost.withoutWWW(a), y = SiteHost.withoutWWW(b)
        if x == y { return true }
        let (short, long) = x.count < y.count ? (x, y) : (y, x)
        return long.hasSuffix("." + short) && SiteMatch.isOwnSite(short)
    }

    // MARK: Слова

    /// Что сказать человеку. В тексте нет ни ссылки, ни ответа поставщика.
    static func text(_ o: Outcome) -> String {
        switch o {
        case .changed(let before, let after): String(localized: "Адрес прокси сменён: \(before.text) → \(after.text)")
        case .fresh(let now): String(localized: "Новый адрес прокси: \(now.text)")
        case .same(let now): String(localized: "Поставщик не сменил адрес: по-прежнему \(now.text). Обычно адрес можно менять раз в одну-две минуты — попробуйте позже.")
        case .tooSoon(let s): String(localized: "Адрес меняли только что. Повторить можно через \(s) с.")
        case .noLink: String(localized: "У прокси не задана ссылка смены адреса.")
        case .refused(let why): text(why)
        case .proxyDown(let why): why.isEmpty ? String(localized: "После смены адреса прокси не отвечает.")
                                              : String(localized: "После смены адреса прокси не отвечает: \(why)")
        case .offline: String(localized: "Нет интернета — сменить адрес не удалось.")
        case .proxyGone: String(localized: "Прокси удалён.")
        case .declined: String(localized: "Адрес не меняли: запрос по ссылке не отправлен.")
        }
    }

    static func text(_ r: Refusal) -> String {
        switch r {
        case .wait: String(localized: "Поставщик просит подождать: адрес меняли слишком недавно. Попробуйте через минуту-две.")
        case .denied: String(localized: "Поставщик не принял ссылку смены адреса: ключ неверный или срок прокси вышел. Проверьте ссылку в карточке прокси.")
        case .notFound: String(localized: "Ссылка смены адреса не найдена у поставщика. Проверьте её в карточке прокси.")
        case .server: String(localized: "У поставщика сбой — смена адреса сейчас не работает. Попробуйте позже.")
        case .redirect: String(localized: "Ссылка смены адреса уводит на другой сайт — Kaban туда не пошёл. Возьмите у поставщика прямую ссылку.")
        case .unreachable: String(localized: "Ссылка смены адреса не открылась: поставщик не ответил. Проверьте ссылку и интернет.")
        case .http(let code): String(localized: "Поставщик отказал в смене адреса (ответ \(code)).")
        }
    }

    /// Для тестов: забыть всё и вернуть настройки по умолчанию.
    func resetForTests() {
        running.values.forEach { $0.cancel() }
        running.removeAll(); lastRequest.removeAll()
        clock = Date.init
        forcedConsent = nil
        ask = { ProxyRotation.askDirect($0) }
        requester = { await ProxyRotation.request($0) }
        onStateChange = { ProxyRotation.redrawGatePages($0) }
        Self.minInterval = 30; Self.waits = [3, 4, 6, 8, 10]; Self.deadline = 45; Self.timeScale = 1
    }
}
