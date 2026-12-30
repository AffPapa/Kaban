import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Лист «Список аккаунтов»: вставить или открыть файл, проверить столбцы на первой строке, посмотреть таблицу —
/// и одним нажатием получить профили с записями в «Паролях», куки и прокси.
///
/// Сырой текст в листе не показывается (в нём пароли) и живёт только в состоянии листа: закрыли — его нет.
/// В таблице пароль и ключ кодов входа — точками; показать можно щелчком по ячейке.
@MainActor
enum AccountListSheet {
    /// Файл больше — не список аккаунтов, а что-то другое. Тот же предел у вставки из буфера.
    nonisolated static var maxFileBytes: Int { AccountListParser.maxTextBytes }
    /// Сколько байт начала файла читается, чтобы узнать в нём список аккаунтов (весь файл для этого не нужен).
    nonisolated static let sniffBytes = 256 * 1024

    /// Открыть лист: пустой, с вставленным текстом или с файлом списка. Файл читается и разбирается не на главном
    /// потоке; слишком большой — отказ с числом.
    static func show(groupID: UUID?, text: String = "", file: URL? = nil) {
        ProfilesWindow.show()
        Sheets.show(over: ControlCenter.window, forget: true) { close in   // состояние листа (вставленный текст) отпускается сразу
            AccountListView(groupID: groupID, text: text, file: file) { outcome in
                close()
                guard let outcome else { return }
                finish(outcome)
            }
        }
    }

    /// После добавления: новые профили видны и выделены, прокси проверяются, итог — плашкой с «Вернуть».
    static func finish(_ outcome: AccountListImporter.Outcome) {
        let window = ControlCenter.window
        let (title, info, bad) = AccountListImporter.summary(outcome)
        guard !outcome.profiles.isEmpty else { Toast.showError(title, details: info, in: window); return }
        ProfilesWindow.model.reveal(outcome.profiles)
        if !outcome.proxiesAdded.isEmpty || outcome.proxiesReused > 0 {
            ProfileBatchReport.shared.start(outcome.profiles)
            let made = outcome.profiles
            Task { await ProfileBulkCreate.fitProxies(made) }
        }
        AccountListImporter.offerUndo(outcome, in: window)
        if bad { Toast.showError(title, details: info, in: window) }
    }

    /// Что вышло из чтения файла списка.
    enum FileText: Equatable {
        case text(String)
        /// Файл больше предела: его размер в байтах. Такой файл не читается вовсе.
        case tooBig(Int)
        case unreadable

        /// Отказ словами (nil — файл прочитан).
        var refusal: String? {
            switch self {
            case .text: nil
            case .tooBig(let bytes):
                String(localized: "Файл слишком большой: \(AccountListParser.sizeText(bytes)). За раз — не больше \(AccountListParser.sizeText(AccountListParser.maxTextBytes)): разделите список на части.")
            case .unreadable: String(localized: "Файл не читается как текст.")
            }
        }
    }

