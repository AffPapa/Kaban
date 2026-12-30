import Foundation
import Security

/// Секреты (пароли прокси, пароли сайтов и скрытые строки профиля) — только в Keychain.
/// В тестах подменяется памятью: Keychain с Data Protection в ad-hoc сборке даёт −34018.
protocol SecretStore: AnyObject {
    func get(_ key: String) -> String?
    /// Записать (nil — удалить). false — Связка ключей не приняла запись; старое значение при этом не стёрто.
    @discardableResult
    func set(_ key: String, _ value: String?) -> Bool
    func keys(prefix: String) -> [String]
    /// То же, но nil, если список записей Связки ключей прочитать не удалось (пустой список — «записей нет»).
    func readableKeys(prefix: String) -> [String]?
    /// Растёт при каждой записи и удалении: копия базы узнаёт по нему, что пароли менялись, пока она снималась.
    var revision: Int { get }
    /// Запись осталась в старой связке, которая её без вопроса не отдала, и программа ждёт, что её введут заново:
    /// значения у программы нет, и «прежним значением» при замене из копии оно не считается.
    func isLeftUnread(_ key: String) -> Bool
}

/// Что ответила Связка ключей про одну запись: «записи нет» и «прочитать не вышло» — разные вещи.
enum SecretLookup: Equatable {
    case value(String)
    case missing
    case unavailable
}

extension SecretStore {
    func readableKeys(prefix: String) -> [String]? { keys(prefix: prefix) }
    var revision: Int { 0 }
    func isLeftUnread(_ key: String) -> Bool { false }

    func lookup(_ key: String) -> SecretLookup {
        if let v = get(key) { return .value(v) }
        guard let names = readableKeys(prefix: key) else { return .unavailable }
        return names.contains(key) ? .unavailable : .missing
    }
}

final class MemorySecretStore: SecretStore {
    private var items: [String: String] = [:]
    func get(_ key: String) -> String? { items[key] }
    @discardableResult
    func set(_ key: String, _ value: String?) -> Bool { items[key] = value; revision += 1; return true }
    private(set) var revision = 0
    func keys(prefix: String) -> [String] { items.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    /// Для проверок: Связка ключей «не отвечает» на вопрос о списке записей.
    var unreadable = false
    func readableKeys(prefix: String) -> [String]? { unreadable ? nil : keys(prefix: prefix) }
}

// MARK: - Связка ключей

/// Две связки macOS: новая (Data Protection, нужна подпись команды) и старая (файловая — туда пишут сборки без подписи).
enum KeychainKind: Sendable { case modern, legacy }

/// Низкоуровневые операции со Связкой ключей. Вынесены отдельно, чтобы логику переноса и удаления
/// проверять в тестах без настоящей Связки (она в тестовой сборке спрашивает разрешение у владельца).
protocol KeychainBackend: AnyObject {
    func read(_ account: String, in kind: KeychainKind) -> (status: OSStatus, value: String?)
    /// Имена всех записей приложения (только атрибуты, без паролей: такой запрос ничего не расшифровывает).
    func accounts(in kind: KeychainKind) -> (status: OSStatus, names: [String])
    func add(_ account: String, _ value: String, in kind: KeychainKind) -> OSStatus
    func update(_ account: String, _ value: String, in kind: KeychainKind) -> OSStatus
    func delete(_ account: String, in kind: KeychainKind) -> OSStatus
}

/// Запрет окон macOS «введите пароль связки» и «программа хочет использовать данные из связки».
/// Их показывает только старая (файловая) связка, и ключ запроса `kSecUseAuthenticationUI` на неё не действует
/// (`SecItem.h`: «Legacy keychain items will still activate UI if needed») — действует только общий выключатель
/// `SecKeychainSetUserInteractionAllowed`: с ним связка вместо окна отвечает `errSecInteractionNotAllowed`.
/// Функция открытая, но помечена устаревшей — поэтому вызов идёт через протокол (иначе предупреждение сборки).
private protocol KeychainPromptSwitch {
    func forbid() -> OSStatus
    func allowed() -> Bool?
}

private struct KeychainPrompts: KeychainPromptSwitch {
    @available(macOS, deprecated: 10.10)
    func forbid() -> OSStatus { SecKeychainSetUserInteractionAllowed(false) }

