import Foundation
import WebKit

/// Работа с куки и данными сайтов в хранилище профиля.
@MainActor
enum CookieWorkbench {
    /// Хранилище именно этого профиля. Для удалённого/удаляемого — пустое временное, чтобы ничего не записать в чужой профиль.
    static func store(_ ref: ProfileRef) -> WKWebsiteDataStore {
        if case .persistent(let id) = ref, BrowserApp.shared.profiles.profile(id).map({ $0.state == .pendingDeletion }) ?? true {
            return .nonPersistent()
        }
        return BrowserApp.shared.makeContext(ref).store
    }

    static func all(_ ref: ProfileRef) async -> [CookieItem] { sorted(await store(ref).httpCookieStore.allCookies()) }

    static func sorted(_ cookies: [HTTPCookie]) -> [CookieItem] {
        cookies.map(CookieItem.init).sorted { ($0.bareDomain, $0.name) < ($1.bareDomain, $1.name) }
    }

    /// Адрес записи куки: имя, сайт и путь. Две куки с одним адресом — одна и та же запись, вторая затирает первую.
    struct Slot: Hashable {
        var name: String, domain: String, path: String
        init(_ c: CookieItem) { name = c.name; domain = c.domain; path = c.path }
        init(_ c: HTTPCookie) { name = c.name; domain = c.domain; path = c.path }
    }

    /// Записать куки и дождаться, пока WebKit их сохранит. Возвращает число тех, что реально легли в хранилище
    /// (просроченные и отвергнутые не считаются).
    @discardableResult
    static func write(_ items: [CookieItem], into ref: ProfileRef) async -> Int { await writeKept(items, into: ref).count }

