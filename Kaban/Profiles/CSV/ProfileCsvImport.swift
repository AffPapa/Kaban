import Foundation

/// Импорт профилей из таблицы CSV: разбор и план (чистая логика, без базы) и запись пачкой — одной транзакцией.
enum ProfileCsvImport {
    /// Таблица из файла: заголовки, строки данных (выровнены по ширине заголовка), разделитель и откуда она.
    struct Table: Equatable {
        var headers: [String]
        var rows: [[String]]
        var delimiter: Character
        var source: ProfileCsvSource
        /// Номер первой строки данных для человека: в таблице — 2 (первая — заголовки), в JSON — 1.
        var firstLine = 2
        /// Записи файла, которые профилем не оказались (номера строк) — попадут в «пропущено».
        var broken: [Int] = []
        /// Строки (номера для человека), где заполненных ячеек больше, чем столбцов в заголовке: лишнее обрезается,
        /// а что куда съехало — не понять. Такая строка профилем не становится — пропуск с причиной.
        var wide: [Int] = []
    }

    /// Разобрать текст CSV. nil — нет даже строки заголовков.
    static func table(_ text: String, delimiter: Character? = nil) -> Table? {
        try? table(checked: text, delimiter: delimiter)
    }

    /// Таблица из готовых строк (первая — заголовки): общий вход для CSV и для таблицы Excel.
    static func table(rows: [[String]], delimiter: Character = ",") -> Table? {
        var all = rows
        guard !all.isEmpty else { return nil }
        let headers = all.removeFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let width = headers.count
        var wide: [Int] = []
        let rows = all.enumerated().map { n, r -> [String] in
            if r.count == width { return r }
            if r.count > width {
                // Пустой хвост «,,,» из Excel — не беда; заполненная лишняя ячейка значит, что строка съехала.
                if r[width...].contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { wide.append(n + 2) }
                return Array(r.prefix(width))
            }
            return r + Array(repeating: "", count: width - r.count)
        }
        return Table(headers: headers, rows: rows, delimiter: delimiter, source: .detect(headers), wide: wide)
    }

    /// Таблица Excel (.xlsx) из байтов файла. Ошибка — `XlsxError` с текстом для человека; nil — лист пустой.
    static func table(spreadsheet data: Data, limits: XlsxLimits = .standard) throws -> Table? {
        let rows = try XlsxReader.rows(data, limits: limits)
        guard fits(rows, limits: limits) else { throw XlsxError.tooBig }
        return table(rows: rows)
    }

    /// Таблица CSV с пределами: столбцы, длина ячейки, общий объём (числа строк предел не касается — см. `csvCells`).
    static func table(checked text: String, delimiter: Character? = nil, limits: XlsxLimits = .standard) throws -> Table? {
        guard text.utf8.count <= limits.fileBytes else { throw XlsxError.tooBig }
        let body = text.hasPrefix(CsvCodec.bom) ? String(text.dropFirst()) : text
        let sep = delimiter ?? CsvCodec.detectDelimiter(body)
        // Незакрытая кавычка — ошибка с номером строки (`CsvCodec.UnclosedQuote`), а не «всё остальное — одна ячейка».
        let rows = try CsvCodec.parseChecked(body, delimiter: sep)
        guard fits(rows, limits: limits, csv: true) else { throw XlsxError.tooBig }
        return table(rows: rows, delimiter: sep)
    }

    /// Строки укладываются в пределы. Отдельно — ширина шапки × число строк: `table(rows:)` выравнивает по ней каждую строку.
    static func fits(_ rows: [[String]], limits: XlsxLimits, csv: Bool = false) -> Bool {
        guard csv || rows.count <= limits.rows, (rows.first?.count ?? 0) * rows.count <= (csv ? limits.csvCells : limits.cells) else { return false }
        var bytes = 0
        for r in rows {
            guard r.count <= limits.columns else { return false }
            for c in r {
                let n = c.utf8.count
                bytes += n
                guard n <= limits.cellBytes, bytes <= limits.textBytes else { return false }
            }
        }
        return true
    }

