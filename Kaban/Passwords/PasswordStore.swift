import Foundation
import LocalAuthentication

/// Логин сайта в профиле. Пароль, ключ кодов входа и запасные коды — только в хранилище секретов (Keychain);
/// в базе — сайт, имя, почта, телефон, заметка и отметки «есть ключ кодов», «есть запасные коды».
struct LoginItem: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var profileID: UUID
    var host: String
    var username: String
    var createdAt = Date()
    var lastUsed: Date?
    /// Данные аккаунта (схема 5): почта, телефон и заметка — обычным текстом, как имя.
    var email = ""
    var phone = ""
    var note = ""
    /// У записи есть ключ кодов входа / запасные коды. Сами они — в Связке ключей (`PasswordStore+Account.swift`).
    var hasCode = false
    var hasBackupCodes = false
}

/// Аккаунт профиля для таблицы профилей и поиска: сайт и имя сохранённого входа. Пароля здесь нет.
struct ProfileAccount: Equatable, Hashable, Sendable {
    var host: String
    var username: String
    /// Почта записи — только для поиска профиля (таблица и ⌘K); в столбце «Аккаунты» её нет.
    var email = ""
}

/// Менеджер паролей: свой список на каждый профиль.
@MainActor
final class PasswordStore {
    let db: SQLiteDatabase
    let secrets: SecretStore
    init(db: SQLiteDatabase, secrets: SecretStore) { self.db = db; self.secrets = secrets }

    /// Имя записи пароля в Связке ключей. Ключ кодов входа и запасные коды лежат рядом: `codeKey`, `backupKey`.
    func key(_ l: LoginItem) -> String { "profile.\(l.profileID.uuidString).login.\(l.id.uuidString)" }

    /// Сайт без «www.» и «m.» — один логин подходит к обоим.
    nonisolated static func normalize(_ host: String) -> String {
        SiteHost.normalized(host)
    }

    func row(_ r: SQLRow) -> LoginItem? {
        guard let id = r.uuid("id"), let pid = r.uuid("profile_id") else { return nil }
        return LoginItem(id: id, profileID: pid, host: r.string("host"), username: r.string("username"), createdAt: r.date("created_at") ?? Date(), lastUsed: r.date("last_used"),
                         email: r.string("email"), phone: r.string("phone"), note: r.string("note"),
                         hasCode: r.bool("has_code"), hasBackupCodes: r.bool("has_backup"))
    }

    func all(_ profileID: UUID) -> [LoginItem] {
        ((try? db.query("SELECT * FROM logins WHERE profile_id=? ORDER BY host, username", [profileID])) ?? []).compactMap(row)
    }

    /// Входы всех рабочих профилей — поиск «в каком профиле этот вход». Паролей в ответе нет, Связка ключей не трогается.
    func everywhere() -> [LoginItem] {
        let active = Set(BrowserApp.shared.profiles.active.map(\.id))
        return ((try? db.query("SELECT * FROM logins ORDER BY host, username", [])) ?? []).compactMap(row).filter { active.contains($0.profileID) }
    }

    /// Запись «сайт + имя» профиля — одна (`host` уже приведён `normalize`).
    private func login(_ profileID: UUID, _ host: String, _ username: String) -> LoginItem? {
        (try? db.query("SELECT * FROM logins WHERE profile_id=? AND host=? AND username=?", [profileID, host, username]))?.first.flatMap(row)
    }

    /// Логины для страницы: только тот же сайт (с точностью до «www.» и «m.»). Поддомен сайта записи сюда не входит:
    /// на площадках, где поддомены раздают посторонним, это чужой сайт (см. `SiteMatch`, `findRelated`).
    func find(_ profileID: UUID, host: String) -> [LoginItem] { find(profileID, host: host, .exact) }

    /// Логины «от другого адреса того же сайта» (accounts.google.com ↔ google.com). Сами не подставляются никуда:
    /// только по явному выбору человека, с названным адресом записи. Под общими суффиксами площадок — пусто.
    func findRelated(_ profileID: UUID, host: String) -> [LoginItem] { find(profileID, host: host, .related) }

