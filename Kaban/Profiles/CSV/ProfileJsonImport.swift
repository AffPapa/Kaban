import Foundation

/// Профили из JSON чужого браузера → та же таблица, что у CSV и Excel: дальше общий предпросмотр, план и запись.
/// Имена полей — только из открытой документации (GoLogin, Octo Browser, Vision, MoreLogin); чего в ней нет — не угадываем.
/// Файл чужой: любой мусор — ошибка словами, а не падение.
enum ProfileJsonImport {
    enum Problem: Error, Equatable {
        /// Не JSON или профилей узнаваемого вида внутри нет.
        case notProfiles
        /// Выгрузка Octo Browser: содержимое закрыто, прочитает его только сам Octo.
        case octoSealed
        case tooBig

        var text: String {
            switch self {
            case .notProfiles: String(localized: "Профили в файле не найдены. Подойдут JSON из GoLogin, Octo Browser, Vision и MoreLogin, таблицы CSV и Excel.")
            case .octoSealed: String(localized: "Файл выгрузки Octo Browser закрыт: прочитать его может только сам Octo. Перенесите профили таблицей — столбцы Profile name, Description, Proxy, Cookie, Folder.")
            case .tooBig: XlsxError.tooBig.text
            }
        }
    }

    /// Прокси был в профиле, но в файле его нет (или это встроенный прокси чужого сервиса). Такая ячейка создаёт профиль
    /// «только через прокси» без прокси: в сеть он не выйдет, пока прокси не назначат.
    static let lostProxy = "proxy-not-in-file"

    /// Столбцы таблицы. Заголовки узнаёт обычное сопоставление (`ProfileCsvField.detect`).
    private static let headers = ["name", "group", "tags", "note", "startUrl", "proxy", "proxyType", "proxyHost", "proxyPort",
                                  "proxyLogin", "proxyPassword", "changeIpUrl", "cookies"]

