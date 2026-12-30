import AppKit
import SwiftUI

/// Листы пароля файла профиля поверх пульта: «задать пароль» при переносе и «ввести пароль» при добавлении из файла.
/// Пароль никуда не записывается: из листа наружу выходит только готовый ключ (перенос) или ответ «подошёл» (добавление).
@MainActor
enum ProfilePasswordSheets {
    /// Перенос: спросить новый пароль (дважды) и вернуть ключ для всей пачки файлов. nil — человек отказался.
    static func newKey(profiles: Int) async -> ProfileCipher.Key? {
        await present { finish in NewProfilePasswordView(model: NewProfilePasswordModel(profiles: profiles), done: finish) } ?? nil
    }

    /// Добавление из файла: спрашивать пароль, пока `verify` отвечает «не подошёл». false — человек отказался.
    /// `lastTry` — пароль от соседних файлов к этому не подошёл: вопрос один, лист говорит об этом сразу.
    static func unlock(file: String, lastTry: Bool = false,
                       verify: @escaping @MainActor (String) async -> ProfileFileImport.PasswordVerdict) async -> Bool {
        await present { finish in
            UnlockProfileFileView(model: UnlockProfileFileModel(file: file, lastTry: lastTry, verify: verify), done: finish)
        } ?? false
    }

    /// Показать лист на пульте и дождаться ответа. На пульте уже есть лист или пульта нет — отдельным окном
    /// (как `ProfileTemplateSheets`); закрытие такого окна крестиком — отказ. Ответ отдаётся ровно один раз.
    private static func present<T: Sendable, V: View>(@ViewBuilder _ content: @escaping (_ finish: @escaping (T?) -> Void) -> V) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            var answer: T?
            Sheets.show(String(localized: "Пароль файла профиля"), over: ControlCenter.window, alone: true,
                        onClose: { continuation.resume(returning: answer) }) { close in
                content { answer = $0; close() }
            }
        }
    }
}

/// Новый пароль — один ввод на файл профиля и на копию базы: два поля, проверка длины и совпадения, «Придумать пароль».
/// `digitsAllowed` — принимать ли пароль из одних цифр: файлу профиля можно (с предупреждением), копии базы нельзя
/// (`BackupPasswordRules`: в копии все пароли сразу). Без указания — строже.
@MainActor
class NewPasswordModel: ObservableObject {
    @Published var first = ""
    @Published var second = ""
    /// Пароль, придуманный кнопкой «Придумать пароль». Показывается открыто, пока стоит в обоих полях:
    /// человек должен успеть его записать — после сохранения узнать его негде.
    @Published private(set) var generated: String?
    /// Придуманный пароль только что скопирован кнопкой (строка «Скопировано» рядом с кнопкой).
    @Published private(set) var copied = false
    private let digitsAllowed: Bool

    init(digitsAllowed: Bool = false) { self.digitsAllowed = digitsAllowed }

    private var acceptable: Bool { digitsAllowed ? ProfileCipher.acceptable(first) : BackupPasswordRules.acceptable(first) }

    /// Что не так с введённым (пока человек только начал — молчим).
    var problem: String? {
        if first.isEmpty { return nil }
        if !ProfileCipher.acceptable(first) { return String(localized: "Пароль короче \(ProfileCipher.minPasswordLength) знаков.") }
        if !acceptable { return String(localized: "Пароль из одних цифр легко подобрать. Добавьте буквы.") }
        if !second.isEmpty, first != second { return String(localized: "Пароли не совпадают.") }
        return nil
    }

    /// Спокойное предупреждение: пароль принимается, но подбирается перебором. Сохранить не мешает.
    var warning: String? {
        guard acceptable, ProfileCipher.isWeak(first) else { return nil }
        return String(localized: "Такой пароль можно подобрать. Лучше \(ProfileCipher.strongPasswordLength) знаков и больше.")
    }

    /// Придуманный пароль для показа: только пока он стоит в обоих полях (человек его не правил).
    var shownGenerated: String? {
        guard let generated, first == generated, second == generated else { return nil }
        return generated
    }

    var isValid: Bool { acceptable && first == second }

    /// «Придумать пароль»: тот же генератор, что в «Паролях». Пароль встаёт в оба поля и показывается открыто.
    func generate() {
        let password = PasswordStore.generate()
        generated = password
        first = password
        second = password
        copied = false
    }

    /// «Скопировать пароль»: как пароли сайтов — с пометкой «скрытое» и только на этом Mac (`putConcealed`):
    /// менеджеры буфера обмена его не запоминают, на iPhone и другие Mac он не уезжает.
    /// Выделить и скопировать пароль с экрана обычным ⌘C нельзя — другого пути в буфер у него нет.
    @discardableResult
    func copyGenerated(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let password = shownGenerated else { return false }
        pasteboard.putConcealed(password)
        copied = true
        return true
    }

    /// Забрать пароль и очистить поля: дальше он живёт только там, куда его передали.
    func take() -> String? {
        guard isValid else { return nil }
        let password = first
        clear()
        return password
    }

    func clear() { first = ""; second = ""; generated = nil; copied = false }
}

/// Новый пароль для файла профиля: одни цифры принимаются с предупреждением, ключ получается не на главном потоке.
@MainActor
final class NewProfilePasswordModel: NewPasswordModel {
    let profiles: Int
    @Published private(set) var busy = false
    @Published private(set) var failed = false

    init(profiles: Int) {
        self.profiles = profiles
        super.init(digitsAllowed: true)
    }

    var title: String {
        profiles == 1 ? String(localized: "Пароль для файла профиля") : String(localized: "Пароль для файлов профилей: \(profiles)")
    }