    /// Прочитать текстовый файл списка. Размер проверяется до чтения: большой файл в память не попадает.
    nonisolated static func load(_ url: URL) -> FileText {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return .unreadable }
        guard size <= AccountListParser.maxTextBytes else { return .tooBig(size) }
        guard let data = try? Data(contentsOf: url), let text = CsvCodec.text(from: data) else { return .unreadable }
        return .text(text)
    }

    /// Прочитать текстовый файл списка. nil — не читается или слишком большой.
    nonisolated static func read(_ url: URL) -> String? {
        if case .text(let text) = load(url) { return text }
        return nil
    }

    /// Начало файла текстом (не больше `sniffBytes`) — чтобы узнать вид файла, не читая его целиком.
    /// Последняя, оборванная строка отбрасывается.
    nonisolated static func head(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: sniffBytes), !data.isEmpty else { return nil }
        if data.count == sniffBytes, let cut = data.lastIndex(where: { $0 == 10 || $0 == 13 }) { data = data.prefix(upTo: cut) }
        // Обрезка могла разорвать знак из нескольких байт — тогда отступаем ещё на несколько байт.
        for drop in 0..<4 where data.count > drop {
            if let text = CsvCodec.text(from: data.dropLast(drop)) { return text }
        }
        return nil
    }

    /// Файл — список аккаунтов: .txt без строки заголовков, где большинство строк разбирается. Смотрится только
    /// начало файла, поэтому ответ быстрый при любом размере. Таблицы с заголовками (CSV из Kaban, AdsPower,
    /// Dolphin) сюда не попадают — у них свой лист.
    nonisolated static func isAccountListFile(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "txt", let text = head(url) else { return false }
        return looksLikeAccountList(text)
    }

    /// Текст файла, если это список аккаунтов (см. `isAccountListFile`); nil — не список, не читается или слишком большой.
    nonisolated static func accountListText(_ url: URL) -> String? {
        isAccountListFile(url) ? read(url) : nil
    }

    nonisolated static func looksLikeAccountList(_ text: String) -> Bool {
        // Смотрим не дальше первых 200 строк и не больше начала текста: узнавание не должно зависеть от размера файла.
        let lines = AccountListParser.scan(String(text.utf8.prefix(sniffBytes)) ?? String(text.prefix(sniffBytes / 4)), maxLines: 200).lines
        guard let first = lines.first else { return false }
        let headers = CsvCodec.parse(first.text, delimiter: CsvCodec.detectDelimiter(first.text)).first ?? []
        if ProfileCsvField.detectAll(headers).contains(where: { $0 != .ignore }) { return false }
        let plan = AccountListParser.parse(lines.map(\.text).joined(separator: "\n"))
        // «Сайт не указан» — не помеха: его спросит лист.
        let good = plan.rows.filter { $0.problem == nil || $0.problem == .noSite || $0.problem == .cookiesNeedSite }
        // Список прокси тоже «разбирается» (адрес как логин, порт как пароль) — аккаунт виден по почте, куки или ключу.
        let telling = good.filter { !$0.cookies.isEmpty || $0.code != nil || !$0.email.isEmpty || AccountListParser.looksLikeEmail($0.login) }
        return !telling.isEmpty && good.count * 10 >= plan.rows.count * 6
    }
}

struct AccountListView: View {
    static let previewRows = 200

    let done: (AccountListImporter.Outcome?) -> Void
    /// Вставленный текст. Нигде не показывается и не сохраняется.
    @State private var text: String
    @State private var options = AccountListOptions()
    @State private var plan = AccountListPlan()
    @State private var existing: [String: String] = [:]
    @State private var parsing = false
    @State private var generation = 0
    /// Идущий разбор. Новый текст или настройка отменяют прежний разбор — два разбора одного списка разом не идут.
    @State private var parseTask: Task<Void, Never>?
    /// Файл, с которым открыли лист: читается при появлении листа, не на главном потоке.
    private let file: URL?
    @State private var reading = false
    @State private var prefix = String(localized: "Профиль")
    @State private var groupID: UUID?
    @State private var tags = ""
    @State private var useProxies = true
    @State private var skipDuplicates = true
    /// Ячейки, которые человек попросил показать («строка-столбец»).
    @State private var revealed = Set<String>()
    @State private var busy = false
    @State private var progress = ""
    @State private var readError = ""

    init(groupID: UUID?, text: String = "", file: URL? = nil, done: @escaping (AccountListImporter.Outcome?) -> Void) {
        self.done = done
        self.file = file
        _groupID = State(initialValue: groupID)
        _text = State(initialValue: text)
    }

