// Почта: команды IMAP, которые Kaban умеет отправлять, и разбор их ответов в простые значения.
// Список закрыт: проверка возможностей, вход, список папок, открытие папки ТОЛЬКО на просмотр, поиск и чтение писем,
// ожидание, «пустая» команда, выход. Команду можно собрать только функциями этого файла (у `ImapCommand` закрытый
// конструктор), а отправить — только через `ImapSession`: команд, которые что-то меняют на сервере, здесь нет,
// и сторож-тест читает исходники, чтобы они не появились.
import Foundation

/// Готовая к отправке команда. Собирается только здесь.
struct ImapCommand: Sendable {
    /// Имя для журнала (`UID FETCH`). Доводы в журнал не идут.
    let name: String
    /// Байты без метки и перевода строки. Частей больше одной — между ними нужно дождаться «+» от сервера.
    let parts: [Data]
    /// В команде пароль: в отладочную печать она не попадает вовсе, даже именем.
    let isSecret: Bool

    private init(_ name: String, _ parts: [Data], secret: Bool = false) { (self.name, self.parts, self.isSecret) = (name, parts, secret) }

    private init(_ name: String, text: String) { self.init(name, [Data(text.utf8)]) }

    static let capability = ImapCommand("CAPABILITY", text: "CAPABILITY")
    static let noop = ImapCommand("NOOP", text: "NOOP")
    static let logout = ImapCommand("LOGOUT", text: "LOGOUT")
    static let idle = ImapCommand("IDLE", text: "IDLE")
    /// Все папки ящика; особые пометки (`\Junk`) Gmail, Яндекс и Dovecot отдают в этом же ответе.
    static let list = ImapCommand("LIST", text: "LIST \"\" \"*\"")
    /// Конец ожидания: строка без метки.
    static let doneLine = Data("DONE\r\n".utf8)

    /// Вход именем и паролем. Обычные знаки идут в кавычках с экранированием, остальное (не ASCII, управляющие) — литералом.
    static func login(user: String, password: MailSecret) -> ImapCommand {
        ImapCommand("LOGIN", pieces(["LOGIN ", .string(user), " ", .string(password.reveal)]), secret: true)
    }

    /// Вход способом PLAIN — для серверов, где LOGIN запрещён (`LOGINDISABLED`).
    static func authenticatePlain(user: String, password: MailSecret) -> ImapCommand {
        let token = Data(("\0" + user + "\0" + password.reveal).utf8).base64EncodedData()
        return ImapCommand("AUTHENTICATE", [Data("AUTHENTICATE PLAIN".utf8), token], secret: true)
    }

    /// Открыть папку только на просмотр. Имя — как его отдал сервер (`ImapFolder.name`).
    static func examine(_ folder: String) -> ImapCommand {
        ImapCommand("EXAMINE", pieces(["EXAMINE ", .string(folder)]))
    }

    /// Номера писем (UID), принятых сервером не раньше этого дня (сервер сравнивает только дату, без времени).
    static func uidSearch(since: Date) -> ImapCommand {
        ImapCommand("UID SEARCH", text: "UID SEARCH SINCE " + ImapDates.day(since))
    }

    /// Прочитать письма. `nil` — читать нечего (пустой набор) или в запросе негодное имя части.
    static func uidFetch(_ uids: ImapUIDSet, _ items: [ImapFetchItem]) -> ImapCommand? {
        let words = items.compactMap(\.text)
        guard !uids.isEmpty, !items.isEmpty, words.count == items.count else { return nil }
        return ImapCommand("UID FETCH", text: "UID FETCH \(uids.text) (UID " + words.joined(separator: " ") + ")")
    }

    // MARK: Сборка доводов

    private enum Piece: ExpressibleByStringLiteral {
        case raw(String)
        case string(String)
        init(stringLiteral value: String) { self = .raw(value) }
    }