    private func find(_ profileID: UUID, host: String, _ kind: SiteMatch) -> [LoginItem] {
        // Скрытые строки (`notesHost`) — не логины сайтов: страницам не предлагаются никогда.
        all(profileID).filter { l in l.host != Self.notesHost && SiteMatch.of(page: host, login: l.host) == kind }
            .sorted { ($0.lastUsed ?? $0.createdAt) > ($1.lastUsed ?? $1.createdAt) }
    }

    /// Сайты и имена сохранённых входов всех профилей одним запросом — для столбца «Аккаунты» и поиска профилей.
    /// Читается только таблица логинов: Связка ключей не трогается, паролей в ответе нет. Скрытые строки
    /// (`notesHost`) не входят — это не аккаунты сайтов. У каждого профиля — от последнего использованного.
    func accountsByProfile() -> [UUID: [ProfileAccount]] {
        let rows = (try? db.query("""
            SELECT profile_id, host, username, email FROM logins WHERE host<>?
            ORDER BY COALESCE(last_used, created_at) DESC, host, username
            """, [Self.notesHost])) ?? []
        var map: [UUID: [ProfileAccount]] = [:]
        for r in rows {
            guard let pid = r.uuid("profile_id") else { continue }
            map[pid, default: []].append(ProfileAccount(host: r.string("host"), username: r.string("username"), email: r.string("email")))
        }
        return map
    }

    func password(_ l: LoginItem) -> String? { secrets.get(key(l)) }

    /// Записать строку и пароль. true — пароль точно лежит в Связке ключей (записан, прочитан обратно и совпал).
    /// false — не принято: новой записи без пароля в списке не остаётся, у прежней остаётся прежний пароль.
    private func write(_ item: LoginItem, _ password: String, isNew: Bool) -> Bool {
        // До изменения строки отличаем отсутствующий пароль от недоступного для отката.
        let prior: String?
        switch isNew ? SecretLookup.missing : secrets.lookup(key(item)) {
        case .value(let value): prior = value
        case .missing: prior = nil
        case .unavailable where secrets.isLeftUnread(key(item)): prior = nil
        case .unavailable: return false
        }
        // Не «заменить строку»: у существующей записи остаются почта, телефон, заметка и отметки о кодах.
        guard (try? db.run("""
            INSERT INTO logins(id,profile_id,host,username,created_at,last_used) VALUES(?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET last_used=excluded.last_used
            """, [item.id, item.profileID, item.host, item.username, item.createdAt, item.lastUsed])) != nil else { return false }
        // Отказ контрольного чтения бывает разовым — читаем второй раз, прежде чем считать запись неудачной.
        let wrote = secrets.set(key(item), password)
        guard wrote, secrets.get(key(item)) == password || secrets.get(key(item)) == password else {
            if isNew {
                _ = try? db.run("DELETE FROM logins WHERE id=?", [item.id])
                secrets.set(key(item), nil)
            } else if wrote, prior != password {
                secrets.set(key(item), prior)
            }
            return false
        }
        changed()
        return true
    }

    /// `saveChecked`, где ответ не нужен (проверки).
    @discardableResult
    func save(_ profileID: UUID, host: String, username: String, password: String) -> LoginItem {
        saveChecked(profileID, host: host, username: username, password: password)
            ?? LoginItem(profileID: profileID, host: Self.normalize(host), username: username)
    }

    /// Сохранить или обновить (сайт + имя — один логин). nil — не сохранено (см. `write`).
    func saveChecked(_ profileID: UUID, host: String, username: String, password: String) -> LoginItem? {
        let h = Self.normalize(host)
        let old = login(profileID, h, username)
        var item = old ?? LoginItem(profileID: profileID, host: h, username: username)
        item.lastUsed = Date()
        guard write(item, password, isNew: old == nil) else { return nil }
        return self.item(item.id) ?? item
    }

