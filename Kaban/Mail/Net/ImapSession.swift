// Почта: сеанс IMAP — одно соединение с сервером. Ведёт метки команд, собирает непрошеные ответы, замечает прощание
// сервера (BYE), следит за временем и переводит ответы сервера в `MailError`. Пароль не попадает ни в ошибки, ни в журнал:
// слова сервера после входа проходят через `MailError(hiding:)`, команда входа в отладочную печать не выводится вовсе.
import Foundation

/// Сколько ждать сервер.
struct ImapTimeouts: Sendable {
    /// Соединение и приветствие, секунд.
    var connect: TimeInterval = 30
    /// Тишина сервера посреди команды (между кусками ответа), секунд.
    var command: TimeInterval = 60
}

/// Чем кончилось ожидание новых писем.
enum ImapIdleResult: Sendable, Equatable {
    /// В папке что-то изменилось (пришло письмо); число — сколько писем в папке теперь, если сервер сказал.
    case changed(exists: Int?)
    /// Время вышло или ожидание остановили (`stopIdle`): изменений не было.
    case quiet
}

/// Перевод слов сервера в причину ошибки. Чистые функции: их читают тесты и таблица подсказок.
enum ImapErrors {
    /// При каких обстоятельствах сервер отказал.
    enum Moment: Sendable { case login, command, bye }

    /// Причина по словам и коду ответа. Тексты — Gmail, Яндекс, Mail.ru, Dovecot, Outlook.
    static func reason(code: String?, text: String, at moment: Moment) -> MailError.Reason {
        let t = text.lowercased(), code = code?.uppercased() ?? ""
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        // Нужен пароль приложения: Gmail «Application-specific password required», «Please log in via your web browser»;
        // Mail.ru «Application password is REQUIRED» (и то же латиницей по-русски); Яндекс «…use an app password».
        if has("application-specific password", "application password", "app password", "app-password", "apppassword",
               "parol prilozheniya", "пароль приложения", "via your web browser") || code == "WEBALERT" { return .needsAppPassword }
        // Яндекс не различает «неверный пароль» и «доступ выключен»: честнее сказать «не принял пароль», подсказку даст таблица сервиса.
        if has("invalid credentials or imap is disabled") { return .wrongPassword }
        if has("not enabled for imap", "imap is disabled", "imap access is disabled", "imap disabled", "imap access disabled", "enable imap",
               "imap is not enabled", "доступ по imap") { return .imapDisabled }
        if has("too many", "rate limit", "ratelimit", "try again later", "exceeded", "temporarily blocked", "temporarily locked", "throttl")
            || ["LIMIT", "OVERQUOTA", "THROTTLED"].contains(code) { return .tooManyAttempts }
        if ["UNAVAILABLE", "INUSE", "SERVERBUG"].contains(code) || has("temporar", "unavailable", "shutting down", "timeout", "timed out", "autologout") {
            return .serverUnreachable
        }
        switch moment {
        case .login: return ["PRIVACYREQUIRED", "CONTACTADMIN"].contains(code) ? .other : .wrongPassword
        case .command: return .other
        case .bye: return .serverUnreachable
        }
    }

    /// Ошибка из ответа сервера. `hiding` — пароль и то, что рядом с ним: в пояснение они не попадут.
    static func error(_ response: ImapResponse, at moment: Moment, hiding secrets: [String] = []) -> MailError {
        let code = response.code?.name
        let text = [code.map { "[\($0)]" }, response.text.isEmpty ? nil : response.text].compactMap { $0 }.joined(separator: " ")
        // Отказ на BAD при входе — не про пароль: сервер не понял команду.
        let moment: Moment = moment == .login && response.status == .bad ? .command : moment
        return MailError(reason(code: code, text: response.text, at: moment), detail: text.isEmpty ? response.status?.rawValue : text, hiding: secrets)
    }
}

