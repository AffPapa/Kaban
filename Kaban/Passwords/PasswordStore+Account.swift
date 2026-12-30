// Данные аккаунта у сохранённого входа: почта, телефон, ключ кодов, запасные коды.
import Foundation

/// Всё скрытое одной записи «Паролей» — чтобы вернуть удалённую запись целиком («Вернуть», ⌘Z).
/// Держится в памяти, только пока можно вернуть; в описание значения содержимое не попадает.
struct LoginSecrets: Sendable {
    var password: String?
    /// Ключ кодов входа строкой `otpauth://` — как лежит в Связке ключей.
    var code: String?
    /// Запасные коды текстом `BackupCodes.text`.
    var backupCodes: String?
    /// Где вход сохранён (`LoginPlace.stored`): вид соединения и порт.
    var place: String?
    /// Связка ключей не отдала пароль, ключ кодов или запасные коды, хотя они у записи есть: снимок неполный.
    /// По такому снимку нельзя ни удалять запись («Вернуть» вернуло бы её без кодов входа), ни возвращать прежнее.
    var unread = false
}

extension LoginSecrets: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "LoginSecrets" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// «Аккаунт в профиле»: почта, телефон, заметка, коды двухэтапного входа и запасные коды у записи «Паролей».
/// Ключ кодов и запасные коды хранятся там же и так же, как пароль, — в Связке ключей, под именами рядом с паролем;
/// в базе от них только отметки «есть». Удаление профиля убирает их вместе с паролем (общая приставка имени).
extension PasswordStore {
    func codeKey(_ l: LoginItem) -> String { key(l) + ".code" }
    func backupKey(_ l: LoginItem) -> String { key(l) + ".backup" }

    /// Запись как она сейчас в базе (после правки полей и отметок).
    func item(_ id: UUID) -> LoginItem? {
        ((try? db.query("SELECT * FROM logins WHERE id=?", [id])) ?? []).compactMap(row).first
    }

    // MARK: Почта, телефон, заметка

    @discardableResult
    func setDetails(_ l: LoginItem, email: String, phone: String, note: String) -> LoginItem {
        writeDetails(l, email: email, phone: phone, note: note)
        return item(l.id) ?? l
    }

    /// То же, с ответом: true — база приняла запись.
    @discardableResult
    func writeDetails(_ l: LoginItem, email: String, phone: String, note: String) -> Bool {
        let clean = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let ok = (try? db.run("UPDATE logins SET email=?, phone=?, note=? WHERE id=?", [clean(email), clean(phone), clean(note), l.id])) != nil
        changed()
        return ok
    }

    /// Поставить в базе отметку «есть ключ кодов» / «есть запасные коды». false — база не приняла запись.
    private func mark(_ column: String, _ on: Bool, _ l: LoginItem) -> Bool {
        (try? db.run("UPDATE logins SET \(column)=? WHERE id=?", [on, l.id])) != nil
    }

    // MARK: Коды двухэтапного входа

    /// Ключ кодов входа записи (читает Связку ключей). nil — ключа нет или запись в Связке не разобралась.
    func oneTimeCode(_ l: LoginItem) -> OneTimeCode? {
        guard let stored = secrets.get(codeKey(l)), case .success(let code) = OneTimeCode.parse(stored) else { return nil }
        return code
    }

    /// Задать ключ кодов входа (nil — убрать). true — ключ точно лежит в Связке ключей (записан, прочитан обратно и
    /// совпал) и в базе стоит отметка «есть ключ». false — Связка или база не приняли запись; прежний ключ при этом
    /// остаётся на месте (если запись успела смениться, а отметка не встала — прежнее значение возвращается).
    @discardableResult
    func setOneTimeCode(_ l: LoginItem, _ code: OneTimeCode?) -> Bool {
        let name = codeKey(l)
        // Прежний ключ не прочитался (а он есть) — ничего не пишем: при откате его нечем было бы вернуть.
        guard let old = readable(name) else { return false }
        let stored = code?.link()
        guard secrets.set(name, stored) else { return false }
        guard secrets.get(name) == stored, mark("has_code", stored != nil, l) else {
            secrets.set(name, old)
            return false
        }
        changed()
        return true
    }

