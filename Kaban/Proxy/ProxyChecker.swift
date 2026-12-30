// Проверка прокси: живой ли, адрес, страна, часовой пояс, задержка.
import Foundation
import os

struct ProxyCheckResult: Equatable, Sendable {
    var ip = ""
    var country = ""
    var countryCode = ""
    var city = ""
    var timezone = ""
    var lat: Double?
    var lon: Double?
    var latencyMs = 0
}

enum ProxyCheckError: LocalizedError {
    case auth, noPassword, passwordMissing, http(Int), badAnswer, network(String)
    /// У этого Mac нет интернета: прокси тут ни при чём, «не отвечает» ему не ставим.
    case offline
    /// Проверку позвали без прокси. Проверять «без прокси» нельзя: запрос ушёл бы с адреса этого Mac.
    case noProxy
    var errorDescription: String? {
        switch self {
        case .offline: String(localized: "Нет интернета")
        case .noProxy: String(localized: "Прокси не задан")
        case .auth: String(localized: "Прокси не принял логин или пароль")
        // Что нажать, говорит совет (`ProxyTrouble.advice`) и кнопка «Изменить…» рядом — в причине этого нет.
        case .noPassword: String(localized: "Прокси просит пароль, а он не задан")
        case .passwordMissing: String(localized: "Пароль прокси не найден в Связке ключей")
        case .http(let c): String(localized: "Прокси ответил ошибкой \(c)")
        case .badAnswer: String(localized: "Не удалось узнать IP и страну прокси")
        case .network(let m): m
        }
    }
}

/// Проверка прокси: запрос к сервису GeoIP ЧЕРЕЗ прокси, без куки и кэша. Прямого пути нет.
enum ProxyChecker {
    /// Сервисы по очереди: если первый недоступен — второй. В тестах подменяется адресом стенда.
    nonisolated(unsafe) static var geoURLs: [URL] = [URL(string: "https://ipwho.is/")!, URL(string: "https://ipapi.co/json/")!]

    /// Сессия проверки: только через прокси. Без прокси её не бывает — параметр обязательный.
    static func session(proxy: ProxyEndpoint, timeout: TimeInterval = 15) -> URLSession {
        let cfg = configuration(timeout: timeout)
        cfg.proxyConfigurations = [proxy.makeConfiguration()]
        // Делегат отвечает на вопрос «логин/пароль прокси» сам: без него macOS показывает системное окно
        // «Требуется аутентификация прокси» со ссылкой в Системные настройки.
        return URLSession(configuration: cfg, delegate: ProxyAuthDelegate(proxy: proxy), delegateQueue: nil)
    }