    /// Склеить команду; строка с необычными знаками становится литералом и делит команду на части.
    private static func pieces(_ list: [Piece]) -> [Data] {
        var parts = [Data()]
        for piece in list {
            switch piece {
            case .raw(let s): parts[parts.count - 1].append(Data(s.utf8))
            case .string(let s):
                if let quoted = quoted(s) {
                    parts[parts.count - 1].append(quoted)
                } else {
                    let bytes = Data(s.utf8)
                    parts[parts.count - 1].append(Data("{\(bytes.count)}".utf8))
                    parts.append(bytes)
                }
            }
        }
        return parts
    }

    /// Строка в кавычках с экранированием `\` и `"`; `nil` — в строке есть знаки, которым в кавычках нельзя.
    static func quoted(_ s: String) -> Data? {
        var out = Data([0x22])
        for b in s.utf8 {
            guard b >= 0x20, b < 0x7F else { return nil }
            if b == 0x22 || b == 0x5C { out.append(0x5C) }
            out.append(b)
        }
        out.append(0x22)
        return out
    }
}

/// Набор номеров писем (UID) для чтения.
struct ImapUIDSet: Sendable, Equatable {
    let text: String
    var isEmpty: Bool { text.isEmpty }

    /// Перечисленные номера; соседние склеиваются в отрезки (`3:7,9`).
    init(_ uids: [UInt32]) {
        var out: [String] = []
        var start: UInt32?, last: UInt32 = 0
        func flush() { if let s = start { out.append(s == last ? "\(s)" : "\(s):\(last)") } }
        for uid in Set(uids).sorted() where uid > 0 {
            if start != nil, uid == last + 1 { last = uid; continue }
            flush()
            (start, last) = (uid, uid)
        }
        flush()
        text = out.joined(separator: ",")
    }

    /// Все письма с номера `first` и новее (`first:*`).
    init(from first: UInt32) { text = "\(max(first, 1)):*" }
}

/// Что прочитать у письма. Тело читается только «подглядыванием» (PEEK): отметка «прочитано» на сервере не ставится.
enum ImapFetchItem: Sendable, Equatable {
    case envelope, size, internalDate, bodyStructure
    /// Письмо целиком.
    case whole
    /// Часть письма (`TEXT`, `HEADER`, `1`, `1.2`, `2.MIME`); `first` — только первые столько байт.
    case part(String, first: Int? = nil)

    var text: String? {
        switch self {
        case .envelope: return "ENVELOPE"
        case .size: return "RFC822.SIZE"
        case .internalDate: return "INTERNALDATE"
        case .bodyStructure: return "BODYSTRUCTURE"
        case .whole: return "BODY.PEEK[]"
        case .part(let name, let first):
            let ok = !name.isEmpty && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E }
            guard ok, (first ?? 1) > 0 else { return nil }
            return "BODY.PEEK[\(name.uppercased())]" + (first.map { "<0.\($0)>" } ?? "")
        }
    }
}

/// Папка из ответа сервера на список папок.
struct ImapFolder: Sendable, Equatable {
    /// Имя как на сервере, в его кодировке: его и передавать в `examine`.
    var name: String
    /// Разделитель уровней (`/`, `.`); `nil` — плоский список.
    var delimiter: String?
    /// Пометки строчными буквами: `\junk`, `\noselect`, `\hasnochildren`.
    var flags: Set<String>

    /// Имя для сравнения: раскодированное, строчными буквами.
    var readable: String { ImapFolderNames.decode(name).lowercased() }
    /// Папку можно открыть.
    var isSelectable: Bool { !flags.contains("\\noselect") && !flags.contains("\\nonexistent") }

    init(name: String, delimiter: String? = nil, flags: Set<String> = []) { (self.name, self.delimiter, self.flags) = (name, delimiter, flags) }

    /// Разобрать строку `* LIST (пометки) "разделитель" имя`.
    init?(_ response: ImapResponse) {
        guard let rest = response.data("LIST") ?? response.data("XLIST"), rest.count >= 3, let flags = rest[0].list, let name = rest[2].text else { return nil }
        self.init(name: name, delimiter: rest[1].text, flags: Set(flags.compactMap { $0.text?.lowercased() }))
    }
}

