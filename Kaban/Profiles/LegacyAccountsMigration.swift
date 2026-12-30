import Foundation

/// Строка убранных «Аккаунтов» в старом файле `.kabanprofile` (версия 1.0). Нужна только для чтения старых файлов.
struct LegacyProfileVariable: Codable, Equatable, Sendable {
    var name: String
    var value: String
    var secret: Bool
}

/// Перенос данных убранных функций «Аккаунты» и «Передача профиля» (были в версии 1.0), без потерь:
/// 1. обычные строки и текст передачи дописываются в заметку профиля (`moveFieldsToNotes`, только база);
/// 2. скрытые строки из Связки ключей переезжают в «Пароли» этого профиля (`moveSecrets`).
/// Оба шага можно запускать сколько угодно раз: сделанное не повторяется, несделанное доделывается.
@MainActor
enum LegacyAccountsMigration {
    static var isEnglish: Bool { Bundle.main.preferredLocalizations.first == "en" }

    // MARK: Текст для заметки

    /// Заголовки блоков в заметке: (по-русски, по-английски).
    nonisolated static let accountsHead = ("— Аккаунты —", "— Accounts —")
    nonisolated static let handoverHead = ("— Передача профиля —", "— Profile Handover —")

    /// Заметка без перенесённых блоков: шаблон и «Дублировать» аккаунты не берут — как и раньше.
    /// Блоки дописаны в конец заметки, поэтому отрезается всё от первого заголовка блока.
    nonisolated static func noteWithoutBlocks(_ note: String) -> String {
        let heads = [accountsHead.0, accountsHead.1, handoverHead.0, handoverHead.1]
        let lines = note.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { heads.contains($0) }) else { return note }
        return lines[..<i].joined(separator: "\n").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }

    /// Блок(и) текста из старых полей; пустая строка — переносить нечего. Скрытых значений здесь не бывает.
    static func noteBlock(plain: [String: String], handoverJSON: String, english: Bool = isEnglish) -> String {
        func line(_ title: String, _ value: String) -> String {
            // Значение в несколько строк: вторая и следующие — с отступом.
            title + ": " + value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\n  ")
        }
        var lines: [String] = []
        let vars = plain.filter { !$0.key.isEmpty || !$0.value.isEmpty }.sorted { $0.key < $1.key }
        if !vars.isEmpty {
            lines.append(english ? accountsHead.1 : accountsHead.0)
            lines += vars.map { line($0.key, $0.value) }
        }
        let h = (try? JSONSerialization.jsonObject(with: Data(handoverJSON.utf8))) as? [String: Any] ?? [:]
        let fields: [(String, String, String)] = [("owner", "Ведёт", "Run by"), ("purpose", "Для чего", "Purpose"),
                                                  ("accounts", "Аккаунты", "Accounts"), ("instructions", "Что делать", "Instructions")]
        let filled = fields.compactMap { key, ru, en -> String? in
            guard let v = (h[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return line(english ? en : ru, v)
        }
        if !filled.isEmpty {
            lines.append(english ? handoverHead.1 : handoverHead.0)
            lines += filled
        }
        return lines.joined(separator: "\n")
    }

    /// Заметка с дописанным блоком: перед блоком одна пустая строка.
    static func note(_ note: String, adding block: String) -> String {
        guard !block.isEmpty else { return note }
        let old = note.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return old.isEmpty ? block : old + "\n\n" + block
    }

    static func plainVariables(_ json: String) -> [String: String] {
        // Число или «да/нет» в значении (так могла записать не сама программа) берём текстом: раньше из-за одного такого
        // значения из вида пропадали все строки профиля.
        guard let d = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return [:] }
        return d.compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
    }

    // MARK: Шаг 1 — обычные строки и передача → в заметку

    /// Вызывается при запуске сразу после миграций схемы, до чтения профилей. Один запрос, если переносить нечего.
    /// На профиль — одна транзакция: исходное в страховку `legacy_profile_fields`, блок в заметку, столбцы в `{}`.
    /// Оборвалась — не изменилось ничего, следующий запуск повторит. Возвращает число перенесённых профилей.
    @discardableResult
    static func moveFieldsToNotes(_ db: SQLiteDatabase, english: Bool = isEnglish, now: Date = Date()) -> Int {
        let rows = (try? db.query("""
            SELECT id,note,variables_json,handover_json FROM profiles
            WHERE state<>? AND (variables_json NOT IN ('{}','') OR handover_json NOT IN ('{}',''))
            """, [ProfileState.pendingDeletion.rawValue])) ?? []
        var moved = 0
        for r in rows {
            let id = r.string("id"), vars = r.string("variables_json"), hand = r.string("handover_json")
            let text = note(r.string("note"), adding: noteBlock(plain: plainVariables(vars), handoverJSON: hand, english: english))
            let ok: Void? = try? db.transaction {
                _ = try db.run("INSERT INTO legacy_profile_fields(profile_id,variables_json,handover_json,migrated_at) VALUES(?,?,?,?)", [id, vars, hand, now])
                _ = try db.run("UPDATE profiles SET note=?, variables_json='{}', handover_json='{}' WHERE id=?", [text, id])
            }
            if ok != nil { moved += 1 }
        }
        return moved
    }

    // MARK: Шаг 2 — скрытые строки → в «Пароли» профиля

    struct SecretsOutcome: Equatable {
        /// Перенесено за этот проход: профиль → сколько строк.
        var moved: [UUID: Int] = [:]
        /// Ждут переноса (Связка ключей не прочитала значение или не приняла запись): профиль → сколько строк.
        var waiting: [UUID: Int] = [:]
        /// Список записей Связки ключей не прочитался вовсе — сколько строк ждёт, неизвестно.
        var listUnreadable = false
        /// Из ждущих — строки, чьи записи остались в старой связке и без вопроса не отдаются (`isLeftUnread`):
        /// повтор прохода им не поможет, их вернёт только сама Связка ключей.
        var leftUnread = 0
    }

    static let secretMarker = ".var."

    /// Разобрать ключ `profile.<id>.var.<имя>`.
    static func parseKey(_ key: String) -> (profile: UUID, name: String)? {
        let head = "profile."
        guard key.hasPrefix(head) else { return nil }
        let rest = key.dropFirst(head.count)
        guard rest.count > 36 + secretMarker.count, let id = UUID(uuidString: String(rest.prefix(36))),
              rest.dropFirst(36).hasPrefix(secretMarker) else { return nil }
        return (id, String(rest.dropFirst(36 + secretMarker.count)))
    }

    /// Порядок строго «записать в „Пароли“ → прочитать обратно и сверить → только потом удалить старый ключ»:
    /// при любом сбое значение лежит хотя бы в одном месте. В заметку скрытые значения не пишутся никогда.
    static func moveSecrets(profiles: ProfileStore, passwords: PasswordStore, secrets: SecretStore) -> SecretsOutcome {
        var out = SecretsOutcome()
        guard let keys = secrets.readableKeys(prefix: "profile.") else { out.listUnreadable = true; return out }
        for key in keys {
            guard let (id, name) = parseKey(key) else { continue }
            // Профиля нет или он удаляется — ключ не трогаем: его уберёт удаление профиля.
            guard let p = profiles.profile(id), p.state != .pendingDeletion else { continue }
            guard let value = secrets.get(key) else {
                out.waiting[id, default: 0] += 1
                if secrets.isLeftUnread(key) { out.leftUnread += 1 }
                continue
            }
            if value.isEmpty { secrets.set(key, nil); continue }
            guard passwords.adoptSecret(profileID: id, name: name, value: value) else { out.waiting[id, default: 0] += 1; continue }
            // Не удалился — не страшно: следующий проход увидит запись с тем же значением и только уберёт ключ.
            if secrets.set(key, nil) { out.moved[id, default: 0] += 1 }
        }
        return out
    }

    /// Отметка в настройках: старых скрытых строк в Связке ключей не осталось. Новые появиться не могут — в этом виде
    /// их писала только версия 1.0.
    static let secretsDoneKey = "legacy.secrets.done"

    /// Перенос при запуске. Он читает список записей Связки ключей на главном потоке, поэтому идёт, только пока не
    /// пройдёт до конца: список прочитался и ни у одного существующего профиля старых строк не осталось (ждущих
    /// значения, не убранных, у профиля в очереди на удаление). nil — отметка стоит, проход не нужен.
    /// Строки, оставшиеся в старой связке неотданными (`leftUnread`), проходу «до конца» не мешают: иначе он шёл бы
    /// при каждом запуске впустую. Отдаст их Связка ключей позже — перенесёт проход из окна «Пароли».
    /// Кнопка «Повторить попытку» и окно «Пароли» зовут `runSecrets` без оглядки на отметку.
    @discardableResult
    static func moveSecretsOnce(noting database: AppDatabase, profiles: ProfileStore, passwords: PasswordStore, secrets: SecretStore) -> SecretsOutcome? {
        guard database.setting(secretsDoneKey) == nil else { return nil }
        let out = moveSecrets(profiles: profiles, passwords: passwords, secrets: secrets)
        if !out.listUnreadable, out.waiting.values.reduce(0, +) == out.leftUnread, let left = secrets.readableKeys(prefix: "profile."),
           !left.contains(where: { key in !secrets.isLeftUnread(key) && (parseKey(key).map { profiles.profile($0.profile) != nil } ?? false) }) {
            database.setSetting(secretsDoneKey, "1")
        }
        return out
    }

    static func runSecretsAtLaunch() {
        let app = BrowserApp.shared
        if let out = moveSecretsOnce(noting: app.database, profiles: app.profiles, passwords: app.passwords, secrets: app.secrets) {
            LegacyAccountsStatus.shared.apply(out)
        }
    }

    /// Проход по настоящим хранилищам приложения: по кнопке «Повторить попытку» и при открытии окна «Пароли».
    static func runSecrets() {
        let app = BrowserApp.shared
        LegacyAccountsStatus.shared.apply(moveSecrets(profiles: app.profiles, passwords: app.passwords, secrets: app.secrets))
    }
}