    @available(macOS, deprecated: 10.10)
    func allowed() -> Bool? {
        var state: DarwinBoolean = true
        return SecKeychainGetUserInteractionAllowed(&state) == errSecSuccess ? state.boolValue : nil
    }
}

final class SystemKeychain: KeychainBackend {
    /// Окна Связки ключей запрещены на всё время работы программы — один раз, до первого обращения к связке.
    private static let promptsForbidden: Bool = (KeychainPrompts() as KeychainPromptSwitch).forbid() == errSecSuccess
    /// Разрешены ли сейчас окна Связки ключей (nil — система не ответила). Для проверок.
    static var promptsAllowed: Bool? { (KeychainPrompts() as KeychainPromptSwitch).allowed() }

    init() { _ = Self.promptsForbidden }

    /// Имя записей в Связке ключей — идентификатор этой копии программы: у настоящего браузера `com.github.affpapa.kaban`,
    /// у сборки для проверок своё, и до записей владельца она не дотягивается.
    private let service = AppPaths.bundleID

    private func base(_ account: String?, _ kind: KeychainKind) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let account { q[kSecAttrAccount as String] = account }
        if kind == .modern { q[kSecUseDataProtectionKeychain as String] = true }
        return q
    }

    func read(_ account: String, in kind: KeychainKind) -> (status: OSStatus, value: String?) {
        var q = base(account, kind)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let d = out as? Data else { return (st, nil) }
        return (st, String(data: d, encoding: .utf8))
    }

