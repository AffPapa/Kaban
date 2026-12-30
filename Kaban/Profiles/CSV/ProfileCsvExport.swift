import Foundation

/// Выгрузка таблицы профилей в CSV для Excel и Numbers: UTF-8 с BOM, запятая, кавычки по RFC 4180.
/// Пароль прокси — только по галочке (по умолчанию его в файле нет).
enum ProfileCsvExport {
    /// Одна строка таблицы — уже готовые тексты (чистые данные, без базы).
    struct Record: Equatable {
        var number: Int?
        var name: String
        var group = ""
        var tags: [String] = []
        var status = ""
        var note = ""
        var startURL = ""
        var proxyType = ""
        var proxyHost = ""
        var proxyPort = ""
        var proxyUser = ""
        var proxyPassword = ""
        var proxyChangeURL = ""
        var reminders = ""
        var country = ""
        var created: Date?
        /// Сайты сохранённых входов профиля, по одному на вход (от последнего использованного). Только сайты:
        /// имён входа и паролей в таблице нет.
        var accountSites: [String] = []
    }

    /// Столбец «Аккаунты»: число входов и сайты без повторов — «3: instagram.com, tiktok.com». Входов нет — пусто.
    static func accountsText(_ sites: [String]) -> String {
        guard !sites.isEmpty else { return "" }
        var seen = Set<String>()
        let unique = sites.filter { seen.insert($0).inserted }
        return "\(sites.count): \(unique.joined(separator: ", "))"
    }

    static func headers(includePassword: Bool) -> [String] {
        var h: [ProfileCsvField] = [.number, .name, .group, .tags, .status, .note, .reminders, .startURL, .proxyType, .proxyHost, .proxyPort, .proxyUser]
        if includePassword { h += [.proxyPassword, .proxyChangeURL] }
        h += [.country, .created, .accounts]
        return h.map(\.title)
    }

    /// Дата «2026-12-20 14:05» — так её понимают и Excel, и Numbers при любом языке системы.
    static func dateText(_ d: Date?) -> String {
        d.map(dateFormat().string(from:)) ?? ""
    }
    static func date(_ s: String) -> Date? { dateFormat().date(from: s) }
    private static func dateFormat() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }

    static func csv(_ records: [Record], includePassword: Bool) -> String {
        var rows: [[String]] = [headers(includePassword: includePassword)]
        rows.reserveCapacity(records.count + 1)
        for r in records {
            var row = [r.number.map(String.init) ?? "", r.name, r.group, r.tags.joined(separator: ", "), r.status, r.note, r.reminders, r.startURL,
                       r.proxyType, r.proxyHost, r.proxyPort, r.proxyUser]
            if includePassword { row += [r.proxyPassword, r.proxyChangeURL] }
            row += [r.country, dateText(r.created), accountsText(r.accountSites)]
            rows.append(row)
        }
        return CsvCodec.encode(rows)
    }

    /// Строки по профилям — из памяти: номера, группы и теги из кэша пульта, прокси из списка, пароль — из Связки только по галочке.
    @MainActor
    static func records(_ ids: [UUID], includePassword: Bool) -> [Record] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let groups = cache.groupsByID, tagMap = cache.tagMap, numbers = cache.numbers
        let accounts = cache.accounts   // сайты и имена входов одним запросом; в таблицу идут только сайты
        let proxies = Dictionary(app.proxies.proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let reminders = Dictionary(grouping: ProfileReminders.shared.all, by: \.profileID)
        return ids.compactMap { id -> Record? in
            guard let p = app.profiles.profile(id), p.state != .pendingDeletion else { return nil }
            var r = Record(number: numbers[id], name: p.name)
            r.group = p.groupID.flatMap { groups[$0]?.name } ?? ""
            r.tags = tagMap[id] ?? []
            r.status = p.ownStage
            r.note = p.note
            r.startURL = p.startURL
            r.reminders = (reminders[id] ?? []).map(\.csvLine).joined(separator: "\n")
            r.created = p.createdAt
            r.accountSites = accounts[id]?.list.map(\.host) ?? []
            if let px = p.proxyID.flatMap({ proxies[$0] }) {
                r.proxyType = px.proto.rawValue
                r.proxyHost = px.host
                r.proxyPort = String(px.port)
                r.proxyUser = px.username
                r.country = px.countryName
                if includePassword {   // ссылка смены адреса — тоже ключ к прокси: в ней номер доступа у поставщика
                    r.proxyChangeURL = px.changeIPURL
                    if case .ok(let pw) = app.proxies.passwordState(px) { r.proxyPassword = pw }
                }
            } else if p.proxyOnly { r.proxyType = closedMark }
            return r
        }
    }

    /// В столбце «Тип прокси» у профиля, которому без прокси в сеть нельзя, а прокси нет: на другом Mac он останется закрытым.
    static var closedMark: String { String(localized: "прокси не назначен") }

    /// Таблицу «с паролями» записать полностью нельзя: у этих профилей пароль прокси есть, но из Связки ключей он
    /// не прочитался. Файл с пустым паролем на их месте выглядел бы как удачная выгрузка — поэтому он не пишется вовсе.
    struct MissingPasswords: Error, Equatable {
        /// Названия профилей (не секрет).
        var profiles: [String]
        var text: String {
            let shown = profiles.prefix(5).map { "«\($0)»" }.joined(separator: ", ")
            let names = profiles.count > 5 ? String(localized: "\(shown) и ещё \(profiles.count - 5)") : shown
            return String(localized: "Пароль прокси не прочитался из Связки ключей у профилей: \(names). Таблица с паролями не сохранена — в ней остались бы пустые пароли. Введите пароль этих прокси заново в «Прокси» или сохраните таблицу без паролей.")
        }
    }

    /// Профили из списка, у чьего прокси пароль есть, а прочитать его не удалось.
    @MainActor
    static func missingPasswords(_ ids: [UUID]) -> [String] {
        let app = BrowserApp.shared
        return ids.compactMap { id -> String? in
            guard let p = app.profiles.profile(id), p.state != .pendingDeletion, let px = app.proxies.proxy(p.proxyID),
                  app.proxies.passwordState(px) == .missing else { return nil }
            return p.name
        }
    }

    /// Записать файл (права 0600: в заметках и логинах может быть личное). С паролями — только если прочитались все
    /// (`MissingPasswords`).
    @MainActor
    static func write(_ ids: [UUID], includePassword: Bool, to url: URL) throws -> Int {
        if includePassword {
            let gaps = missingPasswords(ids)
            if !gaps.isEmpty { throw MissingPasswords(profiles: gaps) }
        }
        let recs = records(ids, includePassword: includePassword)
        try SecureFile.write(csv(recs, includePassword: includePassword), to: url)
        return recs.count
    }

    /// «Экспорт таблицы профилей (CSV)…» (команда ⌘K): то же окно «Перенести профили…», формат — таблица CSV.
    /// Галочка пароля и предупреждение — в самом окне сохранения, итог — плашкой.
    @MainActor
    static func run(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        ProfilesWindow.model.transfer(ids, format: .csv)
    }
}