    /// Строка, готовая стать профилем.
    struct Row: Equatable {
        var line: Int
        /// Номер профиля из столбца «№» своей таблицы (в профиль не пишется; по нему обновление различает одноимённых).
        var number: Int?
        var name = ""
        var group = ""
        var tags: [String] = []
        var status = ""
        var note = ""
        /// Основного столбца «Заметка» в строке нет: `note` собрана только из дописываемого (столбцы «В заметку», лишние
        /// стартовые страницы). При обновлении найденного профиля такая заметка дописывается к прежней, а не заменяет её.
        var noteAppends = false
        var startURL = ""
        var reminders = ""
        var proxy: ProxyParser.Parsed?
        /// Текст куки, если формат узнан.
        var cookies: String?
        /// В строке были куки, но формат не узнан — профиль создаётся без них.
        var cookiesUnrecognized = false
        /// У профиля был прокси, но в файле его нет: профиль создаётся «только через прокси» и без прокси в сеть не выйдет.
        var proxyLost = false
    }

    struct Skip: Equatable {
        var line: Int
        var reason: String
    }

    struct Plan: Equatable {
        var rows: [Row] = []
        var skipped: [Skip] = []
    }

    /// Значения «без прокси» в столбце типа (AdsPower пишет noproxy).
    private static let noProxyWords: Set<String> = ["", "noproxy", "no proxy", "no_proxy", "none", "direct", "без прокси", "нет", "-"]

    /// «Прокси нужен, но его нет» (`ProfileCsvExport.closedMark`) — на любом языке интерфейса, с которым таблицу сохранили.
    private static let closedWords: Set<String> = ["прокси не назначен", "proxy not assigned", ProfileJsonImport.lostProxy]

