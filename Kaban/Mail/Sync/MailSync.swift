// Почта: один проход по ящику — вход, «Входящие» и «Спам» только на просмотр, новые письма за 30 дней в хранилище.
// Сеть здесь не выбирается: соединение даёт `MailConnect` (правило `MailProxy`: прокси профиля или согласие «напрямую»).
// Пароль приходит параметром на время входа и нигде не остаётся.
import Foundation

/// Что сделал проход.
struct MailSyncReport: Sendable, Equatable {
    /// Сколько заголовков записано.
    var saved = 0
    /// Сколько писем пропало с сервера и убрано из кэша.
    var removed = 0
    /// У скольких папок сменилось поколение (кэш сброшен).
    var resets = 0
    /// Сколько папок прочитано.
    var folders = 0

    var hasChanges: Bool { saved > 0 || removed > 0 || resets > 0 }
}

/// Окружение прохода: хранилище, соединение, «сейчас».
struct MailSyncEnv: Sendable {
    var door: MailSyncDoor
    var connect: MailConnect
    var now: @Sendable () -> Date
    var timeouts = ImapTimeouts()
    /// Ящик ещё в списке? Спрашивается перед каждой записью на диск: проход по уже удалённому ящику ничего не пишет.
    var alive: @Sendable (UUID) async -> Bool = { _ in true }

    init(door: MailSyncDoor, connect: @escaping MailConnect, now: @escaping @Sendable () -> Date = { Date() }, timeouts: ImapTimeouts = ImapTimeouts()) {
        (self.door, self.connect, self.now, self.timeouts) = (door, connect, now, timeouts)
    }
}

/// Сервер не умеет постоянное ожидание писем (IDLE): ящик читается только обходом.
struct MailNoIdleError: Error {}

/// Где в письме текст — по строению письма (BODYSTRUCTURE).
struct MailTextShape: Sendable, Equatable {
    /// Имя части для чтения: `TEXT` у простого письма, `1`, `1.2` — у составного.
    var section: String
    var isHTML: Bool
    var charset: String?
    var encoding: String?
}

enum MailSync {
    /// Заголовки читаются пачками.
    static let batch = 50
    /// Сколько байт начала текста читать у свежего письма.
    static let plainBytes = 4096
    static let htmlBytes = 16384
    static let day: TimeInterval = 86400

    /// С какого дня искать письма: 30 дней и сутки запаса (сервер сравнивает только день, по Гринвичу).
    static func searchStart(_ now: Date) -> Date { now.addingTimeInterval(-Double(MailRules.historyDays + 1) * day) }
    /// Письма старше этого не сохраняются.
    static func keepStart(_ now: Date) -> Date { now.addingTimeInterval(-Double(MailRules.historyDays) * day) }

    // MARK: Проход

    /// Один проход по ящику. Ошибка `MailError` — о ящике или связи; иная — о хранилище (состояние ящика не меняет).
    static func pass(_ box: MailBox, password: MailSecret, env: MailSyncEnv) async throws -> MailSyncReport {
        let s = try await ImapSession.open(box, password: MailCheck.loginSecret(password, box: box), connect: env.connect, timeouts: env.timeouts)
        do {
            var report = MailSyncReport()
            let names = pickFolders(try await s.listFolders())
            guard let inbox = names[.inbox] else { throw MailError(.other, detail: "no inbox folder") }
            try await folder(.inbox, inbox, box: box, session: s, env: env, report: &report)
            if let spam = names[.spam] {
                do {
                    try await folder(.spam, spam, box: box, session: s, env: env, report: &report)
                } catch let e as MailError where e.reason == .other {
                    // Сервер отказал в папке спама (её нет, она закрыта): «Входящие» прочитаны, ящик рабочий.
                }
            }
            await s.logout()
            return report
        } catch {
            await s.close()
            throw error
        }
    }