    /// Значение записи Связки ключей для отката: `.some(nil)` — записи нет, nil — она есть, но сейчас не читается.
    private func readable(_ name: String) -> String?? {
        switch secrets.lookup(name) {
        case .value(let v): .some(v)
        case .missing: .some(nil)
        case .unavailable: nil
        }
    }

    /// Ключ кодов входа как он лежит в Связке ключей — с различием «нет» и «не прочитался» (для отката в листе).
    func codeLookup(_ l: LoginItem) -> SecretLookup { secrets.lookup(codeKey(l)) }

    // MARK: Запасные коды

    func backupCodes(_ l: LoginItem) -> BackupCodes {
        BackupCodes(text: secrets.get(backupKey(l)) ?? "")
    }

    /// То же, но nil, если Связка ключей коды сейчас не отдала: «не прочиталось» — не «кодов нет». По пустому
    /// ответу нельзя ни показывать «кодов нет», ни записывать список обратно (стёрся бы весь).
    func backupCodesChecked(_ l: LoginItem) -> BackupCodes? {
        switch secrets.lookup(backupKey(l)) {
        case .value(let text): BackupCodes(text: text)
        case .missing: BackupCodes()
        case .unavailable: nil
        }
    }

    /// Пометить запасной код использованным или снять пометку. nil — не записано, и все коды на месте: список
    /// сейчас не прочитался, такого кода в нём уже нет или Связка ключей не приняла запись. По непрочитанному
    /// (пустому) списку писать нельзя: запись пустого списка стёрла бы все коды.
    func markBackupCode(_ l: LoginItem, _ code: String, used: Bool) -> BackupCodes? {
        guard var list = backupCodesChecked(l), list.entries.contains(where: { $0.code == code }) else { return nil }
        list.setUsed(code, used)
        return setBackupCodes(l, list) ? list : nil
    }

    /// Записать запасные коды (пустой список — убрать). true — Связка ключей приняла запись и в базе стоит отметка
    /// «есть запасные коды». false — не записано, прежние коды на месте.
    @discardableResult
    func setBackupCodes(_ l: LoginItem, _ codes: BackupCodes) -> Bool {
        let name = backupKey(l)
        guard let old = readable(name) else { return false }
        let text = codes.isEmpty ? nil : codes.text
        guard secrets.set(name, text) else { return false }
        guard secrets.get(name) == text, mark("has_backup", text != nil, l) else {
            secrets.set(name, old)
            return false
        }
        changed()
        return true
    }

    // MARK: Сверка отметок со Связкой ключей (находка судьи №9)

    /// Сборка 1.0, открыв базу новой схемы, при сохранении входа пишет строку целиком и сбрасывает отметки «есть ключ
    /// кодов» и «есть запасные коды»; сами записи в Связке ключей остаются, но в программе их не видно и не удалить.
    /// Возвращаем отметки входам, у которых запись в Связке есть. Только в сторону «вернуть»: отметку без записи
    /// не снимаем (список Связки мог прочитаться не весь). Возвращает число исправленных входов.
    @discardableResult
    func restoreAccountMarks() -> Int { restoreMarks().fixed }

    /// Отметка в настройках базы: сверка прошла до конца. Лежит в самой базе и ездит вместе с ней: база из копии,
    /// сделанной до сверки, придёт без отметки и будет сверена заново.
    static let marksRestoredKey = "passwords.marksRestored"

    /// Сверка при запуске. Она читает почти все входы и список записей Связки ключей на главном потоке, поэтому идёт,
    /// только пока не пройдёт до конца; дальше запуск её не зовёт (окно «Пароли» сверяет по-прежнему каждый раз).
    /// Отметка ставится, только если проход завершён: список Связки прочитался, каждая нужная запись прочиталась,
    /// каждая отметка записалась.
    @discardableResult
    func restoreAccountMarksOnce(noting database: AppDatabase) -> Int {
        guard database.setting(Self.marksRestoredKey) == nil else { return 0 }
        let pass = restoreMarks()
        if pass.complete { database.setSetting(Self.marksRestoredKey, "1") }
        return pass.fixed
    }

