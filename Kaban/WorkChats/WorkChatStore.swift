// Рабочие чаты в базе: аккаунты и путь в сеть.
import Foundation

/// Путь рабочего чата в сеть. Прочесть не удалось — «через прокси, которого нет»: чат закрыт, а не «напрямую».
enum WorkChatPath: Equatable, Sendable {
    case direct
    case proxy(UUID)

    /// Номер прокси, которого не бывает: им помечен путь, который не удалось прочесть.
    static let unknownProxy = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    var proxyID: UUID? { if case .proxy(let id) = self { return id }; return nil }

    init(stored: String?) {
        if stored == "direct" { self = .direct } else { self = .proxy(stored.flatMap(UUID.init(uuidString:)) ?? Self.unknownProxy) }
    }

    var stored: String {
        switch self {
        case .direct: "direct"
        case .proxy(let id): id.uuidString
        }
    }
}

/// Страница панели сайтов: аккаунт Telegram (рабочий чат) или любой сайт по адресу — в самой программе, отдельно
/// от профилей. Своё хранилище WebKit и свой путь в сеть.
struct WorkChat: Identifiable, Equatable, Sendable {
    var id = UUID()
    var storeUUID: UUID
    var title: String
    var path: WorkChatPath
    /// «Всегда на связи»: чат не засыпает.
    var alwaysOn = false
    /// Сделанный шаг удаления (`WorkChatDeletion`); nil — чат живой.
    var deletionStep: Int?
    /// День (по счёту календаря), который уже учтён, и сколько дней страница работала после последнего нажатия в ней.
    var workDay = 0, idleDays = 0
    var muted = false
    /// «Уведомления» и «Показывать число» — отдельно от звука (KK23). В записи лежит только «выключено»: прежняя
    /// запись читается как «включено», а прежняя сборка лишние ключи пропускает.
    var notifies = true, showsCount = true
    /// Страница показала, что в аккаунт вошли. nil — запись прежней сборки: вход считаем сделанным, хранилище бережём.
    var signedIn: Bool?
    /// Хранилища, брошенные до входа ради другого пути: ждут удаления (`WorkChatDeletion.dropOldStores`).
    var oldStores: [UUID] = []
    /// Адрес страницы; nil — это Telegram (`home`).
    var url: URL?
    /// Ширина колонки с этой страницей; nil — обычная (`WorkChatsModel.width(of:)`).
    var width: Double?
    /// Масштаб и значок сайта (картинка строкой `data:`; nil — буква и цвет).
    var zoom: Double?
    /// Вид страницы: как на телефоне (по умолчанию у новых) или как на компьютере (KK27). В записи лежит `view`:
    /// «phone» или «desktop». Запись без него — страница, добавленная до этого обновления (`viewPending`): она остаётся
    /// как на компьютере, пока человек не ответит на строку в шапке колонки («Принять» или «Оставить прежний вид»):
    /// сайт не должен молча увидеть другую строку браузера при тех же куках. Прежняя сборка ключ `view` пропускает.
    var mobile = true
    /// Прежняя запись без выбора вида: ждёт ответа человека (`WorkChatsModel.settleView`).
    var viewPending = false
    var icon: String?

    var isTelegram: Bool { url == nil }
    /// Что страница открывает.
    @MainActor var address: URL { url ?? Self.home }

    /// Официальная веб-версия. В тестах — местная страница.
    @MainActor static var home = URL(string: "https://web.telegram.org/a/")!
    /// Номер нового хранилища. В тестах — из общего набора: запас WebKit там выбран.
    @MainActor static var newStore: () -> UUID = { UUID() }
    /// Аккаунтов Telegram, «Всегда на связи» (на все страницы вместе), страниц панели всего.
    static let limit = 10, alwaysOnLimit = 3, pageLimit = 15
    /// Ширина колонки со страницей: Telegram помещается в 360, сайту бывает нужно больше.
    static let minWidth = 360.0, maxWidth = 640.0

