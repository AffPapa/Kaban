// Разбор вставленного списка аккаунтов: разделитель, столбцы, ошибки по строкам.
import Foundation

/// Что лежит в столбце вставленного списка аккаунтов. Порядок столбцов выбирает человек.
enum AccountListField: String, CaseIterable, Identifiable, Sendable {
    case login, password, email, emailPassword, code, cookies, proxy, phone, site, note, skip
    var id: String { rawValue }

    var title: String {
        switch self {
        case .login: String(localized: "Логин")
        case .password: String(localized: "Пароль")
        case .email: String(localized: "Почта")
        case .emailPassword: String(localized: "Пароль почты")
        case .code: String(localized: "Ключ кодов входа")
        case .cookies: String(localized: "Куки")
        case .proxy: String(localized: "Прокси")
        case .phone: String(localized: "Телефон")
        case .site: String(localized: "Сайт")
        case .note: String(localized: "Заметка")
        case .skip: String(localized: "Пропустить")
        }
    }

    /// В предпросмотре — точками, пока человек сам не попросит показать.
    var isHidden: Bool { self == .password || self == .emailPassword || self == .code }

    /// Точками ли показывать значение в предпросмотре. Открыто — только то, что по виду не секрет: почта, телефон,
    /// сайт, адрес прокси. «Пропустить», «Заметка» и логин, не похожий на почту или телефон, закрыты до щелчка:
    /// в перепутанном столбце там может лежать второй пароль или запасной код.
    func hides(_ value: String) -> Bool {
        switch self {
        case .password, .emailPassword, .code, .skip, .note: return true
        case .login: return !(AccountListParser.looksLikeEmail(value) || AccountListParser.looksLikePhone(value))
        case .email: return !AccountListParser.looksLikeEmail(value)
        case .phone: return !AccountListParser.looksLikePhone(value)
        case .cookies, .proxy: return false
        // Сайт открыт, только если это просто имя сайта; адрес с логином и паролем внутри, путём или ключами — закрыт.
        case .site: return AccountListParser.normalizedSite(value) != value.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }
}

enum AccountListDelimiter: String, CaseIterable, Identifiable, Sendable {
    case auto, colon, semicolon, pipe, tab
    var id: String { rawValue }

    var character: Character? {
        switch self {
        case .auto: nil
        case .colon: ":"
        case .semicolon: ";"
        case .pipe: "|"
        case .tab: "\t"
        }
    }

    static func named(_ c: Character) -> AccountListDelimiter { allCases.first { $0.character == c } ?? .colon }

    var title: String {
        switch self {
        case .auto: String(localized: "Сам определить")
        case .colon: String(localized: "Двоеточие :")
        case .semicolon: String(localized: "Точка с запятой ;")
        case .pipe: String(localized: "Черта |")
        case .tab: String(localized: "Табуляция")
        }
    }
}

/// Одна строка списка после разбора. Пароль, ключ кодов и куки живут здесь только в памяти, пока открыт лист;
/// в описание значения они не попадают (см. расширение ниже).
struct AccountListRow: Identifiable, Sendable {
    /// Почему строка не будет добавлена.
    enum Problem: Equatable, Sendable {
        case nothing, noPasswordNoCookies, badCookies, cookiesNeedSite, badCode, unsupportedCode, codeNeedsLogin, badProxy, noSite, tooLong
        /// В столбце «Сайт» написан не сайт.
        case badSite
        /// У почты тот же сайт и логин, что у основного входа, а пароль другой.
        case mailClash

        var title: String {
            switch self {
            case .nothing: String(localized: "нет ни логина, ни куки")
            case .noPasswordNoCookies: String(localized: "нет ни пароля, ни куки")
            case .badCookies: String(localized: "куки не распознаны")
            case .cookiesNeedSite: String(localized: "строке Cookie нужен сайт — укажите его в поле «Сайт»")
            case .badCode: String(localized: "ключ кодов входа не распознан")
            case .unsupportedCode: String(localized: "такие коды входа Kaban не считает — нужен ключ кодов по времени")
            case .codeNeedsLogin: String(localized: "ключ кодов входа без логина и пароля — его некуда сохранить")
            case .badProxy: String(localized: "прокси не распознан")
            case .noSite: String(localized: "непонятно, для какого сайта пароль — укажите его в поле «Сайт»")
            case .badSite: String(localized: "в столбце «Сайт» не адрес сайта — исправьте его или очистите ячейку")
            case .mailClash: String(localized: "у почты тот же сайт и логин, что у основного входа, а пароль другой — оставьте один")
            case .tooLong: String(localized: "строка слишком длинная — больше \(AccountListParser.sizeText(AccountListParser.maxLineBytes))")
            }
        }
    }