    /// «Входящие» и «Спам» среди папок сервера. Сначала общее правило сеанса; чего оно не нашло — по именам,
    /// раскодированным полной раскодировкой `MailFolderName`.
    static func pickFolders(_ folders: [ImapFolder]) -> [MailFolder: String] {
        var out = ImapFolders.pick(folders)
        let usable = folders.filter(\.isSelectable)
        if out[.inbox] == nil, let f = usable.first(where: { MailFolderName.decode($0.name).lowercased() == "inbox" }) { out[.inbox] = f.name }
        if out[.spam] == nil {
            let spam = usable.first { f in
                guard f.name != out[.inbox] else { return false }
                let full = MailFolderName.decode(f.name).lowercased()
                let leaf = f.delimiter.flatMap { d in d.isEmpty ? nil : full.components(separatedBy: d).last } ?? full
                return ImapFolders.spamNames.contains(leaf) || ImapFolders.spamNames.contains(full)
            }
            if let spam { out[.spam] = spam.name }
        }
        return out
    }

    /// Перед записью на диск: проход не оборван (сменился путь ящика) и ящик не удалён. Иначе — отмена, без записи.
    private static func stillWanted(_ box: UUID, _ env: MailSyncEnv) async throws {
        try Task.checkCancellation()
        guard await env.alive(box) else { throw CancellationError() }
    }

    private static func folder(_ folder: MailFolder, _ name: String, box: MailBox, session s: ImapSession, env: MailSyncEnv,
                               report: inout MailSyncReport) async throws {
        let state = try await s.examine(name)
        let now = env.now()
        var cursor: MailFolderCursor
        if let old = try await env.door.cursor(box: box.id, folder: folder), old.uidValidity == state.uidValidity {
            cursor = old
        } else {
            // Папку читаем впервые или у неё сменилось поколение: прежние номера писем недействительны, кэш папки сбрасывается.
            cursor = MailFolderCursor(box: box.id, folder: folder, serverName: name, uidValidity: state.uidValidity)
            try await stillWanted(box.id, env)
            if try await env.door.saveCursor(cursor) { report.resets += 1 }
        }
        cursor.serverName = name
        report.folders += 1

        let onServer = try await s.uidSearch(since: searchStart(now))
        // Чего на сервере за окно больше нет — убрать из кэша.
        let known = try await env.door.knownUIDs(box: box.id, folder: folder, uidValidity: state.uidValidity)
        var gone = known.subtracting(onServer)
        if !gone.isEmpty, state.exists > 0 {
            // Поиск мог ответить пусто или не полностью (сбой сервера, обрезанный ответ), а закладка уже наверху — стёртое
            // из списка письмо не вернулось бы. Поэтому спрашиваем сами письма: стирается только то, чего на сервере нет.
            // Письма, которые просто вышли за 30 дней, уберёт суточная уборка по возрасту.
            let stillThere = try await s.fetch(ImapUIDSet(gone.sorted()), [.size])
            gone.subtract(stillThere.map(\.uid))
        }
        if !gone.isEmpty {
            try await stillWanted(box.id, env)
            try await env.door.remove(gone.sorted().map { MailMessageKey(box: box.id, folder: folder, uidValidity: state.uidValidity, uid: $0) })
            report.removed += gone.count
        }

        let fresh = onServer.filter { $0 > cursor.highestUID }
        var start = 0
        while start < fresh.count {
            let chunk = Array(fresh[start..<min(start + batch, fresh.count)])
            start += chunk.count
            var fetched = try await s.fetch(ImapUIDSet(chunk), [.envelope, .size, .internalDate, .bodyStructure])
            // Сервер отдал не всю пачку — недостающее спрашиваем ещё раз, иначе закладка перешагнёт письмо навсегда.
            let got = Set(fetched.map(\.uid))
            let missing = chunk.filter { !got.contains($0) }
            if !missing.isEmpty { fetched += try await s.fetch(ImapUIDSet(missing), [.envelope, .size, .internalDate, .bodyStructure]) }
            var headers: [MailHeader] = []
            var shapes: [UInt32: MailTextShape] = [:]
            for f in fetched where chunk.contains(f.uid) {
                let h = header(f, key: MailMessageKey(box: box.id, folder: folder, uidValidity: state.uidValidity, uid: f.uid), now: now)
                guard h.date >= keepStart(now) else { continue }
                headers.append(h)
                if h.date >= now.addingTimeInterval(-day), let shape = textShape(f.bodyStructure) { shapes[f.uid] = shape }
            }
            try await previews(&headers, shapes, session: s)
            try await stillWanted(box.id, env)
            if !headers.isEmpty { try await env.door.save(headers) }
            report.saved += headers.count
            cursor.highestUID = max(cursor.highestUID, chunk.last ?? 0)
            cursor.syncedAt = now
            try await env.door.saveCursor(cursor)
        }
        if fresh.isEmpty {
            try await stillWanted(box.id, env)
            cursor.syncedAt = now
            try await env.door.saveCursor(cursor)
        }
    }