    init(title: String, path: WorkChatPath, store: UUID = UUID()) {
        storeUUID = store
        signedIn = false
        self.title = title
        self.path = path
    }

    /// Сайт по адресу. Хранилище WebKit за номером заводится только при первом открытии страницы.
    init(site: URL, title: String, path: WorkChatPath, store: UUID = UUID()) {
        self.init(title: title.isEmpty ? site.host ?? site.absoluteString : title, path: path, store: store)
        url = site
    }

    /// Адрес сайта из записи или набранный человеком (без «https://» — дописывается). nil — не адрес сайта.
    static func pageURL(_ text: String, typed: Bool = true) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
        if typed, !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host?.isEmpty == false else { return nil }
        // Имя и пароль внутри адреса (`https://имя:пароль@сайт`) в запись не идут: список страниц и копии базы —
        // открытый текст. Адрес сохраняется без них — и набранный человеком, и прочитанный из записи.
        guard u.user != nil || u.password != nil else { return u }
        var parts = URLComponents(url: u, resolvingAgainstBaseURL: false)
        parts?.user = nil
        parts?.password = nil
        return parts?.url
    }

    /// Без номера и хранилища записи нет (nil); всё остальное терпит мусор. Адрес есть, но не читается — записи тоже
    /// нет: принять её за Telegram значило бы открыть Telegram в хранилище чужого сайта.
    ///
    /// Номер хранилища сайта лежит под ключом `siteStore`, а не `store`: сборка, которая панели ещё не знает, такую
    /// запись прочесть не может и сохраняет как есть — а не открывает в хранилище сайта Telegram и не теряет адрес.
    init?(json: [String: Any]) {
        guard let id = (json["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        if let raw = json["url"] {
            guard let u = (raw as? String).flatMap({ Self.pageURL($0, typed: false) }) else { return nil }
            url = u
        }
        guard let store = (json[url == nil ? "store" : "siteStore"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        self.id = id
        storeUUID = store
        title = json["title"] as? String ?? ""
        if title.isEmpty { title = url?.host ?? "Telegram" }
        width = (json["width"] as? NSNumber)?.doubleValue
        zoom = (json["zoom"] as? NSNumber)?.doubleValue
        switch json["view"] as? String {
        case nil: mobile = false; viewPending = true
        case "desktop": mobile = false
        default: mobile = true
        }
        icon = json["icon"] as? String
        path = WorkChatPath(stored: json["net"] as? String)
        alwaysOn = json["always"] as? Bool ?? false
        // Шаг удаления — только 1…4 (`WorkChatDeletion`). Ноль, отрицательное или не число — запись испорчена: принять
        // её за начатое удаление значило бы стереть хранилище живой страницы при запуске.
        if let raw = json["deleting"] {
            guard let step = raw as? Int, (1...4).contains(step) else { return nil }
            deletionStep = step
        }
        workDay = json["workDay"] as? Int ?? 0
        idleDays = max(0, json["idleDays"] as? Int ?? 0)
        muted = json["muted"] as? Bool ?? false
        notifies = json["notify"] as? Bool ?? true
        showsCount = json["count"] as? Bool ?? true
        signedIn = json["signedIn"] as? Bool
        oldStores = (json["oldStores"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        // Действующее хранилище среди «брошенных» — запись испорчена: уборка брошенных стёрла бы вход.
        guard !oldStores.contains(store) else { return nil }
    }

    var json: [String: Any] {
        var d: [String: Any] = ["id": id.uuidString, "title": title, "net": path.stored]
        if let url { d["url"] = url.absoluteString; d["siteStore"] = storeUUID.uuidString } else { d["store"] = storeUUID.uuidString }
        if let width { d["width"] = width }
        if let zoom { d["zoom"] = zoom }
        if !viewPending { d["view"] = mobile ? "phone" : "desktop" }   // ключа нет, пока человек не ответил на строку о виде
        if let icon { d["icon"] = icon }
        d["always"] = alwaysOn   // и «нет»: выключенное человеком не путать с записью, где выбора ещё не было
        if let deletionStep { d["deleting"] = deletionStep }
        if workDay > 0 { d["workDay"] = workDay }
        if idleDays > 0 { d["idleDays"] = idleDays }
        if muted { d["muted"] = true }
        if !notifies { d["notify"] = false }
        if !showsCount { d["count"] = false }
        if let signedIn { d["signedIn"] = signedIn }
        if !oldStores.isEmpty { d["oldStores"] = oldStores.map(\.uuidString) }
        return d
    }
}

/// Список страниц панели (рабочих чатов и сайтов): запись `workChats` в таблице настроек. В `profiles` чатов нет — поэтому прогрев, счётчики,
/// сценарии и синхронизатор о них не знают.
@MainActor
final class WorkChatStore {
    static let shared = WorkChatStore()
    nonisolated static let key = "workChats", brokenKey = "workChat.broken"
    /// Разрешения и масштаб чата (`SiteSettingsStore`): запись на чат, уходит вместе с ним.
    static func siteKey(_ id: UUID) -> String { "workChat.site." + id.uuidString }

    private var db: AppDatabase { BrowserApp.shared.database }
    private(set) var all: [WorkChat] = []
    /// Записи, которые прочесть не удалось: лежат в списке как были, чтобы их хранилища не сочли ничьими.
    private(set) var unreadable: [Any] = []
    /// Номера хранилищ, названные нечитаемыми записями: заняты, пока запись лежит в списке.
    private var reserved: Set<UUID> = []

    /// Занят ли номер хранилища профилем (в том числе тем, что удаляется). Сверка действует всегда. Тесты, где профили
    /// прошлых тестов делят хранилища общего набора со страницами панели, выключают её сами — явно, сбросом
    /// `WorkChatsModel.resetForTests()`; сама программа это значение не меняет никогда.
    static var isProfileStore: @MainActor (UUID) -> Bool = { profileHolds($0) }
    static func profileHolds(_ store: UUID) -> Bool { BrowserApp.shared.profiles.profiles.contains { $0.storeUUID == store } }

    init() { reload() }

    /// Живые чаты (без тех, что удаляются).
    var chats: [WorkChat] { all.filter { $0.deletionStep == nil } }
    func chat(_ id: UUID) -> WorkChat? { chats.first { $0.id == id } }
    /// Аккаунты Telegram: раздел пульта, его число и «В Telegram» знают только их. Панель — все страницы (`chats`).
    var telegrams: [WorkChat] { chats.filter(\.isTelegram) }
    /// Есть место ещё для одной страницы; для ещё одного аккаунта Telegram.
    var canAddPage: Bool { chats.count < WorkChat.pageLimit }
    var canAdd: Bool { canAddPage && telegrams.count < WorkChat.limit }
    /// Есть место ещё для одного «Всегда на связи».
    var canStayOn: Bool { chats.count(where: \.alwaysOn) < WorkChat.alwaysOnLimit }
    /// «Всегда на связи» на деле: только первые по списку в пределах `alwaysOnLimit`. Список с лишними отметками
    /// (чужая копия базы, починенная запись) читается целиком, но сверх предела страницы сами не поднимаются.
    func staysOn(_ c: WorkChat) -> Bool {
        c.alwaysOn && chats.lazy.filter(\.alwaysOn).prefix(WorkChat.alwaysOnLimit).contains { $0.id == c.id }
    }

    func reload() {
        all = []; unreadable = []; reserved = []
        var undecided: [UUID] = []
        guard let raw = db.setting(Self.key) else { return }
        guard let list = Self.parse(raw) else {
            db.setSetting(Self.brokenKey, raw)   // запись испорчена целиком: откладываем, а не затираем
            return
        }
        // Номер хранилища (и брошенных хранилищ) записи — только её. Совпал с хранилищем профиля или другой записи
        // (нарочно собранная копия базы) — запись нечитаемая: открыть её значило бы пустить страницу в чужие куки,
        // сменить чужому хранилищу путь в сеть, а удалить — стереть чужие данные. Кто из двоих настоящий, не узнать:
        // откладываются обе. Номера берутся из сырых записей (`storeNumbers`), в том числе нечитаемых: запись с
        // испорченным адресом своё хранилище держит по-прежнему, и читаемая соседка с тем же номером его не получит.
        let read = list.map { item in (item, (item as? [String: Any]).flatMap(WorkChat.init(json:))) }
        var holders: [UUID: Int] = [:]
        for (item, _) in read { for s in Self.storeNumbers(raw: item) { holders[s, default: 0] += 1 } }
        // Номер записи — тоже только её. Две записи с одним номером (испорченная копия базы): страница одной открылась бы
        // с куками и путём в сеть другой (`chat(id)` находит первую). Откладываются обе, хранилища обеих заняты.
        var ids: [UUID: Int] = [:]
        for (item, _) in read { if let id = Self.recordID(raw: item) { ids[id, default: 0] += 1 } }
        for (item, chat) in read {
            let numbers = Self.storeNumbers(raw: item)
            guard var c = chat, ids[c.id] == 1, !numbers.contains(where: { holders[$0, default: 0] > 1 || Self.isProfileStore($0) }) else {
                unreadable.append(item); reserved.formUnion(numbers); continue
            }
            if (item as? [String: Any])?["always"] == nil { undecided.append(c.id); c.alwaysOn = false }
            all.append(c)
        }
        // Аккаунты из прежней сборки, где «Всегда на связи» пряталось в меню: первым трём включаем, как новым.
        for id in undecided where canStayOn { if let i = all.firstIndex(where: { $0.id == id && $0.deletionStep == nil }) { all[i].alwaysOn = true } }
    }

    /// Номер хранилища занят не этой записью: профилем, другой страницей или записью, которую прочесть не удалось.
    /// `reload` такие записи откладывает; это второй рубеж — для записи, чей номер заняли уже после чтения списка.
    func isForeign(_ s: UUID, to id: UUID) -> Bool {
        Self.isProfileStore(s) || reserved.contains(s) || all.contains { $0.id != id && ([$0.storeUUID] + $0.oldStores).contains(s) }
    }

    /// Номера хранилищ, которые запись называет своими (`store`, `siteStore`, `oldStores`), — прямо из сырой записи,
    /// читается она целиком или нет.
    nonisolated static func storeNumbers(raw item: Any) -> Set<UUID> {
        guard let d = item as? [String: Any] else { return [] }
        var named = d["oldStores"] as? [Any] ?? []
        for key in ["store", "siteStore"] { if let v = d[key] { named.append(v) } }
        return Set(named.compactMap { ($0 as? String).flatMap(UUID.init(uuidString:)) })
    }
    /// Номер записи прямо из сырой записи — читается она целиком или нет.
    nonisolated static func recordID(raw item: Any) -> UUID? {
        ((item as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:))
    }
    /// Все хранилища записи — только её.
    func ownsStores(_ c: WorkChat) -> Bool { !([c.storeUUID] + c.oldStores).contains { isForeign($0, to: c.id) } }

    private nonisolated static func parse(_ raw: String) -> [Any]? {
        (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [Any]
    }

    /// Записать список (`chats` — тот, что станет действующим). false — база запись не приняла: на диске прежний список.
    @discardableResult
    private func save(_ chats: [WorkChat]? = nil) -> Bool {
        let list = (chats ?? all).map { $0.json as Any } + unreadable
        guard !list.isEmpty else { db.setSetting(Self.key, nil); return db.setting(Self.key) == nil }
        guard let data = try? JSONSerialization.data(withJSONObject: list, options: .sortedKeys),
              let text = String(data: data, encoding: .utf8) else { return false }
        db.setSetting(Self.key, text)
        return db.setting(Self.key) == text   // при отказе базы настройка остаётся прежней
    }

    /// Убрать нечитаемую запись из списка (`dropBroken`): уходит только запись, хранилище никто не трогает. Список
    /// читается заново — соседка, чей номер хранилища спорил с этой записью, перестаёт быть спорной.
    func dropUnreadable(at i: Int) {
        guard unreadable.indices.contains(i) else { return }
        unreadable.remove(at: i)
        save()
        reload()
    }

    func add(_ c: WorkChat) { all.append(c); save() }

    /// Изменить запись. Сначала диск, потом память: не сохранилось — список прежний и здесь (false). Иначе программа
    /// жила бы с новым путём в сеть, а после перезапуска вернулась бы к старому (или удаляла бы без отметки о начале).
    @discardableResult
    func update(_ id: UUID, _ change: (inout WorkChat) -> Void) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return false }
        var next = all
        change(&next[i])
        guard save(next) else { return false }
        all = next
        return true
    }

    func remove(_ id: UUID) {
        all.removeAll { $0.id == id }
        db.setSetting(Self.siteKey(id), nil)
        save()
    }

    /// На шаг среди своих: аккаунт Telegram — среди аккаунтов (так их показывает раздел пульта), сайт — среди сайтов.
    func move(_ id: UUID, by step: Int) {
        let live = chats.filter { $0.isTelegram == chat(id)?.isTelegram }
        guard let i = live.firstIndex(where: { $0.id == id }), live.indices.contains(i + step),
              let a = all.firstIndex(where: { $0.id == id }), let b = all.firstIndex(where: { $0.id == live[i + step].id }) else { return }
        all.swapAt(a, b)
        save()
    }

    /// На место `index` среди живых страниц — порядок значков панели.
    func move(_ id: UUID, to index: Int) {
        var live = chats
        guard let from = live.firstIndex(where: { $0.id == id }) else { return }
        let c = live.remove(at: from)
        live.insert(c, at: min(max(index, 0), live.count))
        guard live.map(\.id) != chats.map(\.id) else { return }
        all = live + all.filter { $0.deletionStep != nil }
        save()
    }

    /// Список из чужой копии базы: чаты остаются (иначе их хранилища сочтут ничьими), а путь в сеть у каждого
    /// неизвестен — чат закрыт, пока человек не выберет путь сам.
    nonisolated static func withUnknownPaths(_ raw: String) -> String {
        guard let list = parse(raw), let data = try? JSONSerialization.data(withJSONObject: list.map { item -> Any in
            guard var d = item as? [String: Any] else { return item }
            d["net"] = WorkChatPath.proxy(WorkChatPath.unknownProxy).stored
            return d
        }, options: .sortedKeys) else { return raw }   // не прочёлся — чатов из него и так не будет
        return String(data: data, encoding: .utf8) ?? raw
    }

    /// Сколько рабочих чатов ходит через этот прокси.
    func usage(proxy id: UUID) -> Int { chats.count { $0.path == .proxy(id) } }

    /// Хранилища чатов для уборки данных без владельца — прямо из базы. nil — прочли не всё: чистить нельзя.
    static func ownedStores(_ db: AppDatabase) -> Set<UUID>? {
        guard let rows = try? db.db.query("SELECT key,value FROM settings WHERE key IN (?,?)", [key, brokenKey]) else { return nil }
        if rows.contains(where: { $0.string("key") == brokenKey }) { return nil }
        guard let raw = rows.first?.string("value") else { return [] }
        guard let list = parse(raw) else { return nil }
        let chats = list.compactMap { ($0 as? [String: Any]).flatMap(WorkChat.init(json:)) }
        return chats.count == list.count ? Set(chats.flatMap { [$0.storeUUID] + $0.oldStores }) : nil
    }
}
