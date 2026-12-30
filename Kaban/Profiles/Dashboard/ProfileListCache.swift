// Запас для таблицы и поиска: аккаунты и числа профилей одним чтением базы.
import Foundation

/// Аккаунты профиля для таблицы и поиска: сайты и имена сохранённых входов (из «Паролей» профиля), без паролей.
struct ProfileAccounts: Equatable {
    /// От последнего использованного.
    let list: [ProfileAccount]
    /// Первый аккаунт: «instagram.com · shop_brand» (без имени — только сайт).
    let first: String
    /// Сколько ещё, кроме первого («+2» в ячейке).
    var more: Int { max(0, list.count - 1) }
    /// Строка столбца и ⌘K: «instagram.com · shop_brand +2».
    var title: String { more > 0 ? "\(first) +\(more)" : first }
    /// Всё, по чему ищем: сайты и имена в нижнем регистре.
    let searchText: String

    /// Подсказка ячейки: все аккаунты столбиком (длинный список обрезается).
    let help: String

    /// Сколько аккаунтов перечислять в подсказке ячейки.
    static let helpLimit = 12

    init?(_ list: [ProfileAccount]) {
        guard let head = list.first else { return nil }
        self.list = list
        first = Self.line(head)
        searchText = list.map { $0.host + " " + $0.username + ($0.email.isEmpty ? "" : " " + $0.email) }.joined(separator: "\n").lowercased()
        var lines = list.prefix(Self.helpLimit).map(Self.line)
        if list.count > Self.helpLimit { lines.append(String(localized: "и ещё \(list.count - Self.helpLimit)")) }
        help = lines.joined(separator: "\n")
    }

    static func line(_ a: ProfileAccount) -> String { a.username.isEmpty ? a.host : "\(a.host) · \(a.username)" }
}

/// Группы, теги, номера, аккаунты и строки поиска профилей — в памяти, пока профили не менялись.
/// Пульт (боковое меню, таблица, карточка, меню строки) берёт отсюда, а не ходит в базу на каждую отрисовку.
/// Группы, теги и связка «профиль → теги» перечитываются из базы, только когда они могли измениться
/// (`ProfileStore.listsVersion`); правка самих профилей (статус, архив, прокси…) в базу не ходит вовсе.
/// Строка поиска пересчитывается только у профиля, который изменился.
/// Аккаунты (сайт и имя сохранённых входов) читаются одним запросом на все профили и перечитываются, только когда
/// «Пароли» менялись (`kabanPasswordsChanged`); Связка ключей при этом не читается.
@MainActor
final class ProfileListCache {
    static let shared = ProfileListCache()

    private var passwordsObserver: NSObjectProtocol?
    private init() {
        passwordsObserver = NotificationCenter.default.addObserver(forName: .kabanPasswordsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountsStale = true; self?.accountsEpoch += 1 }
        }
    }

    private var storeID: ObjectIdentifier?
    private var version = -1
    private var listsVersion = -1
    private var _groups: [ProfileGroup] = []
    private var _groupsByID: [UUID: ProfileGroup] = [:]
    private var _tags: [ProfileTag] = []
    private var _tagMap: [UUID: [String]] = [:]
    private var _numbers: [UUID: Int] = [:]
    private var _haystacks: [UUID: (profile: Profile, text: String)] = [:]
    /// При какой версии списка профилей строка поиска профиля уже сверена: при той же версии профиль не сравнивается заново.
    private var _haystackChecked: [UUID: Int] = [:]
    private var _accounts: [UUID: ProfileAccounts] = [:]
    private var accountsStale = true
    /// Растёт с каждой сменой «Паролей»: по нему стареют числа, посчитанные поиском по логинам (`ProfileSavedLists.count`).
    private(set) var accountsEpoch = 0
    private var accountsStoreID: ObjectIdentifier?
    /// Сколько раз аккаунты перечитывались из базы (для тестов: один запрос на все профили, а не по запросу на строку).
    private(set) var accountReloads = 0
    /// Сколько раз данные перечитывались из базы (для тестов: отрисовка без изменений не должна перечитывать).
    private(set) var reloads = 0

    private func refresh() {
        let s = BrowserApp.shared.profiles
        let sid = ObjectIdentifier(s)
        guard sid != storeID || s.version != version else { return }
        let newStore = sid != storeID
        let lists = newStore || s.listsVersion != listsVersion
        storeID = sid
        if lists {
            _groups = s.groups()
            _groupsByID = Dictionary(_groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            _tags = s.tags()
            _tagMap = s.tagMap()
            _haystacks = [:]; _haystackChecked = [:]
            reloads += 1
        }
        // Номера: все разом — только когда списки могли измениться (загрузка, импорт, возврат из копии). Новому
        // профилю номер выдаётся отдельно, остальные ради него не перечитываются.
        if lists {
            _numbers = ProfileNumbers.numbers(s, ensureTable: newStore)
        } else {
            let fresh = s.profiles.filter { _numbers[$0.id] == nil }
            if !fresh.isEmpty { _numbers.merge(ProfileNumbers.assign(fresh, in: s)) { _, new in new } }
            // В памяти — номера только существующих профилей: занятые номера удалённых помнит база.
            if _numbers.count > s.profiles.count { _numbers = _numbers.filter { s.profile($0.key) != nil } }
        }
        version = s.version   // после чтения: само чтение версию не меняет, но запись номеров может идти в ту же базу
        listsVersion = s.listsVersion
    }

    private func refreshAccounts() {
        let store = BrowserApp.shared.passwords
        let sid = ObjectIdentifier(store)
        guard accountsStale || sid != accountsStoreID else { return }
        accountsStale = false
        accountsStoreID = sid
        _accounts = store.accountsByProfile().compactMapValues(ProfileAccounts.init)
        _haystacks = [:]; _haystackChecked = [:]   // строки поиска включают аккаунты
        accountReloads += 1
    }

    /// Аккаунты всех профилей (у кого сохранённых входов нет — записи нет).
    var accounts: [UUID: ProfileAccounts] { refreshAccounts(); return _accounts }

    var groups: [ProfileGroup] { refresh(); return _groups }
    var tags: [ProfileTag] { refresh(); return _tags }
    var tagMap: [UUID: [String]] { refresh(); return _tagMap }
    var numbers: [UUID: Int] { refresh(); return _numbers }
    func number(_ id: UUID) -> Int? { refresh(); return _numbers[id] }

    var groupsByID: [UUID: ProfileGroup] { refresh(); return _groupsByID }

    /// Строка поиска профиля (всё, кроме прокси: прокси меняются отдельно и добавляются при поиске).
    func haystack(_ p: Profile) -> String {
        refresh()
        refreshAccounts()
        if let h = _haystacks[p.id] {
            // Версия списка та же, что при прошлой сверке, — профиль не менялся: набор буквы за буквой не сравнивает
            // все профили целиком на каждую букву.
            if _haystackChecked[p.id] == version { return h.text }
            if h.profile == p { _haystackChecked[p.id] = version; return h.text }
        }
        let group = p.groupID.flatMap { _groupsByID[$0]?.name } ?? ""
        let h = ProfileSearch.haystack(p, tags: _tagMap[p.id] ?? [], groupName: group, accounts: _accounts[p.id]?.searchText ?? "")
        _haystacks[p.id] = (p, h)
        _haystackChecked[p.id] = version
        return h
    }
}