    /// То же, вместе с местом входа (вид соединения и порт страницы). У существующей записи место пишется раньше
    /// пароля: база его не приняла — пароль не меняется, иначе новый пароль остался бы привязан к прежней службе
    /// на том же имени и вставлялся бы там без вопроса. Пароль не лёг — возвращается прежнее место.
    func saveChecked(_ profileID: UUID, host: String, username: String, password: String, place: LoginPlace?) -> LoginItem? {
        guard let place else { return saveChecked(profileID, host: host, username: username, password: password) }
        let old = login(profileID, Self.normalize(host), username)
        let oldPlace = old.flatMap { self.place($0) }
        if let old { guard setPlace(old, place) else { return nil } }
        guard let item = saveChecked(profileID, host: host, username: username, password: password) else {
            if let old { setPlace(old, oldPlace) }
            return nil
        }
        // Новая запись без отметки места вставлялась бы на любом порту этого имени без вопроса — такую не оставляем.
        if old == nil, !setPlace(item, place) { return deleteChecked(item) ? nil : item }
        return item
    }

    // MARK: Скрытые строки бывших «Аккаунтов» профиля

    /// «Сайт» таких записей. Зона `.invalid` зарезервирована и в интернете не существует: ни одна страница
    /// так не называется, поэтому автозаполнение эту запись никуда не подставит.
    static let notesHost = "notes.kaban.invalid"

    /// Скрытые строки профиля (имя и значение) — для файла профиля «с паролями».
    func hiddenNotes(_ profileID: UUID) -> [(name: String, value: String)] {
        all(profileID).filter { $0.host == Self.notesHost }.compactMap { l in password(l).map { (l.username, $0) } }
    }

    /// Есть ли у профиля скрытые строки — по базе, Связка ключей не читается: вопрос «нужно ли подтверждение
    /// владельца Mac перед выгрузкой» не должен зависеть от того, отдала ли Связка значение именно сейчас.
    /// База не ответила — считаем, что есть (подтверждение спросят).
    func hasHiddenNotes(_ profileID: UUID) -> Bool {
        guard let rows = try? db.query("SELECT 1 FROM logins WHERE profile_id=? AND host=? LIMIT 1", [profileID, Self.notesHost]) else { return true }
        return !rows.isEmpty
    }

    /// Скрытые строки для файла профиля — все или ничего: nil, если значение хоть одной Связка ключей сейчас
    /// не отдала (файл «с паролями», в котором строки молча нет, хуже отказа). Строка, у которой значения в Связке
    /// нет совсем, пропускается: переносить нечего.
    func hiddenNotesChecked(_ profileID: UUID) -> [(name: String, value: String)]? {
        var out: [(name: String, value: String)] = []
        for l in all(profileID) where l.host == Self.notesHost {
            switch secrets.lookup(key(l)) {
            case .value(let v): out.append((l.username, v))
            case .missing: continue
            case .unavailable: return nil
            }
        }
        return out
    }

    /// Принять скрытую строку (перенос из версии 1.0 и из старых файлов профиля): запись «без сайта» с именем строки.
    /// true — значение точно лежит в «Паролях»: записано, прочитано обратно и совпало (или такая запись уже была).
    /// false — Связка ключей не приняла или не вернула значение; строки без пароля в списке не остаётся.
    func adoptSecret(profileID: UUID, name: String, value: String) -> Bool {
        let mine = all(profileID).filter { $0.host == Self.notesHost }
        var username = name, n = 2
        while let l = mine.first(where: { $0.username == username }) {
            if password(l) == value { return true }
            username = "\(name) (\(n))"   // имя занято другим значением
            n += 1
        }
        let item = LoginItem(profileID: profileID, host: Self.notesHost, username: username)
        return write(item, value, isNew: true)
    }

    /// Есть ли уже такой логин с тем же паролем (тогда не спрашиваем).
    func isKnown(_ profileID: UUID, host: String, username: String, password: String) -> Bool {
        let h = Self.normalize(host)
        guard let l = login(profileID, h, username) else { return false }
        return self.password(l) == password
    }