    private static func configuration(timeout: TimeInterval) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 2
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpAdditionalHeaders = ["User-Agent": SafariIdentity.userAgent, "Accept": "application/json"]
        return cfg
    }

    /// Проверить прокси. Прокси обязателен: проверки «без прокси» нет — она ушла бы с адреса этого Mac.
    static func check(_ proxy: ProxyEndpoint) async throws -> ProxyCheckResult {
        // Без пароля прокси всё равно ответит «нужна авторизация» — не ходим в сеть зря.
        if proxy.passwordMissing { throw ProxyCheckError.passwordMissing }
        let s = session(proxy: proxy)
        defer { s.invalidateAndCancel() }
        let auth = s.delegate as? ProxyAuthDelegate
        var lastError: Error = ProxyCheckError.badAnswer
        for url in geoURLs {
            let start = Date()
            do {
                let (data, resp) = try await s.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 407 { throw ProxyCheckError.auth }
                guard (200..<300).contains(code) else { lastError = ProxyCheckError.http(code); continue }
                guard var r = parse(data) else { lastError = ProxyCheckError.badAnswer; continue }
                r.latencyMs = Int(Date().timeIntervalSince(start) * 1000)
                return r
            } catch let e as ProxyCheckError {
                if case .auth = e { throw e }
                lastError = e
            } catch {
                let meaning = failure(error, proxyRejected: auth?.proxyRejected == true, serverAsked: auth?.serverAsked == true,
                                      taskCancelled: Task.isCancelled)
                guard case ProxyCheckError.network = meaning else { throw meaning }
                lastError = meaning
            }
        }
        throw lastError
    }

    /// Что значит сбой запроса проверки. Сбой сети (`.network`) — пробуем следующий сервис; остальное — итог сразу.
    /// Отмена — только когда сняли саму задачу проверки. Запрос, который оборвали мы сами отказом на вопрос о логине
    /// (прокси или то, что стоит на его месте, ответило «401» вместо «407»), — не отмена, а «не принял логин или пароль»:
    /// иначе проверка кончалась бы без итога, и прокси оставался «рабочим» по старой отметке.
    static func failure(_ error: Error, proxyRejected: Bool, serverAsked: Bool, taskCancelled: Bool) -> Error {
        if taskCancelled, isCancellation(error) { return CancellationError() }
        // Прокси отверг логин или пароль (мы отменили повторный вопрос) — это «неверный пароль», а не сеть.
        if proxyRejected { return ProxyCheckError.auth }
        let ns = error as NSError
        if ns.code == NSURLErrorUserAuthenticationRequired { return ProxyCheckError.auth }
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorNotConnectedToInternet { return ProxyCheckError.offline }
        if isCancellation(error) {
            // Задача жива, а запрос «отменён»: его оборвали не мы снаружи. Спросили логин — отказ; иначе — прокси не ответил.
            return serverAsked ? ProxyCheckError.auth : ProxyCheckError.network(unknownReason)
        }
        return ProxyCheckError.network(humanize(error))
    }

    /// Понимает ответы ipwho.is и ipapi.co.
    static func parse(_ data: Data) -> ProxyCheckResult? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let ok = o["success"] as? Bool, !ok { return nil }
        if o["error"] as? Bool == true { return nil }
        guard let ip = o["ip"] as? String, !ip.isEmpty else { return nil }
        var r = ProxyCheckResult(ip: ip)
        r.country = (o["country"] as? String) ?? (o["country_name"] as? String) ?? ""
        r.countryCode = ((o["country_code"] as? String) ?? "").uppercased()
        r.city = (o["city"] as? String) ?? ""
        if let tz = o["timezone"] as? [String: Any] { r.timezone = (tz["id"] as? String) ?? "" } else { r.timezone = (o["timezone"] as? String) ?? "" }
        r.lat = (o["latitude"] as? Double) ?? (o["latitude"] as? NSNumber)?.doubleValue
        r.lon = (o["longitude"] as? Double) ?? (o["longitude"] as? NSNumber)?.doubleValue
        return r
    }

    /// Проверку отменили (задачу сняли): это не ответ прокси, и итогом проверки не считается. Из `check` такая ошибка
    /// выходит только при снятой задаче (`failure`).
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// Причина отказа словами. Текст системы человеку не показывается никогда: незнакомая ошибка — «Прокси не ответил»,
    /// а её область и код уходят в журнал (без адреса и без текста — в нём может оказаться что угодно).
    static func humanize(_ error: Error) -> String {
        let ns = error as NSError
        let cfNetworkDomain = "kCFErrorDomainCFNetwork"
        switch (ns.domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorTimedOut), (NSPOSIXErrorDomain, Int(ETIMEDOUT)):
            return String(localized: "Прокси не ответил вовремя")
        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSPOSIXErrorDomain, Int(ECONNREFUSED)), (NSPOSIXErrorDomain, Int(EHOSTUNREACH)):
            return cannotConnect
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            return hostNotFound
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet): return String(localized: "Нет интернета")
        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed): return secureFailure
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost), (NSPOSIXErrorDomain, Int(ECONNRESET)), (NSPOSIXErrorDomain, Int(EPIPE)):
            return String(localized: "Соединение оборвалось")
        // 310 — прокси HTTPS не пустил, 122 — SOCKS5 не принял логин и пароль (коды CFNetwork).
        case (NSURLErrorDomain, NSURLErrorUserAuthenticationRequired), (cfNetworkDomain, 310), (cfNetworkDomain, 122):
            return authRefused
        default:
            NSLog("Kaban: проверка прокси — незнакомая ошибка системы, область %@, код %ld", ns.domain, ns.code)
            return unknownReason
        }
    }

    // Причины, по которым подбор типа (`ProxyAutoType.verdict`) решает, пробовать ли другой тип.
    static var secureFailure: String { String(localized: "Ошибка защищённого соединения") }
    static var cannotConnect: String { String(localized: "Не удалось подключиться к прокси") }
    static var hostNotFound: String { String(localized: "Адрес не найден") }
    static var authRefused: String { String(localized: "Прокси не принял логин или пароль") }

    /// Причина, когда система сказала то, чего мы не знаем. Совет «Проверьте ещё раз…» к ней добавляет `ProxyTrouble`.
    static var unknownReason: String { String(localized: "Прокси не ответил") }

    /// Запрос ссылки смены адреса у поставщика прокси: НАПРЯМУЮ, с адреса этого Mac — единственный запрос раздела
    /// «Прокси» мимо прокси, и только по нажатию человека (почему так и что при этом видно — см. `ProxyRotation`).
    /// Без куки и кэша; перенаправление — только в пределах сайта поставщика; тело ответа не читается вовсе.
    /// Возвращает один лишь код ответа; nil — поставщик не ответил.
    static func requestAddressChange(_ url: URL) async -> Int? {
        let delegate = ProxyAuthDelegate(proxy: nil, redirectAllowed: { from, to in ProxyRotation.sameSite(from, to) })
        let session = URLSession(configuration: configuration(timeout: 15), delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (bytes, response) = try? await session.bytes(from: url) else { return nil }
        bytes.task.cancel()   // в теле может быть что угодно, и оно нам не нужно
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}

/// Ответ на вопросы авторизации у наших запросов через прокси профиля.
/// - Прокси спрашивает пароль впервые — отдаём логин и пароль из записи прокси.
/// - Они уже не подошли или их нет — отменяем; системное окно macOS не появляется никогда.
/// - Логин сайта (не прокси) этим запросам не нужен — тоже отменяем, без окон.
final class ProxyAuthDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let username: String
    let password: String
    private let rejected = OSAllocatedUnfairLock(initialState: false)
    /// Прокси не принял наши логин и пароль (или они не заданы).
    var proxyRejected: Bool { rejected.withLock { $0 } }
    private let asked = OSAllocatedUnfairLock(initialState: false)
    /// Логин спросил не прокси, а сервер («401»: Basic, Digest и др.), и мы отказали: запрос оборван нами.
    var serverAsked: Bool { asked.withLock { $0 } }
    /// Можно ли идти по перенаправлению (с какого адреса начали, куда ведут). nil — как обычно, идти.
    /// Нужен запросу значка сайта: чужой сервер не должен увести его на адреса этого Mac и местной сети.
    private let redirectAllowed: (@Sendable (_ from: URL?, _ to: URL?) -> Bool)?

    init(proxy: ProxyEndpoint?, redirectAllowed: (@Sendable (_ from: URL?, _ to: URL?) -> Bool)? = nil) {
        username = proxy?.username ?? ""
        password = proxy?.password ?? ""
        self.redirectAllowed = redirectAllowed
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let redirectAllowed else { completionHandler(request); return }
        completionHandler(redirectAllowed(task.originalRequest?.url, request.url) ? request : nil)
    }

    func decide(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        if space.isProxy() {
            if challenge.previousFailureCount == 0, !username.isEmpty, !password.isEmpty {
                return (.useCredential, URLCredential(user: username, password: password, persistence: .none))
            }
            rejected.withLock { $0 = true }
            return (.cancelAuthenticationChallenge, nil)
        }
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM,
             NSURLAuthenticationMethodNegotiate, NSURLAuthenticationMethodDefault:
            asked.withLock { $0 = true }
            return (.cancelAuthenticationChallenge, nil)
        default:
            return (.performDefaultHandling, nil)   // проверка сертификата сервера — как обычно
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (d, c) = decide(challenge)
        completionHandler(d, c)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (d, c) = decide(challenge)
        completionHandler(d, c)
    }
}