    /// Тип прокси из ячейки: `.some(nil)` — без прокси, `nil` — тип не поддерживается.
    static func proxyType(_ raw: String) -> ProxyProtocol?? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if noProxyWords.contains(t) { return .some(nil) }
        switch t {
        case "http": return .some(.http)
        case "https", "ssl": return .some(.https)
        case "socks5", "socks", "socks5h", "socks 5": return .some(.socks5)
        default: return nil
        }
    }

    /// `own` — таблица самого Kaban: теги в ней разделены только запятой, как в карточке; «;» и «|» — часть названия.
    /// В чужих таблицах это тоже разделители.
    static func splitTags(_ raw: String, own: Bool = false) -> [String] {
        var seen = Set<String>()
        return raw.split(whereSeparator: { (own ? ",\n\r" : ",;|\n\r").contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Статус: готовое значение — названием на языке интерфейса, иначе как в файле.
    static func status(_ raw: String) -> String {
        // Перевод строки внутри названия — пробел, как в справочнике этапов: иначе профиль не попадёт в фильтр своего этапа.
        let t = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)   // как `ProfileStore.stageName`
        return ProfileStages.display(t)
    }

    /// Куки из ячейки: (текст, узнан ли формат). Пустая ячейка — (nil, true).
    static func cookies(_ raw: String) -> (text: String?, recognized: Bool) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != "[]", t != "{}" else { return (nil, true) }
        guard let items = try? CookieCodec.decode(t), !items.isEmpty else { return (nil, false) }
        return (t, true)
    }

    /// План: что станет профилями, что пропущено и почему. Номера строк — как в таблице (заголовок — строка 1).
    static func plan(_ table: Table, mapping: [ProfileCsvField]) -> Plan {
        var plan = Plan(skipped: table.broken.map { Skip(line: $0, reason: String(localized: "запись не похожа на профиль")) })
        var col: [ProfileCsvField: Int] = [:]
        for (i, f) in mapping.enumerated() where f != .ignore && f != .toNote && !f.informational && col[f] == nil { col[f] = i }
        // «В заметку» — сколько угодно столбцов, все дописываются в заметку профиля.
        let extra = mapping.enumerated().filter { $0.element == .toNote && $0.offset < table.headers.count }.map(\.offset)
        let loaded = Array(col.values) + extra
        let wide = Set(table.wide)
        let numberCol = mapping.firstIndex(of: .number)
        // «proxyid» из чужой таблицы — номер прокси в списке того браузера. Сам прокси по нему взять неоткуда, но
        // заполненный номер значит, что профиль работал через прокси: без адреса он создаётся закрытым, а не «напрямую».
        let proxyIdCol = table.headers.indices.first { ProfileCsvField.normalize(table.headers[$0]) == "proxyid" && (mapping.count <= $0 || mapping[$0] == .ignore) }
        let labels = extra.map { noteLabel(table.headers[$0]) }
        for (n, r) in table.rows.enumerated() {
            let line = n + table.firstLine
            if wide.contains(line) {
                plan.skipped.append(Skip(line: line, reason: String(localized: "в строке больше ячеек, чем столбцов в заголовке")))
                continue
            }
            func v(_ f: ProfileCsvField) -> String {
                guard let i = col[f], i < r.count else { return "" }
                return CsvCodec.unescapeFormula(r[i].trimmingCharacters(in: .whitespacesAndNewlines))
            }
            // Строка без единого загружаемого значения (хвост «,,,,» из Excel) — просто пропускаем.
            if loaded.allSatisfy({ $0 >= r.count || r[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            var row = Row(line: line)
            row.number = numberCol.flatMap { $0 < r.count ? Int(r[$0].trimmingCharacters(in: .whitespacesAndNewlines)) : nil }
            row.name = v(.name)
            row.group = v(.group)
            row.tags = splitTags(v(.tags), own: table.source == .kaban)
            row.status = status(v(.status))
            row.note = col[.note].flatMap { $0 < r.count ? CsvCodec.unescapeFormula(r[$0]) : nil }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mainNote = row.note
            row.note = appendToNote(row.note, zip(extra, labels).compactMap { i, label -> String? in
                guard i < r.count else { return nil }
                let text = CsvCodec.unescapeFormula(r[i]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                // Свой столбец «В заметку» — текст как есть; чужой (логин, User-Agent…) — с названием столбца, чтобы было понятно, что это.
                let header = table.headers[i]
                return ProfileCsvField.detect(header) == .toNote || header.isEmpty ? text : "\(label): \(text)"
            })
            row.reminders = v(.reminders)
            let pages = startPages(v(.startURL))
            row.startURL = pages.first ?? ""
            if pages.count > 1 { row.note = appendToNote(row.note, [String(localized: "Ещё стартовые страницы: \(pages.dropFirst().joined(separator: " "))")]) }
            row.noteAppends = mainNote.isEmpty && !row.note.isEmpty
            switch proxy(line: v(.proxy), type: v(.proxyType), host: v(.proxyHost), port: v(.proxyPort),
                         user: v(.proxyUser), password: v(.proxyPassword), changeURL: v(.proxyChangeURL)) {
            case .success(let p): row.proxy = p
            case .failure(.notInFile): row.proxyLost = true
            case .failure(let why): plan.skipped.append(Skip(line: line, reason: why.text)); continue
            }
            if row.proxy == nil, !row.proxyLost, let i = proxyIdCol, i < r.count {
                let id = r[i].trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty, id != "0", !noProxyWords.contains(id.lowercased()) { row.proxyLost = true }
            }
            let c = cookies(col[.cookies].map { $0 < r.count ? r[$0] : "" } ?? "")
            row.cookies = c.text
            row.cookiesUnrecognized = !c.recognized
            plan.rows.append(row)
        }
        return plan
    }

    /// Название столбца перед значением в заметке — не длиннее этого. Заголовок повторяется в заметке каждой строки:
    /// без предела таблица с заголовком в мегабайт и тысячами строк разворачивалась в гигабайты заметок.
    static let noteLabelLimit = 80

    static func noteLabel(_ header: String) -> String {
        let one = header.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return one.count > noteLabelLimit ? String(one.prefix(noteLabelLimit)) + "…" : one
    }

    /// Заметка с дописанными строками: каждая с новой строки, после того, что уже было в столбце «Заметка».
    static func appendToNote(_ note: String, _ lines: [String]) -> String {
        ([note] + lines).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Стартовые страницы ячейки: чужие браузеры открывают несколько, по одной на строку. В профиле Kaban она одна,
    /// остальные уходят в заметку. Файл чужой: берутся только адреса сайтов, `file:`, `javascript:` и прочее — нет.
    static func startPages(_ raw: String) -> [String] {
        raw.replacingOccurrences(of: ",http", with: " http").split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",;")) }.filter { s in
            let scheme = s.prefix { $0 != ":" && $0 != "/" && $0 != "?" }.lowercased()
            guard !s.isEmpty, scheme.count < s.count, s.dropFirst(scheme.count).first == ":" else { return !s.isEmpty }
            // Двоеточие после имени с точкой — порт («example.com:8080»), а не схема.
            return ["http", "https", "kaban"].contains(scheme) || scheme.contains(".")
        }
    }

    /// Профили, которые уже есть в Kaban, — чтобы повторный импорт того же файла не плодил дублей. Узнаются по названию
    /// (без учёта регистра); строка без названия — по прокси у профиля с именем «Профиль N». Сколько одноимённых уже
    /// есть, столько строк и пропускается: два «fb» в файле при одном «fb» в списке дадут один новый.
    static func skippingExisting(_ plan: Plan, _ existing: [Existing]) -> Plan {
        // Один существующий профиль расходуется один раз — по имени или по прокси, а не дважды (номер в `existing`).
        var byName: [String: [Int]] = [:], byProxy: [String: [Int]] = [:]
        for (i, e) in existing.enumerated() {
            byName[e.name.lowercased(), default: []].append(i)
            if e.autoNamed, let k = e.proxyKey { byProxy[k, default: []].append(i) }
        }
        var used = Set<Int>()
        func take(_ list: [Int]?, where fits: (Existing) -> Bool = { _ in true }) -> Bool {
            guard let i = list?.first(where: { !used.contains($0) && fits(existing[$0]) }) else { return false }
            used.insert(i)
            return true
        }
        var out = Plan(skipped: plan.skipped)
        for row in plan.rows {
            let there: Bool
            if row.name.isEmpty {
                there = row.proxy.map { p in
                    take(byProxy[ProxyRecord.dedupeKey(p)]) { p.typeGuessed || $0.proto == nil || $0.proto == p.proto }
                } ?? false
            } else {
                there = take(byName[row.name.lowercased()])
            }
            if there { out.skipped.append(Skip(line: row.line, reason: String(localized: "такой профиль уже есть"))) } else { out.rows.append(row) }
        }
        return out
    }

    struct Existing: Equatable {
        var name: String
        var proxyKey: String?
        var proto: ProxyProtocol?
        /// Имя дал Kaban («Профиль 12»): в файле у такой строки названия не было.
        var autoNamed = false
    }

    @MainActor
    static func existingProfiles() -> [Existing] {
        let app = BrowserApp.shared
        let keys = Dictionary(app.proxies.proxies.map { ($0.id, app.proxies.dedupeKey($0)) }, uniquingKeysWith: { a, _ in a })
        let prefix = String(localized: "Профиль") + " "
        return app.profiles.profiles.filter { $0.state != .pendingDeletion }.map { p in
            Existing(name: p.name, proxyKey: p.proxyID.flatMap { keys[$0] }, proto: app.proxies.proxy(p.proxyID)?.proto,
                     autoNamed: p.name.hasPrefix(prefix) && Int(p.name.dropFirst(prefix.count)) != nil)
        }
    }

    /// Честная строка для предпросмотра: какие известные столбцы чужой выгрузки не переносятся. Таких нет — nil.
    static func notCarriedNote(_ table: Table, mapping: [ProfileCsvField]) -> String? {
        let list = ProfileCsvField.notCarried(headers: table.headers, mapping: mapping)
        guard !list.isEmpty else { return nil }
        let names = list.joined(separator: ", ")
        return String(localized: "Не переносятся столбцы: \(names). Устройство профиля (User-Agent, размер экрана) Kaban подбирает сам; остальное можно сохранить в заметке — выберите для столбца «В заметку».")
    }

    /// Ещё две честные строки предпросмотра для чужой выгрузки: чужое устройство не переносится (если об этом ещё не
    /// сказано строкой про столбцы), а тип прокси MoreLogin записан числом. Сказать нечего — nil.
    static func foreignNote(_ table: Table, mapping: [ProfileCsvField]) -> String? {
        var out: [String] = []
        if table.source != .kaban, table.source != .other, notCarriedNote(table, mapping: mapping) == nil {
            out.append(String(localized: "Устройство из чужого браузера не переносится: Kaban подберёт каждому профилю своё."))
        }
        if table.source == .moreLogin, mapping.contains(.proxyHost), !mapping.contains(.proxyType) {
            out.append(String(localized: "Тип прокси в файле MoreLogin записан числом, расшифровки у нас нет: прокси добавятся как HTTP. Если это SOCKS5, поменяйте тип в «Прокси»."))
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    enum ProxyProblem: Error, Equatable {
        case unsupportedType(String), unreadable
        /// Прокси у профиля был, но в файл не попал (`ProfileJsonImport.lostProxy`).
        case notInFile
        var text: String {
            switch self {
            case .unsupportedType(let t): String(localized: "тип прокси «\(t)» не поддерживается")
            case .unreadable: String(localized: "прокси не распознан")
            case .notInFile: String(localized: "прокси нет в файле")
            }
        }
    }

    /// Прокси строки: строкой целиком (любой формат, который понимает «Прокси») или по частям — хост, порт, логин, пароль.
    /// Без прокси — `.success(nil)`. Прокси указан, но не разобран — ошибка: такой профиль пошёл бы с настоящего IP.
    static func proxy(line: String, type: String, host: String, port: String, user: String, password: String,
                      changeURL: String) -> Result<ProxyParser.Parsed?, ProxyProblem> {
        if let c = ProfileJsonImport.proxyCells(json: line) {   // прокси объектом JSON прямо в ячейке
            return proxy(line: c.line, type: c.type, host: c.host, port: c.port, user: c.user, password: c.password,
                         changeURL: c.changeURL.isEmpty ? changeURL : c.changeURL)
        }
        if line == ProfileJsonImport.lostProxy { return .failure(.notInFile) }
        let kind = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), closed = closedWords.contains(kind)
        guard let typed = closed ? .some(nil) : proxyType(type) else { return .failure(.unsupportedType(type.trimmingCharacters(in: .whitespaces))) }
        let hasLine = !line.isEmpty && !noProxyWords.contains(line.lowercased())
        let hasParts = !host.isEmpty
        guard hasLine || hasParts else {
            // Адреса нет. «Без прокси» — только если так и написано или о прокси в строке нет ни слова; тип, порт или
            // логин без адреса значат, что прокси был и потерялся: такой профиль закрыт, а не «напрямую».
            let saysNone = !line.isEmpty || (!kind.isEmpty && typed == nil && !closed)
            let traces = typed != nil || (!port.isEmpty && port != "0") || !user.isEmpty || !password.isEmpty || !changeURL.isEmpty
            return closed || (traces && !saysNone) ? .failure(.notInFile) : .success(nil)
        }
        // Тип «без прокси» при заполненном адресе — адрес важнее (так пишут шаблоны, где тип не обязателен).
        let proto = typed ?? .http
        var parsed: ProxyParser.Parsed
        if hasLine {
            guard let p = ProxyParser.parse(line, defaultProtocol: proto) else { return .failure(.unreadable) }
            parsed = p
        } else {
            let h = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            // Свой CSV пишет IPv6 без скобок (так он хранится): в отдельном столбце адреса это тоже годный адрес.
            if ProxyParser.validHost(host) || (h.contains(":") && ProxyParser.isBareHost(h)), let pt = Int(port), (1...65535).contains(pt) {
                // Тип в своём столбце не написан — он предположен, как у строки прокси без «socks5://»: сохранённый
                // SOCKS5 с тем же адресом не должен молча стать HTTP.
                parsed = ProxyParser.Parsed(proto: proto, host: h, port: pt, username: user, password: password, typeGuessed: typed == nil)
            } else if port.isEmpty, let p = ProxyParser.parse(host, defaultProtocol: proto) {
                // В чужих таблицах в столбце «Адрес прокси» бывает вся строка целиком (адрес:порт:логин:пароль).
                parsed = p
            } else { return .failure(.unreadable) }
        }
        if typed != nil { parsed.typeGuessed = false }   // тип написан в своём столбце
        // Логин и пароль из своих столбцов — если в самой строке прокси их не было.
        if parsed.password.isEmpty { parsed.password = password }
        if parsed.username.isEmpty { parsed.username = user }
        if parsed.changeIPURL.isEmpty, changeURL.lowercased().hasPrefix("http") { parsed.changeIPURL = changeURL }
        return .success(parsed)
    }

    // MARK: - Запись

    struct Outcome {
        var created: [UUID] = []
        var skipped: [Skip] = []
        var proxiesAdded = 0
        var proxiesReused = 0
        /// Новые прокси, чей пароль Связка ключей не приняла.
        var proxiesNoPassword = 0
        /// Профиль → текст куки: загружаются в хранилища после записи профилей.
        var cookieJobs: [(profileID: UUID, text: String)] = []
        /// Строки, где куки были, но формат не узнан.
        var cookieLines: [Int] = []
        /// Строки, где прокси был, но в файле его нет: профили закрыты для сети, пока прокси не назначат.
        var proxyLostLines: [Int] = []
        /// База не приняла пачку — ничего не создано.
        var failed = false
    }

    /// Создать профили по плану: группы, прокси (без повторов — уже сохранённые берутся как есть), профили и теги —
    /// одной общей транзакцией и одним обновлением списка. Сбой любой части — не создаётся ничего.
    @MainActor
    static func apply(_ plan: Plan, storesLeft: Int? = nil) -> Outcome {
        var out = Outcome(skipped: plan.skipped)
        // Каждая строка с куки заводит хранилище WebKit, а их запас на запуск ограничен: строки сверх него
        // не добавляются вовсе — куки в них могли бы не сохраниться.
        var plan = plan
        var left = storesLeft ?? BrowserApp.shared.registry.budgetLeft
        plan.rows = plan.rows.filter { row in
            guard row.cookies != nil else { return true }
            left -= 1
            if left < 0 { out.skipped.append(Skip(line: row.line, reason: String(localized: "запас профилей с куки на этот запуск кончился, добавьте после перезапуска Kaban"))) }
            return left >= 0
        }
        guard !plan.rows.isEmpty else { return out }
        let app = BrowserApp.shared
        let store = app.profiles, proxies = app.proxies, db = store.dbHandle
        var addedProxyIDs: [UUID] = []
        var newProfiles: [Profile] = []
        do {
            try db.transaction {
                // Группы: по имени без учёта регистра; новые — разными цветами, как «Новая группа…».
                var groupByName = Dictionary(store.groups().map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
                var groupCount = groupByName.count
                for name in plan.rows.map(\.group) where !name.isEmpty && groupByName[name.lowercased()] == nil {
                    let g = ProfileGroup(name: name, color: ProfileColor.allCases[groupCount % ProfileColor.allCases.count], sortOrder: groupCount)
                    try db.run("INSERT INTO profile_groups(id,name,color,sort_order) VALUES(?,?,?,?)", [g.id, g.name, g.color.rawValue, g.sortOrder])
                    groupByName[name.lowercased()] = g.id
                    groupCount += 1
                }

                // Прокси: точно такой уже есть (адрес, порт, логин, пароль) — берём его; новые — одной пачкой.
                // Строки, которые отличаются только паролем, — разные прокси (сессия поставщика в пароле).
                let wanted = plan.rows.compactMap(\.proxy)
                let before = ProxyMatcher(proxies)
                out.proxiesReused = Set(wanted.compactMap { before.find($0)?.id }).count
                _ = proxies.takeRefusedPasswords()   // счёт только этой таблицы
                let (added, _) = proxies.addBatch(wanted)
                out.proxiesNoPassword = proxies.takeRefusedPasswords()
                addedProxyIDs = added.map(\.id)
                let saved = ProxyMatcher(proxies)
                out.proxiesAdded = added.count
                if wanted.contains(where: { saved.find($0) == nil }) { throw SQLError(message: "csv: прокси не сохранились") }

                // Профили: пустое имя — «Профиль N»; отпечаток — как у нового профиля, под прокси, если он уже проверен.
                var taken = Set(store.profiles.filter { $0.state != .pendingDeletion }.map(\.name))
                var order = (store.profiles.map(\.sortOrder).max() ?? 0)
                let now = Date()
                let prefix = String(localized: "Профиль")
                var nextN = store.active.count + 1
                let records = Dictionary(proxies.proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for (i, row) in plan.rows.enumerated() {
                    var name = row.name
                    if name.isEmpty {
                        while taken.contains("\(prefix) \(nextN)") { nextN += 1 }
                        name = "\(prefix) \(nextN)"
                    }
                    taken.insert(name)
                    var p = Profile(name: name)
                    order += 1
                    p.sortOrder = order
                    p.createdAt = now.addingTimeInterval(Double(i) / 1000)   // порядок как в таблице
                    p.groupID = row.group.isEmpty ? nil : groupByName[row.group.lowercased()]
                    p.status = row.status
                    p.note = row.note
                    p.startURL = row.startURL
                    p.proxyID = row.proxy.flatMap { saved.find($0)?.id }
                    if p.proxyID == nil, row.proxyLost || row.proxy != nil { p.netMode = .proxy }   // прокси потерян или не сохранился — закрыт для сети
                    let px = p.proxyID.flatMap { records[$0] }
                    p.giveDevice(proxy: px)
                    newProfiles.append(p)
                }
                store.saveMany(newProfiles)
                guard newProfiles.allSatisfy({ store.profile($0.id) != nil }) else { throw SQLError(message: "csv: профили не сохранились") }

                // Теги: существующие по имени без учёта регистра, новые добавляются один раз.
                var tagByName: [String: UUID] = [:]
                for r in try db.query("SELECT id,name FROM tags") { if let id = r.uuid("id") { tagByName[r.string("name").lowercased()] = id } }
                for (p, row) in zip(newProfiles, plan.rows) {
                    for t in row.tags {
                        let id: UUID
                        if let have = tagByName[t.lowercased()] { id = have } else {
                            id = UUID()
                            try db.run("INSERT INTO tags(id,name,color) VALUES(?,?,?)", [id, t, "gray"])
                            tagByName[t.lowercased()] = id
                        }
                        try db.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) VALUES(?,?)", [p.id, id])
                    }
                }
            }
        } catch {
            NSLog("Kaban: импорт CSV отменён: %@", String(describing: error))
            for id in addedProxyIDs { proxies.secrets.set("proxy.\(id.uuidString)", nil) }
            proxies.reload(); proxies.notifyChange()
            // События «создан» уже стоят в очереди журнала (их ставит `saveMany`), а самих профилей после отката нет.
            store.journal.forget(newProfiles.map(\.id))
            store.reload(); store.notifyChange()
            out.failed = true
            out.proxiesAdded = 0; out.proxiesReused = 0; out.proxiesNoPassword = 0
            return out
        }
        ProfileReminders.shared.save(zip(newProfiles, plan.rows).flatMap { ProfileReminder.read(csv: $1.reminders, profile: $0.id) })
        store.notifyChange()   // группы и теги появились вместе с профилями — одно обновление
        out.created = newProfiles.map(\.id)
        AutoWarm.shared.profilesCreated(zip(newProfiles, plan.rows).filter { $0.1.cookies == nil }.map(\.0.id))   // строка с куки — не «новый» профиль
        for (p, row) in zip(newProfiles, plan.rows) {
            if let c = row.cookies { out.cookieJobs.append((p.id, c)) }
            if row.cookiesUnrecognized { out.cookieLines.append(row.line) }
            if row.proxyLost { out.proxyLostLines.append(row.line) }
        }
        return out
    }

    /// Загрузить куки в созданные профили. `progress(сделано, всего)`. Возвращает, у скольких профилей куки легли.
    @MainActor
    static func importCookies(_ jobs: [(profileID: UUID, text: String)], progress: (Int, Int) -> Void = { _, _ in }) async -> Int {
        var ok = 0
        for (i, job) in jobs.enumerated() {
            if await CookieWorkbench.importText(job.text, into: job.profileID) > 0 { ok += 1 }
            progress(i + 1, jobs.count)
        }
        return ok
    }

    // MARK: - Итог

    /// «Создано 12, пропущено 3» и причины по группам: «прокси не распознан — строки 4, 9».
    static func summary(_ o: Outcome, cookiesLoaded: Int? = nil) -> (title: String, info: String) {
        if o.failed {
            return (String(localized: "Профили не созданы"),
                    String(localized: "Профили не сохранились — ничего не изменено. Проверьте свободное место на диске и попробуйте ещё раз."))
        }
        let title = String(localized: "Создано \(o.created.count), пропущено \(o.skipped.count)")
        var lines: [String] = []
        let byReason = Dictionary(grouping: o.skipped, by: \.reason)
        for reason in byReason.keys.sorted() {
            let rows = byReason[reason]!.map(\.line)
            lines.append(String(localized: "Пропущено — \(reason): строки \(lineList(rows))"))
        }
        if o.proxiesAdded + o.proxiesReused > 0 {
            lines.append(String(localized: "Прокси: новых \(o.proxiesAdded), уже были в списке \(o.proxiesReused)"))
        }
        if o.proxiesNoPassword > 0 { lines.append(ProxyStore.noPasswordText(o.proxiesNoPassword)) }
        if !o.proxyLostLines.isEmpty { lines.append(proxyLostText(o.proxyLostLines)) }
        if let cookiesLoaded, !o.cookieJobs.isEmpty {
            lines.append(String(localized: "Куки загружены в профилей: \(cookiesLoaded) из \(o.cookieJobs.count)"))
        }
        if !o.cookieLines.isEmpty {
            lines.append(String(localized: "Куки не распознаны (профили созданы без куки): строки \(lineList(o.cookieLines))"))
        }
        return (title, lines.joined(separator: "\n"))
    }

    static func proxyLostText(_ lines: [Int]) -> String {
        String(localized: "Прокси этих профилей в файле нет: строки \(lineList(lines)). Они закрыты: без прокси в сеть не выйдут. Назначьте им прокси.")
    }

    /// «4, 9, 12». Длинный список (больше `limit` номеров) сворачивает соседние номера в отрезки — «4–40, 52, 60–75»:
    /// так по итогу можно найти каждую строку. «и ещё N» остаётся, только когда и отрезков больше `limit`.
    static func lineList(_ lines: [Int], limit: Int = 12) -> String {
        guard lines.count > limit else { return lines.map(String.init).joined(separator: ", ") }
        var runs: [(from: Int, to: Int)] = []
        for n in lines {
            if let last = runs.last, n == last.to + 1 { runs[runs.count - 1].to = n } else { runs.append((n, n)) }
        }
        let shown = runs.prefix(limit).map { $0.from == $0.to ? "\($0.from)" : $0.to == $0.from + 1 ? "\($0.from), \($0.to)" : "\($0.from)–\($0.to)" }
            .joined(separator: ", ")
        let rest = runs.dropFirst(limit).reduce(0) { $0 + $1.to - $1.from + 1 }
        return rest > 0 ? String(localized: "\(shown) и ещё \(rest)") : shown
    }
}