    var explanation: String {
        profiles == 1
            ? String(localized: "В файле куки входа — с ними можно войти в аккаунты. Файл будет зашифрован: открыть его можно только с этим паролем.")
            : String(localized: "В файлах куки входа — с ними можно войти в аккаунты. Файлы будут зашифрованы одним паролем: открыть их можно только с ним.")
    }

    override var problem: String? { failed ? String(localized: "Не удалось зашифровать. Попробуйте ещё раз.") : super.problem }

    override func generate() {
        guard !busy else { return }
        failed = false
        super.generate()
    }

    var canSubmit: Bool { !busy && isValid }

    /// Получить ключ из пароля. Поля очищаются сразу: дальше живёт только ключ.
    func submit() async -> ProfileCipher.Key? {
        guard !busy, let password = take() else { return nil }
        busy = true; failed = false
        let key = await Task.detached(priority: .userInitiated) { try? ProfileCipher.makeKey(password: password) }.value
        busy = false
        failed = key == nil
        return key
    }
}

/// Поля нового пароля с «Придумать пароль» — общая часть листов файла профиля и копии базы.
struct NewPasswordFields: View {
    @ObservedObject var model: NewPasswordModel
    var busy = false

    var body: some View {
        Form {
            SecureField("Пароль", text: $model.first)
            SecureField("Пароль ещё раз", text: $model.second)
        }
        .formStyle(.columns)
        .disabled(busy)
        // Отдельной строкой под полями: в нижнем ряду три кнопки не помещаются в ширину листа.
        Button("Придумать пароль") { model.generate() }.controlSize(.small).disabled(busy)
        if let shown = model.shownGenerated {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(verbatim: shown).font(.system(.body, design: .monospaced))
                    Button("Скопировать пароль") { model.copyGenerated() }.controlSize(.small)
                    if model.copied { Text("Скопировано").font(.caption).foregroundStyle(.secondary) }
                }
                Text("Запишите пароль сейчас: после сохранения Kaban его не покажет, а восстановить пароль нельзя.").note()
            }
        }
    }
}

struct NewProfilePasswordView: View {
    @StateObject var model: NewProfilePasswordModel
    let done: (ProfileCipher.Key?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.title).font(.title3.bold())
            Text(model.explanation).fixedSize(horizontal: false, vertical: true)
            NewPasswordFields(model: model, busy: model.busy)
            VStack(alignment: .leading, spacing: 4) {
                if let problem = model.problem { Text(problem).foregroundStyle(.orange) }
                else if let warning = model.warning { Text(warning) }
                Text("Пароль восстановить нельзя. Забудете его — файл не откроется.")
                Text("Kaban пароль не хранит. Передайте его отдельно от файла.")
            }
            .font(.caption).foregroundStyle(.secondary)
            SheetButtons("Зашифровать и сохранить", ready: model.canSubmit, cancel: { model.clear(); done(nil) }) {
                Task { if let key = await model.submit() { done(key) } }
            } leading: { if model.busy { ProgressView().controlSize(.small) } }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Пароль от зашифрованного файла профиля: спрашиваем, пока не подойдёт или человек не откажется.
/// `lastTry` — пароль от соседних файлов пачки к этому файлу не подошёл: попытка одна, потом файл пропускается.
@MainActor
final class UnlockProfileFileModel: ObservableObject {
    let file: String
    let lastTry: Bool
    private let verify: @MainActor (String) async -> ProfileFileImport.PasswordVerdict
    @Published var password = ""
    @Published private(set) var busy = false
    @Published private(set) var wrong = false

    init(file: String, lastTry: Bool = false, verify: @escaping @MainActor (String) async -> ProfileFileImport.PasswordVerdict) {
        self.file = file
        self.lastTry = lastTry
        self.verify = verify
    }

    var explanation: String {
        lastTry ? String(localized: "Пароль от остальных файлов к этому файлу не подошёл. Попробуйте ещё раз — если пароль не подойдёт, файл будет пропущен: возможно, он повреждён.")
                : String(localized: "Введите пароль, который задали при сохранении файла.")
    }

    var canSubmit: Bool { !busy && !password.isEmpty }

    /// Попробовать пароль. Поле очищается сразу; не подошёл — остаётся строка «Пароль не подошёл или файл повреждён»,
    /// без подробностей. Ответ `true` — лист пора закрыть: пароль подошёл или спрашивать дальше незачем.
    func submit() async -> Bool {
        guard canSubmit else { return false }
        let tried = password
        password = ""
        busy = true
        let verdict = await verify(tried)
        busy = false
        wrong = verdict != .fits
        return verdict != .wrong
    }

    func clear() { password = "" }
}

struct UnlockProfileFileView: View {
    @StateObject var model: UnlockProfileFileModel
    let done: (Bool?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Файл «\(model.file)» защищён паролем")).font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)
            Text(model.explanation).fixedSize(horizontal: false, vertical: true)
            Form {
                SecureField("Пароль", text: $model.password)
            }
            .formStyle(.columns)
            .disabled(model.busy)
            if model.wrong {
                Text("Пароль не подошёл или файл повреждён. Проверьте раскладку клавиатуры и Caps Lock.")
                    .font(.caption).foregroundStyle(.orange)
            }
            SheetButtons("Добавить", ready: model.canSubmit, cancel: { model.clear(); done(false) }) {
                Task { if await model.submit() { done(true) } }
            } leading: { if model.busy { ProgressView().controlSize(.small) } }
        }
        .padding(20)
        .frame(width: 440)
    }
}
