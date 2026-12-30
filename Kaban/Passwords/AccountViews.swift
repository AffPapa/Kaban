// Данные аккаунта в «Паролях»: код входа, почта, телефон, запасные коды и лист правки.
import AppKit
import SwiftUI

/// Запись, чьи данные аккаунта сейчас правят в листе.
struct AccountEditing: Identifiable {
    let item: LoginItem
    var fields: AccountFields
    var id: UUID { item.id }
}

// MARK: - Действия раздела «Пароли» с данными аккаунта

extension PasswordsModel {
    /// Раздел всё ещё показывает эту запись (пока шло подтверждение, человек мог уйти, сменить профиль или поиск).
    func stillShowing(_ l: LoginItem) -> Bool {
        ControlCenter.isVisible && ControlCenter.model.pane == .passwords && (profileID == l.profileID || !hasProfile) && filtered.contains { $0.id == l.id }
    }

    /// Перечитать список, не пряча уже показанные пароли и коды (после правки полей и отметки запасного кода).
    func refreshKeepingShown() {
        let shown = revealed, shownCodes = codes, shownBackups = backups
        reload()
        let alive = Set(items.map(\.id))
        codes = shownCodes.filter { alive.contains($0.key) }
        backups = shownBackups.filter { alive.contains($0.key) }
        revealedKeepingCodes(shown.filter { alive.contains($0.key) })
    }

    /// Показать или скрыть текущий код входа записи (после Touch ID). Дальше ячейка сама считает код каждую секунду.
    func toggleCode(_ l: LoginItem) {
        if codes[l.id] != nil { codes[l.id] = nil; return }
        Task { @MainActor in
            guard await PasswordStore.authenticate(String(localized: "показать код входа для \(Self.subject(l))")) else { return }
            guard stillShowing(l) else { return }
            codes[l.id] = BrowserApp.shared.passwords.oneTimeCode(l)
        }
    }

    /// Скопировать действующий код входа одним щелчком — как «скрытое», только на этом Mac. true — скопировано.
    @discardableResult
    func copyCode(_ l: LoginItem) async -> Bool {
        guard await PasswordStore.authenticate(String(localized: "скопировать код входа для \(Self.subject(l))")),
              !KabanLock.shared.isLocked,   // пока висел Touch ID, Kaban могли запереть
              let code = BrowserApp.shared.passwords.oneTimeCode(l) else { return false }
        AccountClipboard.copyHidden(code.code())
        Toast.show("Код входа скопирован", in: Toast.controlCenterWindow)
        return true
    }

    /// Скопировать сам ключ кодов входа (чтобы завести его в другом приложении) — как «скрытое».
    @discardableResult
    func copyCodeKey(_ l: LoginItem) async -> Bool {
        guard await PasswordStore.authenticate(String(localized: "скопировать ключ кодов входа для \(Self.subject(l))")),
              !KabanLock.shared.isLocked,
              let code = BrowserApp.shared.passwords.oneTimeCode(l) else { return false }
        AccountClipboard.copyHidden(code.portable(issuer: l.host, account: l.username))
        if code.isStandard { Toast.show("Ключ кодов входа скопирован", in: Toast.controlCenterWindow) }
        else { Toast.show("Ключ кодов входа скопирован ссылкой: в ней длина кода и шаг", in: Toast.controlCenterWindow) }
        return true
    }

    /// Почта и телефон — обычной строкой.
    func copyPlain(_ text: String, done: String.LocalizationValue) {
        guard !text.isEmpty else { return }
        AccountClipboard.copyPlain(text)
        Toast.show(done, in: Toast.controlCenterWindow)
    }

    /// Показать или скрыть запасные коды записи (после Touch ID).
    func toggleBackupCodes(_ l: LoginItem) {
        if backups[l.id] != nil { backups[l.id] = nil; return }
        Task { @MainActor in
            guard await PasswordStore.authenticate(String(localized: "показать запасные коды для \(Self.subject(l))")) else { return }
            guard stillShowing(l) else { return }
            // Связка ключей коды не отдала — так и сказать, а не показывать «осталось 0 из 0».
            guard let list = BrowserApp.shared.passwords.backupCodesChecked(l) else { return Self.backupUnreadable() }
            backups[l.id] = list
        }
    }

    static func backupUnreadable() {
        Toast.show(verbatim: String(localized: "Связка ключей не отдала запасные коды. Попробуйте ещё раз."), in: Toast.controlCenterWindow, isError: true)
    }