    /// Начало текста и код или ссылка у писем за последние сутки: читается только начало текстовой части, без отметки «прочитано».
    private static func previews(_ headers: inout [MailHeader], _ shapes: [UInt32: MailTextShape], session s: ImapSession) async throws {
        var groups: [String: [UInt32]] = [:]
        for (uid, shape) in shapes { groups[shape.section + (shape.isHTML ? " html" : ""), default: []].append(uid) }
        for (_, uids) in groups.sorted(by: { $0.key < $1.key }) {
            guard let first = uids.first, let shape = shapes[first] else { continue }
            let fetched: [ImapFetched]
            do {
                fetched = try await s.fetch(ImapUIDSet(uids.sorted()), [.part(shape.section, first: shape.isHTML ? htmlBytes : plainBytes)])
            } catch let e as MailError where e.reason == .other {
                continue   // сервер не отдал часть: письмо остаётся без начала текста, оно появится при открытии
            }
            for f in fetched {
                guard let i = headers.firstIndex(where: { $0.uid == f.uid }), let own = shapes[f.uid], let raw = f.parts[own.section.uppercased()] else { continue }
                let text = decode(raw, own)
                let plain = own.isHTML ? MailHtmlSafe.text(fromHTML: text) : text
                headers[i].preview = preview(plain)
                headers[i].found = MailCodeFinder.find(subject: headers[i].subject, plain: own.isHTML ? nil : text, html: own.isHTML ? text : nil)
            }
        }
    }

    // MARK: Разбор ответа сервера

    /// Заголовок письма из конверта: тема и имя отправителя раскодируются (закодированные слова, сырые русские байты).
    static func header(_ f: ImapFetched, key: MailMessageKey, now: Date) -> MailHeader {
        func address(_ a: ImapEnvelopeAddress) -> MailAddress {
            MailAddress(name: a.name.map { MailHeaderWords.decode($0) } ?? "", address: a.address)
        }
        let e = f.envelope
        let date = f.internalDate ?? e?.date.flatMap { MailHeaderWords.date($0) } ?? now
        return MailHeader(key: key, from: e?.from.first.map(address) ?? MailAddress(address: ""), to: (e?.to ?? []).map(address),
                          subject: e?.subject.map { MailHeaderWords.decode($0) } ?? "", date: date, size: f.size ?? 0,
                          hasAttachments: f.hasAttachments)
    }

    /// Первая текстовая часть письма: простой текст, а если его нет — HTML. Вложенные файлы и письма пропускаются.
    static func textShape(_ structure: ImapValue?) -> MailTextShape? {
        guard let list = structure?.list else { return nil }
        var found: [MailTextShape] = []
        collect(list, path: [], into: &found, depth: 0)
        return found.first { !$0.isHTML } ?? found.first
    }