    func accounts(in kind: KeychainKind) -> (status: OSStatus, names: [String]) {
        var q = base(nil, kind)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let arr = out as? [[String: Any]] else { return (st, []) }
        return (st, arr.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    func add(_ account: String, _ value: String, in kind: KeychainKind) -> OSStatus {
        var q = base(account, kind)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil)
    }

    func update(_ account: String, _ value: String, in kind: KeychainKind) -> OSStatus {
        SecItemUpdate(base(account, kind) as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
    }

    func delete(_ account: String, in kind: KeychainKind) -> OSStatus {
        SecItemDelete(base(account, kind) as CFDictionary)
    }
}

/// Отметка «старая связка разобрана»: после неё программа к старой связке не обращается вовсе.
/// Живёт в `UserDefaults` программы — не в базе: из копии базы не берётся, сбросы настроек её не трогают.
/// Рядом — имена записей (не значения), которые старая связка без вопроса не отдала: такой секрет числится
/// «не прочитан», пока человек не введёт его заново или не удалит.
final class LegacyKeychainMark {
    static let doneKey = "keychain.legacyMoved"
    static let unreadKey = "keychain.legacyUnread"
    private let defaults: UserDefaults?
    private var memoryDone = false
    private var memoryUnread: [String] = []

    /// `nil` — отметка только в памяти (проверки на подменной связке).
    init(defaults: UserDefaults? = nil) { self.defaults = defaults }

    var isDone: Bool { defaults?.bool(forKey: Self.doneKey) ?? memoryDone }

    var unread: Set<String> {
        get { Set(defaults.map { $0.stringArray(forKey: Self.unreadKey) ?? [] } ?? memoryUnread) }
        set {
            let names = newValue.sorted()
            if let defaults {
                if names.isEmpty { defaults.removeObject(forKey: Self.unreadKey) } else { defaults.set(names, forKey: Self.unreadKey) }
            } else { memoryUnread = names }
        }
    }

    func setDone(unread names: Set<String>) {
        unread = names
        if let defaults { defaults.set(true, forKey: Self.doneKey) } else { memoryDone = true }
    }
}

/// Секреты в Связке ключей.
/// - Список имён записей читается один раз и дальше живёт в памяти: карточка профиля и
///   поиск отсутствующего ключа не выгружают Связку.
/// - Запись — «обновить, а если нет — добавить», с проверкой результата: неудача не стирает старое значение.
/// - Старая связка разбирается один раз (`moveLegacy`): всё, что она отдаёт без вопроса, переписывается в новую и
///   из старой удаляется, ставится отметка `LegacyKeychainMark` — и больше старая связка не читается ни списком, ни
///   поиском. Единственное исключение — имена, которые она тогда не отдала (`unread`): при каждом запуске они
///   молча (окна запрещены) перечитываются, и отдавшееся переносится; удаление такого секрета убирает и запись старой.
/// - Пока отметки нет (перенос не доведён) или новая связка недоступна (сборка без подписи команды), работает прежний
///   порядок: удаление стирает запись из обеих связок, найденное в старой при чтении переносится в новую.
final class KeychainSecretStore: SecretStore {
    private let backend: KeychainBackend
    /// Новая связка недоступна (сборка без подписи команды: −34018) — работаем только со старой.
    private(set) var modernAvailable = true
    private var modernNames: Set<String> = []
    private var legacyNames: Set<String> = []
    /// nil — список имён ещё не читали; false — прочитать не удалось, работаем прямыми запросами.
    private var indexValid: Bool?
    /// Когда список не прочитался: отказ бывает временным, поэтому через `retryAfter` секунд пробуем снова.
    private var indexFailedAt = Date.distantPast
    static let retryAfter: TimeInterval = 2
    private(set) var revision = 0
    /// Прочитанные пароли прокси: новая вкладка и восстановление сеанса не ходят в Связку заново.
    /// Сбрасываются при любой записи и удалении через это хранилище. Пароли сайтов в памяти не держим.
    private var valueCache: [String: String] = [:]
    static let cachedPrefixes = ["proxy."]
    private static func cacheable(_ key: String) -> Bool { cachedPrefixes.contains { key.hasPrefix($0) } }

    private let mark: LegacyKeychainMark
    /// Имена, которые старая связка не отдала при переносе (значения остались в ней): «не прочитано».
    private var unread: Set<String> = []
    /// Старая связка закрыта: перенос сделан, новая доступна. Трогаются только записи с именами из `unread`.
    private var legacyClosed: Bool { modernAvailable && mark.isDone }
    /// Неотданные записи в этом запуске уже перечитывали.
    private var unreadRetried = false

    /// Настоящая Связка ключей; отметка переноса — в настройках программы.
    convenience init() { self.init(backend: SystemKeychain(), mark: LegacyKeychainMark(defaults: .standard)) }

    init(backend: KeychainBackend, mark: LegacyKeychainMark = LegacyKeychainMark()) {
        self.backend = backend
        self.mark = mark
    }

    private var writeKind: KeychainKind { modernAvailable ? .modern : .legacy }

    private func loadIndex() -> Bool {
        if indexValid == true { return true }
        if indexValid == false, abs(indexFailedAt.timeIntervalSinceNow) < Self.retryAfter { return false }
        var ok = true
        if modernAvailable {
            let m = backend.accounts(in: .modern)
            switch m.status {
            case errSecSuccess: modernNames = Set(m.names)
            case errSecItemNotFound: modernNames = []
            case errSecMissingEntitlement: modernAvailable = false
            default: ok = false
            }
        }
        if legacyClosed {
            legacyNames = []
            unread = mark.unread
            if ok, !unreadRetried {
                unreadRetried = true
                retryUnread()
            }
        } else {
            unread = []
            let l = backend.accounts(in: .legacy)
            switch l.status {
            case errSecSuccess: legacyNames = Set(l.names)
            case errSecItemNotFound: legacyNames = []
            default: ok = false
            }
            if ok, modernAvailable { moveLegacy() }
        }
        indexValid = ok
        if !ok { indexFailedAt = Date() }
        return ok
    }

    /// Что вышло с одной записью старой связки.
    private enum LegacyFate {
        /// В старой связке её больше нет: переписана в новую или была точной копией записи новой.
        case gone
        /// Старая связка значение не отдала либо оно расходится с записью новой связки: остаётся на месте.
        case kept
        /// Новая связка запись не приняла или старая не дала удалить уже переписанную копию.
        case failed
    }

    /// Перенести одну запись старой связки (окна системы запрещены). Запись, которая есть и в новой связке, удаляется
    /// из старой только после сверки: расходится или не читается — остаётся, новая связка не перезаписывается.
    private func settleLegacy(_ key: String) -> LegacyFate {
        let r = backend.read(key, in: .legacy)
        if r.status == errSecItemNotFound { return .gone }
        guard r.status == errSecSuccess, let value = r.value else { return .kept }
        if modernNames.contains(key) {
            let m = backend.read(key, in: .modern)
            guard m.status == errSecSuccess, m.value == value else { return .kept }
        } else {
            guard write(key, value, in: .modern) else { return .failed }
            modernNames.insert(key)
        }
        let st = backend.delete(key, in: .legacy)
        return st == errSecSuccess || st == errSecItemNotFound ? .gone : .failed
    }

    /// Разовый перенос старой связки (списки имён обеих связок уже прочитаны).
    /// Отметка ставится, когда в старой связке остались одни неотданные и расходящиеся записи — их имена запоминаются
    /// как «не прочитано»; не записалось в новую или не удалилось из старой — перенос повторится при следующем
    /// запуске, а пока работает прежний порядок.
    private func moveLegacy() {
        var kept: Set<String> = []
        var complete = true
        for key in legacyNames.sorted() {
            switch settleLegacy(key) {
            case .gone: legacyNames.remove(key)
            case .kept: kept.insert(key)
            case .failed:
                if !modernAvailable { return }
                complete = false
            }
        }
        guard complete else { return }
        mark.setDone(unread: kept)
        legacyNames = []
        unread = kept
        unreadRetried = true
    }

    /// Раз за запуск: неотданные при переносе записи молча перечитываются — связка входа могла быть заперта только
    /// в тот раз. Отдавшееся переносится, имя уходит из списка; остальная старая связка не трогается.
    private func retryUnread() {
        var left = unread
        for key in unread.sorted() where settleLegacy(key) == .gone { left.remove(key) }
        guard left != unread else { return }
        unread = left
        mark.unread = left
    }

    /// Секрет введён заново или удалён: «не прочитано» про него больше не говорим.
    private func forgetUnread(_ key: String) {
        guard unread.remove(key) != nil else { return }
        mark.unread = unread
    }

    func get(_ key: String) -> String? {
        if let v = valueCache[key] { return v }
        let v = fetch(key)
        if let v, Self.cacheable(key) { valueCache[key] = v }
        return v
    }

    private func fetch(_ key: String) -> String? {
        if loadIndex() {
            if modernAvailable, modernNames.contains(key) {
                let r = backend.read(key, in: .modern)
                if r.status == errSecSuccess { return r.value }
                if r.status == errSecItemNotFound { modernNames.remove(key) } else { return nil }
            }
            guard legacyNames.contains(key) else { return nil }
            let r = backend.read(key, in: .legacy)
            guard r.status == errSecSuccess, let value = r.value else {
                if r.status == errSecItemNotFound { legacyNames.remove(key) }
                return nil
            }
            migrateFromLegacy(key, value)
            return value
        }
        // Список имён недоступен — прямые запросы.
        if modernAvailable {
            let r = backend.read(key, in: .modern)
            if r.status == errSecMissingEntitlement { modernAvailable = false } else if r.status != errSecItemNotFound { return r.value }
        }
        if legacyClosed { return nil }
        let r = backend.read(key, in: .legacy)
        guard r.status == errSecSuccess, let value = r.value else { return nil }
        migrateFromLegacy(key, value)
        return value
    }

    /// Перенести запись из старой связки в новую; старую копию удалить, только если новая записалась.
    private func migrateFromLegacy(_ key: String, _ value: String) {
        guard modernAvailable else { return }
        guard write(key, value, in: .modern) else { return }
        modernNames.insert(key)
        if backend.delete(key, in: .legacy) == errSecSuccess { legacyNames.remove(key) }
    }

    /// Обновить, а если записи нет — добавить. true — записано.
    private func write(_ key: String, _ value: String, in kind: KeychainKind) -> Bool {
        var st = backend.update(key, value, in: kind)
        if st == errSecItemNotFound { st = backend.add(key, value, in: kind) }
        if st == errSecDuplicateItem { st = backend.update(key, value, in: kind) }
        if st == errSecMissingEntitlement, kind == .modern {
            modernAvailable = false
            return false
        }
        return st == errSecSuccess
    }

    @discardableResult
    func set(_ key: String, _ value: String?) -> Bool {
        valueCache[key] = nil
        revision += 1
        _ = loadIndex()
        guard let value else { return remove(key) }
        var kind = writeKind
        var ok = write(key, value, in: kind)
        if !ok, kind == .modern, !modernAvailable {
            kind = .legacy
            ok = write(key, value, in: .legacy)
        }
        guard ok else { return false }
        if kind == .modern {
            modernNames.insert(key)
            if legacyClosed {
                // Введён заново: прежняя неотданная запись старой связки больше не нужна. Не удалилась — имя остаётся.
                if unread.contains(key) {
                    let old = backend.delete(key, in: .legacy)
                    if old == errSecSuccess || old == errSecItemNotFound { forgetUnread(key) }
                }
            } else if legacyNames.contains(key) || indexValid != true, backend.delete(key, in: .legacy) == errSecSuccess {
                // Старая копия больше не нужна и не должна всплыть после удаления.
                legacyNames.remove(key)
            }
        } else {
            legacyNames.insert(key)
        }
        return true
    }

    /// Удалить из обеих связок. true — записи нигде не осталось.
    /// Сначала старая связка, и только после неё новая: если старая отказала, свежее значение в новой остаётся на месте
    /// (удаление не состоялось, вернётся false), а не уступает место устаревшей копии, которую чтение потом «перенесло» бы.
    /// После переноса (`legacyClosed`) из старой связки удаляется только запись с именем из `unread` — иначе её
    /// значение осталось бы в связке входа после удаления прокси, входа или профиля. Отказала — имя остаётся в списке.
    private func remove(_ key: String) -> Bool {
        if legacyClosed {
            if unread.contains(key) {
                let old = backend.delete(key, in: .legacy)
                guard old == errSecSuccess || old == errSecItemNotFound else { return false }
                forgetUnread(key)
            }
        } else {
            let old = backend.delete(key, in: .legacy)
            guard old == errSecSuccess || old == errSecItemNotFound else { return false }
            legacyNames.remove(key)
        }
        guard modernAvailable else { return true }
        let st = backend.delete(key, in: .modern)
        if st == errSecMissingEntitlement {
            modernAvailable = false
            // Новая связка пропала посреди работы: секреты снова в старой — убрать и оттуда (как без подписи команды).
            let old = backend.delete(key, in: .legacy)
            return old == errSecSuccess || old == errSecItemNotFound
        }
        guard st == errSecSuccess || st == errSecItemNotFound else { return false }
        modernNames.remove(key)
        return true
    }

    func readableKeys(prefix: String) -> [String]? { loadIndex() ? keys(prefix: prefix) : nil }

    func isLeftUnread(_ key: String) -> Bool { loadIndex() && legacyClosed && unread.contains(key) && !modernNames.contains(key) }

    func keys(prefix: String) -> [String] {
        if loadIndex() {
            return modernNames.union(legacyNames).union(unread).filter { $0.hasPrefix(prefix) }.sorted()
        }
        var all = Set<String>()
        if modernAvailable { all.formUnion(backend.accounts(in: .modern).names) }
        if legacyClosed { all.formUnion(mark.unread) } else { all.formUnion(backend.accounts(in: .legacy).names) }
        return all.filter { $0.hasPrefix(prefix) }.sorted()
    }
}