    /// Запасной код: скопировать как «скрытое» и пометить использованным. Плашка даёт снять пометку.
    /// Пометка не записалась (Связка ключей отказала) — плашка так и говорит: код скопирован, но не помечен.
    func useBackupCode(_ l: LoginItem, _ code: String) {
        AccountClipboard.copyHidden(code)
        guard setBackupCode(l, code, used: true) else {
            Toast.show("Запасной код скопирован, но не помечен использованным: Связка ключей не приняла запись", in: Toast.controlCenterWindow, isError: true)
            return
        }
        Toast.show("Запасной код скопирован и помечен использованным", in: Toast.controlCenterWindow,
                   action: Toast.Action(String(localized: "Не использован")) { [weak self] in
            guard let self, !self.setBackupCode(l, code, used: false) else { return }
            Toast.show("Пометку снять не удалось: Связка ключей не приняла запись", in: Toast.controlCenterWindow, isError: true)
        })
    }

    /// true — пометка записана.
    @discardableResult
    func setBackupCode(_ l: LoginItem, _ code: String, used: Bool) -> Bool {
        guard let list = BrowserApp.shared.passwords.markBackupCode(l, code, used: used) else { return false }
        if backups[l.id] != nil { backups[l.id] = list }
        return true
    }

    /// Открыть лист «Данные аккаунта» (после Touch ID: в листе видны запасные коды и можно убрать ключ кодов).
    func edit(_ l: LoginItem) {
        Task { @MainActor in
            guard await PasswordStore.authenticate(String(localized: "изменить данные аккаунта для \(Self.subject(l))")) else { return }
            guard !KabanLock.shared.isLocked, stillShowing(l), let fresh = BrowserApp.shared.passwords.item(l.id) else { return }
            // Запасные коды не прочитались — лист не открываем: в нём они выглядели бы пустыми.
            guard !fresh.hasBackupCodes || BrowserApp.shared.passwords.backupCodesChecked(fresh) != nil else { return Self.backupUnreadable() }
            editing = AccountEditing(item: fresh, fields: Self.fields(for: fresh))
        }
    }

    /// Поля листа для записи: открытые — из базы, запасные коды — из Связки ключей. Ключ кодов в лист не выводится.
    /// Запасные коды не прочитались — поле остаётся «не менять» (nil): правка почты не должна стереть коды.
    static func fields(for l: LoginItem) -> AccountFields {
        var f = AccountFields(l)
        f.backupText = l.hasBackupCodes ? BrowserApp.shared.passwords.backupCodesChecked(l)?.text : ""
        return f
    }

    /// Сохранить лист. Ключ кодов или запасные коды изменились — плашка «Вернуть» и ⌘Z возвращают прежние:
    /// потерять ключ кодов значит потерять вход в аккаунт. nil — сохранено. Сохранилось не всё (`codeChanged`,
    /// `details`) — «Вернуть» предлагается тоже: прежний ключ кодов не должен пропасть без пути назад.
    @discardableResult
    func saveAccount(_ l: LoginItem, _ fields: AccountFields) -> AccountFields.Problem? {
        let store = BrowserApp.shared.passwords
        let before = store.secretsSnapshot(l)
        // Прежний ключ кодов или запасные коды не прочитались — не меняем ничего: «Вернуть» вернуло бы пустоту.
        guard !before.unread else { return .keychain }
        let problem = fields.apply(to: l, store: store)
        let after = store.item(l.id).map(store.secretsSnapshot)
        guard problem == nil || before.code != after?.code || before.backupCodes != after?.backupCodes else { return problem }
        refreshKeepingShown()
        codes[l.id] = nil       // показанный код мог быть от прежнего ключа
        backups[l.id] = nil
        if before.code != after?.code || before.backupCodes != after?.backupCodes {
            let text = problem == nil ? String(localized: "Данные аккаунта для \(Self.subject(l)) изменены")
                : String(localized: "Данные аккаунта для \(Self.subject(l)) изменены не полностью")
            offerAccountUndo(text, l, before)
        }
        return problem
    }