    func markUsed(_ l: LoginItem) { _ = try? db.run("UPDATE logins SET last_used=? WHERE id=?", [Date(), l.id]) }

    func delete(_ l: LoginItem) { deleteChecked(l) }

    /// То же, с ответом: true — строка действительно удалена из базы (только тогда есть что «Вернуть»).
    @discardableResult
    func deleteChecked(_ l: LoginItem) -> Bool {
        // База не удалила строку — пароль тоже остаётся: иначе после перезапуска в списке был бы вход без пароля.
        guard (try? db.run("DELETE FROM logins WHERE id=?", [l.id])) != nil else { return false }
        // Строки уже не было (удалили в другом окне) — возвращать нечего; записи Связки без строки убираем всё равно.
        let removed = ((try? db.scalar("SELECT changes()").int) ?? 0) > 0
        // Связка ключей не удалила запись — помечаем уборку недоделанной (`finishCleanup` повторит её): иначе пароль
        // удалённого входа остался бы в Связке навсегда и уходил бы в каждую копию базы. Отметка — под служебным
        // именем сайта: «Сбросить настройки сайта» её не сотрёт.
        let left = [key(l), codeKey(l), backupKey(l)].filter { !secrets.set($0, nil) }
        if !left.isEmpty {
            _ = try? db.run("INSERT INTO site_settings(profile_id,host,key,value) VALUES(?,?,?,?) ON CONFLICT(profile_id,host,key) DO UPDATE SET value=excluded.value",
                            [l.profileID, Self.notesHost, Self.cleanupKey(l.id), "1"])
        }
        setPlace(l, nil)
        changed()
        return removed
    }

    /// Удалить входы так, чтобы каждый можно было вернуть целиком: возвращает удалённые вместе со скрытым для
    /// «Вернуть». На месте остаются входы, чей пароль или коды Связка ключей сейчас не отдала («Вернуть» вернуло бы
    /// их без кодов входа), и те, чью строку база не удалила («Вернуть» переписало бы действующие пароль и коды).
    /// Одно «пароли изменились» на всю пачку, а не на каждую строку.
    func deleteReturnable(_ list: [LoginItem]) -> [(LoginItem, LoginSecrets)] {
        var out: [(LoginItem, LoginSecrets)] = []
        batch {
            for l in list {
                let kept = secretsSnapshot(l)
                if !kept.unread, deleteChecked(l) { out.append((l, kept)) }
            }
        }
        return out
    }

    /// Ключ строки в `site_settings`: у удалённого входа в Связке ключей остались записи, уборку надо повторить.
    static func cleanupKey(_ id: UUID) -> String { "login.cleanup." + id.uuidString }

    /// Доделать уборку Связки ключей за удалёнными входами (при открытии «Паролей» и при следующем удалении).
    /// Вход с тем же номером успели вернуть — его записи не трогаем, отметка снимается. Возвращает, сколько входов убрано.
    @discardableResult
    func finishCleanup() -> Int {
        guard let rows = try? db.query("SELECT profile_id, key FROM site_settings WHERE key LIKE 'login.cleanup.%'"), !rows.isEmpty else { return 0 }
        var done = 0
        for r in rows {
            guard let pid = r.uuid("profile_id"), let id = UUID(uuidString: String(r.string("key").dropFirst("login.cleanup.".count))) else { continue }
            let ghost = LoginItem(id: id, profileID: pid, host: "", username: "")
            let alive = item(id) != nil
            guard alive || [key(ghost), codeKey(ghost), backupKey(ghost)].filter({ !secrets.set($0, nil) }).isEmpty else { continue }
            _ = try? db.run("DELETE FROM site_settings WHERE profile_id=? AND key=?", [pid, r.string("key")])
            if !alive { done += 1 }
        }
        return done
    }

    func changed() {
        if batching > 0 { batchChanged = true; return }
        NotificationCenter.default.post(name: .kabanPasswordsChanged, object: nil)
    }