    /// Строка — повтор.
    enum Duplicate: Equatable, Sendable {
        /// Такой же аккаунт стоит выше в этом списке.
        case line(Int)
        /// Такой аккаунт уже есть в «Паролях» профиля.
        case profile(String)

        var title: String {
            switch self {
            case .line(let n): String(localized: "повтор строки \(n)")
            case .profile(let name): String(localized: "уже есть в профиле «\(name)»")
            }
        }
    }

    /// Номер строки в тексте (с единицы).
    let id: Int
    var login = ""
    var password = ""
    var email = ""
    var emailPassword = ""
    var phone = ""
    var note = ""
    /// Сайт аккаунта без «www.» (из столбца, поля «Сайт» или по куки).
    var site = ""
    var code: OneTimeCode?
    var cookies: [CookieItem] = []
    var cookieSummary: CookieSummary?
    /// Сайт строки Cookie не указан человеком, а узнан по именам куки — его стоит проверить глазами.
    var siteGuessed = false
    var proxy: ProxyParser.Parsed?
    var problem: Problem?
    var duplicate: Duplicate?
    /// Значения по столбцам — для предпросмотра (пароль и ключ там показываются точками). Куки сюда не кладутся:
    /// они уже разобраны в `cookies`, второй раз держать длинный текст незачем.
    var values: [String] = []

    /// Будет запись в «Паролях»: есть и логин, и пароль.
    var hasLogin: Bool { !login.isEmpty && !password.isEmpty }
    /// Отдельная запись для почты: адрес и пароль почты.
    var mailAccount: (host: String, address: String)? {
        guard !emailPassword.isEmpty else { return nil }
        let address = email.isEmpty ? login : email
        guard let at = address.lastIndex(of: "@") else { return nil }
        let host = String(address[address.index(after: at)...]).lowercased()
        return host.contains(".") ? (host, address) : nil
    }
    /// Вход в почту — та же запись «Паролей», что и основной вход: тот же сайт (после того же приведения, что делает
    /// `PasswordStore`: без «www.» и «m.») и то же имя. Двух паролей в одной записи не бывает.
    var mailIsSameEntry: Bool {
        guard let mail = mailAccount else { return false }
        return SiteHost.normalized(mail.host) == SiteHost.normalized(site) && mail.address == login
    }
}

extension AccountListRow: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "AccountListRow(\(id))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["id": id], displayStyle: .struct) }
}

/// Как разбирать список.
struct AccountListOptions: Equatable, Sendable {
    var delimiter: AccountListDelimiter = .auto
    /// Порядок столбцов; пусто — угадать по первой строке.
    var columns: [AccountListField] = []
    /// Сайт для всех строк, если в строке своего нет («facebook.com»).
    var site = ""
}

/// Разобранный список.
struct AccountListPlan: Sendable {
    var rows: [AccountListRow] = []
    /// Разделитель, которым список разобран на самом деле.
    var delimiter: Character = ":"
    /// Столбцы, которыми список разобран на самом деле.
    var columns: [AccountListField] = []
    /// Первая строка, разложенная по столбцам, — образец. Скрытые столбцы показываются точками.
    var sample: [String] = []
    /// Строк в тексте больше предела — разобраны первые `AccountListParser.maxRows`.
    var truncated = false
    /// Текст больше `AccountListParser.maxTextBytes` — он не разбирался вовсе; здесь его размер в байтах.
    var tooBigBytes: Int?

    /// Строки, которые будут добавлены: без ошибок и, если просили, без повторов.
    func importable(skipDuplicates: Bool) -> [AccountListRow] {
        rows.filter { $0.problem == nil && !(skipDuplicates && $0.duplicate != nil) }
    }
    var problems: [AccountListRow] { rows.filter { $0.problem != nil } }
    var duplicates: [AccountListRow] { rows.filter { $0.problem == nil && $0.duplicate != nil } }
}

extension AccountListPlan: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "AccountListPlan(\(rows.count))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["rows": rows.count], displayStyle: .struct) }
}

/// Разбор «грязного» списка аккаунтов: «логин:пароль:почта:ключ кодов:куки» в любом порядке и с любым из четырёх
/// разделителей. Работает без окна, без базы и без сети — его можно звать не с главного потока.
///
/// Двоеточие встречается внутри адресов, прокси и куки, поэтому строка режется с оглядкой:
/// - куки в JSON (`[{…}]`) и текст в кавычках — один кусок, что бы в них ни стояло;
/// - адрес со схемой (`http://…`, `socks5://логин:пароль@адрес:порт`, `otpauth://…`) — один кусок;
/// - если кусков всё равно больше, чем столбцов, лишние приклеиваются обратно: к прокси (адрес:порт:логин:пароль),
///   потом к куки, иначе к последнему столбцу.
enum AccountListParser {
    /// Больше строк за раз не разбираем: список на десятки тысяч строк — это уже не «вставить и проверить глазами».
    static let maxRows = 5000