    /// «Вернуть» прежние данные аккаунта. Связка ключей не приняла прежний ключ кодов или запасные коды — плашка
    /// так и говорит и предлагает «Вернуть» ещё раз: снимок прежних данных не выбрасывается после первой неудачи.
    private func offerAccountUndo(_ text: String, _ l: LoginItem, _ before: LoginSecrets) {
        UndoCenter.offerReporting(text, actionName: String(localized: "изменение данных аккаунта"),
                                  holdsSecret: true, profiles: [l.profileID]) { [weak self] in
            let ok = BrowserApp.shared.passwords.restoreAccount(l, secrets: before)
            self?.refreshKeepingShown()
            self?.codes[l.id] = nil
            self?.backups[l.id] = nil
            guard !ok else { return .restored }
            guard let self else { return .failed(Self.accountUndoRefused) }
            self.offerAccountUndo(Self.accountUndoRefused, l, before)
            return .handled
        }
    }

    static var accountUndoRefused: String {
        String(localized: "Не возвращено: Связка ключей не приняла прежние данные аккаунта. Попробуйте ещё раз")
    }
}

extension PasswordStore {
    /// Вернуть прежние данные аккаунта существующей записи: почту, телефон, заметку, ключ кодов и запасные коды.
    /// true — вернулось всё; false — записи уже нет либо Связка ключей или база что-то не приняли.
    @discardableResult
    func restoreAccount(_ l: LoginItem, secrets saved: LoginSecrets) -> Bool {
        guard let now = item(l.id), !saved.unread else { return false }
        var ok = true
        if let stored = saved.code, case .success(let code) = OneTimeCode.parse(stored) { ok = setOneTimeCode(now, code) } else { ok = setOneTimeCode(now, nil) }
        ok = setBackupCodes(now, BackupCodes(text: saved.backupCodes ?? "")) && ok
        return writeDetails(now, email: l.email, phone: l.phone, note: l.note) && ok
    }
}

/// Действующий код и отсчёт: пересчитывается раз в секунду, последние пять секунд — красным.
struct LiveCode: View {
    let code: OneTimeCode
    let font: Font

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = code.secondsLeft(at: context.date)
            HStack(spacing: 6) {
                // Выделить и скопировать код мышью нельзя: так он лёг бы в буфер без пометки «скрытое». Для копирования — кнопка.
                Text(verbatim: OneTimeCode.spaced(code.code(at: context.date))).font(font)
                Text(verbatim: String(localized: "\(left) с")).font(.caption).monospacedDigit()
                    .foregroundStyle(left <= 5 ? Color.red : Color.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Полоса «данные аккаунта» под таблицей

/// Данные выбранной записи: почта, телефон, код входа, запасные коды, заметка. Всё копируется одним щелчком.
struct AccountDetailBar: View {
    @ObservedObject var model: PasswordsModel
    let item: LoginItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: item.username.isEmpty ? item.host : "\(item.host) · \(item.username)").font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Button("Данные аккаунта…") { model.edit(item) }
                    .help("Почта, телефон, ключ кодов входа, запасные коды и заметка этой записи")
            }
            HStack(alignment: .top, spacing: 22) {
                plain(String(localized: "Почта"), item.email, copied: "Почта скопирована")
                plain(String(localized: "Телефон"), item.phone, copied: "Телефон скопирован")
                codeBlock
                backupBlock
                Spacer(minLength: 0)
            }
            if !item.note.isEmpty {
                HStack(alignment: .top, spacing: 4) {
                    Text(verbatim: item.note).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                    Button { model.copyPlain(item.note, done: "Заметка скопирована") } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.hitBorderless).help("Скопировать").accessibilityLabel("Скопировать")
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func caption(_ title: String) -> some View {
        Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
    }

    private func plain(_ title: String, _ value: String, copied: String.LocalizationValue) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            caption(title)
            HStack(spacing: 4) {
                Text(verbatim: value.isEmpty ? "—" : value).lineLimit(1).textSelection(.enabled)
                if !value.isEmpty {
                    Button { model.copyPlain(value, done: copied) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.hitBorderless).help("Скопировать").accessibilityLabel("Скопировать")
                }
            }
        }
    }