/// Сеанс с сервером. Одна команда за раз: вторая, пока идёт первая, получает ошибку (кроме `stopIdle`).
/// Любая ошибка сети или разбора закрывает соединение; дальше нужен новый сеанс.
actor ImapSession {
    private let transport: any MailTransport
    private let timeouts: ImapTimeouts
    private let log: (@Sendable (String) -> Void)?
    private var parser: ImapParser
    private var counter = 0
    private var busy = false
    private var opened = false
    private var closed = false
    /// Идёт ожидание писем: сервер ответил «+» на команду ожидания.
    private var idling = false
    /// Ожидание просили закончить (срок вышел, `stopIdle`, пришло письмо).
    private var stopRequested = false
    private var doneSent = false
    private var secrets: [String] = []
    private var unsolicited: [ImapResponse] = []

    /// Возможности сервера заглавными буквами (`IDLE`, `AUTH=PLAIN`, `LOGINDISABLED`).
    private(set) var capabilities: Set<String> = []
    /// Вход выполнен.
    private(set) var isLoggedIn = false
    /// Слова, которыми сервер попрощался (BYE), если попрощался.
    private(set) var farewell: String?

    /// - Parameter log: отладочная печать (имена команд и состояния ответов). Команда входа и её доводы сюда не попадают.
    init(transport: any MailTransport, timeouts: ImapTimeouts = ImapTimeouts(), limits: ImapParser.Limits = ImapParser.Limits(),
         log: (@Sendable (String) -> Void)? = nil) {
        self.transport = transport
        self.timeouts = timeouts
        self.log = log
        self.parser = ImapParser(limits: limits)
        self.maxResponses = limits.responses
    }

    /// Сколько ответов без метки принимается на одну команду: сервер, который шлёт их без конца, не съест память.
    private let maxResponses: Int

    // MARK: Открытые действия

    /// Соединиться, принять приветствие и узнать возможности сервера.
    func connect() async throws {
        try begin()
        defer { busy = false }
        guard !opened else { return }
        do {
            let transport = transport
            try await Self.limited(timeouts.connect) { try await transport.open() }
            opened = true
            let hello = try await readResponse(timeout: timeouts.connect)
            if hello.status == .bye { farewell = hello.text; throw ImapErrors.error(hello, at: .bye) }
            guard hello.isUntagged, hello.status == .ok || hello.status == .preauth else { throw MailError(.parseFailed, detail: "unexpected greeting") }
            if hello.status == .preauth { isLoggedIn = true }
            if !noteCapabilities(hello.code) { try await refreshCapabilities() }
        } catch {
            throw await fail(error)
        }
    }

    /// Войти. Способ выбирается сам: LOGIN, а где он запрещён — AUTHENTICATE PLAIN. После отказа сеанс остаётся открытым,
    /// но повторять вход не нужно: сервис сочтёт это подбором пароля.
    func login(user: String, password: MailSecret) async throws {
        try begin()
        defer { busy = false }
        guard !isLoggedIn else { return }
        secrets = [password.reveal, Data(("\0" + user + "\0" + password.reveal).utf8).base64EncodedString(),
                   ImapCommand.quoted(password.reveal).map { String(decoding: $0.dropFirst().dropLast(), as: UTF8.self) } ?? ""]
        let command: ImapCommand
        if !capabilities.contains("LOGINDISABLED") { command = .login(user: user, password: password) }
        else if capabilities.contains("AUTH=PLAIN") { command = .authenticatePlain(user: user, password: password) }
        else { throw MailError(.other, detail: "server does not allow password login") }
        let (done, others) = try await run(command, at: .login)
        isLoggedIn = true
        keep(others)
        if !noteCapabilities(done.code), !others.contains(where: { noteCapabilities($0) }) { try await refreshCapabilities() }
    }

    /// Папки ящика.
    func listFolders() async throws -> [ImapFolder] {
        try begin()
        defer { busy = false }
        let (_, others) = try await run(.list)
        keep(others.filter { ImapFolder($0) == nil })
        return others.compactMap(ImapFolder.init)
    }

    /// Открыть папку только на просмотр (сервер ничего не меняет, отметки «прочитано» не ставятся).
    func examine(_ folder: String) async throws -> ImapFolderState {
        try begin()
        defer { busy = false }
        let (_, others) = try await run(.examine(folder))
        var state = ImapFolderState()
        for r in others {
            if let (n, _) = r.numbered("EXISTS") { state.exists = Int(clamping: n) }
            else if r.code?.name == "UIDVALIDITY", let n = r.code?.values.first?.number { state.uidValidity = UInt32(clamping: n) }
            else if r.code?.name == "UIDNEXT", let n = r.code?.values.first?.number { state.uidNext = UInt32(clamping: n) }
        }
        return state
    }

    /// Номера писем (UID) открытой папки, принятых не раньше дня `since`, по возрастанию.
    func uidSearch(since: Date) async throws -> [UInt32] {
        try begin()
        defer { busy = false }
        let (_, others) = try await run(.uidSearch(since: since))
        keep(others.filter { $0.data("SEARCH") == nil })
        return others.compactMap { $0.data("SEARCH") }.flatMap { $0 }.compactMap { $0.number.flatMap(UInt32.init(exactly:)) }.sorted()
    }

    /// Прочитать письма открытой папки. Пустой набор — пустой ответ без обращения к серверу.
    func fetch(_ uids: ImapUIDSet, _ items: [ImapFetchItem]) async throws -> [ImapFetched] {
        try begin()
        defer { busy = false }
        guard !uids.isEmpty else { return [] }
        guard let command = ImapCommand.uidFetch(uids, items) else { throw MailError(.other, detail: "bad fetch request") }
        let (_, others) = try await run(command)
        keep(others.filter { $0.numbered("FETCH") == nil })
        return others.compactMap(ImapFetched.init)
    }

    /// Письмо целиком, как лежит на сервере; `nil` — письма с таким номером нет.
    func fetchMessage(uid: UInt32) async throws -> Data? {
        try await fetch(ImapUIDSet([uid]), [.whole]).first { $0.uid == uid && $0.whole != nil }?.whole
    }

    /// Ждать новых писем в открытой папке не дольше `seconds` (сервер сам сообщит). Раньше срока остановит `stopIdle`.
    func idle(for seconds: TimeInterval) async throws -> ImapIdleResult {
        try begin()
        defer { busy = false; idling = false; stopRequested = false }
        guard capabilities.contains("IDLE") else { throw MailError(.other, detail: "server has no IDLE") }
        do {
            stopRequested = false
            let tag = try await send(.idle)
            var result = ImapIdleResult.quiet
            let timer = Task { [weak self] in
                try await Task.sleep(for: .seconds(max(seconds, 0)))
                await self?.stopIdle()
            }
            defer { timer.cancel() }
            while true {
                // Срок ожидания стережёт таймер (он шлёт DONE); здесь — только страховка от сервера, который замолчал совсем.
                let r = try await readResponse(timeout: seconds + timeouts.command)
                if r.kind == .continuation {
                    idling = true
                    await sendDoneIfAsked()
                    continue
                }
                if r.kind == .tagged(tag) {
                    guard r.status == .ok else { throw ImapErrors.error(r, at: .command) }
                    return result
                }
                try check(r, saying: false)
                if let (n, _) = r.numbered("EXISTS") { result = .changed(exists: Int(clamping: n)) }
                else if r.numbered("RECENT") != nil || r.numbered("FETCH") != nil, result == .quiet { result = .changed(exists: nil) }
                else { keep([r]) }
                if result != .quiet { await stopIdle() }
            }
        } catch {
            throw await fail(error)
        }
    }

    /// Закончить ожидание раньше срока; вне ожидания ничего не делает.
    func stopIdle() async {
        guard busy else { return }
        stopRequested = true
        await sendDoneIfAsked()
    }

    /// Строка конца ожидания уходит один раз и только после того, как сервер начал ждать.
    private func sendDoneIfAsked() async {
        guard stopRequested, idling, !doneSent, !closed else { return }
        doneSent = true
        try? await transport.write(ImapCommand.doneLine)
    }

    /// «Пустая» команда: проверить, что соединение живо.
    func noop() async throws {
        try begin()
        defer { busy = false }
        keep(try await run(.noop).others)
    }

    /// Попрощаться и закрыть соединение. Ошибок не бросает.
    func logout() async {
        if opened, !closed, !busy {
            busy = true
            _ = try? await run(.logout, farewellIsFine: true)
            busy = false
        }
        await close()
    }

    /// Закрыть соединение без прощания.
    func close() async {
        closed = true
        await transport.close()
    }

    /// Забрать накопленные непрошеные ответы сервера (не больше 200 последних).
    func takeUnsolicited() -> [ImapResponse] {
        defer { unsolicited = [] }
        return unsolicited
    }

    // MARK: Внутреннее

    private func begin() throws {
        guard !closed else { throw MailError(.serverUnreachable, detail: farewell ?? "connection is closed") }
        guard !busy else { throw MailError(.other, detail: "session is busy") }
        busy = true
    }

    private func keep(_ responses: [ImapResponse]) {
        unsolicited.append(contentsOf: responses)
        if unsolicited.count > 200 { unsolicited.removeFirst(unsolicited.count - 200) }
    }

    @discardableResult
    private func noteCapabilities(_ code: ImapCode?) -> Bool {
        guard let code, code.name == "CAPABILITY" else { return false }
        capabilities = Set(code.values.compactMap(\.word))
        return true
    }

    private func noteCapabilities(_ response: ImapResponse) -> Bool {
        guard let words = response.data("CAPABILITY") else { return false }
        capabilities = Set(words.compactMap(\.word))
        return true
    }

    private func refreshCapabilities() async throws {
        let (_, others) = try await run(.capability)
        for r in others where !noteCapabilities(r) { keep([r]) }
    }

    /// Отправить команду: метка, части, между частями — ожидание «+». Возвращает метку.
    /// Если сервер ответил состоянием раньше, чем принял все части, оно остаётся первым в очереди разбора.
    private func send(_ command: ImapCommand) async throws -> String {
        counter += 1
        let tag = "K" + String(counter)
        doneSent = false
        if !command.isSecret { log?("> \(tag) \(command.name)") }
        for (i, part) in command.parts.enumerated() {
            var line = i == 0 ? Data((tag + " ").utf8) : Data()
            line.append(part)
            let last = i == command.parts.count - 1
            // Часть с литералом кончается на «{N}»: перевод строки — сразу за ним, сами байты — после «+».
            line.append(Data("\r\n".utf8))
            try await transport.write(line)
            if !last {
                let r = try await readResponse(timeout: timeouts.command)
                guard r.kind == .continuation else {
                    pushedBack = r
                    return tag
                }
            }
        }
        return tag
    }

    private var pushedBack: ImapResponse?

    /// Выполнить команду до ответа с её меткой. Отказ сервера — `MailError`; сбой сети или разбора закрывает соединение.
    private func run(_ command: ImapCommand, at moment: ImapErrors.Moment = .command, farewellIsFine: Bool = false) async throws -> (done: ImapResponse, others: [ImapResponse]) {
        do {
            let tag = try await send(command)
            var others: [ImapResponse] = []
            while true {
                let r = try await readResponse(timeout: timeouts.command)
                if r.kind == .tagged(tag) {
                    if !command.isSecret { log?("< \(tag) \(r.status?.rawValue ?? "?")") }
                    guard r.status == .ok else { throw Refusal(error: ImapErrors.error(r, at: moment, hiding: secrets)) }
                    return (r, others)
                }
                try check(r, saying: farewellIsFine, at: moment)
                if r.kind != .continuation { others.append(r) }
                if others.count > maxResponses { throw MailError(.parseFailed, detail: "too many replies to one command") }
            }
        } catch let refusal as Refusal {
            throw refusal.error   // сервер отказал, но соединение живо
        } catch {
            throw await fail(error)
        }
    }

    /// Отказ сервера на команду: соединение после него остаётся рабочим.
    private struct Refusal: Error { let error: MailError }

    /// Прощание сервера и неразобранная строка обрывают команду.
    private func check(_ r: ImapResponse, saying farewellIsFine: Bool, at moment: ImapErrors.Moment = .command) throws {
        if r.kind == .unparsed { throw MailError(.parseFailed, detail: "server reply is not IMAP", hiding: secrets) }
        if r.isUntagged, r.status == .bye {
            farewell = r.text
            if !farewellIsFine {
                let reason = ImapErrors.reason(code: r.code?.name, text: r.text, at: .bye)
                throw MailError(reason, detail: "BYE " + r.text, hiding: secrets)
            }
        }
    }

    /// Очередной ответ сервера: из уже принятых байт или из сети.
    private func readResponse(timeout: TimeInterval) async throws -> ImapResponse {
        if let r = pushedBack { pushedBack = nil; return r }
        while true {
            if let r = try parser.next() { return r }
            let transport = transport
            let data = try await Self.limited(timeout) { try await transport.read(upTo: 64 * 1024) }
            guard !data.isEmpty else {
                throw MailError(.serverUnreachable, detail: farewell.map { "BYE " + $0 } ?? (parser.pending > 0 ? "connection closed in the middle of a reply" : "connection closed"), hiding: secrets)
            }
            parser.feed(data)
        }
    }

    /// Сбой: закрыть соединение и привести ошибку к `MailError`.
    private func fail(_ error: any Error) async -> MailError {
        await close()
        if let e = error as? MailError { return MailError(e.reason, detail: e.detail, hiding: secrets) }
        if error is CancellationError { return MailError(.other, detail: "cancelled") }
        return MailError(.serverUnreachable, detail: "connection failed")
    }

    /// Действие с пределом времени: не уложилось — отменяется (транспорт обязан прервать ожидание) и бросается ошибка.
    private static func limited<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw MailError(.serverUnreachable, detail: "server did not answer in time")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw MailError(.serverUnreachable, detail: "no answer") }
            return first
        }
    }
}

extension ImapSession {
    /// Открыть сеанс ящика целиком: путь (`MailConnect`: прокси профиля или отказ), соединение, приветствие, вход.
    /// При любой ошибке соединение закрыто.
    static func open(_ box: MailBox, password: MailSecret, connect: MailConnect, timeouts: ImapTimeouts = ImapTimeouts()) async throws -> ImapSession {
        let session = ImapSession(transport: try await connect(box), timeouts: timeouts)
        do {
            try await session.connect()
            try await session.login(user: box.loginName, password: password)
            return session
        } catch {
            await session.close()
            throw error
        }
    }
}