    static func table(_ data: Data, limits: XlsxLimits = .standard) throws -> ProfileCsvImport.Table {
        guard data.count <= limits.fileBytes else { throw Problem.tooBig }
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw Problem.notProfiles }
        guard let (list, source) = find(root, depth: 0) else {
            throw isOctoSealed(root) ? Problem.octoSealed : Problem.notProfiles
        }
        guard list.count < limits.rows else { throw Problem.tooBig }
        var rows: [[String]] = [headers]
        var broken: [Int] = []
        for (i, item) in list.enumerated() {
            guard let o = item as? [String: Any], service(o) == source else {
                broken.append(i + 1)
                rows.append(Array(repeating: "", count: headers.count))
                continue
            }
            rows.append(row(o, source))
        }
        guard ProfileCsvImport.fits(rows, limits: limits) else { throw Problem.tooBig }
        // Столбцы, пустые во всём файле, в предпросмотре только мешают.
        let used = headers.indices.filter { c in c == 0 || rows.dropFirst().contains { !$0[c].isEmpty } }
        guard var table = ProfileCsvImport.table(rows: rows.map { r in used.map { r[$0] } }) else { throw Problem.notProfiles }
        table.source = source
        table.firstLine = 1   // у JSON нет строки заголовков: номер — порядковый номер профиля в файле
        table.broken = broken
        return table
    }

    // MARK: Узнавание

    /// Чей это профиль — по полям, которых у других нет. Не узнали — nil.
    static func service(_ o: [String: Any]) -> ProfileCsvSource? {
        func has(_ keys: String...) -> Bool { keys.contains { o[$0] != nil } }
        if o["envName"] is String { return .moreLogin }
        if o["profile_name"] is String { return .vision }
        if o["title"] is String, has("start_pages", "description", "storage_options", "fingerprint", "pinned_tag") { return .octo }
        if o["name"] is String, has("browserType", "navigator", "startUrl", "proxyEnabled") { return .goLogin }
        return nil
    }

    /// Обёртки ответов: GoLogin — `profiles`, Octo — `data`, Vision — `data.items`, MoreLogin — `data.dataList`.
    private static let wrappers = ["profiles", "data", "items", "dataList"]

    private static func find(_ any: Any, depth: Int) -> ([Any], ProfileCsvSource)? {
        guard depth < 4 else { return nil }
        if let list = any as? [Any] {
            for case let o as [String: Any] in list { if let s = service(o) { return (list, s) } }
            return nil
        }
        guard let o = any as? [String: Any] else { return nil }
        if let s = service(o) { return ([o], s) }
        for k in wrappers { if let inner = o[k], let found = find(inner, depth: depth + 1) { return found } }
        return nil
    }

    /// Записи выгрузки Octo: `{uuid, title, data}`, старый вид `{data, signature}`; `data` — закрытая строка.
    private static func isOctoSealed(_ root: Any) -> Bool {
        var list = root as? [Any] ?? []
        if let o = root as? [String: Any] { list = o["data"] as? [Any] ?? (o["data"] as? [String: Any])?["exported"] as? [Any] ?? [o] }
        return list.contains { any in
            guard let o = any as? [String: Any], o["data"] is String else { return false }
            return (o["uuid"] is String && o["title"] is String) || o["signature"] is String
        }
    }

    // MARK: Профиль → строка таблицы

    private static func row(_ o: [String: Any], _ source: ProfileCsvSource) -> [String] {
        var name = "", group = "", note = ""
        var tags: [String] = [], pages: [String] = []
        switch source {
        case .goLogin:
            name = text(o["name"]); note = text(o["notes"]); pages = [text(o["startUrl"])]
            // В Kaban группа одна: первая папка — группа, остальные — теги.
            let folders = names(o["folders"])
            group = folders.first ?? ""
            tags = names(o["tags"]) + folders.dropFirst()
        case .octo:
            name = text(o["title"]); note = text(o["description"]); pages = names(o["start_pages"])
            group = names(o["folder"]).first ?? ""; tags = names(o["tags"])
        case .vision:
            name = text(o["profile_name"]); note = text(o["profile_notes"]); tags = names(o["profile_tags"])
        case .moreLogin:
            name = text(o["envName"]); note = text(o["envRemark"]); group = text(o["groupName"]); tags = names(o["tagInfos"])
            pages = names((o["afterStartupConfig"] as? [String: Any])?["autoOpenUrls"])
        default: break
        }
        let p = proxy(o, source)
        return [name, group, tags.map { $0.replacingOccurrences(of: ",", with: " ") }.joined(separator: ", "), note,
                pages.filter { !$0.isEmpty }.joined(separator: "\n"),
                p.line, p.type, p.host, p.port, p.user, p.password, p.changeURL, cookies(o["cookies"])]
    }

    struct ProxyCells: Equatable {
        var line = "", type = "", host = "", port = "", user = "", password = "", changeURL = ""
    }

    private static func proxy(_ o: [String: Any], _ source: ProfileCsvSource) -> ProxyCells {
        // Признаки «профиль работал через прокси», которые не зависят от самого адреса: номер прокси в списке
        // чужого браузера и галочка «прокси включён». Адреса при них нет (объекта нет, он пустой или без адреса) —
        // прокси был и в файл не попал: профиль создаётся закрытым, а не «напрямую».
        let id = text(o[source == .vision ? "proxy_id" : "proxyId"])
        let used = !(id.isEmpty || id == "0") || isOn(o["proxyEnabled"]) || isOn(o["proxy_enabled"])
        var cells = ProxyCells()
        if let p = o["proxy"] as? [String: Any] { cells = proxyCells(p, source) }
        else if let line = o["proxy"] as? String, !line.isEmpty { cells = ProxyCells(line: line) }
        if used, cells == ProxyCells() { cells.line = lostProxy }
        return cells
    }

    /// «Включено» в JSON: true, 1, "true", "1".
    private static func isOn(_ any: Any?) -> Bool {
        if let n = any as? NSNumber { return n.boolValue }
        if let s = any as? String { return ["true", "1", "yes"].contains(s.trimmingCharacters(in: .whitespaces).lowercased()) }
        return false
    }

    /// Прокси-объект по частям. Имена полей у каждого сервиса свои, между собой не пересекаются по смыслу.
    static func proxyCells(_ p: [String: Any], _ source: ProfileCsvSource) -> ProxyCells {
        func first(_ keys: String...) -> String { keys.lazy.map { text(p[$0]) }.first { !$0.isEmpty } ?? "" }
        var c = ProxyCells()
        c.type = source == .moreLogin ? "" : first("mode", "type", "proxy_type").lowercased()   // у MoreLogin тип — число без расшифровки
        c.host = first("host", "proxy_ip", "proxyIp")
        c.port = first("port", "proxy_port", "proxyPort")
        c.user = first("username", "login", "proxy_username")
        c.password = first("password", "proxy_password")
        c.changeURL = first("changeIpUrl", "change_ip_url", "update_url", "refreshUrl")
        if c.type == "none" { return ProxyCells() }
        // Встроенные прокси GoLogin живут только внутри GoLogin; прокси без адреса подключить тоже нельзя.
        if ["gologin", "tor", "geolocation"].contains(c.type) || c.host.isEmpty { return p.isEmpty ? ProxyCells() : ProxyCells(line: lostProxy) }
        return c
    }

    /// Прокси-объект, записанный прямо в ячейку таблицы.
    static func proxyCells(json line: String) -> ProxyCells? {
        guard line.hasPrefix("{"), let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        return proxyCells(o, .goLogin)
    }

    private static func text(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        return ""
    }

    /// Список названий: строки или объекты с названием. Номера вместо названий (UUID) тегом не становятся.
    private static func names(_ any: Any?) -> [String] {
        let list = any as? [Any] ?? any.map { [$0] } ?? []
        return list.compactMap { item in
            let s = (item as? [String: Any]).map { o in ["name", "title", "tagName", "tag_name", "url"].lazy.map { text(o[$0]) }.first { !$0.isEmpty } ?? "" } ?? text(item)
            return s.isEmpty || UUID(uuidString: s) != nil ? nil : s
        }
    }

    private static func cookies(_ any: Any?) -> String {
        if let s = any as? String { return s }
        guard let list = any as? [Any], !list.isEmpty, let data = try? JSONSerialization.data(withJSONObject: list) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