    private static func collect(_ part: [ImapValue], path: [Int], into found: inout [MailTextShape], depth: Int) {
        guard depth < 16, found.count < 32, let first = part.first else { return }
        if first.list != nil {   // составная часть: сначала дети, потом вид
            for (i, child) in part.enumerated() {
                guard let inner = child.list else { break }
                collect(inner, path: path + [i + 1], into: &found, depth: depth + 1)
            }
            return
        }
        guard part.count >= 7, first.text?.lowercased() == "text", let subtype = part[1].text?.lowercased(), subtype == "plain" || subtype == "html" else { return }
        // Текстовый файл-вложение — не текст письма.
        if part.dropFirst(7).contains(where: { $0.list?.first?.text?.lowercased() == "attachment" }) { return }
        var charset: String?
        if let params = part[2].list {
            var i = 0
            while i + 1 < params.count {
                if params[i].text?.lowercased() == "charset" { charset = params[i + 1].text }
                i += 2
            }
        }
        let section = path.isEmpty ? "TEXT" : path.map(String.init).joined(separator: ".")
        found.append(MailTextShape(section: section, isHTML: subtype == "html", charset: charset, encoding: part[5].text))
    }

    /// Байты части в текст: кодировка передачи, затем набор знаков. Обрезанный хвост (половина знака) убирается.
    static func decode(_ raw: Data, _ shape: MailTextShape) -> String {
        var text = MailCharset.decode(MimeDecode.decode(raw, transferEncoding: shape.encoding), charset: shape.charset)
        while text.hasSuffix("\u{FFFD}") { text.removeLast() }
        return text
    }

    /// Начало текста одной строкой.
    static func preview(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(line.prefix(MailRules.previewLength))
    }

    // MARK: Тело письма по запросу

    /// Скачать письмо целиком, сохранить и дописать в заголовок код, ссылку и начало текста, найденные по полному тексту.
    static func fetchBody(_ key: MailMessageKey, box: MailBox, password: MailSecret, env: MailSyncEnv) async throws -> Data {
        guard let cursor = try await env.door.cursor(box: key.box, folder: key.folder), cursor.uidValidity == key.uidValidity,
              try await env.door.header(key) != nil else {
            throw MailError(.other, detail: "message is no longer in the list")
        }
        let s = try await ImapSession.open(box, password: MailCheck.loginSecret(password, box: box), connect: env.connect, timeouts: env.timeouts)
        let data: Data
        do {
            let state = try await s.examine(cursor.serverName)
            guard state.uidValidity == key.uidValidity else { throw MailError(.other, detail: "folder was rebuilt on server") }
            guard let got = try await s.fetchMessage(uid: key.uid) else {
                try await env.door.remove([key])
                throw MailError(.other, detail: "message is gone from server")
            }
            data = got
            await s.logout()
        } catch {
            await s.close()
            throw error
        }
        try await stillWanted(key.box, env)
        try await storeBody(data, key: key, door: env.door)
        return data
    }

    /// Порядок записи: заголовок уже есть, затем тело, затем дополненный заголовок.
    static func storeBody(_ data: Data, key: MailMessageKey, door: MailSyncDoor) async throws {
        guard var h = try await door.header(key) else { throw MailError(.other, detail: "message is no longer in the list") }
        try await door.saveBody(data, for: key)
        let message = MimeTree.parse(data)
        let found = message.found()
        let before = h
        if let code = found.code { h.found.code = code }
        if let link = found.link { h.found.link = link }
        if h.preview.isEmpty { h.preview = preview(message.displayText) }
        if h != before { try await door.save([h]) }
    }

    // MARK: Постоянное ожидание

    /// Держать ожидание писем во «Входящих» на готовом сеансе: каждые `wait()` секунд ожидание открывается заново,
    /// о новом письме сообщает `onChange`. Кончается, когда `keepGoing` ответит «нет», при отмене или ошибке связи.
    static func watch(_ s: ImapSession, wait: @Sendable () -> TimeInterval, keepGoing: @Sendable () async -> Bool,
                      onChange: @Sendable () async -> Void) async throws {
        do {
            guard await s.capabilities.contains("IDLE") else { throw MailNoIdleError() }
            _ = try await s.examine("INBOX")
            while await keepGoing(), !Task.isCancelled {
                if case .changed = try await s.idle(for: wait()) { await onChange() }
            }
            await s.logout()
        } catch {
            await s.close()
            throw error
        }
    }
}
