import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// Копия базы в интерфейсе: строки настроек, листы «Сделать копию», «Вернуть из копии» и «Пароль копий по расписанию»,
// команды ⌘K. Вся работа — в `Kaban/Storage/Backup*.swift`; здесь только вопросы человеку и слова.

/// Что входит в копию и что нет — одни и те же слова в настройках, в листах и в итоге.
enum BackupWords {
    static var contents: String {
        String(localized: "В копии: профили, прокси, группы, теги, шаблоны, записи «Паролей», закладки, история и настройки. С паролем — ещё пароли сайтов и прокси и ключи кодов входа.")
    }
    static var noCookies: String {
        String(localized: "Куки и данные сайтов в копию не входят — их переносит файл профиля.")
    }
    /// Заметки — файлы, а не база: в копию не входят, у них свой экспорт.
    static var noNotes: String {
        String(localized: "Заметки в копию тоже не входят: сохраните их экспортом в колонке «Заметки».")
    }
    /// Документы — тоже файлы: у них своя выгрузка.
    static var noDocuments: String {
        String(localized: "Документы в копию тоже не входят: сохраните их кнопкой «Выгрузить все…» в разделе «Документы».")
    }
    /// Почта — скачиваемый кэш и свои файлы: в копию не входит (решение 4 цели «Почта»).
    static var noMail: String {
        String(localized: "Почта в копию тоже не входит: ящики и письма остаются на этом Mac, пароли ящиков — в Связке ключей.")
    }
    /// Предупреждение в листах: системное окно подтверждения не должно быть неожиданным.
    static var asksOwner: String {
        String(localized: "Kaban попросит подтвердить это Touch ID или паролем этого Mac.")
    }
    /// Под кнопкой, когда подтверждения не было: лист остаётся, можно попробовать ещё раз.
    static var notConfirmed: String {
        String(localized: "Не подтверждено Touch ID или паролем этого Mac — Kaban ничего не сделал.")
    }
    static func counts(_ c: BackupFile.Counts) -> String {
        String(localized: "профилей — \(c.profiles), прокси — \(c.proxies), записей «Паролей» — \(c.logins), групп — \(c.groups), шаблонов — \(c.templates)")
    }
}

// MARK: - Настройки

/// Настройки, «Копия базы»: копия одной кнопкой и папка копий.
struct BackupNowSettingsRow: View {
    @ObservedObject private var center = BackupCenter.shared

    var body: some View {
        SettingRow("Копия базы", "Профили, прокси, записи «Паролей» и настройки — одним файлом с паролем. Куки в копию не входят: их переносит файл профиля.") {
            Button("Сделать копию сейчас…") { BackupFlow.makeCopy() }
        }
        if let text = center.statusText {
            SettingRow("Готовые копии", note: text) {
                Button("Показать копии в Finder") { center.showFolder() }
            }
        }
    }
}

/// Настройки, «Копия базы»: расписание, сколько копий хранить и пароль копий по расписанию.
struct BackupScheduleSettingsRows: View {
    @ObservedObject private var center = BackupCenter.shared
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        Picker(selection: live.binding({ center.schedule }, { v in
            center.schedule = v
            Task { await center.runScheduledIfDue() }   // включили — первая копия сразу, а не через час
        })) {
            ForEach(BackupSchedule.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: {
            Text("Копия сама по расписанию")
            Text("Копии лежат на этом Mac, в данных Kaban.").settingNote()
        }
        if center.schedule != .off {
            Picker("Хранить копий", selection: live.binding({ center.keep }, { center.keep = $0 })) {
                ForEach(BackupCenter.keepChoices, id: \.self) { Text(verbatim: "\($0)").tag($0) }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    if center.hasPassword { Button("Убрать пароль…") { BackupFlow.confirmRemovePassword() } }
                    Button(center.hasPassword ? String(localized: "Сменить пароль…") : String(localized: "Задать пароль…")) { BackupFlow.setSchedulePassword() }
                }
            } label: {
                Text("Пароль копий по расписанию")
                Text(center.hasPassword ? String(localized: "Задан: пароли сайтов и прокси входят в копии. Хранится в Связке ключей этого Mac.")
                                        : String(localized: "Не задан: пароли сайтов и прокси в копии по расписанию не входят.")).settingNote()
            }
        }
    }
}

// MARK: - Сценарии

@MainActor
enum BackupFlow {
    static var fileType: UTType? { UTType(filenameExtension: BackupFile.fileExtension) }