    private var batching = 0
    private var batchChanged = false

    /// Много записей подряд — одно «пароли изменились» в конце: иначе каждое окно перечитывало бы входы на каждую строку.
    func batch(_ body: () -> Void) {
        batching += 1
        body()
        batching -= 1
        if batching == 0, batchChanged { batchChanged = false; changed() }
    }

    // MARK: «Никогда для этого сайта» — сайты профиля, где не предлагать сохранить пароль

    /// Хранится в настройках сайтов профиля (таблица site_settings): удаляется вместе с профилем.
    static let neverKey = "passwords.never"

    /// Не предлагать сохранить пароль на этом сайте (и его поддоменах) в этом профиле.
    func isNeverSave(_ profileID: UUID, host: String) -> Bool {
        let h = Self.normalize(host)
        return neverSaveHosts(profileID).contains { h == $0 || h.hasSuffix("." + $0) }
    }

    func setNeverSave(_ profileID: UUID, host: String, _ on: Bool) {
        let h = Self.normalize(host)
        guard !h.isEmpty else { return }
        if on {
            _ = try? db.run("INSERT INTO site_settings(profile_id,host,key,value) VALUES(?,?,?,?) ON CONFLICT(profile_id,host,key) DO UPDATE SET value=excluded.value",
                            [profileID, h, Self.neverKey, "1"])
        } else {
            _ = try? db.run("DELETE FROM site_settings WHERE profile_id=? AND host=? AND key=?", [profileID, h, Self.neverKey])
        }
        changed()
    }

    /// Сайты-исключения профиля по алфавиту (для раздела «Пароли»).
    func neverSaveHosts(_ profileID: UUID) -> [String] {
        ((try? db.query("SELECT host FROM site_settings WHERE profile_id=? AND key=? ORDER BY host", [profileID, Self.neverKey])) ?? []).map { $0.string("host") }
    }

    /// «Забыть исключения»: снова предлагать сохранить пароль на всех сайтах профиля.
    func forgetNeverSave(_ profileID: UUID) {
        _ = try? db.run("DELETE FROM site_settings WHERE profile_id=? AND key=?", [profileID, Self.neverKey])
        changed()
    }

    func deleteAll(_ profileID: UUID) { batch { all(profileID).forEach(delete) } }

    /// Вернуть удалённый логин (кнопка «Вернуть» и ⌘Z): та же запись и пароль снова в Связке ключей.
    @discardableResult
    func restore(_ l: LoginItem, password: String?) -> Bool { restore(l, secrets: LoginSecrets(password: password)) }

