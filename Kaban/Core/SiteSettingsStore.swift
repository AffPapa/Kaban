// Настройки сайта в профиле: разрешения (камера, место, уведомления), масштаб и прочие ключи.
import Foundation

enum SitePermission: String, CaseIterable, Sendable {
    case camera, microphone, location, notifications, popups, autoplay
    var title: String {
        switch self {
        case .camera: String(localized: "Камера"); case .microphone: String(localized: "Микрофон"); case .location: String(localized: "Геопозиция")
        case .notifications: String(localized: "Уведомления"); case .popups: String(localized: "Всплывающие окна"); case .autoplay: String(localized: "Автовоспроизведение")
        }
    }
}

enum PermissionDecision: String, Sendable { case ask, allow, deny }

/// Настройки «профиль + сайт»: разрешения, масштаб, выключенный блокировщик, режим чтения.
/// Приватные сессии хранят всё в памяти (ключ профиля — nil в базе не пишется).
@MainActor
final class SiteSettingsStore {
    private let db: SQLiteDatabase
    private var memory: [String: String] = [:]
    /// Прочитанное из базы (в том числе «значения нет»): загрузка страницы спрашивает одни и те же ключи по девять раз.
    /// Писать в таблицу `site_settings` мимо этого класса можно только для ключей, которые он не читает.
    private var cache: [String: String?] = [:]
    /// Решения, которые база не приняла (ключ как в `cache`): пока запись не прошла, действует то, что выбрал человек,
    /// а не прежнее значение из базы — иначе после «Запретить» камера снова разрешалась бы сама. Запись повторяется
    /// при каждом чтении и при следующей записи; до конца запуска.
    private var unsaved: [String: String?] = [:]
    var unsavedCount: Int { unsaved.count }

    /// Решения рабочего чата лежат в его записи настроек: в `site_settings` место только профилям.
    private let database: AppDatabase
    private func chatValues(_ id: UUID) -> [String: String] { database.json(WorkChatStore.siteKey(id)) ?? [:] }
    func forgetCache() { cache.removeAll() }

    init(database: AppDatabase) { db = database.db; self.database = database }

    nonisolated static func normalizedHost(_ host: String?) -> String {
        SiteHost.bare(host ?? "")
    }

    func value(_ ref: ProfileRef, host: String?, key: String) -> String? {
        let h = Self.normalizedHost(host)
        switch ref {
        case .persistent(let id):
            let ck = "\(id)|\(h)|\(key)"
            if let pending = unsaved[ck] {
                if write(id, h, key, pending) { unsaved[ck] = nil; cache[ck] = .some(pending) }
                return pending
            }
            if let hit = cache[ck] { return hit }
            // База не ответила — «значения нет» не запоминаем: следующий вопрос прочитает заново.
            guard let rows = try? db.query("SELECT value FROM site_settings WHERE profile_id=? AND host=? AND key=?", [id, h, key]) else { return nil }
            let v = rows.first?.string("value")
            if cache.count > 4000 { cache.removeAll() }
            cache[ck] = .some(v)
            return v
        case .privateSession(let sid):
            return memory["\(sid)|\(h)|\(key)"]
        case .workChat(let id): return chatValues(id)["\(h)|\(key)"]
        }
    }

    private func write(_ id: UUID, _ h: String, _ key: String, _ value: String?) -> Bool {
        if let value {
            return (try? db.run("INSERT INTO site_settings(profile_id,host,key,value) VALUES(?,?,?,?) ON CONFLICT(profile_id,host,key) DO UPDATE SET value=excluded.value", [id, h, key, value])) != nil
        }
        return (try? db.run("DELETE FROM site_settings WHERE profile_id=? AND host=? AND key=?", [id, h, key])) != nil
    }

    /// false — база запись не приняла: решение держится в памяти до конца запуска и записывается при первой возможности.
    @discardableResult
    func set(_ ref: ProfileRef, host: String?, key: String, _ value: String?) -> Bool {
        let h = Self.normalizedHost(host)
        switch ref {
        case .persistent(let id):
            let ck = "\(id)|\(h)|\(key)"
            cache[ck] = nil
            let saved = write(id, h, key, value)
            unsaved[ck] = saved ? nil : .some(value)
            return saved
        case .privateSession(let sid):
            memory["\(sid)|\(h)|\(key)"] = value
        case .workChat(let id):
            var all = chatValues(id)
            all["\(h)|\(key)"] = value
            database.setJSON(WorkChatStore.siteKey(id), all.isEmpty ? nil : all)
        }
        return true
    }

    func permission(_ ref: ProfileRef, host: String?, _ p: SitePermission) -> PermissionDecision {
        PermissionDecision(rawValue: value(ref, host: host, key: "perm." + p.rawValue) ?? "") ?? (p == .autoplay ? .allow : .ask)
    }

    @discardableResult
    func setPermission(_ ref: ProfileRef, host: String?, _ p: SitePermission, _ d: PermissionDecision) -> Bool {
        set(ref, host: host, key: "perm." + p.rawValue, d == .ask ? nil : d.rawValue)
    }