    /// Команды ⌘K: «Сделать копию базы» и «Вернуть из копии».
    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("backupNow", String(localized: "Сделать копию базы…"), "externaldrive.badge.plus",
                          ["копия", "копия базы", "резерв", "бэкап", "сохранить базу", "backup", "back up", "copy of database"]) { _ in makeCopy() },
         QuickOpenCommand("backupRestore", String(localized: "Вернуть из копии…"), "externaldrive.badge.timemachine",
                          ["вернуть из копии", "восстановить", "копия", "restore", "backup", "recover"]) { _ in restore() }]
    }

    /// «Сделать копию сейчас»: куда сохранить → пароль → итог.
    static func makeCopy() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = BackupFolder.manualName(at: Date())
        if let fileType { panel.allowedContentTypes = [fileType] }
        panel.message = BackupWords.noCookies
        panel.prompt = String(localized: "Сохранить")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        BackupSheets.show(String(localized: "Копия базы Kaban")) { close in
            BackupCopyView(model: BackupCopyModel(center: .shared, target: url), close: close)
        }
    }

    /// «Вернуть из копии»: выбрать файл → пароль → что внутри → подтверждение → перезапуск.
    static func restore() {
        let center = BackupCenter.shared
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let fileType { panel.allowedContentTypes = [fileType] }
        if !center.copies.isEmpty { panel.directoryURL = center.folder }
        panel.prompt = String(localized: "Выбрать")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let model = BackupRestoreModel(center: center, file: url)
        BackupSheets.show(String(localized: "Вернуть из копии"), onClose: { model.cancel() }) { close in
            BackupRestoreView(model: model, close: close)
        }
    }

    /// «Убрать пароль…» — с вопросом: прежние копии с паролем без него не открыть, а узнать его потом негде.
    static func confirmRemovePassword() {
        guard NSAlert.ask(String(localized: "Убрать пароль копий по расписанию?"),
                          String(localized: "Новые копии по расписанию будут без паролей сайтов и прокси. Копии, сделанные раньше, открываются прежним паролем: если вы его не записали, открыть их не получится."),
                          yes: String(localized: "Убрать пароль"), no: String(localized: "Оставить пароль"), destructive: true) else { return }
        Task { await BackupCenter.shared.removePassword() }   // с подтверждением владельца Mac; не подтверждено — пароль остаётся
    }

    static func setSchedulePassword() {
        BackupSheets.show(String(localized: "Пароль копий по расписанию")) { close in
            BackupSchedulePasswordView(model: BackupPasswordModel(), center: .shared, close: close)
        }
    }
}

/// Лист поверх настроек или пульта — того, что впереди (окон нет или на нём уже лист — отдельным окном).
@MainActor
enum BackupSheets {
    static func show<V: View>(_ title: String, onClose: (() -> Void)? = nil, @ViewBuilder _ content: (_ close: @escaping () -> Void) -> V) {
        let host = [SettingsPlace.window, ControlCenter.window].compactMap { $0 }.filter(\.isVisible).min { $0.orderedIndex < $1.orderedIndex }
        Sheets.show(title, over: host, alone: true, onClose: onClose, content)
    }
}

// MARK: - Новый пароль

/// Новый пароль копии — общий ввод `NewPasswordModel` в строгом виде: пароль из одних цифр не принимается
/// (`BackupPasswordRules`: в копии все пароли сразу).
typealias BackupPasswordModel = NewPasswordModel

/// Работа идёт: колёсико и что делается.
private struct BackupWorking: View {
    let text: LocalizedStringKey
    var body: some View { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(text) } }
}

/// Mac спросит владельца — или уже спросил, и он не подтвердил.
private struct BackupOwnerNote: View {
    let center: BackupCenter
    let notConfirmed: Bool
    var body: some View {
        if notConfirmed { Text(BackupWords.notConfirmed).note(.orange) } else if center.asksOwner { Text(BackupWords.asksOwner).note() }
    }
}

private struct BackupFailed: View {
    let title: LocalizedStringKey
    let text: String
    let close: () -> Void
    var body: some View {
        Text(title).font(.title3.bold())
        Text(text).fixedSize(horizontal: false, vertical: true)
        HStack { Spacer(); Button("Закрыть", action: close).keyboardShortcut(.defaultAction) }
    }
}

// MARK: - Сделать копию

/// «Сделать копию сейчас»: пароль (новый или тот же, что у копий по расписанию) → работа → итог.
@MainActor
final class BackupCopyModel: ObservableObject {
    enum Stage: Equatable {
        case password
        case working
        case done(BackupFile.Manifest)
        case failed(String)
    }