    /// То же, вместе с ключом кодов входа и запасными кодами. Отметки «есть коды» ставятся по тому, что Связка
    /// ключей действительно приняла. true — запись вернулась целиком: пароль, ключ кодов и запасные коды лежат
    /// в Связке ключей, строка — в базе. Пароль Связка не приняла — запись не возвращается вовсе (строки без пароля
    /// в списке не остаётся); не принят ключ кодов или запасные коды — запись возвращается без них, ответ false.
    @discardableResult
    func restore(_ l: LoginItem, secrets saved: LoginSecrets) -> Bool {
        guard let password = saved.password, !password.isEmpty else { return false }
        // Профиль удалён навсегда (или удаляется) — его логин не возвращаем, иначе запись осталась бы без владельца.
        guard BrowserApp.shared.profiles.profile(l.profileID).map({ $0.state != .pendingDeletion }) ?? false else { return false }
        // Сайт и имя уже заняты другим входом (его сохранили после удаления): действующий вход не трогаем.
        guard !restoreConflicts(l) else { return false }
        // Что лежит в Связке ключей до возврата: база строку не примет — возвращаем именно это, а не стираем
        // (строка могла и не удаляться: тогда это действующие пароль и коды входа).
        let names = [key(l), codeKey(l), backupKey(l)]
        let prior = names.map { secrets.lookup($0) }
        func putBack() {
            for (name, was) in zip(names, prior) {
                switch was {
                case .value(let v): secrets.set(name, v)
                case .missing: secrets.set(name, nil)
                case .unavailable: break
                }
            }
        }
        guard secrets.set(key(l), password), secrets.get(key(l)) == password else { putBack(); return false }
        let hasCode = saved.code.map { !$0.isEmpty && secrets.set(codeKey(l), $0) } ?? false
        let hasBackup = saved.backupCodes.map { !$0.isEmpty && secrets.set(backupKey(l), $0) } ?? false
        // Не «заменить строку»: замена по сайту и имени вытеснила бы чужой вход, а его пароль остался бы в Связке.
        guard (try? db.run("""
            INSERT INTO logins(id,profile_id,host,username,created_at,last_used,email,phone,note,has_code,has_backup)
            VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET profile_id=excluded.profile_id, host=excluded.host, username=excluded.username,
                created_at=excluded.created_at, last_used=excluded.last_used, email=excluded.email, phone=excluded.phone,
                note=excluded.note, has_code=excluded.has_code, has_backup=excluded.has_backup
            """, [l.id, l.profileID, l.host, l.username, l.createdAt, l.lastUsed, l.email, l.phone, l.note, hasCode, hasBackup])) != nil else {
            // База не приняла строку: скрытое без записи в списке не оставляем — в Связке снова то, что было до попытки.
            putBack()
            return false
        }
        setPlace(l, LoginPlace(stored: saved.place))
        changed()   // вернувшийся логин снова виден в столбце «Аккаунты» и в адресной строке
        return (saved.code ?? "").isEmpty == !hasCode && (saved.backupCodes ?? "").isEmpty == !hasBackup
    }

    /// Сайт и имя возвращаемого входа уже заняты другим входом этого профиля.
    func restoreConflicts(_ l: LoginItem) -> Bool {
        login(l.profileID, l.host, l.username).map { $0.id != l.id } ?? false
    }

    // MARK: Импорт CSV (Safari, Chrome, Firefox, 1Password, Bitwarden)

    struct ImportResult: Equatable {
        var added = 0
        /// Сколько строк не добавили вход, а заменили другим пароль уже имевшегося (тот же сайт и имя — в списке
        /// или выше в этом же файле). В `added` они тоже входят. Строка с тем же паролем, что уже лежит, не считается.
        var updated = 0
        var skipped = 0
        /// Сколько ключей кодов входа из файла легло в Связку ключей.
        var codes = 0
        /// Сколько ключей кодов входа не принято: строка не похожа на ключ или Связка ключей отказала. Пароль таких
        /// строк принят.
        var codesFailed = 0
        /// Сколько паролей не приняла Связка ключей (или база): этих записей в списке нет.
        var refused = 0
    }

    func importCSV(_ text: String, into profileID: UUID) -> ImportResult {
        let rows = CsvCodec.parse(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return ImportResult() }
        func col(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }
        guard let iu = col(["url", "login_uri", "website", "web site", "origin", "hostname"]),
              let ip = col(["password", "login_password"]) else { return ImportResult() }
        let iname = col(["username", "login_username", "login", "user name", "email"])
        // Ключ кодов входа и заметка, если менеджер паролей их выгрузил (Safari, 1Password, Bitwarden).
        let icode = col(["otpauth", "login_totp", "totp", "otp", "one-time password"])
        let inote = col(["note", "notes", "login_notes"])
        var r = ImportResult()
        batch { for row in rows.dropFirst() {
            guard row.count > max(iu, ip) else { r.skipped += 1; continue }
            let url = row[iu], pwd = row[ip]
            let user = iname.flatMap { $0 < row.count ? row[$0] : nil } ?? ""
            let host = Self.normalize(url)
            guard !pwd.isEmpty, !host.isEmpty, host.contains(".") || host == "localhost" else { r.skipped += 1; continue }
            let existed = login(profileID, host, user), sameAsBefore = existed.map { password($0) == pwd } ?? false
            guard let item = saveChecked(profileID, host: host, username: user, password: pwd) else { r.refused += 1; continue }
            if let existed, !sameAsBefore {
                r.updated += 1
                // Пароль пришёл с другого порта или вида соединения, чем помнит запись: место — по адресу из файла,
                // иначе новый пароль вставлялся бы без вопроса на прежней службе того же имени.
                if let from = LoginPlace(URL(string: url.trimmingCharacters(in: .whitespaces))), let was = place(existed), was != from { setPlace(item, from) }
            }
            if let i = icode, i < row.count, !row[i].trimmingCharacters(in: .whitespaces).isEmpty {
                if case .success(let code) = OneTimeCode.parse(row[i]), setOneTimeCode(item, code) { r.codes += 1 } else { r.codesFailed += 1 }
            }
            if let i = inote, i < row.count, !row[i].isEmpty, item.note.isEmpty { setDetails(item, email: item.email, phone: item.phone, note: row[i]) }
            r.added += 1
        } }
        return r
    }