    private var codeBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            caption(String(localized: "Код входа"))
            HStack(spacing: 4) {
                if !item.hasCode {
                    Text(verbatim: "—")
                } else {
                    if let code = model.codes[item.id] {
                        LiveCode(code: code, font: .system(.title3, design: .monospaced))
                    } else {
                        Text(verbatim: "••• •••").font(.system(.title3, design: .monospaced))
                    }
                    Button { model.toggleCode(item) } label: { Image(systemName: model.codes[item.id] == nil ? "eye" : "eye.slash") }
                        .buttonStyle(.hitBorderless(trailing: 2)).help(model.codes[item.id] == nil ? String(localized: "Показать код входа") : String(localized: "Скрыть код входа"))
                        .accessibilityLabel(model.codes[item.id] == nil ? String(localized: "Показать код входа") : String(localized: "Скрыть код входа"))
                    Button { Task { @MainActor in await model.copyCode(item) } } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.hitBorderless(leading: 2)).help("Скопировать код входа").accessibilityLabel("Скопировать код входа")
                }
            }
        }
    }

    private var backupBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            caption(String(localized: "Запасные коды"))
            if !item.hasBackupCodes {
                Text(verbatim: "—")
            } else if let list = model.backups[item.id] {
                HStack(spacing: 4) {
                    Menu {
                        ForEach(list.entries.filter { !$0.used }, id: \.code) { e in
                            Button { model.useBackupCode(item, e.code) } label: { Text(verbatim: e.code) }
                        }
                        let used = list.entries.filter(\.used)
                        if !used.isEmpty {
                            Divider()
                            Menu("Использованные") {
                                ForEach(used, id: \.code) { e in
                                    Button { model.setBackupCode(item, e.code, used: false) } label: { Text(verbatim: BackupCodes.usedMark + " " + e.code) }
                                }
                            }
                        }
                    } label: {
                        Text(verbatim: String(localized: "Осталось: \(list.left) из \(list.entries.count)"))
                    }
                    .fixedSize()
                    .help("Щелчок по коду копирует его и помечает использованным")
                    Button { model.toggleBackupCodes(item) } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(.hitBorderless(leading: 2)).help("Скрыть запасные коды").accessibilityLabel("Скрыть запасные коды")
                }
            } else {
                Button("Показать") { model.toggleBackupCodes(item) }.buttonStyle(.hitLink)
            }
        }
    }
}

// MARK: - Поля «данные аккаунта» в листах

/// Почта, телефон, ключ кодов входа, запасные коды и заметка — общая часть листов «Добавить пароль» и «Данные аккаунта».
struct AccountFieldsView: View {
    @Binding var fields: AccountFields
    /// У записи уже есть ключ кодов входа (его самого лист не показывает).
    let hasCode: Bool

    var body: some View {
        TextField("Почта", text: $fields.email)
        TextField("Телефон", text: $fields.phone)
        TextField("Ключ кодов входа", text: $fields.codeInput,
                  prompt: Text(verbatim: hasCode ? String(localized: "Уже задан. Вставьте новый, чтобы заменить") : String(localized: "Ключ настройки или строка otpauth://")))
            .font(.system(.body, design: .monospaced))
            .disabled(fields.removeCode)
        if let problem = fields.codeProblem {
            Text(verbatim: AccountFields.problemText(problem)).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Ключ настройки сайт показывает рядом с QR-кодом, когда включаете двухэтапный вход. Kaban будет считать коды сам.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if hasCode {
            Toggle("Убрать ключ кодов входа", isOn: $fields.removeCode)
        }
        LabeledContent("Запасные коды") {
            TextEditor(text: Binding(get: { fields.backupText ?? "" }, set: { fields.backupText = $0 }))
                .font(.system(.body, design: .monospaced)).frame(height: 72)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
        }
        Text("По одному коду на строку. Использованный код помечается «✓».")
            .font(.caption).foregroundStyle(.secondary)
        LabeledContent("Заметка") {
            TextEditor(text: $fields.note).frame(height: 54)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
        }
        Text(AccountFields.noteHint).font(.caption).foregroundStyle(.secondary)
    }
}

/// Лист «Данные аккаунта» выбранной записи.
struct AccountEditSheet: View {
    let item: LoginItem
    @State var fields: AccountFields
    /// Сохранить; вернуть причину отказа (nil — сохранено, лист можно закрыть).
    let save: (AccountFields) -> AccountFields.Problem?
    let cancel: () -> Void
    /// Что не сохранилось — словами (`AccountFields.saveProblemText`).
    @State private var failure: String?

    var body: some View {
        Form {
            Text(verbatim: item.username.isEmpty ? item.host : "\(item.host) · \(item.username)").font(.headline)
            AccountFieldsView(fields: $fields, hasCode: item.hasCode)
            if let failure {
                Text(verbatim: failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Отмена") { cancel() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    if let problem = save(fields) { failure = AccountFields.saveProblemText(problem) } else { cancel() }
                }
                .keyboardShortcut(.defaultAction).disabled(fields.codeProblem != nil)
            }
        }
        .padding().frame(width: 500)
    }
}