    let center: BackupCenter
    let target: URL
    let password = BackupPasswordModel()
    /// Тем же паролем, что копии по расписанию (он в Связке ключей): копия одной кнопкой.
    @Published var useStored: Bool
    @Published private(set) var stage = Stage.password
    /// Владелец Mac не подтвердил копию: лист остаётся на вопросе о пароле, введённое не теряется.
    @Published private(set) var notConfirmed = false
    let hasStored: Bool

    private var passwordWatch: AnyCancellable?

    init(center: BackupCenter, target: URL) {
        self.center = center
        self.target = target
        // Одно чтение на оба признака: два разных ответа Связки ключей спрятали бы и переключатель, и поля пароля.
        let stored = center.hasPassword
        hasStored = stored
        useStored = stored
        // Кнопка «Зашифровать и сохранить» зависит от полей пароля — их перемены перерисовывают и этот лист.
        passwordWatch = password.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var canSubmit: Bool { stage == .password && (useStored || password.isValid) }

    /// Подтверждение владельца Mac, ключ и запись — в `BackupCenter.makeManual`: до подтверждения Связка ключей
    /// не читается и файл не пишется.
    func submit() async {
        guard canSubmit else { return }
        let choice: BackupCenter.CopyPassword = useStored ? .stored : .typed(password.first)
        notConfirmed = false
        stage = .working
        do {
            let manifest = try await center.makeManual(to: target, password: choice)
            password.clear()
            stage = .done(manifest)
        } catch BackupError.notConfirmed {
            notConfirmed = true
            stage = .password
        } catch BackupCenter.NoKey.typed {
            password.clear()
            stage = .failed(String(localized: "Не удалось зашифровать. Попробуйте ещё раз."))
        } catch {
            password.clear()
            stage = .failed(BackupRestore.map(error).text)
        }
    }

    /// Итог словами: сколько чего вошло и чего в копии нет.
    static func summary(_ m: BackupFile.Manifest) -> [String] {
        var lines = [String(localized: "В копии: \(BackupWords.counts(m.counts)).")]
        lines.append(String(localized: "Паролей сайтов и прокси, ключей кодов входа: \(m.secretCount)."))
        if m.unreadableSecrets > 0 {
            lines.append(String(localized: "Не удалось прочитать записей Связки ключей: \(m.unreadableSecrets) — в копию они не вошли."))
        }
        lines.append(BackupWords.noCookies)
        lines.append(BackupWords.noNotes)
        lines.append(BackupWords.noDocuments)
        lines.append(BackupWords.noMail)
        return lines
    }
}

struct BackupCopyView: View {
    @StateObject var model: BackupCopyModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.stage {
            case .password:
                Text("Пароль для копии базы").font(.title3.bold())
                Text(BackupWords.contents).fixedSize(horizontal: false, vertical: true)
                Text(BackupWords.noCookies).fixedSize(horizontal: false, vertical: true)
                Text(BackupWords.noNotes).fixedSize(horizontal: false, vertical: true)
                Text(BackupWords.noDocuments).fixedSize(horizontal: false, vertical: true)
                Text(BackupWords.noMail).fixedSize(horizontal: false, vertical: true)
                if model.hasStored {
                    Toggle("Тот же пароль, что у копий по расписанию", isOn: $model.useStored)
                }
                if !model.useStored {
                    NewPasswordFields(model: model.password)
                    if let problem = model.password.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                    else if let warning = model.password.warning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                    Text("Пароль восстановить нельзя. Забудете его — копия не откроется.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                BackupOwnerNote(center: model.center, notConfirmed: model.notConfirmed)
                SheetButtons("Зашифровать и сохранить", ready: model.canSubmit, cancel: { model.password.clear(); close() }) { Task { await model.submit() } }
            case .working:
                BackupWorking(text: "Kaban делает копию базы")
            case .done(let manifest):
                Text("Копия сохранена").font(.title3.bold())
                ForEach(BackupCopyModel.summary(manifest), id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.target]) }
                    Spacer()
                    Button("Готово") { close() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let text):
                BackupFailed(title: "Копию сделать не удалось", text: text, close: close)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Пароль копий по расписанию

struct BackupSchedulePasswordView: View {
    @StateObject var model: BackupPasswordModel
    let center: BackupCenter
    let close: () -> Void
    @State private var failed = false
    @State private var notConfirmed = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Пароль копий по расписанию").font(.title3.bold())
            Text("С паролем в копии по расписанию входят пароли сайтов и прокси и ключи кодов входа. Пароль хранится в Связке ключей этого Mac.")
                .fixedSize(horizontal: false, vertical: true)
            NewPasswordFields(model: model)
            if let problem = model.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            else if let warning = model.warning { Text(warning).font(.caption).foregroundStyle(.secondary) }
            if failed { Text("Связка ключей не приняла пароль. Попробуйте ещё раз.").font(.caption).foregroundStyle(.orange) }
            BackupOwnerNote(center: center, notConfirmed: notConfirmed)
            Text("Запишите пароль: на другом Mac копию без него не открыть. Копии, сделанные раньше, открываются прежним паролем.")
                .note()
            SheetButtons("Сохранить пароль", ready: model.isValid && !saving, cancel: { model.clear(); close() }, action: save)
        }
        .padding(20)
        .frame(width: 460)
    }