/// Постоянный номер профиля («профиль 237»): по порядку создания, не меняется и не переиспользуется.
/// Хранится в своей таблице, чтобы не трогать запись профиля: удалённый профиль оставляет номер занятым.
@MainActor
enum ProfileNumbers {
    nonisolated static func ensureTable(_ db: SQLiteDatabase) {
        _ = try? db.run("CREATE TABLE IF NOT EXISTS profile_numbers(profile_id TEXT PRIMARY KEY, number INTEGER NOT NULL)")
    }

    /// Сколько раз читались все номера разом (для тестов: «+» таблицу номеров целиком не перечитывает).
    private(set) static var fullReads = 0

    /// Номера существующих профилей — полная сверка с базой. Номера удалённых профилей остаются занятыми в базе,
    /// а в память не берутся. `ensureTable: false` — таблица номеров уже проверена для этого хранилища.
    static func numbers(_ store: ProfileStore, ensureTable: Bool = true) -> [UUID: Int] {
        let db = store.dbHandle
        if ensureTable { Self.ensureTable(db) }
        fullReads += 1
        var map: [UUID: Int] = [:]
        for r in (try? db.query("SELECT profile_id, number FROM profile_numbers")) ?? [] {
            if let id = r.uuid("profile_id"), store.profile(id) != nil { map[id] = r.int("number") }
        }
        let missing = store.profiles.filter { map[$0.id] == nil }
        return missing.isEmpty ? map : map.merging(assign(missing, in: store)) { _, new in new }
    }

    /// Номера профилям, у которых их нет в памяти, — без чтения остальных. Записанный раньше номер остаётся за
    /// профилем; новому достаётся следующий после наибольшего в базе (по дате создания). В базе номера удалённых
    /// профилей остаются — поэтому номер не повторяется никогда. База не приняла запись — номеров не выдаём.
    static func assign(_ profiles: [Profile], in store: ProfileStore) -> [UUID: Int] {
        let db = store.dbHandle
        var map: [UUID: Int] = [:]
        let wrote: Void? = try? db.transaction {
            for r in try db.query("SELECT profile_id, number FROM profile_numbers WHERE profile_id IN (SELECT value FROM json_each(?))",
                                  [profiles.map(\.id).sqlList]) {
                if let id = r.uuid("profile_id") { map[id] = r.int("number") }
            }
            var maxN = Int(try db.scalar("SELECT COALESCE(MAX(number), 0) FROM profile_numbers").int ?? 0)
            for p in profiles.sorted(by: { ($0.createdAt, $0.sortOrder) < ($1.createdAt, $1.sortOrder) }) where map[p.id] == nil {
                maxN += 1
                _ = try db.run("INSERT OR IGNORE INTO profile_numbers(profile_id, number) VALUES(?,?)", [p.id.uuidString, maxN])
                map[p.id] = maxN
            }
        }
        return wrote == nil ? [:] : map
    }
}