    // MARK: Генератор

    static func generate(length: Int = 20, symbols: Bool = true) -> String {
        let lower = Array("abcdefghijkmnopqrstuvwxyz"), upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ"), digits = Array("23456789"), sym = Array("-_.!@#%+=?")
        var pools = [lower, upper, digits]
        if symbols { pools.append(sym) }
        let all = pools.flatMap { $0 }
        let n = max(length, pools.count)
        var out = pools.map { $0.randomElement()! }       // хотя бы по одному из каждой группы
        while out.count < n { out.append(all.randomElement()!) }
        return String(out.shuffled())
    }

    // MARK: Touch ID

    /// Подтверждение владельцем Mac (Touch ID или пароль входа) перед показом/вставкой пароля.
    /// Обходы для проверок лежат только в отладочной сборке (`#if DEBUG`; вид сборки `Test` — тоже отладочный):
    /// в сборке для людей их нет совсем, `scripts/check_bundle.sh` следит за именами.
    #if DEBUG
    nonisolated(unsafe) static var skipAuthentication = false
    /// Для проверок: ответ «владельца Mac» вместо Touch ID (nil — обычная проверка).
    static var authenticationProbe: (@MainActor (String) -> Bool)?
    #endif
    /// Проверка владельца включена (выключатель в «Паролях») — без неё пароли не показываются и в файл не уходят.
    static var needsAuthentication: Bool {
        #if DEBUG
        authenticationProbe != nil || (!skipAuthentication && BrowserApp.shared.settings.passwordsTouchID)
        #else
        BrowserApp.shared.settings.passwordsTouchID
        #endif
    }

    /// Выключатель «Спрашивать Touch ID…». Выключить можно только с подтверждением владельца Mac: иначе человек
    /// у незапертого Mac снимает защиту одним нажатием (находка судьи №8). Возвращает, принята ли перемена.
    @discardableResult
    static func setTouchIDRequired(_ on: Bool) async -> Bool {
        let settings = BrowserApp.shared.settings
        guard settings.passwordsTouchID != on else { return true }
        if !on { guard await authenticate(String(localized: "выключить проверку Touch ID для паролей")) else { return false } }
        settings.passwordsTouchID = on
        return true
    }

    static func authenticate(_ reason: String) async -> Bool {
        #if DEBUG
        if let probe = authenticationProbe { return probe(reason) }
        if skipAuthentication { return true }
        #endif
        if !BrowserApp.shared.settings.passwordsTouchID { return true }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            // Без вопроса — только если у Mac нет пароля входа (подтверждать нечем). Любой другой отказ — «не подтверждено».
            return err?.domain == LAError.errorDomain && err?.code == LAError.Code.passcodeNotSet.rawValue
        }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

extension Notification.Name {
    /// Логины или исключения «никогда» изменились (значок ключа в адресной строке, раздел «Пароли»).
    static let kabanPasswordsChanged = Notification.Name("kaban.passwords.changed")
}