    /// Разрешение камеры и микрофона хранится по имени сайта, без порта. Поэтому запомненное «Разрешить» действует
    /// только для обычного порта (https — 443): другой порт того же сервера — другой сервис, его спрашиваем каждый раз
    /// и «Разрешить» для него не запоминаем. Запрет действует на любой порт. `port` — как у `WKSecurityOrigin`: 0 — обычный.
    nonisolated static func mediaMemoryCovers(scheme: String, port: Int) -> Bool {
        port == 0 || (scheme.lowercased() == "https" && port == 443) || (scheme.lowercased() == "http" && port == 80)
    }

    func zoom(_ ref: ProfileRef, host: String?) -> Double {
        Double(value(ref, host: host, key: "zoom") ?? "") ?? 1.0
    }

    func setZoom(_ ref: ProfileRef, host: String?, _ z: Double) {
        set(ref, host: host, key: "zoom", abs(z - 1.0) < 0.001 ? nil : String(format: "%.2f", z))
    }

    func blockerDisabled(_ ref: ProfileRef, host: String?) -> Bool { value(ref, host: host, key: "blocker.off") == "1" }
    func setBlockerDisabled(_ ref: ProfileRef, host: String?, _ off: Bool) { set(ref, host: host, key: "blocker.off", off ? "1" : nil) }

    /// Сайты профиля с заданным решением по разрешению (для скрипта запрета геопозиции).
    func hosts(_ ref: ProfileRef, with p: SitePermission, _ d: PermissionDecision) -> [String] {
        let key = "perm." + p.rawValue
        switch ref {
        case .persistent(let id):
            var out = ((try? db.query("SELECT host FROM site_settings WHERE profile_id=? AND key=? AND value=?", [id, key, d.rawValue])) ?? []).map { $0.string("host") }
            for (ck, v) in unsaved {   // решения, которые база ещё не приняла, — главнее записанного
                let parts = ck.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0] == "\(id)", parts[2] == key else { continue }
                out.removeAll { $0 == parts[1] }
                if v == d.rawValue { out.append(String(parts[1])) }
            }
            return out
        case .privateSession(let sid):
            return memory.compactMap { k, v in
                let parts = k.split(separator: "|", omittingEmptySubsequences: false)
                return parts.count == 3 && parts[0] == "\(sid)" && parts[2] == key && v == d.rawValue ? String(parts[1]) : nil
            }
        case .workChat(let id):
            return chatValues(id).compactMap { k, v in v == d.rawValue && k.hasSuffix("|" + key) ? String(k.dropLast(key.count + 1)) : nil }
        }
    }

    /// Имя `host` — сам сайт `site` или его поддомен («pay.shop.example» для «shop.example»; «notshop.example» — чужой).
    /// Так же данные сайта стирает WebKit (`SiteData.matches`).
    nonisolated static func covers(_ site: String, _ host: String) -> Bool { !site.isEmpty && (host == site || host.hasSuffix("." + site)) }

    /// Имя сайта из ключа памяти «кто|сайт|ключ».
    private static func host(inKey k: String, owner: String) -> String? {
        let parts = k.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == owner ? String(parts[1]) : nil
    }

    /// Частная сессия закончилась: её решения по сайтам больше никому не нужны (получить ту же сессию заново нельзя).
    func forget(privateSession sid: UUID) {
        let owner = "\(sid)|"
        memory = memory.filter { !$0.key.hasPrefix(owner) }
    }
    var memoryCount: Int { memory.count }

    /// Стереть решения по сайту и его поддоменам: данные поддоменов WebKit стирает вместе с сайтом.
    func clearSite(_ ref: ProfileRef, host: String?) {
        let h = Self.normalizedHost(host)
        let covered: (String, String) -> Bool = { k, owner in Self.host(inKey: k, owner: owner).map { Self.covers(h, $0) } ?? false }
        if let id = ref.profileID, !h.isEmpty {   // где сохранён вход, помнит «Пароли»: без отметки пароль встал бы на другой порт без вопроса
            _ = try? db.run("DELETE FROM site_settings WHERE profile_id=? AND (host=? OR substr(host, -length(?)) = ?) AND key NOT LIKE 'login.place.%'", [id, h, "." + h, "." + h])
        }
        cache.removeAll()
        if let id = ref.profileID { unsaved = unsaved.filter { !covered($0.key, "\(id)") } }
        // Разрешённые сайты уже вписаны в скрипты открытых страниц (место из отпечатка, уведомления): пересобрать их
        // сейчас, до перезагрузки, — иначе стёртое разрешение геопозиции действовало бы до закрытия вкладки.
        BrowserApp.shared.refreshPageScripts(ref)
        // Только своя частная сессия: у других окон свои решения по этому же сайту.
        if case .privateSession(let sid) = ref { memory = memory.filter { !covered($0.key, "\(sid)") } }
    }
}