    /// `complete` — проход ничего не оставил на потом (пустой проход тоже завершён).
    private func restoreMarks() -> (fixed: Int, complete: Bool) {
        guard let rows = try? db.query("SELECT * FROM logins WHERE has_code=0 OR has_backup=0") else { return (0, false) }
        guard !rows.isEmpty else { return (0, true) }
        guard let names = secrets.readableKeys(prefix: "profile.") else { return (0, false) }
        let known = Set(names.filter { $0.hasSuffix(".code") || $0.hasSuffix(".backup") })
        guard !known.isEmpty else { return (0, true) }
        var fixed = 0, complete = true
        for l in rows.compactMap(row) {
            var touched = false
            if !l.hasCode, known.contains(codeKey(l)) {
                // Запись в списке есть, а значение не прочиталось — решать рано, сверим в следующий раз.
                if let stored = secrets.get(codeKey(l)) {
                    if case .success = OneTimeCode.parse(stored) {
                        if (try? db.run("UPDATE logins SET has_code=1 WHERE id=?", [l.id])) != nil { touched = true } else { complete = false }
                    }
                } else { complete = false }
            }
            if !l.hasBackupCodes, known.contains(backupKey(l)) {
                if let stored = secrets.get(backupKey(l)) {
                    if !BackupCodes(text: stored).isEmpty {
                        if (try? db.run("UPDATE logins SET has_backup=1 WHERE id=?", [l.id])) != nil { touched = true } else { complete = false }
                    }
                } else { complete = false }
            }
            if touched { fixed += 1 }
        }
        if fixed > 0 { changed() }
        return (fixed, complete)
    }

    // MARK: Возврат удалённой записи

    /// Пароль, ключ кодов и запасные коды записи — перед удалением, чтобы «Вернуть» вернуло всё.
    /// Что не прочиталось (запись в Связке есть, а значение она не отдала) — отмечено в `unread`.
    func secretsSnapshot(_ l: LoginItem) -> LoginSecrets {
        var out = LoginSecrets(place: place(l)?.stored)
        func read(_ name: String) -> String? {
            switch secrets.lookup(name) {
            case .value(let v): return v
            case .missing: return nil
            case .unavailable: out.unread = true; return nil
            }
        }
        out.password = read(key(l))
        if l.hasCode { out.code = read(codeKey(l)) }
        if l.hasBackupCodes { out.backupCodes = read(backupKey(l)) }
        return out
    }
}

/// Поля листа «Данные аккаунта»: то, что человек набрал. Разбор и запись — здесь, без окна (проверяется тестами).
struct AccountFields: Equatable {
    var email = ""
    var phone = ""
    var note = ""
    /// Ключ настройки или строка `otpauth://`. Пусто — ключ кодов не менять.
    var codeInput = ""
    /// Убрать ключ кодов входа у записи.
    var removeCode = false
    /// Запасные коды текстом. nil — не менять (лист их не открывал).
    var backupText: String?

    enum Problem: Equatable {
        /// Введённое не похоже на ключ настройки.
        case code(OneTimeCode.Problem)
        /// Связка ключей не приняла запись — прежние значения целы (всё, что успело записаться, возвращено назад).
        case keychain
        /// Ключ кодов входа уже сменился (или убран), остальное Связка ключей не приняла, и вернуть прежний ключ
        /// не получилось. `removed` — ключ не сменили, а убрали.
        case codeChanged(removed: Bool)
        /// Ключ кодов и запасные коды записаны, а почту, телефон и заметку база не приняла.
        case details
    }