    // MARK: Пределы

    /// Текст больше не разбирается вовсе: файл или вставка такого размера — не список аккаунтов.
    static let maxTextBytes = 8 * 1024 * 1024
    /// Строка длиннее пропускается с причиной. Куки одного аккаунта в JSON — десятки килобайт, полмегабайта хватает с запасом.
    static let maxLineBytes = 512 * 1024
    /// Адрес со схемой (`socks5://…`, `otpauth://…`) длиннее не бывает — дальше не смотрим.
    static let maxLinkChars = 4096
    /// Столбцов угадывается не больше: остальные куски строки приклеятся к куки, прокси или последнему столбцу.
    static let maxGuessedColumns = 64

    /// «8 МБ», «512 КБ», «12,3 МБ» — для отказа с числом.
    static func sizeText(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        if bytes >= 1_048_576 {
            let text = mb == mb.rounded() ? String(Int(mb)) : mb.formatted(.number.precision(.fractionLength(1)))
            return String(localized: "\(text) МБ")
        }
        return String(localized: "\(max(1, bytes / 1024)) КБ")
    }

    /// Отказ для текста больше предела: с его размером и самим пределом.
    static func tooBigText(_ bytes: Int) -> String {
        String(localized: "Текст слишком большой: \(sizeText(bytes)). За раз — не больше \(sizeText(maxTextBytes)): разделите список на части.")
    }

    // MARK: Строки

    /// Строки списка после первого прохода по тексту.
    struct Scan: Sendable {
        var lines: [(number: Int, text: String)] = []
        /// Номера строк длиннее `maxLineBytes`: их текст не хранится, строка будет пропущена с причиной.
        var tooLong = Set<Int>()
        /// Проход остановлен: строк набралось `maxLines`, остаток текста не читался.
        var stopped = false
    }

    /// Пробелы по краям строки без табуляции (она — разделитель столбцов).
    private static let edgeSpaces = CharacterSet.whitespaces.subtracting(CharacterSet(charactersIn: "\t"))

    /// Строка для разбора по столбцам: при разделителе-табуляции крайние табуляции остаются (пустые ячейки),
    /// при любом другом — это просто отступ.
    static func cellsLine(_ line: String, delimiter: Character) -> String {
        delimiter == "\t" ? line : line.trimmingCharacters(in: .whitespaces)
    }

    /// Строки списка с номерами. Пустые и «# пояснение» пропускаются. Куки в JSON, записанные в несколько строк,
    /// остаются одной строкой списка.
    static func lines(_ text: String) -> [(number: Int, text: String)] { scan(text).lines }

    /// Один проход по тексту за время, пропорциональное его длине: идём по байтам (все знаки, которые здесь важны, —
    /// латиница), на строки режем не дальше `maxLines`. Скобка без пары не заставляет перечитывать весь текст
    /// много раз: на неудачные поиски конца JSON отведён запас в две длины текста, дальше скобки — обычные знаки.
    static func scan(_ text: String, maxLines: Int = .max) -> Scan {
        var out = Scan()
        let bytes = Array(text.utf8)
        let n = bytes.count
        bytes.withUnsafeBufferPointer { p in
            var current: [UInt8] = []
            var overflow = false
            var number = 1, startNumber = 1
            var wasted = 0
            let budget = n * 2 + 4096
            var i = 0
            func flush() {
                if overflow {
                    out.lines.append((startNumber, ""))
                    out.tooLong.insert(startNumber)
                } else if !current.isEmpty {
                    // Табуляция по краям — пустая ячейка таблицы, а не пробел: срезать её нельзя, иначе столбцы съедут
                    // влево и пароль встанет на место логина. Пустоту и «# пояснение» узнаём по обрезанной копии.
                    let raw = String(decoding: current, as: UTF8.self)
                    let bare = raw.trimmingCharacters(in: .whitespaces)
                    if !bare.isEmpty, !bare.hasPrefix("#") { out.lines.append((startNumber, raw.trimmingCharacters(in: edgeSpaces))) }
                }
                current.removeAll(keepingCapacity: true)
                overflow = false
            }
            while i < n {
                let c = p[i]
                if c == 10 || c == 13 {
                    flush()
                    number += 1; startNumber = number
                    i += (c == 13 && i + 1 < n && p[i + 1] == 10) ? 2 : 1
                    if out.lines.count >= maxLines { out.stopped = true; return }
                    continue
                }
                if overflow { i += 1; continue }
                if (c == 0x5B || c == 0x7B), wasted <= budget {
                    let (length, scanned) = jsonSpan(p, from: i, limit: maxLineBytes)
                    if let length {
                        var k = i
                        let end = i + length
                        while k < end {
                            let ch = p[k]
                            if ch == 10 || ch == 13 {
                                number += 1
                                current.append(32)
                                if ch == 13, k + 1 < end, p[k + 1] == 10 { k += 1 }
                            } else {
                                current.append(ch)
                            }
                            k += 1
                        }
                        i = end
                    } else {
                        wasted += scanned
                        current.append(c); i += 1
                    }
                } else {
                    current.append(c); i += 1
                }
                if current.count > maxLineBytes { overflow = true; current.removeAll(keepingCapacity: false) }
            }
            flush()
        }
        return out
    }