/// Какие папки читать: «Входящие» и «Спам».
enum ImapFolders {
    /// Известные имена папки спама (после раскодирования, строчными буквами, последний уровень).
    static let spamNames: Set<String> = ["spam", "junk", "junk e-mail", "junk email", "junk mail", "bulk mail", "bulk", "спам", "нежелательная почта", "нежелательные"]

    /// Найти папки по особым пометкам и известным именам; имя — как на сервере.
    static func pick(_ folders: [ImapFolder]) -> [MailFolder: String] {
        var out: [MailFolder: String] = [:]
        let usable = folders.filter(\.isSelectable)
        if let inbox = usable.first(where: { $0.name.uppercased() == "INBOX" }) ?? usable.first(where: { $0.flags.contains("\\inbox") }) { out[.inbox] = inbox.name }
        let marked = usable.first { $0.flags.contains("\\junk") || $0.flags.contains("\\spam") }
        let named = usable.first { f in
            guard f.name.uppercased() != "INBOX" else { return false }
            let full = f.readable
            let leaf = f.delimiter.flatMap { d in d.isEmpty ? nil : full.components(separatedBy: d).last } ?? full
            return spamNames.contains(leaf) || spamNames.contains(full)
        }
        if let spam = marked ?? named { out[.spam] = spam.name }
        return out
    }
}

/// Имена папок в «изменённом UTF-7» (русские папки выглядят как `&BCEEPwQwBDw-`). Маленькая внутренняя раскодировка:
/// полную пишет задание ML2 (`MailFolderName`), ведущий объединит.
enum ImapFolderNames {
    static func decode(_ name: String) -> String {
        guard name.contains("&") else { return name }
        var out = "", rest = Substring(name)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let dash = after.firstIndex(of: "-") else { return out + rest[amp...] }
            let code = after[..<dash]
            if code.isEmpty {
                out += "&"
            } else {
                var b64 = code.replacingOccurrences(of: ",", with: "/")
                while b64.count % 4 != 0 { b64 += "=" }
                if let data = Data(base64Encoded: b64), data.count % 2 == 0, let text = String(data: data, encoding: .utf16BigEndian) { out += text }
                else { out += "&" + code + "-" }
            }
            rest = after[after.index(after: dash)...]
        }
        return out + rest
    }
}

/// Состояние папки после открытия на просмотр.
struct ImapFolderState: Sendable, Equatable {
    /// Поколение папки (UIDVALIDITY); 0 — сервер не сказал.
    var uidValidity: UInt32 = 0
    /// Сколько писем в папке.
    var exists: Int = 0
    /// Номер, который получит следующее письмо; 0 — сервер не сказал.
    var uidNext: UInt32 = 0
}

/// Отправитель или получатель из «конверта» письма; имя — байты как пришли (закодированные слова раскодирует ML2).
struct ImapEnvelopeAddress: Sendable, Equatable {
    var name: Data?
    var mailbox: String
    var host: String
    /// Адрес `ящик@сервер`.
    var address: String { host.isEmpty ? mailbox : mailbox + "@" + host }
}

/// «Конверт» письма: поля заголовка, которые сервер разобрал сам. Тексты — байты как пришли.
struct ImapEnvelope: Sendable, Equatable {
    var date: String?
    var subject: Data?
    var from: [ImapEnvelopeAddress] = []
    var to: [ImapEnvelopeAddress] = []
    var messageID: String?

    init() {}

    /// Разобрать список ENVELOPE: (дата тема от отправитель ответить кому копия скрытая в-ответ-на номер).
    init?(_ value: ImapValue) {
        guard let f = value.list, f.count >= 6 else { return nil }
        date = f[0].text
        subject = f[1].bytes
        from = Self.addresses(f[2])
        to = Self.addresses(f[5])
        messageID = f.count > 9 ? f[9].text : nil
    }

    private static func addresses(_ value: ImapValue) -> [ImapEnvelopeAddress] {
        (value.list ?? []).compactMap { item in
            guard let a = item.list, a.count >= 4, let mailbox = a[2].text else { return nil }   // без ящика — служебная запись группы
            return ImapEnvelopeAddress(name: a[0].bytes, mailbox: mailbox, host: a[3].text ?? "")
        }
    }
}