@MainActor
extension ProxyStore {
    /// Проверить прокси. Повторный вызов, пока идёт проверка того же прокси, ждёт её результат.
    /// Результат обновляет только поля состояния; прокси, удалённый за время проверки, не возвращается.
    /// Итог привязан к редакции подключения (`ProxyEndpoint`: вид, адрес, порт, логин, пароль), которую проверяли:
    /// подключение поправили, пока шла проверка, — ответ прежней редакции отбрасывается, нынешняя проверяется отдельно,
    /// и все ждавшие получают её итог.
    @discardableResult
    func check(_ id: UUID) async -> ProxyRecord? {
        if let running = checking[id] { return await running.value }
        guard proxy(id) != nil else { return nil }
        let task = Task { @MainActor [weak self] () -> ProxyRecord? in
            guard let self else { return nil }
            let record = await self.runCheck(id)
            // Отметка ставится до того, как ответ получат ждущие (ворота профиля читают её сразу после ответа).
            if Task.isCancelled { self.noteCheck(id, stopped: true) }
            return record
        }
        checking[id] = task
        noteCheck(id, stopped: false)
        // Сняли того, кто начал проверку («Остановить», удаление прокси), — снимается и она сама.
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if checking[id] == task { checking[id] = nil }
        return result
    }

    /// Снять идущие проверки этих прокси: запросы обрываются, состояние прокси остаётся каким было.
    func cancelChecks(_ ids: some Sequence<UUID>) {
        for id in ids { checking[id]?.cancel() }
    }