    /// То же, что `jsonSpan` для знаков, но по байтам текста и не дальше `limit` байт. Ответ: длина куска JSON
    /// (nil — не JSON, скобка не закрыта или кусок длиннее предела) и сколько байт на это просмотрено.
    private static func jsonSpan(_ p: UnsafeBufferPointer<UInt8>, from: Int, limit: Int) -> (length: Int?, scanned: Int) {
        let n = p.count
        let open = p[from]
        var k = from + 1
        while k < n, p[k] == 32 || p[k] == 10 || p[k] == 13 || p[k] == 9 { k += 1 }
        guard k < n else { return (nil, k - from) }
        let next = p[k]
        let fits = open == 0x5B ? (next == 0x7B || next == 0x22 || next == 0x5D) : (next == 0x22 || next == 0x7D)
        guard fits else { return (nil, k - from) }
        let end = min(n, from + limit)
        var depth = 0, inString = false
        var i = from
        while i < end {
            let c = p[i]
            if inString {
                if c == 0x5C { i += 1 } else if c == 0x22 { inString = false }
            } else if c == 0x22 {
                inString = true
            } else if c == 0x5B || c == 0x7B {
                depth += 1
            } else if c == 0x5D || c == 0x7D {
                depth -= 1
                if depth == 0 { return (i - from + 1, i - from + 1) }
            }
            i += 1
        }
        return (nil, end - from)
    }

    /// Длина куска JSON, который начинается с `[` или `{` в позиции `from`; nil — это не JSON или скобка не закрыта.
    /// Чтобы пароль вида «[abc» не проглотил остаток списка, JSON узнаётся по началу: `[{`, `["`, `{"`, `[]`, `{}`.
    static func jsonSpan(_ chars: [Character], from: Int) -> Int? {
        var scanned = 0
        return jsonSpan(chars, from: from, scanned: &scanned)
    }

    /// То же со счётом просмотренных знаков: по нему `tokens` не даёт строке из незакрытых скобок разбираться
    /// за время «длина в квадрате».
    static func jsonSpan(_ chars: [Character], from: Int, scanned: inout Int) -> Int? {
        let open = chars[from]
        var k = from + 1
        while k < chars.count, chars[k] == " " || chars[k] == "\n" || chars[k] == "\t" { k += 1 }
        scanned += k - from
        guard k < chars.count else { return nil }
        let next = chars[k]
        let fits = open == "[" ? (next == "{" || next == "\"" || next == "]") : (next == "\"" || next == "}")
        guard fits else { return nil }
        var depth = 0, inString = false
        var i = from
        while i < chars.count {
            let c = chars[i]
            if inString {
                if c == "\\" { i += 1 } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
            } else if c == "[" || c == "{" {
                depth += 1
            } else if c == "]" || c == "}" {
                depth -= 1
                if depth == 0 { scanned += i - from + 1; return i - from + 1 }
            }
            i += 1
        }
        scanned += chars.count - from
        return nil
    }

    // MARK: Разделитель и куски