    /// То же, но возвращает сами куки, которые легли в хранилище. Одинаковые строки (одно имя, сайт и путь) — одна
    /// запись: считается последняя, как её и оставит WebKit. Отмена задачи останавливает запись на следующей куке.
    static func writeKept(_ items: [CookieItem], into ref: ProfileRef) async -> [CookieItem] {
        let cs = store(ref).httpCookieStore
        var wrote: [Slot: CookieItem] = [:]
        var order: [Slot] = []
        for item in items {
            if Task.isCancelled { break }
            guard let c = item.makeHTTPCookie() else { continue }
            await cs.setCookie(c)
            let slot = Slot(item)
            if wrote.updateValue(item, forKey: slot) == nil { order.append(slot) }
        }
        let now = Dictionary(await cs.allCookies().map { (Slot($0), $0.value) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { slot in wrote[slot].flatMap { now[slot] == $0.value ? $0 : nil } }
    }

    /// Удаляет куки и возвращает те, что удалены на самом деле: кука, которую сайт успел обновить (другое значение
    /// или срок), остаётся — список на экране устарел.
    @discardableResult
    static func delete(_ items: [CookieItem], in ref: ProfileRef) async -> [CookieItem] {
        let cs = store(ref).httpCookieStore
        let targets = Set(items)
        var gone: [CookieItem] = []
        for c in await cs.allCookies() {
            let item = CookieItem(c)
            guard targets.contains(item) else { continue }
            await cs.deleteCookie(c)
            gone.append(item)
        }
        return gone
    }

    /// Вернуть удалённые куки. Адрес, на который сайт за это время записал новую куку, не трогается: свежий вход
    /// главнее возвращаемого. Возвращает число записанных.
    @discardableResult
    static func restore(_ items: [CookieItem], into ref: ProfileRef) async -> Int {
        let taken = Set(await store(ref).httpCookieStore.allCookies().map { Slot($0) })
        return await write(items.filter { !taken.contains(Slot($0)) }, into: ref)
    }

    static func deleteAll(in ref: ProfileRef, domain: String? = nil) async {
        SleptSessionData.forget(ref: ref, host: domain)   // вход стёрт — спящая вкладка не должна вернуть его данными сеанса
        await deleteCookies(in: ref, domains: domain.map { [$0] })
    }

    /// Сколько раз список куки читался целиком ради удаления по сайтам (для проверок).
    static var domainSweeps = 0

    /// Куки этих сайтов (с поддоменами и родительскими) — одним чтением списка; nil — все куки профиля.
    private static func deleteCookies(in ref: ProfileRef, domains: Set<String>?) async {
        let cs = store(ref).httpCookieStore
        domainSweeps += 1
        for c in await cs.allCookies() {
            if let domains {
                let b = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                guard domains.contains(where: { d in b == d || b.hasSuffix("." + d) || d.hasSuffix("." + b) }) else { continue }
            }
            await cs.deleteCookie(c)
        }
    }

    /// Чем кончилась правка куки.
    enum ReplaceOutcome: Equatable { case done, rejected, taken }

    /// Правка куки. Сменили имя, сайт или путь, а по новому адресу уже лежит другая кука — `taken`, ничего не тронуто:
    /// иначе запись затёрла бы и её. Новая записывается до удаления старой: негодная правка не теряет куку.
    static func edit(_ old: CookieItem, with new: CookieItem, in ref: ProfileRef) async -> ReplaceOutcome {
        guard new.makeHTTPCookie() != nil else { return .rejected }
        let moved = Slot(old) != Slot(new)
        if moved, await store(ref).httpCookieStore.allCookies().contains(where: { Slot($0) == Slot(new) }) { return .taken }
        guard await write([new], into: ref) == 1 else {
            // Просроченную правку WebKit понимает как «удалить»: по прежнему адресу она стёрла бы старую.
            if !moved { await write([old], into: ref) }
            return .rejected
        }
        if moved { await delete([old], in: ref) }
        return .done
    }

    @discardableResult
    static func replace(_ old: CookieItem, with new: CookieItem, in ref: ProfileRef) async -> Bool {
        await edit(old, with: new, in: ref) == .done
    }

    /// Копия в другой профиль. У закрытого получателя хранилище после записи отпускается, и сеансовая кука (без срока,
    /// живёт только в памяти) до первого открытия не дожила бы — ей ставится срок, как при импорте в закрытый профиль.
    static func transfer(_ items: [CookieItem], to ref: ProfileRef) async -> Int {
        let open = BrowserApp.shared.windows.controllers.contains { $0.ref == ref }
        return await write(open ? items : CookieCodec.keepingSessionCookies(items), into: ref)
    }

    // Для экспорта/импорта профиля (M2).
    static func exportJSON(profileID: UUID) async -> String? {
        let items = await all(.persistent(profileID))
        return items.isEmpty ? nil : CookieCodec.encodeJSON(items)
    }

    static func importText(_ text: String, into profileID: UUID) async -> Int {
        guard let items = try? CookieCodec.decode(text) else { return 0 }
        // Профиль только что создан и закрыт: сеансовые куки до первого открытия иначе не дожили бы, а хранилище
        // после записи отпускается.
        return await AccountListImporter.storeCookies(CookieCodec.keepingSessionCookies(items), profileID)
    }

    // MARK: Данные сайтов

    struct SiteRecord: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var types: Set<String>
    }

    static func siteRecords(_ ref: ProfileRef) async -> [SiteRecord] {
        let recs = await store(ref).dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return recs.map { SiteRecord(name: $0.displayName, types: $0.dataTypes) }.sorted { $0.name < $1.name }
    }

    /// Удаляет данные сайтов и перепроверяет, что их больше нет. Возвращает имена, которые остались.
    @discardableResult
    static func removeSites(_ names: Set<String>, in ref: ProfileRef) async -> [String] {
        let s = store(ref)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        for n in names { SleptSessionData.forget(ref: ref, host: n) }
        let recs = await s.dataRecords(ofTypes: types).filter { names.contains($0.displayName) }
        await s.removeData(ofTypes: types, for: recs)
        // Куки с поддоменами иногда остаются в записи — дочищаем по домену: один проход по списку на все сайты разом.
        if !names.isEmpty { await deleteCookies(in: ref, domains: names) }
        let left = await s.dataRecords(ofTypes: types).map(\.displayName).filter { names.contains($0) }
        return left
    }

    static func typeTitle(_ t: String) -> String {
        switch t {
        case WKWebsiteDataTypeCookies: String(localized: "куки")
        case WKWebsiteDataTypeLocalStorage: String(localized: "локальное хранилище")
        case WKWebsiteDataTypeSessionStorage: String(localized: "сеансовое хранилище")
        case WKWebsiteDataTypeIndexedDBDatabases: String(localized: "база IndexedDB")
        case WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache: String(localized: "кэш")
        case WKWebsiteDataTypeServiceWorkerRegistrations: String(localized: "фоновые скрипты")
        case WKWebsiteDataTypeWebSQLDatabases: "WebSQL"
        case WKWebsiteDataTypeOfflineWebApplicationCache: String(localized: "офлайн-кэш")
        case WKWebsiteDataTypeFileSystem: String(localized: "файлы сайта")
        case WKWebsiteDataTypeSearchFieldRecentSearches: String(localized: "поиски")
        case WKWebsiteDataTypeMediaKeys: String(localized: "ключи медиа")
        case WKWebsiteDataTypeHashSalt: String(localized: "соль")
        default: String(localized: "прочее")
        }
    }
}