    private func save() {
        guard model.isValid, !saving else { return }
        let password = model.first
        saving = true
        failed = false
        notConfirmed = false
        Task {
            // Подтверждение владельца Mac — внутри `setPassword`. Не подтверждено — лист остаётся, поля целы.
            switch await center.setPassword(password) {
            case .saved: model.clear(); close()
            case .notConfirmed: notConfirmed = true
            case .refused: model.clear(); failed = true
            }
            saving = false
        }
    }
}

// MARK: - Вернуть из копии

/// «Вернуть из копии»: файл читается и проверяется → пароль (если нужен) → что внутри → подтверждение → копия
/// нынешнего состояния, подготовка замены и перезапуск. До нажатия «Заменить и перезапустить» в данных Kaban
/// не меняется ничего; отказ на любом шаге оставляет всё как было.
@MainActor
final class BackupRestoreModel: ObservableObject {
    enum Stage: Equatable {
        case reading
        case password
        case preview(BackupPreview)
        case replacing
        case restarting
        case failed(String)
    }

    let center: BackupCenter
    let file: URL
    @Published var password = ""
    @Published private(set) var stage = Stage.reading
    @Published private(set) var wrong = false
    @Published private(set) var busy = false
    /// Владелец Mac не подтвердил замену: лист остаётся на «что внутри», можно подтвердить ещё раз.
    @Published private(set) var notConfirmed = false
    private var data: Data?
    private var opened: BackupRestore.Opened?
    /// Лист закрыт: результат проверки файла, пришедший после этого, удаляется, а не остаётся лежать в папке «к замене».
    private var closed = false

    init(center: BackupCenter, file: URL) {
        self.center = center
        self.file = file
    }

    var fileName: String { file.lastPathComponent }
    var currentCounts: BackupFile.Counts { center.currentCounts }

    /// Прочитать файл. Копия без пароля открывается сразу; копия по расписанию с этого Mac — паролем из Связки ключей.
    func begin() async {
        guard stage == .reading, data == nil else { return }
        let url = file
        do {
            let read = try await Task.detached(priority: .userInitiated) { try BackupFile.read(url) }.value
            data = read
            if try BackupRestore.passwordParams(of: read) == nil {
                try await open(read, key: nil)
            } else if let key = await center.storedKey(for: read) {
                // Пароль из Связки ключей не подошёл — спросим у человека; любая другая беда — отказ с объяснением.
                do { try await open(read, key: key) } catch BackupError.wrongPassword { stage = .password }
            } else {
                stage = .password
            }
        } catch {
            stage = .failed(BackupRestore.map(error).text)
        }
    }

    private func open(_ data: Data, key: ProfileCipher.Key?) async throws {
        let dir = center.stageFolder
        let result = try await Task.detached(priority: .userInitiated) { try BackupRestore.open(data, key: key, workDir: dir) }.value
        guard !closed else { result.discard(); return }
        opened = result
        stage = .preview(result.preview)
    }

    var canUnlock: Bool { stage == .password && !busy && !password.isEmpty }

    /// Попробовать пароль. Поле очищается сразу. Не подошёл — остаёмся на вопросе; файл испорчен, чужой или новее —
    /// отказ с объяснением, без новых вопросов.
    func unlock() async {
        guard canUnlock, let data else { return }
        let tried = password
        password = ""
        busy = true
        defer { busy = false }
        do {
            let key = try await Task.detached(priority: .userInitiated) { try BackupRestore.key(password: tried, for: data) }.value
            try await open(data, key: key)
            wrong = false
        } catch {
            let problem = BackupRestore.map(error)
            if problem == .wrongPassword { wrong = true } else { stage = .failed(problem.text) }
        }
    }

    /// Можно ли потерять незаконченную работу ради перезапуска. Подменяется в тестах.
    var mayLoseWork: @MainActor () async -> Bool = { await UnsentTextGuard.mayRelaunch() }