    private static let urlPattern = try? NSRegularExpression(
        pattern: #"^[A-Za-z][A-Za-z0-9+.\-]*://(?:[^\s/:@;|]+(?::[^\s/@;|]*)?@)?(?:\[[0-9A-Fa-f:]+\]|[^\s/:;|@]+)(?::\d{1,5}(?!\d))?(?:[/?#][^\s;|:]*)?"#)
    private static let codeLinkPattern = try? NSRegularExpression(pattern: #"^otpauth://[^?\s]*\?[^\s:;|]*"#, options: [.caseInsensitive])

    /// Сколько знаков в начале куска нельзя резать: JSON, текст в кавычках, адрес со схемой.
    /// `wasted` — сколько знаков уже просмотрено впустую (скобки без пары): после двух длин строки JSON больше не ищем.
    private static func protectedPrefix(_ chars: [Character], from: Int, wasted: inout Int) -> Int {
        var i = from
        while i < chars.count, chars[i] == " " { i += 1 }
        guard i < chars.count else { return 0 }
        if chars[i] == "[" || chars[i] == "{", wasted <= chars.count * 2 + 1024 {
            var scanned = 0
            if let n = jsonSpan(chars, from: i, scanned: &scanned) { return i - from + n }
            wasted += scanned
        }
        if chars[i] == "\"" {
            var k = i + 1
            while k < chars.count, chars[k] != "\"" { k += 1 }
            if k < chars.count { return k - from + 1 }
        }
        // Адрес со схемой: проверяем, только если впереди есть «://» раньше любого пробела.
        var k = i, colon = -1
        while k < chars.count, chars[k] != " ", chars[k] != "\t", k - i < 24 {
            if chars[k] == ":" { colon = k; break }
            k += 1
        }
        guard colon > i, colon + 2 < chars.count, chars[colon + 1] == "/", chars[colon + 2] == "/" else { return 0 }
        // Адрес не бывает длиннее `maxLinkChars`: остаток длинной строки целиком в текст не копируем.
        let rest = String(chars[i..<min(chars.count, i + maxLinkChars)])
        let range = NSRange(rest.startIndex..., in: rest)
        for pattern in [codeLinkPattern, urlPattern] {
            if let m = pattern?.firstMatch(in: rest, range: range), m.range.length > 0, let r = Range(m.range, in: rest) {
                return i - from + rest.distance(from: rest.startIndex, to: r.upperBound)
            }
        }
        return 0
    }

    /// Разрезать строку по разделителю, не трогая JSON, кавычки и адреса со схемой.
    static func tokens(_ line: String, delimiter: Character) -> [String] {
        let chars = Array(line)
        var out: [String] = []
        var i = 0
        var wasted = 0
        while true {
            var token: [Character] = []
            let n = protectedPrefix(chars, from: i, wasted: &wasted)
            token.append(contentsOf: chars[i..<(i + n)])
            i += n
            while i < chars.count, chars[i] != delimiter { token.append(chars[i]); i += 1 }
            var text = String(token).trimmingCharacters(in: .whitespaces)
            if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
            out.append(text)
            if i >= chars.count { break }
            i += 1
        }
        return out
    }

    /// Разделитель списка: тот, что в большинстве строк встречается первым (логин в начале строки разделителей не содержит).
    static func detectDelimiter(_ lines: [String]) -> Character {
        let candidates: [Character] = ["\t", "|", ";", ":"]
        var votes: [Character: Int] = [:]
        for line in lines.prefix(30) {
            // Отступ в начале строки — не голос за табуляцию.
            let chars = Array(line.trimmingCharacters(in: .whitespaces))
            var wasted = 0
            let start = protectedPrefix(chars, from: 0, wasted: &wasted)
            if let first = chars[start...].first(where: { candidates.contains($0) }) { votes[first, default: 0] += 1 }
        }
        // При равенстве голосов — более редкий в обычном тексте разделитель (порядок `candidates`).
        var best: Character = ":", top = 0
        for c in candidates where (votes[c] ?? 0) > top { best = c; top = votes[c] ?? 0 }
        return best
    }

    // MARK: Что в каком столбце

    // Проверки «на что похож кусок» сначала смотрят на длину: почта, телефон и адрес длинными не бывают, а на куске
    // в сотни килобайт поиск по образцу шёл бы очень долго.
    static func looksLikeEmail(_ s: String) -> Bool {
        s.utf8.count <= 320 && s.range(of: #"^[^@\s:;|]+@[^@\s:;|]+\.[^@\s:;|]{2,}$"#, options: .regularExpression) != nil
    }

    static func looksLikeCookies(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") || t.hasPrefix("{") { return true }
        guard t.utf8.count <= maxLineBytes else { return false }
        if CookieCodec.unwrapBase64(t) != nil { return true }
        if t.lowercased().hasPrefix("cookie:") || t.lowercased().hasPrefix("set-cookie:") { return true }
        // Строка Cookie: хотя бы две пары «имя=значение» через «;».
        let pairs = t.split(separator: ";").filter { $0.contains("=") }
        return pairs.count >= 2 && pairs.count == t.split(separator: ";").count
    }

    static func looksLikeCookiePair(_ s: String) -> Bool {
        s.utf8.count <= 8192 && s.trimmingCharacters(in: .whitespaces).range(of: #"^[A-Za-z_][A-Za-z0-9_.\-]{0,63}=[^\s;]+$"#, options: .regularExpression) != nil
    }

    static func looksLikeCode(_ s: String) -> Bool {
        guard s.utf8.count <= maxLinkChars else { return false }
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("otpauth://") { return true }
        let bare = t.filter { $0 != " " && $0 != "-" }
        return bare.count >= 16 && bare.allSatisfy { ("A"..."Z").contains($0) || ("2"..."7").contains($0) }
    }

    static func looksLikePhone(_ s: String) -> Bool {
        s.utf8.count <= 32 && s.range(of: #"^\+?\d[\d\s()\-]{8,17}$"#, options: .regularExpression) != nil
    }

    static func looksLikeAddress(_ s: String) -> Bool {
        s.utf8.count <= 15 && s.range(of: #"^(\d{1,3}\.){3}\d{1,3}$"#, options: .regularExpression) != nil
    }

    static func looksLikeProxy(_ s: String) -> Bool {
        guard s.utf8.count <= maxLinkChars, s.contains(":"), s.contains("."), !looksLikeEmail(s), let p = ProxyParser.parse(s) else { return false }
        return p.port > 0 && p.host.contains(".")
    }

    /// Угадать столбцы по кускам первой строки: куки, ключ кодов, почту, телефон, прокси и сайт видно по виду,
    /// остальное — по порядку: логин, пароль, после почты — пароль почты.
    static func guessColumns(_ all: [String]) -> [AccountListField] {
        let tokens = Array(all.prefix(maxGuessedColumns))
        // С какого куска до конца строки идут одни пары «имя=значение» (считается один раз, а не для каждого куска).
        let pairsFrom = (tokens.lastIndex { !looksLikeCookiePair($0) } ?? -1) + 1
        var out: [AccountListField] = []
        var used = Set<AccountListField>()
        func take(_ f: AccountListField) -> AccountListField {
            guard used.insert(f).inserted else { return .skip }
            return f
        }
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            defer { i += 1 }
            if t.isEmpty { out.append(.skip); continue }
            if looksLikeCookies(t) { out.append(take(.cookies)); continue }
            // Строка Cookie, разрезанная тем же разделителем («…;c_user=1;xs=2»): после логина и пароля до конца строки
            // идут одни пары «имя=значение» — это куки, остальные куски приклеятся к ним.
            if i >= 2, !used.contains(.cookies), i >= pairsFrom {
                out.append(take(.cookies)); break
            }
            if i >= 2, looksLikeCode(t) { out.append(take(.code)); continue }
            if looksLikeEmail(t) { out.append(i == 0 ? take(.login) : take(.email)); continue }
            if i >= 2, looksLikePhone(t) { out.append(take(.phone)); continue }
            if i >= 1, looksLikeProxy(t) { out.append(take(.proxy)); continue }
            // «адрес:порт» при разделителе-двоеточии: адрес и порт — два куска, столбец один.
            if i >= 1, looksLikeAddress(t), i + 1 < tokens.count, let port = Int(tokens[i + 1]), (1...65535).contains(port) {
                out.append(take(.proxy)); i += 1; continue
            }
            if t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://") { out.append(take(.site)); continue }
            if !used.contains(.login) { out.append(take(.login)); continue }
            if !used.contains(.password) { out.append(take(.password)); continue }
            if out.last == .email, !used.contains(.emailPassword) { out.append(take(.emailPassword)); continue }
            out.append(.skip)
        }
        // Хвост из «пропустить» не нужен: лишние куски и так приклеятся к прокси или куки.
        while out.last == .skip { out.removeLast() }
        return out.isEmpty ? [.login, .password] : out
    }

    /// Куски первой строки для угадывания столбцов. Пустая ячейка первой строки ничего не говорит о столбце, и хвост
    /// из пустых раньше просто отбрасывался: у остальных строк прокси из этого столбца приклеивался к паролю.
    /// Поэтому пустые места заполняются из ближайшей строки ниже (не дальше 30), где на этом месте что-то есть;
    /// для пустого хвоста берётся весь остаток той строки.
    static func guessSample(_ lines: [String], delimiter: Character) -> [String] {
        guard let first = lines.first else { return [] }
        var sample = tokens(first, delimiter: delimiter)
        guard sample.contains(where: \.isEmpty) else { return sample }
        let donors = lines.dropFirst().prefix(30).map { tokens($0, delimiter: delimiter) }
        let tail = (sample.lastIndex { !$0.isEmpty } ?? -1) + 1
        for j in sample.indices where j < tail && sample[j].isEmpty {
            if let d = donors.first(where: { $0.count == sample.count && !$0[j].isEmpty }) { sample[j] = d[j] }
        }
        if tail < sample.count, let d = donors.first(where: { $0.count > tail && !$0[tail].isEmpty }) {
            sample = Array(sample[..<tail]) + d[tail...]
        }
        return sample
    }

    /// Разложить куски по столбцам. Кусков больше, чем столбцов, — лишние приклеиваются обратно тем же разделителем:
    /// к прокси (сколько нужно, чтобы он разобрался, но не больше «адрес:порт:логин:пароль»), потом к куки,
    /// к заметке, иначе к последнему столбцу.
    static func assign(_ all: [String], columns: [AccountListField], delimiter: Character) -> [String] {
        guard !columns.isEmpty else { return [] }
        // Пустые ячейки в хвосте сверх числа столбцов («…\t\t» из таблицы) ничего не значат: приклеивать их
        // к заметке или куки нельзя — столбцы после них съехали бы.
        var tokens = all
        while tokens.count > columns.count, tokens.last?.isEmpty == true { tokens.removeLast() }
        var width = Array(repeating: 1, count: columns.count)
        var surplus = tokens.count - columns.count
        if let p = columns.firstIndex(of: .proxy), p < tokens.count {
            let maxK = min(3, tokens.count - p - 1)
            let glue = { (k: Int) in tokens[p...(p + k)].joined(separator: String(delimiter)) }
            if let kMin = (0...max(0, maxK)).first(where: { ProxyParser.parse(glue($0)) != nil && (delimiter != ":" || glue($0).contains(":")) }) {
                let wanted = max(kMin, min(max(0, surplus), maxK))
                let k = (kMin...wanted).reversed().first { ProxyParser.parse(glue($0)) != nil } ?? kMin
                width[p] = 1 + k
                surplus -= k
            }
        }
        if surplus > 0 {
            let absorber = columns.firstIndex(of: .cookies) ?? columns.firstIndex(of: .note) ?? (columns.count - 1)
            width[absorber] += surplus
        }
        var out: [String] = []
        var i = 0
        for w in width {
            let end = min(tokens.count, i + w)
            out.append(i < end ? tokens[i..<end].joined(separator: String(delimiter)).trimmingCharacters(in: .whitespaces) : "")
            i = end
        }
        return out
    }

    // MARK: Весь список

    /// Ключ повтора: сайт и логин; без логина — сайт и сам текст куки (одна и та же строка Cookie на разных сайтах — разные аккаунты).
    static func duplicateKey(site: String, login: String) -> String { "\(site.lowercased())\n\(login.lowercased())" }

    /// Ключ повтора для логина без пароля: он записан только в заметку профиля, сайта при нём нет.
    static func noteLoginKey(_ login: String) -> String { duplicateKey(site: "", login: login) }

    /// Разобрать список. `existing` — аккаунты, которые уже есть в «Паролях» (ключ `duplicateKey` → имя профиля).
    static func parse(_ text: String, options: AccountListOptions = AccountListOptions(), existing: [String: String] = [:],
                      now: Date = Date(), isCancelled: () -> Bool = { false }) -> AccountListPlan {
        var plan = AccountListPlan()
        let size = text.utf8.count
        guard size <= maxTextBytes else { plan.tooBigBytes = size; return plan }
        // Строк читаем на одну больше предела — только чтобы узнать, что они есть; остаток текста не трогаем.
        let scanned = scan(text, maxLines: maxRows + 1)
        var all = scanned.lines
        if all.count > maxRows { all = Array(all.prefix(maxRows)); plan.truncated = true }
        // Образец столбцов — первая строка, которую можно прочитать (не «слишком длинная»).
        guard let first = all.first(where: { !scanned.tooLong.contains($0.number) }) ?? all.first else { return plan }
        let delimiter = options.delimiter.character ?? detectDelimiter(all.map(\.text))
        plan.delimiter = delimiter
        let firstText = cellsLine(first.text, delimiter: delimiter)
        let columns: [AccountListField]
        if options.columns.isEmpty {
            // Первая читаемая строка и до 30 строк после неё.
            var sampleLines: [String] = []
            for item in all where item.number >= first.number && !scanned.tooLong.contains(item.number) {
                sampleLines.append(cellsLine(item.text, delimiter: delimiter))
                if sampleLines.count > 30 { break }
            }
            columns = guessColumns(guessSample(sampleLines, delimiter: delimiter))
        } else {
            columns = options.columns
        }
        plan.columns = columns
        plan.sample = assign(tokens(firstText, delimiter: delimiter), columns: columns, delimiter: delimiter)
        let defaultSite = normalizedSite(options.site)
        var seen: [String: Int] = [:]
        plan.rows.reserveCapacity(all.count)
        for (number, line) in all {
            // Разбор отменили (лист закрыли, вставили другой текст): бросаем сразу, текст в памяти не держим.
            if isCancelled() { return AccountListPlan() }
            if scanned.tooLong.contains(number) {
                var row = AccountListRow(id: number)
                row.problem = .tooLong
                row.values = Array(repeating: "", count: columns.count)
                plan.rows.append(row)
                continue
            }
            let values = assign(tokens(cellsLine(line, delimiter: delimiter), delimiter: delimiter), columns: columns, delimiter: delimiter)
            var row = self.row(number, values: values, columns: columns, defaultSite: defaultSite, now: now)
            if row.problem == nil {
                let key = row.login.isEmpty ? "\n" + row.site.lowercased() + "\n" + (zip(columns, values).first { $0.0 == .cookies }?.1 ?? "") : duplicateKey(site: row.site, login: row.login)
                if let before = seen[key] {
                    row.duplicate = .line(before)
                } else {
                    seen[key] = number
                    // Логин без пароля записи в «Паролях» не даёт — он лежит в заметке профиля («Логин: …»), сайта
                    // у него там нет: такой повтор узнаём по одному логину (`noteLoginKey`).
                    if !row.login.isEmpty, let name = existing[key] ?? (row.hasLogin ? nil : existing[noteLoginKey(row.login)]) {
                        row.duplicate = .profile(name)
                    }
                }
            }
            plan.rows.append(row)
        }
        return plan
    }

    /// «https://www.Facebook.com/login» → «facebook.com»; не похоже на сайт — пусто.
    static func normalizedSite(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return "" }
        let h = SiteHost.normalized(t)
        // Только имя сайта: буквы, цифры, точки и дефисы. Адрес, который не разобрался, вернулся бы сюда целиком —
        // вместе с логином, паролем и ключами из него, — и лёг бы в открытое поле «сайт».
        guard h.contains("."), h.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return "" }
        return h
    }

    private static func row(_ number: Int, values: [String], columns: [AccountListField], defaultSite: String, now: Date) -> AccountListRow {
        var row = AccountListRow(id: number)
        row.values = zip(columns, values).map { $0.0 == .cookies ? "" : $0.1 } + Array(repeating: "", count: max(0, columns.count - values.count))
        var cookieText = "", codeText = "", proxyText = "", siteText = ""
        for (field, value) in zip(columns, values) where !value.isEmpty {
            switch field {
            case .login: row.login = value
            case .password: row.password = value
            case .email: row.email = value
            case .emailPassword: row.emailPassword = value
            case .phone: row.phone = value
            case .note: row.note = value
            case .code: codeText = value
            case .cookies: cookieText = value
            case .proxy: proxyText = value
            case .site: siteText = value
            case .skip: break
            }
        }
        let ownSite = normalizedSite(siteText)
        // В столбце «Сайт» что-то написано, но это не сайт: общий сайт вместо него молча не подставляем — пароль
        // лёг бы в карточку другого сайта. Строка пропускается с причиной.
        if !siteText.isEmpty, ownSite.isEmpty { row.problem = .badSite }
        let givenSite = ownSite.isEmpty ? defaultSite : ownSite
        if !cookieText.isEmpty {
            do {
                row.cookies = try CookieCodec.decode(cookieText, domain: givenSite.isEmpty ? nil : givenSite)
                // У строки Cookie сроков нет: срок, выдуманный при разборе, человеку как факт не показываем.
                let header = CookieCodec.detect(cookieText) == .header
                row.cookieSummary = CookieSummary(row.cookies, now: now, expiryUnknown: header)
                row.siteGuessed = header && givenSite.isEmpty
            } catch CookieCodecError.needDomain {
                row.problem = row.problem ?? .cookiesNeedSite
            } catch {
                row.problem = row.problem ?? .badCookies
            }
        }
        if !codeText.isEmpty {
            switch OneTimeCode.parse(codeText) {
            case .success(let code): row.code = code
            case .failure(.unsupported): row.problem = row.problem ?? .unsupportedCode
            case .failure: row.problem = row.problem ?? .badCode
            }
        }
        if !proxyText.isEmpty {
            if let p = ProxyParser.parse(proxyText) { row.proxy = p } else { row.problem = row.problem ?? .badProxy }
        }
        // Сайт: свой столбец, поле «Сайт», иначе — по куки: у известного сайта — где вход; у неизвестного — только
        // если все куки одного сайта. В наборе с несколькими сайтами «где куки больше» бывает посторонний сайт,
        // и пароль лёг бы за ним — такую строку пропускаем с причиной «укажите сайт».
        row.site = givenSite
        if row.site.isEmpty, let s = row.cookieSummary {
            switch s.login {
            case .alive(let site, _), .expired(let site, _): row.site = site
            // Куки входа на этом сайте нет: в наборе из нескольких сайтов он может быть посторонним (просто у него
            // больше куки), а настоящий вход — на другом. Пароль за ним не сохраняем — «укажите сайт».
            case .missing(let site): row.site = s.sites.count == 1 ? site : ""
            case .unknown: row.site = s.sites.count == 1 ? s.sites[0] : ""
            }
        }
        if row.problem == nil {
            if row.login.isEmpty, row.cookies.isEmpty { row.problem = .nothing }
            else if row.password.isEmpty, row.cookies.isEmpty { row.problem = .noPasswordNoCookies }
            else if row.hasLogin, row.site.isEmpty { row.problem = .noSite }
            else if row.code != nil, !row.hasLogin { row.problem = .codeNeedsLogin }
            else if row.hasLogin, row.mailIsSameEntry, row.emailPassword != row.password { row.problem = .mailClash }
        }
        return row
    }
}