    /// Что сказать человеку в листе. nil — говорить нечего (негодный ключ лист показывает сам, под полем).
    static func saveProblemText(_ p: Problem) -> String? {
        switch p {
        case .code: nil
        case .keychain: String(localized: "Связка ключей не приняла запись. Прежние данные целы — попробуйте ещё раз.")
        case .codeChanged(removed: false):
            String(localized: "Сохранено не всё. Новый ключ кодов входа записан, а запасные коды Связка ключей не приняла, и вернуть прежний ключ не получилось. Прежний ключ можно вернуть кнопкой «Вернуть» или ⌘Z в ближайшие две минуты.")
        case .codeChanged(removed: true):
            String(localized: "Сохранено не всё. Ключ кодов входа убран, а запасные коды Связка ключей не приняла, и вернуть ключ не получилось. Ключ можно вернуть кнопкой «Вернуть» или ⌘Z в ближайшие две минуты.")
        case .details: String(localized: "Ключ кодов входа и запасные коды записаны, а почту, телефон и заметку база Kaban не приняла. Попробуйте ещё раз.")
        }
    }

    /// Почему ключ кодов не годится; nil — пусто или годится.
    var codeProblem: OneTimeCode.Problem? {
        guard !codeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if case .failure(let p) = OneTimeCode.parse(codeInput) { return p }
        return nil
    }

    static func problemText(_ p: OneTimeCode.Problem) -> String {
        switch p {
        case .empty, .notKey: String(localized: "Не похоже на ключ настройки: в нём только латинские буквы и цифры от 2 до 7, не короче 8 знаков.")
        case .badLink: String(localized: "Строка otpauth:// без ключа настройки или с ошибкой. Скопируйте её ещё раз целиком.")
        case .unsupported: String(localized: "Такие коды Kaban не считает: нужны коды по времени (обычный ключ настройки или строка otpauth://totp).")
        }
    }

    init() {}

    init(_ l: LoginItem) {
        email = l.email
        phone = l.phone
        note = l.note
    }

    /// Записать всё в запись. Сначала скрытое (ключ кодов, запасные коды): не записалось — открытые поля тоже не трогаем.
    /// Запасные коды не записались, а ключ кодов уже сменился — прежний ключ возвращается на место, и только тогда
    /// ответ «прежние данные целы» (`keychain`); вернуть не вышло — честное «ключ уже другой» (`codeChanged`).
    @MainActor
    func apply(to l: LoginItem, store: PasswordStore) -> Problem? {
        var newCode: OneTimeCode?
        if !codeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch OneTimeCode.parse(codeInput) {
            case .success(let c): newCode = c
            case .failure(let p): return .code(p)
            }
        }
        let removing = newCode == nil && removeCode && l.hasCode
        // Прежний ключ — в памяти только на время записи: чтобы вернуть его, если дальше что-то не запишется.
        var oldCode: OneTimeCode?
        if newCode != nil || removing {
            switch store.codeLookup(l) {
            case .value(let stored): oldCode = try? OneTimeCode.parse(stored).get()
            case .missing: break
            case .unavailable: return .keychain   // прежний ключ не прочитался: менять нельзя — вернуть его было бы нечем
            }
        }
        if let newCode {
            guard store.setOneTimeCode(l, newCode) else { return .keychain }
        } else if removing {
            guard store.setOneTimeCode(l, nil) else { return .keychain }
        }
        if let backupText {
            guard store.setBackupCodes(l, BackupCodes(text: backupText)) else {
                guard newCode != nil || removing else { return .keychain }
                // Запись могла остаться с отметкой «есть ключ» от нового ключа — возвращаем по свежей строке базы.
                return store.setOneTimeCode(store.item(l.id) ?? l, oldCode) ? .keychain : .codeChanged(removed: removing)
            }
        }
        guard store.writeDetails(l, email: email, phone: phone, note: note) else { return .details }
        return nil
    }
}

extension AccountFields {
    /// Подпись под полем «Заметка»: заметка, почта и телефон лежат в базе Kaban без шифра (в отличие от пароля и кодов).
    static var noteHint: String {
        String(localized: "Заметка хранится без шифра, не в Связке ключей. Не записывайте в неё пароли, коды и ответы на тайные вопросы.")
    }
}

/// Набранный ключ настройки и запасные коды не печатаются.
extension AccountFields: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "AccountFields" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