    /// «Заменить и перезапустить»: копия нынешнего состояния → подготовка замены → перезапуск.
    /// Подтверждение владельца Mac — внутри `BackupCenter.prepareRestore`, до копии нынешнего состояния.
    func confirm() async {
        guard case .preview(let preview) = stage, let opened, center.mayInterruptDownloads() else { return }
        // Перезапуск после замены никого не спрашивает (`BackupCenter.isRelaunching`): о несохранённых документах,
        // набранном тексте и прогреве спрашиваем здесь, пока ещё ничего не подготовлено.
        guard await mayLoseWork(), case .preview = stage, self.opened != nil else { return }
        notConfirmed = false
        stage = .replacing
        do {
            try await center.prepareRestore(opened)
            self.opened = nil   // дальше файл базы из копии принадлежит папке «к замене»
            stage = .restarting
            center.relaunch()
        } catch BackupError.notConfirmed {
            // Ничего не сделано; проверенный файл копии на месте. Лист успели закрыть — файл убирается.
            if closed { opened.discard(); self.opened = nil; return }
            notConfirmed = true
            stage = .preview(preview)
        } catch {
            self.opened = nil   // при любой другой ошибке подготовка сама убрала файл базы из копии
            stage = .failed(BackupRestore.map(error).text)
        }
    }

    /// Лист закрыт без замены: временный файл базы из копии убирается.
    func cancel() {
        closed = true
        password = ""
        data = nil
        // Идёт подготовка замены — файл базы из копии сейчас у неё: не трогаем (см. `confirm`).
        if stage == .replacing || stage == .restarting { return }
        opened?.discard()
        opened = nil
    }

    /// Что показать перед заменой.
    static func previewLines(_ p: BackupPreview, current: BackupFile.Counts) -> [String] {
        var lines = [String(localized: "Копия от \(BackupCenter.dateText(p.date)), Kaban \(p.appVersion).")]
        lines.append(String(localized: "В копии: \(BackupWords.counts(p.counts))."))
        if p.hasSecrets {
            lines.append(String(localized: "Паролей сайтов и прокси, ключей кодов входа: \(p.secretCount)."))
        } else {
            lines.append(String(localized: "Паролей и ключей в этой копии нет: она сделана без пароля. Останутся те, что сейчас в Связке ключей; ссылки смены адреса у прокси придётся вписать заново."))
        }
        lines.append(String(localized: "Сейчас в Kaban: \(BackupWords.counts(current))."))
        lines.append(String(localized: "Нынешние профили, прокси, записи «Паролей», закладки, история и настройки будут заменены тем, что в копии. Куки и данные сайтов замена не трогает."))
        lines.append(BackupCenter.keptProtectionText)
        lines.append(String(localized: "Перед заменой Kaban сам сохранит копию нынешнего состояния, потом закроется и откроется заново. Если не откроется сам — откройте его."))
        return lines
    }
}

struct BackupRestoreView: View {
    @ObservedObject var model: BackupRestoreModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.stage {
            case .reading:
                BackupWorking(text: "Kaban проверяет файл копии")
            case .password:
                Text(String(localized: "Копия «\(model.fileName)» защищена паролем")).font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text("Введите пароль, который задали для копии.")
                Form { SecureField("Пароль", text: $model.password) }.formStyle(.columns).disabled(model.busy)
                if model.wrong {
                    Text("Пароль не подошёл или файл повреждён. Проверьте раскладку клавиатуры и Caps Lock.")
                        .font(.caption).foregroundStyle(.orange)
                }
                SheetButtons("Открыть копию", ready: model.canUnlock, cancel: close, action: { Task { await model.unlock() } }) {
                    if model.busy { ProgressView().controlSize(.small) }
                }
            case .preview(let preview):
                Text("Вернуть данные из копии?").font(.title3.bold())
                ForEach(BackupRestoreModel.previewLines(preview, current: model.currentCounts), id: \.self) {
                    Text($0).fixedSize(horizontal: false, vertical: true)
                }
                BackupOwnerNote(center: model.center, notConfirmed: model.notConfirmed)
                HStack {
                    Spacer()
                    Button("Отмена") { close() }.keyboardShortcut(.cancelAction)
                    Button("Заменить и перезапустить") { Task { await model.confirm() } }
                }
            case .replacing:
                BackupWorking(text: "Kaban сохраняет копию нынешнего состояния")
            case .restarting:
                BackupWorking(text: "Kaban перезапускается")
            case .failed(let text):
                BackupFailed(title: "Вернуть из копии не удалось", text: text, close: close)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task { await model.begin() }
    }
}