    /// Проверить подключение, подбирая тип, если так велит правило (`ProxyAutoType.plan`). Возвращает итог и тип,
    /// к которому он относится: ответивший, либо тот, на котором прокси внятно отказал (логин, код ошибки).
    func probe(_ ep: ProxyEndpoint, auto: Bool) async -> (outcome: Result<ProxyCheckResult, Error>, proto: ProxyProtocol) {
        var order = ProxyAutoType.plan(recorded: ep.proto, auto: auto)
        var first: Error?
        var i = 0
        while i < order.count {
            var attempt = ep
            attempt.proto = order[i]
            i += 1
            do { return (.success(try await checker(attempt)), attempt.proto) } catch {
                if Task.isCancelled || ProxyChecker.isCancellation(error) { return (.failure(error), ep.proto) }
                switch ProxyAutoType.verdict(error) {
                case .speaks: return (.failure(error), attempt.proto)
                case .dead: return (.failure(first ?? error), ep.proto)
                case .tryNext(let secure):
                    if first == nil { first = error }
                    // Тип назван явно, это HTTPS, и защищённое соединение не сложилось: один раз пробуем остальные.
                    if !auto, order.count == 1, secure { order += ProxyAutoType.afterSecureFailure(ep.proto) }
                }
            }
        }
        return (.failure(first ?? ProxyCheckError.badAnswer), ep.proto)
    }