/// Что показать человеку про перенос скрытых строк (одна строка в карточке профиля).
@MainActor
final class LegacyAccountsStatus: ObservableObject {
    static let shared = LegacyAccountsStatus()
    @Published private(set) var waiting: [UUID: Int] = [:]
    @Published private(set) var listUnreadable = false
    /// Профиль → сколько перенесено и когда (хранится в настройках; строка исчезает через 30 дней или по нажатию).
    @Published private(set) var moved: [String: [Double]] = [:]
    private static let movedKey = "legacy.secrets.moved"
    static let movedLifetime: TimeInterval = 30 * 86_400

    enum Line: Equatable {
        case waiting(Int)
        case keychainUnavailable
        case moved(Int)
    }

    private var database: AppDatabase { BrowserApp.shared.database }
    private var hadLegacyFields: Bool { ((try? database.db.scalar("SELECT COUNT(*) FROM legacy_profile_fields").int) ?? 0) > 0 }

    private init() {
        if let json = database.setting(Self.movedKey), let v = try? JSONDecoder().decode([String: [Double]].self, from: Data(json.utf8)) {
            let now = Date().timeIntervalSince1970
            moved = v.filter { $0.value.count == 2 && now - $0.value[1] < Self.movedLifetime }
        }
    }

    func apply(_ o: LegacyAccountsMigration.SecretsOutcome, now: Date = Date()) {
        waiting = o.waiting
        // Список Связки не прочитался: говорим об этом только тем, у кого «Аккаунты» были (есть страховка переноса).
        // Остальным переносить нечего — строка в каждой карточке была бы шумом.
        listUnreadable = o.listUnreadable && hadLegacyFields
        guard !o.moved.isEmpty else { return }
        for (id, n) in o.moved { moved[id.uuidString] = [Double(n) + (moved[id.uuidString]?.first ?? 0), now.timeIntervalSince1970] }
        storeMoved()
    }

    func line(for profile: UUID, now: Date = Date()) -> Line? {
        if let n = waiting[profile], n > 0 { return .waiting(n) }
        if listUnreadable { return .keychainUnavailable }
        if let m = moved[profile.uuidString], m.count == 2, now.timeIntervalSince1970 - m[1] < Self.movedLifetime { return .moved(Int(m[0])) }
        return nil
    }

    /// «Показать» нажато — строка про перенос больше не нужна.
    func dismissMoved(_ profile: UUID) {
        guard moved.removeValue(forKey: profile.uuidString) != nil else { return }
        storeMoved()
    }

    private func storeMoved() {
        let json = (try? JSONEncoder().encode(moved)).flatMap { String(data: $0, encoding: .utf8) }
        database.setSetting(Self.movedKey, moved.isEmpty ? nil : json)
    }
}