/// Одно письмо из ответа на чтение.
struct ImapFetched: Sendable, Equatable {
    var uid: UInt32
    /// Размер письма на сервере, байт.
    var size: Int?
    /// Когда сервер принял письмо.
    var internalDate: Date?
    var envelope: ImapEnvelope?
    /// Строение письма как отдал сервер (список списков).
    var bodyStructure: ImapValue?
    /// Прочитанные части: ключ — имя части заглавными буквами (`TEXT`, `1`), у целого письма — пустая строка.
    var parts: [String: Data] = [:]

    /// Письмо целиком (`ImapFetchItem.whole`).
    var whole: Data? { parts[""] }
    /// В строении письма есть вложение.
    var hasAttachments: Bool { bodyStructure.map(Self.mentionsAttachment) ?? false }

    private static func mentionsAttachment(_ value: ImapValue) -> Bool {
        switch value {
        case .string(let d): d.count == 10 && String(decoding: d, as: UTF8.self).lowercased() == "attachment"
        case .list(let items): items.contains(where: mentionsAttachment)
        default: false
        }
    }

    /// Разобрать `* n FETCH (UID 5 RFC822.SIZE 100 …)`; `nil` — это не ответ о письме или в нём нет номера.
    init?(_ response: ImapResponse) {
        guard let (_, rest) = response.numbered("FETCH"), let fields = rest.first?.list else { return nil }
        var uid: UInt32?
        var out = ImapFetched(uid: 0)
        var i = 0
        while i + 1 < fields.count {
            let name = fields[i].word ?? "", value = fields[i + 1]
            i += 2
            switch name {
            case "UID": uid = value.number.flatMap(UInt32.init(exactly:))
            case "RFC822.SIZE": out.size = value.number.flatMap(Int.init(exactly:))
            case "INTERNALDATE": out.internalDate = value.text.flatMap(ImapDates.parse)
            case "ENVELOPE": out.envelope = ImapEnvelope(value)
            case "BODYSTRUCTURE": out.bodyStructure = value
            default:
                // BODY[TEXT]<0> → ключ «TEXT»; незнакомые поля (FLAGS, MODSEQ, X-GM-…) пропускаются.
                guard name.hasPrefix("BODY["), let close = name.firstIndex(of: "]"), let data = value == .null ? Data() : value.bytes else { continue }
                out.parts[String(name[name.index(name.startIndex, offsetBy: 5)..<close])] = data
            }
        }
        guard let uid, uid > 0 else { return nil }
        out.uid = uid
        self = out
    }

    init(uid: UInt32) { self.uid = uid }
}

/// Даты IMAP: день для поиска и время приёма письма.
enum ImapDates {
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return c
    }()

    /// День для поиска: `1-Dec-2026` (по Гринвичу).
    static func day(_ date: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: date)
        return "\(c.day ?? 1)-\(months[((c.month ?? 1) - 1) % 12])-\(c.year ?? 1970)"
    }

    /// Время приёма письма: `17-Jul-1996 02:44:25 -0700` (день бывает с пробелом впереди).
    static func parse(_ text: String) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let dmy = parts[0].split(separator: "-"), hms = parts[1].split(separator: ":")
        guard dmy.count == 3, hms.count == 3, let day = Int(dmy[0]), let month = months.firstIndex(where: { $0.lowercased() == dmy[1].lowercased() }),
              let year = Int(dmy[2]), let h = Int(hms[0]), let m = Int(hms[1]), let s = Int(hms[2]),
              (1...31).contains(day), (0...23).contains(h), (0...59).contains(m), (0...60).contains(s), (1900...9999).contains(year) else { return nil }
        var offset = 0
        if parts.count >= 3, parts[2].count == 5, let n = Int(parts[2].dropFirst()), let sign = parts[2].first, sign == "+" || sign == "-" {
            offset = (n / 100 * 3600 + n % 100 * 60) * (sign == "-" ? -1 : 1)
        }
        guard let date = utc.date(from: DateComponents(year: year, month: month + 1, day: day, hour: h, minute: m, second: s)) else { return nil }
        return date.addingTimeInterval(TimeInterval(-offset))
    }
}