    private func runCheck(_ id: UUID) async -> ProxyRecord? {
        var retried = false
        while true {
            // Записи прокси нет — проверять нечего. «Без прокси» проверка не идёт никогда: она ушла бы с адреса этого Mac.
            guard var ep = endpoint(id) else { return nil }
            // Проверку сняли («Остановить», прокси удалили): новых запросов нет, состояние прокси — каким было.
            if Task.isCancelled { return proxy(id) }
            let weather = ProxyCheckWeather.mark()
            let started = Date()
            // Все типы подряд — только на первой проверке и по просьбе человека («Проверить»). Автоматические
            // перепроверки (замена неответившего прокси, открытие профиля) идут одним записанным типом: втрое больше
            // соединений и ожидания им ни к чему.
            let asked = ProxyAutoType.asked.remove(id) != nil
            let auto = ProxyAutoType.isAuto(id) && (asked || proxy(id)?.lastStatus == "unchecked")
            let (outcome, proto) = await probe(ep, auto: auto)
            // Пока шёл запрос, подключение поправили (или прокси удалили): это ответ не того, что записано сейчас.
            guard endpoint(id) == ep else { retried = false; continue }
            // Ответил (или внятно отказал) другой тип — он и записывается; итог ниже относится уже к нему.
            if proto != ep.proto, !Task.isCancelled, setDetectedType(id, proto) {
                ep.proto = proto
                ProxyAutoType.found[id] = proto
            }
            if case .success = outcome { ProxyAutoType.clear([id]) }
            // Mac уснул или сменил сеть посреди проверки: прокси тут ни при чём. Один повтор, когда помеха улеглась;
            // сорвался и он — «не отвечает» всё равно не пишем (как при «нет интернета»), человек проверит ещё раз.
            if case .failure(let e) = outcome, Self.blamesNetwork(e), ProxyCheckWeather.disturbed(since: weather) {
                if retried { return recordCheck(id, started: started, outcome: .failure(ProxyCheckError.offline), of: ep) }
                retried = true
                await ProxyCheckWeather.settle(since: weather)
                continue
            }
            return recordCheck(id, started: started, outcome: outcome, of: ep)
        }
    }

    /// Неудача, в которой могла быть виновата сеть этого Mac. Отказ в логине, ответ прокси с ошибкой и отмена — нет.
    private static func blamesNetwork(_ error: Error) -> Bool {
        if ProxyChecker.isCancellation(error) { return false }
        guard let known = error as? ProxyCheckError else { return true }
        if case .network = known { return true }
        return false
    }

    /// Записать итог проверки прокси (обычной или после смены адреса) и сообщить воротам профилей.
    /// `checked` — подключение, через которое шла проверка. nil в ответ — прокси за это время удалили или его
    /// подключение сменили: итог относится не к нынешней записи и никуда не пишется, ворота о нём не узнают.
    /// nil и тогда, когда итог не записался в базу: прежняя запись — не ответ этой проверки.
    @discardableResult
    func recordCheck(_ id: UUID, started: Date, outcome: Result<ProxyCheckResult, Error>, of checked: ProxyEndpoint? = nil) -> ProxyRecord? {
        // За время запроса (до 30 секунд) прокси могли изменить или удалить — берём то, что есть сейчас.
        guard let current = proxy(id) else { return nil }
        if let checked, endpoint(id) != checked { return nil }
        let isMain = self === BrowserApp.shared.proxies
        // Нет интернета у этого Mac: состояние прокси не трогаем (иначе после обрыва сети «не отвечают» все).
        if case .failure(let e) = outcome, case ProxyCheckError.offline = e {
            if isMain { ProxyGate.shared.proxyChecked(id, offline: true) }
            return current
        }
        // Проверку отменили: прокси не отвечал и не отказывал — его состояние остаётся каким было.
        if case .failure(let e) = outcome, ProxyChecker.isCancellation(e) { return current }
        // Запоздавший ответ: уже записан итог попытки, которая началась позже (обычная проверка и смена адреса идут
        // независимо). Старый ответ затёр бы новый адрес и страну — не пишем его и ворота не трогаем.
        // Время записанной проверки «из будущего» (часы Mac перевели назад) порядком попыток не считается.
        if let last = current.lastCheckedAt, started < last, last <= Date() { return current }
        let updated = applyCheckResult(id) { r in
            r.lastCheckedAt = started
            switch outcome {
            case .success(let res):
                r.lastStatus = "ok"; r.lastError = ""
                r.lastIP = res.ip; r.lastCountry = Locale.current.localizedString(forRegionCode: res.countryCode) ?? res.country; r.lastCountryCode = res.countryCode
                r.lastCity = res.city; r.lastTimezone = res.timezone; r.lastLat = res.lat; r.lastLon = res.lon
                r.lastLatencyMs = res.latencyMs
            case .failure(let error):
                r.lastStatus = "fail"
                var e = error
                if case ProxyCheckError.auth = e, !current.username.isEmpty, !current.hasPassword { e = ProxyCheckError.noPassword }
                r.lastError = (e as? ProxyCheckError)?.errorDescription ?? ProxyChecker.humanize(e)
            }
        }
        if let updated, updated.lastStatus == "ok" {
            let moved = isMain && ProxyNotes.checked(updated, previous: current)
            if !moved, updated.lastCountryCode != current.lastCountryCode { ProxyAutoFit.dismissBars(proxy: id) }   // прежняя страна вернулась
            ProxyAutoFit.refit(proxy: updated, previous: current, moved: moved)
        }
        if isMain { ProxyGate.shared.proxyChecked(id, offline: false) }   // ворота профилей с этим прокси
        // База итог не приняла: в записи остался прежний («работает» часовой давности) — за ответ этой проверки
        // его выдавать нельзя, иначе смена адреса сочла бы прокси рабочим и перезагрузила страницы.
        guard updated != nil else { return nil }
        return proxy(id)
    }