    private var importable: [AccountListRow] { plan.importable(skipDuplicates: skipDuplicates) }
    /// Что из годных строк добавится сейчас, а что — после перезапуска (строки с куки сверх запаса хранилищ).
    private var fitted: (take: [AccountListRow], deferred: [AccountListRow]) {
        AccountListImporter.fitBudget(importable, left: BrowserApp.shared.registry.budgetLeft)
    }
    private var hasProxies: Bool { plan.rows.contains { $0.proxy != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Список аккаунтов").font(.title3.bold())
            Text("Одна строка — один аккаунт: логин, пароль, почта, ключ кодов входа, куки, прокси — в любом порядке. Между ними двоеточие, точка с запятой, черта или табуляция.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Вставить из буфера") { paste() }
                Button("Из файла…") { chooseFile() }
                if reading { ProgressView().controlSize(.small) }
                if !text.isEmpty {
                    Text("Строк: \(plan.rows.count)").monospacedDigit().foregroundStyle(.secondary)
                    if parsing { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Очистить") { text = ""; revealed = []; readError = "" }
                }
            }
            .disabled(busy || reading)
            if !readError.isEmpty { Text(readError).font(.caption).foregroundStyle(.red) }

            if plan.rows.isEmpty {
                hint
            } else {
                controls
                table
                settings
                directNote
                summary
            }

            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button("Отмена") { close(nil) }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(String(localized: "Добавить аккаунты: \(fitted.take.count)")) { Task { await run() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || parsing || reading || fitted.take.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 860, maxWidth: 1100, minHeight: 320)
        .onAppear {
            existing = AccountListImporter.existingAccounts()
            replan()
            if let file { Task { await loadFile(file) } }
        }
        // Лист закрыли — разбор, который ещё идёт, бросаем: вставленный текст в памяти не задерживается.
        .onDisappear { parseTask?.cancel() }
        .onChange(of: text) { _, _ in revealed = []; options.columns = []; replan() }
        // Сайт набирают по букве: разбор ждёт паузу в наборе, а не запускается на каждую букву.
        .onChange(of: options) { old, new in
            if old.delimiter != new.delimiter || old.columns != new.columns { revealed = [] }
            replan(delay: old.site != new.site ? Self.typingDelay : 0)
        }
        .onPasteCommand(of: [.plainText]) { _ in paste() }
    }

    /// Сколько ждать паузы в наборе сайта перед разбором.
    static let typingDelay: UInt64 = 300_000_000

    // MARK: Пусто

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            if text.isEmpty {
                Text("Скопируйте список и нажмите «Вставить из буфера» — или откройте файл .txt.")
            } else if !parsing {
                Text("В тексте не нашлось ни одной строки.")
            }
            Text("Примеры строк:").font(.caption).foregroundStyle(.secondary)
            ForEach(Self.examples, id: \.self) { line in
                Text(verbatim: line).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text("Куки — в любом виде: JSON, строка Cookie или Base64. Пароли и ключи кодов входа попадут в Связку ключей, в таблице ниже они скрыты точками.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
    }

    /// Выдуманные примеры: по ним видно порядок полей и разделители.
    static let examples = [
        "anna.k:пароль:anna.k@mail.example:JBSWY3DPEHPK3PXP:[{\"domain\":\".shop.example\",\"name\":\"sid\",…}]",
        "ivan_p|пароль|ivan_p@mail.example|пароль почты|c_user=1000; xs=abc",
        "maria@mail.example;пароль;198.51.100.7:8080:логин:пароль",
    ]

    // MARK: Разбор

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Разделитель", selection: $options.delimiter) {
                ForEach(AccountListDelimiter.allCases) { d in Text(d.title).tag(d) }
            }
            .fixedSize()
            TextField("Сайт", text: $options.site, prompt: Text(verbatim: "facebook.com"))
                .textFieldStyle(.roundedBorder).frame(width: 200)
                .help("Для какого сайта эти логины и пароли. Можно не указывать, если сайт понятен по куки или есть столбец «Сайт».")
            Spacer()
            Button("Убрать столбец") { setColumns(Array(plan.columns.dropLast())) }.disabled(plan.columns.count <= 1)
            Button("Добавить столбец") { setColumns(plan.columns + [.skip]) }.disabled(plan.columns.count >= 12)
            Button("Определить заново") { options.columns = [] }.disabled(options.columns.isEmpty)
        }
        .disabled(busy)
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Проверьте по первой строке, что лежит в каждом столбце. Открыто показаны только почта, телефон, сайт и адрес прокси; остальное скрыто точками — щёлкните по ним, чтобы показать.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("Строка").font(.caption.bold()).frame(width: 50, alignment: .leading)
                        ForEach(plan.columns.indices, id: \.self) { i in
                            Picker("", selection: binding(i)) {
                                ForEach(AccountListField.allCases) { f in Text(f.title).tag(f) }
                            }
                            .labelsHidden().frame(width: 150)
                            .accessibilityLabel(Text("Что в столбце \(i + 1)"))
                        }
                        Text("Итог").font(.caption.bold()).frame(width: 260, alignment: .leading)
                    }
                    Divider()
                    ForEach(plan.rows.prefix(Self.previewRows)) { row in
                        GridRow {
                            Text(verbatim: "\(row.id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
                            ForEach(plan.columns.indices, id: \.self) { i in cell(row, i) }
                            status(row)
                        }
                    }
                }
                .padding(8)
            }
            .frame(minHeight: 150, maxHeight: 280)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            if plan.rows.count > Self.previewRows {
                Text("Показаны первые \(Self.previewRows) строк из \(plan.rows.count).").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func cell(_ row: AccountListRow, _ i: Int) -> some View {
        let field = plan.columns[i]
        let value = i < row.values.count ? row.values[i] : ""
        // В ключе — номер разбора: после вставки другого списка, смены разделителя или столбцов прежнее «показать»
        // не действует, и новый пароль на том же месте остаётся закрытым.
        let key = AccountListPreview.revealKey(generation: generation, row: row.id, column: i)
        let hideLogins = LoginMask.isOn
        Group {
            if field == .cookies {
                let line = AccountListPreview.text(field, value: value, row: row)
                Text(verbatim: line).help(line)
            } else if AccountListPreview.isClosed(field, value: value, hideLogins: hideLogins) {
                Button {
                    if !revealed.insert(key).inserted { revealed.remove(key) }
                } label: {
                    Text(verbatim: revealed.contains(key) ? value.replacingOccurrences(of: "\n", with: " ")
                                                         : AccountListPreview.text(field, value: value, row: row, hideLogins: hideLogins))
                }
                .buttonStyle(.hitPlain(leading: 0))
                .help(Text("Щелчок — показать или скрыть"))
                .accessibilityLabel(Text("Показать или скрыть значение"))
            } else {
                Text(verbatim: AccountListPreview.text(field, value: value, row: row))
            }
        }
        .font(.caption.monospaced()).lineLimit(1).truncationMode(.tail)
        .frame(width: 150, alignment: .leading)
        .foregroundStyle(field == .skip ? .secondary : .primary)
    }

    @ViewBuilder private func status(_ row: AccountListRow) -> some View {
        let s = AccountListPreview.status(row, skipDuplicates: skipDuplicates)
        Text(verbatim: s.text).font(.caption).lineLimit(1).truncationMode(.tail)
            .foregroundStyle(s.kind == .problem ? Color.red : (s.kind == .warning ? Color.orange : Color.secondary))
            .frame(width: 260, alignment: .leading)
            .help(s.text)
    }

    private var settings: some View {
        HStack(spacing: 12) {
            TextField("Начало названия", text: $prefix, prompt: Text("Профиль")).textFieldStyle(.roundedBorder).frame(width: 150)
                .help("Профили будут названы по порядку: «Профиль 1», «Профиль 2»…")
            if !ProfileListCache.shared.groups.isEmpty {
                groupPicker($groupID)
                .fixedSize()
            }
            TextField("Теги", text: $tags, prompt: Text("через запятую")).textFieldStyle(.roundedBorder).frame(width: 160)
            if hasProxies { Toggle("Назначить прокси из строки", isOn: $useProxies) }
            Toggle("Пропускать повторы", isOn: $skipDuplicates)
            Spacer()
        }
        .disabled(busy)
    }

    /// Прокси в списке есть, а назначать их не просят: профили выйдут в сеть напрямую — об этом сказано заранее.
    @ViewBuilder private var directNote: some View {
        if hasProxies, !useProxies {
            Text(AccountListPreview.directNote).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            let fit = fitted
            Text(AccountListPreview.counts(plan, skipDuplicates: skipDuplicates, deferred: fit.deferred.count)).fontWeight(.medium).monospacedDigit()
            if let reasons = AccountListPreview.problemLines(plan) {
                Text(verbatim: reasons).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if plan.truncated {
                Text("За раз — не больше \(AccountListParser.maxRows) строк. Остальные добавьте следующим списком.").font(.caption).foregroundStyle(.red)
            }
            let withCookies = fit.take.filter { !$0.cookies.isEmpty }.count + fit.deferred.count
            if let note = AccountListPreview.budgetNote(cookieProfiles: withCookies, left: BrowserApp.shared.registry.budgetLeft) {
                Text(verbatim: note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Пароли и ключи кодов входа хранятся в Связке ключей. Вставленный текст Kaban не сохраняет.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Действия

    private func binding(_ i: Int) -> Binding<AccountListField> {
        Binding(get: { i < plan.columns.count ? plan.columns[i] : .skip }, set: { new in
            var c = plan.columns
            guard i < c.count else { return }
            // Одно поле — один столбец: прежний столбец с этим полем становится «Пропустить».
            if new != .skip, let old = c.firstIndex(of: new), old != i { c[old] = .skip }
            c[i] = new
            setColumns(c)
        })
    }

    private func setColumns(_ c: [AccountListField]) {
        revealed = []
        options.columns = c
    }

    private func paste() {
        guard !busy, !reading, let s = ProfileCreator.readClipboard() else { return }
        accept(pasted: s)
    }

    /// Принять вставленный текст. Больше предела — отказ с числом, сам текст не остаётся ни в листе, ни в разборе.
    private func accept(pasted s: String) {
        if let refusal = AccountListPreview.pasteRefusal(bytes: s.utf8.count) { readError = refusal; return }
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        readError = ""
        text = s
    }

    /// Прочитать файл не на главном потоке: окно не замирает и на большом файле. Слишком большой — отказ с числом.
    private func loadFile(_ url: URL) async {
        reading = true
        let result = await Task.detached(priority: .userInitiated) { AccountListSheet.load(url) }.value
        reading = false
        if case .text(let s) = result {
            readError = ""
            text = s
        } else {
            readError = result.refusal ?? ""
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, UTType(filenameExtension: "tsv") ?? .plainText]
        panel.message = String(localized: "Текстовый файл: одна строка — один аккаунт.")
        panel.prompt = String(localized: "Открыть")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await loadFile(url) }
    }

    /// Разбор — не на главном потоке: тысяча строк с куки не должна подвешивать окно. Прежний разбор отменяется
    /// (он бросает работу на ближайшей строке), `delay` — пауза перед началом (набор сайта по букве).
    private func replan(delay: UInt64 = 0) {
        parseTask?.cancel()
        generation += 1
        let me = generation, source = text, opts = options, known = existing
        guard !source.isEmpty else { plan = AccountListPlan(); parsing = false; parseTask = nil; return }
        parsing = true
        parseTask = Task {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
                if Task.isCancelled { return }
            }
            let work = Task.detached(priority: .userInitiated) {
                AccountListParser.parse(source, options: opts, existing: known, isCancelled: { Task.isCancelled })
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, me == generation else { return }
            plan = result
            parsing = false
            if let bytes = result.tooBigBytes { readError = AccountListParser.tooBigText(bytes) }
        }
    }

    /// Закрыть лист: идущий разбор отменяется, вставленный текст отпускается.
    private func close(_ outcome: AccountListImporter.Outcome?) {
        parseTask?.cancel()
        text = ""
        done(outcome)
    }

    private func run() async {
        busy = true
        // Все годные строки: что из них отложить до перезапуска (запас хранилищ), решает сама загрузка — и называет в итоге.
        let rows = importable
        let settings = AccountListImporter.Settings(prefix: prefix, groupID: groupID, tags: tags.split(separator: ",").map(String.init),
                                                    useProxies: useProxies, skipDuplicates: skipDuplicates)
        let outcome = await AccountListImporter.run(rows, skippedProblems: plan.problems.count,
                                                    skippedDuplicates: skipDuplicates ? plan.duplicates.count : 0,
                                                    settings: settings, progress: { progress = $0.text })
        busy = false
        close(outcome)
    }
}

/// Слова предпросмотра — отдельно от окна, чтобы их можно было проверить без него.
enum AccountListPreview {
    static let dots = "••••••"

    /// Ключ «эту ячейку показать открыто». Номер разбора в нём — чтобы раскрытие не переходило на новый список,
    /// где на том же месте стоит другой пароль.
    static func revealKey(generation: Int, row: Int, column: Int) -> String { "\(generation)-\(row)-\(column)" }

    enum Kind { case ok, warning, problem }

    /// Ячейка закрыта (открывается щелчком): значение по виду может быть секретом (`AccountListField.hides`) или
    /// это логин либо почта при включённом «Скрывать логины».
    static func isClosed(_ field: AccountListField, value: String, hideLogins: Bool) -> Bool {
        guard !value.isEmpty, field != .cookies, field != .proxy else { return false }
        return field.hides(value) || (hideLogins && (field == .login || field == .email))
    }

    /// Что показать в ячейке, пока её не открыли щелчком. Пароль, пароль почты, ключ кодов, «Пропустить», «Заметка»
    /// и всё, что не похоже на почту или телефон, — точками (открытое значение лист берёт из строки сам и только
    /// по щелчку). `hideLogins` — включено «Скрывать логины»: логин и почта как «a•••@mail.com».
    static func text(_ field: AccountListField, value: String, row: AccountListRow, hideLogins: Bool = false) -> String {
        guard !value.isEmpty || field == .cookies else { return "" }
        switch field {
        // Куки без срока при записи из списка получают срок на год — так и сказано, а не «до закрытия Kaban».
        case .cookies: return row.cookieSummary?.line(keptForYear: true) ?? ""
        case .proxy:
            guard let p = row.proxy else { return String(localized: "не распознан") }
            return "\(p.proto.rawValue) \(p.host):\(p.port)" + (p.username.isEmpty ? "" : " · \(p.username)")
        // Сайт — только имя сайта: в адресе бывают логин с паролем («https://имя:пароль@сайт») и ключи в хвосте.
        case .site:
            let site = AccountListParser.normalizedSite(value)
            return site.isEmpty ? dots : site
        default:
            if field.hides(value) { return dots }
            if hideLogins, field == .login || field == .email { return LoginMask.login(value) }
            return value.replacingOccurrences(of: "\n", with: " ")
        }
    }

    /// Строка под выключенным «Назначить прокси из строки».
    static var directNote: String {
        String(localized: "Прокси из строк назначены не будут: профили выйдут в сеть напрямую, с адреса этого Mac, — вместе с куки аккаунтов.")
    }

    /// Отказ для вставки больше предела (nil — размер годится).
    static func pasteRefusal(bytes: Int) -> String? {
        bytes > AccountListParser.maxTextBytes ? AccountListParser.tooBigText(bytes) : nil
    }

    /// Итог строки: «будет добавлен», «пропуск: причина» или «повтор».
    static func status(_ row: AccountListRow, skipDuplicates: Bool) -> (text: String, kind: Kind) {
        if let p = row.problem { return (String(localized: "пропуск: \(p.title)"), .problem) }
        if let d = row.duplicate {
            return (skipDuplicates ? String(localized: "пропуск: \(d.title)") : String(localized: "будет добавлен, хотя это \(d.title)"), .warning)
        }
        if let s = row.cookieSummary, !s.looksAlive, s.total > 0 {
            return (String(localized: "будет добавлен, но куки просрочены"), .warning)
        }
        var parts: [String] = []
        if row.hasLogin { parts.append(row.site) }
        if row.code != nil { parts.append(String(localized: "коды входа")) }
        if !row.cookies.isEmpty { parts.append(String(localized: "куки")) }
        if row.proxy != nil { parts.append(String(localized: "прокси")) }
        if row.siteGuessed { parts.append(String(localized: "сайт определён по куки — проверьте")) }
        return (String(localized: "будет добавлен: \(parts.joined(separator: ", "))"), .ok)
    }

    /// `deferred` — сколько годных строк с куки отложено до перезапуска (запас хранилищ на этот запуск).
    static func counts(_ plan: AccountListPlan, skipDuplicates: Bool, deferred: Int = 0) -> String {
        let n = plan.importable(skipDuplicates: skipDuplicates).count - deferred
        var parts = [String(localized: "Будет добавлено: \(n)")]
        if deferred > 0 { parts.append(String(localized: "после перезапуска: \(deferred)")) }
        if !plan.problems.isEmpty { parts.append(String(localized: "с ошибками: \(plan.problems.count)")) }
        if !plan.duplicates.isEmpty { parts.append(String(localized: "повторов: \(plan.duplicates.count)")) }
        return parts.joined(separator: " · ")
    }

    /// «куки не распознаны — строки 4, 9» по причинам; nil — ошибок нет.
    static func problemLines(_ plan: AccountListPlan) -> String? {
        let bad = plan.problems
        guard !bad.isEmpty else { return nil }
        var order: [AccountListRow.Problem] = []
        var byReason: [AccountListRow.Problem: [Int]] = [:]
        for row in bad {
            guard let p = row.problem else { continue }
            if byReason[p] == nil { order.append(p) }
            byReason[p, default: []].append(row.id)
        }
        return order.map { String(localized: "Пропуск — \($0.title): строки \(ProfileCsvImport.lineList(byReason[$0] ?? []))") }.joined(separator: "\n")
    }

    /// Куки пишутся сразу, и каждый профиль с куки занимает место из запаса «150 за запуск». Сверх запаса куки
    /// не пишутся: такие строки не добавляются вовсе, их добавляют после перезапуска.
    static func budgetNote(cookieProfiles: Int, left: Int) -> String? {
        guard cookieProfiles > left else { return nil }
        return String(localized: "Аккаунтов с куки в списке: \(cookieProfiles) — это больше, чем Kaban заводит за один запуск (осталось \(left)). Сейчас добавятся первые \(left) с куки и все строки без куки. Остальные \(cookieProfiles - left) не добавятся: перезапустите Kaban и добавьте их ещё раз — номера строк будут в итоге. Вставленный текст Kaban не хранит.")
    }
}