    /// Проверка многих прокси, не больше 5 одновременно.
    ///
    /// Итоги приходят по одному, и каждый рассылает «прокси изменились». Чтобы пульт не перерисовывал таблицы на
    /// каждый итог (на 5000 профилей — 80 мс работы главного потока на итог), проверка нескольких прокси идёт как
    /// большая пачка (`ProfilesModel.beginBulk`): экран обновляется не чаще раза в `BulkRefresh.every`, в конце —
    /// итоговая перерисовка. Сами итоги и запись в базу те же: скобки касаются только перерисовки.
    func checkAll(_ ids: [UUID], progress: @escaping @MainActor (Int) -> Void = { _ in },
                  finished: @escaping @MainActor (UUID) -> Void = { _ in }) async {
        let bulk = self === BrowserApp.shared.proxies && ids.count > 1
        if bulk { ProfilesWindow.model.beginBulk() }
        defer { if bulk { ProfilesWindow.model.endBulk() } }
        let queue = CheckQueue(ids)
        let workers = (0..<min(5, ids.count)).map { _ in
            Task { @MainActor in
                while !Task.isCancelled, let id = queue.next() {
                    _ = await self.check(id)
                    queue.done += 1
                    finished(id)
                    progress(queue.done)
                }
            }
        }
        // Сняли того, кто ждёт пачку («Остановить проверку»), — ждущие в очереди не начинаются, идущие обрываются.
        await withTaskCancellationHandler { for w in workers { await w.value } } onCancel: { workers.forEach { $0.cancel() } }
    }

    /// «Сменить адрес по ссылке» из раздела «Прокси»: та же смена, что на странице ошибки (`ProxyRotation`).
    func changeIPReport(_ id: UUID) async -> (ok: Bool, text: String) {
        let outcome = await ProxyRotation.shared.rotate(id, in: self)
        return (outcome.isSuccess, ProxyRotation.text(outcome))
    }

    func line(_ r: ProxyRecord, withPassword: Bool) -> String {
        let pass = withPassword && r.hasPassword ? (secrets.get("proxy.\(r.id.uuidString)") ?? "") : ""
        let cred = r.username.isEmpty ? "" : "\(r.username)\(pass.isEmpty ? "" : ":\(pass)")@"
        // Без пароля — только сам адрес: в поле адреса могла попасть целая строка подключения с паролем.
        return "\(r.proto.rawValue)://\(cred)\(ProxyParser.withBrackets(withPassword ? r.host : r.openHost)):\(r.port)"
    }
}

@MainActor
private final class CheckQueue {
    private var items: [UUID]
    var done = 0
    init(_ ids: [UUID]) { items = ids.reversed() }
    func next() -> UUID? { items.popLast() }
}
