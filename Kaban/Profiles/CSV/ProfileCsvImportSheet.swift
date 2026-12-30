import AppKit
import SwiftUI

/// Таблица CSV или Excel: лист сопоставления столбцов с предпросмотром → итог. Файл выбирает `ProfileImportChooser`
/// («Добавить из файла…») — своего окна выбора здесь нет, чтобы список прокси не открылся как таблица.
@MainActor
enum ProfileCsvImportFlow {
    /// Что лежит в файле: текст CSV или уже разобранная таблица Excel.
    enum Loaded {
        case csv(text: String, table: ProfileCsvImport.Table)
        case spreadsheet(ProfileCsvImport.Table)
        case json(ProfileCsvImport.Table)
        case failure(title: String, details: String)
    }

    static func open(_ url: URL) {
        Task { await load(url) }
    }

    /// Файлы .json с профилями чужих браузеров: в лист импорта идёт первый (таблица добавляется по одной), остальные
    /// файлы — как обычно, профилями Kaban. Возвращает то, что чужим не оказалось.
    static func takeForeign(_ urls: [URL]) async -> [URL] {
        var own: [URL] = [], foreign: [URL] = []
        for url in urls { if await isForeign(url) { foreign.append(url) } else { own.append(url) } }
        guard let first = foreign.first else { return own }
        await load(first)
        if foreign.count > 1 {
            Toast.show(verbatim: String(localized: "Таблица добавляется по одной — открыта «\(first.lastPathComponent)»"), in: Toast.controlCenterWindow)
        }
        return own
    }

    /// Чужой JSON: профили узнаны или это закрытая выгрузка Octo (о ней говорим прямо). Файл профиля Kaban и любой
    /// другой JSON — нет: про них скажет обычный путь.
    static func isForeign(_ url: URL) async -> Bool {
        guard url.isFileURL, !ProfileFileImport.isProfileFile(url) else { return false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard case .success(let data) = ProfileFileImport.read(url, limit: XlsxLimits.standard.fileBytes) else { return false }
        return await Task.detached(priority: .userInitiated) {
            do { _ = try ProfileJsonImport.table(data); return true }
            catch { return (error as? ProfileJsonImport.Problem).map { $0 != .notProfiles } ?? false }
        }.value
    }

    /// Прочитать файл и показать лист или понятную ошибку. Таблица Excel разбирается не на главном потоке.
    static func load(_ url: URL, limits: XlsxLimits = .standard) async {
        switch await read(url, limits: limits) {
        case .csv(let text, let table): show(text: text, table: table, fileName: url.lastPathComponent)
        case .json(let table): show(text: nil, json: true, table: table, fileName: url.lastPathComponent)
        case .spreadsheet(let table): show(text: nil, table: table, fileName: url.lastPathComponent)
        case .failure(let title, let details): Toast.showError(title, details: details, in: Toast.controlCenterWindow)
        }
    }

    static func read(_ url: URL, limits: XlsxLimits = .standard) async -> Loaded {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let excelName = ["xlsx", "xlsm", "xls"].contains(url.pathExtension.lowercased())
        let excelTitle = String(localized: "Не удалось прочитать таблицу Excel")
        // Размер — до чтения: огромный файл в память не берём.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let head = (try? FileHandle(forReadingFrom: url))?.readData(ofLength: 8) ?? Data()
        let excel = XlsxReader.looksLikeSpreadsheet(head)
        if size > limits.fileBytes {   // и для CSV: файл больше предела целиком в память не берём
            return .failure(title: excel || excelName ? excelTitle : String(localized: "Не удалось прочитать таблицу"), details: XlsxError.tooBig.text)
        }
        guard let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: url) }).value else {
            return .failure(title: String(localized: "Файл не открылся"), details: String(localized: "Проверьте, что файл на месте и его можно читать."))
        }
        if url.pathExtension.lowercased() == "json" {
            let result: Result<ProfileCsvImport.Table, ProfileJsonImport.Problem> = await Task.detached(priority: .userInitiated) {
                do { return .success(try ProfileJsonImport.table(data, limits: limits)) }
                catch { return .failure(error as? ProfileJsonImport.Problem ?? .notProfiles) }
            }.value
            switch result {
            case .success(let table): return .json(table)
            case .failure(let e): return .failure(title: String(localized: "Не удалось прочитать файл"), details: e.text)
            }
        }
        if url.pathExtension.lowercased() == "zip" {
            return .failure(title: String(localized: "Не удалось прочитать файл"),
                            details: String(localized: "Архив .zip — так выгружает профили Multilogin. Он зашифрован, и прочитать его может только сам Multilogin. Перенесите профили таблицей CSV или Excel: название, заметка, прокси, куки."))
        }
        if excel || excelName {
            let result: Result<ProfileCsvImport.Table?, XlsxError> = await Task.detached(priority: .userInitiated) {
                do { return .success(try ProfileCsvImport.table(spreadsheet: data, limits: limits)) }
                catch { return .failure(error as? XlsxError ?? .damaged) }
            }.value
            switch result {
            case .failure(let e): return .failure(title: excelTitle, details: e.text)
            case .success(let table):
                guard let table, !table.rows.isEmpty else {
                    return .failure(title: String(localized: "В файле нет строк с профилями"),
                                    details: String(localized: "Нужна таблица: первая строка первого листа — названия столбцов, дальше по профилю в строке."))
                }
                return .spreadsheet(table)
            }
        }
        // Перекодировка и разбор CSV — не на главном потоке: таблица в десятки мегабайт не должна подвешивать окно.
        switch await Task.detached(priority: .userInitiated, operation: { parseCsv(data, limits: limits) }).value {
        case .table(let text, let table): return .csv(text: text, table: table)
        case .empty: return noRows
        case .problem(let details): return .failure(title: String(localized: "Не удалось прочитать таблицу"), details: details)
        }
    }

    /// Итог разбора байтов CSV.
    enum CsvParsed: Sendable {
        case table(text: String, table: ProfileCsvImport.Table)
        case empty
        /// Слова для человека: таблица слишком большая или в ней незакрытая кавычка.
        case problem(String)
    }

    /// Байты файла → текст → таблица. Чистая работа без окна и базы: её зовут не с главного потока.
    nonisolated static func parseCsv(_ data: Data, limits: XlsxLimits = .standard) -> CsvParsed {
        guard let text = CsvCodec.text(from: data) else { return .empty }
        do {
            guard let table = try ProfileCsvImport.table(checked: text, limits: limits), !table.rows.isEmpty else { return .empty }
            return .table(text: text, table: table)
        } catch let quote as CsvCodec.UnclosedQuote {
            return .problem(quote.text)
        } catch {
            return .problem(XlsxError.tooBig.text)
        }
    }

    private static var noRows: Loaded {
        .failure(title: String(localized: "В файле нет строк с профилями"),
                 details: String(localized: "Нужна таблица CSV: первая строка — названия столбцов, дальше по профилю в строке."))
    }

    /// `text == nil` — таблица Excel или JSON: разделителя у них нет.
    static func show(text: String?, json: Bool = false, table: ProfileCsvImport.Table, fileName: String) {
        ProfilesWindow.show()
        Sheets.show(over: ControlCenter.window) { close in
            ProfileCsvImportView(text: text, json: json, table: table, fileName: fileName) { ids in
                close()
                guard !ids.isEmpty else { return }
                ProfilesWindow.model.reveal(ids)   // как после пакетного создания: новые профили видны
            }
        }
    }
}

struct ProfileCsvImportView: View {
    /// Текст CSV (его можно разобрать заново с другим разделителем); nil — таблица Excel или JSON.
    let text: String?
    let json: Bool
    let fileName: String
    let done: ([UUID]) -> Void
    @State private var table: ProfileCsvImport.Table
    @State private var mapping: [ProfileCsvField]
    @State private var delimiter: String
    @State private var plan = ProfileCsvImport.Plan()
    /// Не добавлять профили, которые уже есть: повторный импорт того же файла не плодит дублей.
    @State private var skipExisting = true
    @State private var existing: [ProfileCsvImport.Existing] = []
    /// Режим «Обновить найденные профили»: по умолчанию выключен, лист создаёт профили, как раньше.
    @State private var updateMode = false
    @State private var current: [ProfileCsvImport.Current] = []
    @State private var updatePlan = ProfileCsvImport.UpdatePlan()
    @State private var repeats = 0
    @State private var busy = false
    @State private var progress = ""
    /// Идёт пересчёт плана большой таблицы (не на главном потоке); пока он идёт, «Добавить» и «Обновить» недоступны.
    @State private var planning = false
    @State private var generation = 0
    @State private var planTask: Task<Void, Never>?

    init(text: String?, json: Bool = false, table: ProfileCsvImport.Table, fileName: String, done: @escaping ([UUID]) -> Void) {
        self.text = text
        self.json = json
        self.fileName = fileName
        self.done = done
        _table = State(initialValue: table)
        _mapping = State(initialValue: ProfileCsvField.detectAll(table.headers))
        _delimiter = State(initialValue: String(table.delimiter))
    }

    private static let previewRows = 5
    private static let previewProfiles = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: json ? String(localized: "Добавить профили из файла JSON")
                 : text == nil ? String(localized: "Добавить профили из таблицы Excel") : String(localized: "Добавить профили из таблицы CSV"))
                .font(.title3.bold())
            Text(verbatim: "\(fileName) · \(table.source.title) · " + String(localized: "строк: \(table.rows.count)"))
                .font(.callout).foregroundStyle(.secondary)
            if text != nil {
                HStack {
                    Picker("Разделитель", selection: $delimiter) {
                        Text("Запятая ,").tag(",")
                        Text("Точка с запятой ;").tag(";")
                        Text("Табуляция").tag("\t")
                    }
                    .fixedSize()
                    Spacer()
                }
            }
            Text("Проверьте, что лежит в каждом столбце. Узнанные столбцы уже выбраны; лишние — «не загружать».")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { i in
                            Text(table.headers[i].isEmpty ? String(localized: "Столбец \(i + 1)") : table.headers[i])
                                .font(.caption.bold()).lineLimit(1).frame(width: 150, alignment: .leading)
                        }
                    }
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { i in
                            Picker("", selection: binding(i)) {
                                ForEach(ProfileCsvField.allCases) { f in Text(f.title).tag(f) }
                            }
                            .labelsHidden().frame(width: 150)
                            .accessibilityLabel(Text("Что в столбце «\(table.headers[i])»"))
                        }
                    }
                    Divider()
                    ForEach(Array(table.rows.prefix(Self.previewRows).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(table.headers.indices, id: \.self) { i in
                                Text(verbatim: preview(row, i)).font(.caption.monospaced()).lineLimit(1)
                                    .truncationMode(.tail).frame(width: 150, alignment: .leading)
                                    .foregroundStyle(mapping[i] == .ignore || mapping[i].informational ? .secondary : .primary)
                            }
                        }
                    }
                }
                .padding(8)
            }
            .frame(minHeight: 170, maxHeight: 260)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))

            Toggle("Обновить найденные профили", isOn: $updateMode)
                .help("Строка таблицы, чьё название совпало с профилем в Kaban, меняет у него группу, теги, этап, заметку и прокси. Новые профили в этом режиме не создаются.")
            if updateMode { updatePreview }

            if !updateMode { VStack(alignment: .leading, spacing: 4) {
                Text("Будет создано профилей: \(plan.rows.count) · пропущено строк: \(plan.skipped.count)").fontWeight(.medium).monospacedDigit()
                if !plan.skipped.isEmpty {
                    Text(ProfileCsvImport.summary(ProfileCsvImport.Outcome(skipped: plan.skipped)).info).font(.caption).foregroundStyle(.orange)
                }
                let unknownCookies = plan.rows.filter(\.cookiesUnrecognized).map(\.line)
                if !unknownCookies.isEmpty {
                    Text("Куки не распознаны — профили будут без куки: строки \(ProfileCsvImport.lineList(unknownCookies))").font(.caption).foregroundStyle(.orange)
                    if text == nil, !json {
                        Text("Excel обрезает текст ячейки на 32 767 знаках — длинные куки в таблице могли обрезаться.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let note = ProfileCsvImport.notCarriedNote(table, mapping: mapping) {
                    Text(verbatim: note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let note = ProfileCsvImport.foreignNote(table, mapping: mapping) {
                    Text(verbatim: note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                let lost = plan.rows.filter(\.proxyLost).map(\.line)
                if !lost.isEmpty {
                    Text(verbatim: ProfileCsvImport.proxyLostText(lost)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                let direct = plan.rows.filter { $0.proxy == nil && !$0.proxyLost }.count
                if direct > 0 {
                    Text("Без прокси: \(direct) — такие профили ходят с IP этого Mac.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Такие же прокси, что уже есть в списке, второй раз не добавляются. Пароли прокси хранятся в Связке ключей.")
                    .font(.caption).foregroundStyle(.secondary)
                if repeats > 0 {
                    Toggle("Пропустить профили, которые уже есть: \(repeats)", isOn: $skipExisting)
                        .help("Сравниваются названия. Снимите галочку, если это другие профили с такими же названиями.")
                }
            } }
            if !progress.isEmpty { Text(progress).font(.caption).monospacedDigit() }

            HStack {
                Spacer()
                Button("Отмена") { done([]) }.keyboardShortcut(.cancelAction).disabled(busy)
                if updateMode {
                    Button(String(localized: "Обновить профили: \(updatePlan.updates.count)")) { runUpdate() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || planning || updatePlan.updates.isEmpty)
                } else {
                    Button(String(localized: "Добавить профили: \(plan.rows.count)")) { Task { await run() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || planning || plan.rows.isEmpty || !mapping.contains(where: { $0 != .ignore && !$0.informational }))
                }
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 760, maxWidth: 1000)
        .onAppear { existing = ProfileCsvImport.existingProfiles(); current = ProfileCsvImport.currentProfiles(); replan() }
        .onChange(of: updateMode) { _, _ in replan() }
        .onChange(of: skipExisting) { _, _ in replan() }
        .onChange(of: mapping) { _, _ in replan() }
        .onChange(of: delimiter) { _, d in
            guard let text, let c = d.first, c != table.delimiter else { return }
            // Повторный разбор текста — тоже не на главном потоке.
            Task {
                let t = await Task.detached(priority: .userInitiated) { try? ProfileCsvImport.table(checked: text, delimiter: c) }.value
                guard let t, delimiter.first == c else { return }
                table = t
                mapping = ProfileCsvField.detectAll(t.headers)
                replan()
            }
        }
        .onDisappear { planTask?.cancel() }
    }

    private func binding(_ i: Int) -> Binding<ProfileCsvField> {
        Binding(get: { i < mapping.count ? mapping[i] : .ignore }, set: { new in
            guard i < mapping.count else { return }
            // Одно поле — один столбец: прежний столбец с этим полем становится «не загружать».
            // «В заметку» можно выбрать для нескольких столбцов.
            if new != .ignore, new != .toNote, let old = mapping.firstIndex(of: new), old != i { mapping[old] = .ignore }
            mapping[i] = new
        })
    }

    /// Ячейка для предпросмотра: пароли, ключи и ссылки с доступом скрыты, куки — коротко.
    private func preview(_ row: [String], _ i: Int) -> String {
        ProfileCsvPreview.cell(row, i, mapping: mapping, headers: table.headers)
    }

    /// Таблица больше — план считается не на главном потоке.
    static let syncPlanRows = 500

    /// Пересчитать план. Небольшая таблица — сразу; большая — в стороне: каждая смена столбца заново проходит все
    /// строки и разбирает куки, окно при этом должно отвечать. Прежний пересчёт отменяется, берётся только последний.
    private func replan() {
        planTask?.cancel()
        generation += 1
        let me = generation, table = table, mapping = mapping, existing = existing
        let current = updateMode ? current : nil
        let work: @Sendable () -> ProfileCsvPreview.Plans = { ProfileCsvPreview.plans(table, mapping: mapping, existing: existing, current: current) }
        guard table.rows.count > Self.syncPlanRows else { planning = false; take(work()); return }
        planning = true
        planTask = Task {
            let result = await Task.detached(priority: .userInitiated, operation: work).value
            guard !Task.isCancelled, me == generation else { return }
            take(result)
            planning = false
        }
    }

    private func take(_ r: ProfileCsvPreview.Plans) {
        repeats = r.all.rows.count - r.fresh.rows.count
        plan = skipExisting ? r.fresh : r.all
        if let u = r.update { updatePlan = u }
    }

    /// «Было → стало» по профилям, которые изменятся (первые `previewProfiles`), и счёт остальных.
    private var updatePreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Будет обновлено профилей: \(updatePlan.updates.count) · без изменений: \(updatePlan.same) · не найдено: \(updatePlan.notFound.count)")
                .fontWeight(.medium).monospacedDigit()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(updatePlan.updates.prefix(Self.previewProfiles), id: \.profile) { u in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: u.name).font(.caption.bold())
                            ForEach(Array(u.changes.enumerated()), id: \.offset) { _, c in
                                Text(verbatim: "\(c.title): \(c.before) → \(c.after)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    if updatePlan.updates.count > Self.previewProfiles {
                        Text("…и ещё профилей: \(updatePlan.updates.count - Self.previewProfiles)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            if !updatePlan.notFound.isEmpty {
                Text("Профиля с таким названием нет, строки пропущены: \(ProfileCsvImport.lineList(updatePlan.notFound))").font(.caption).foregroundStyle(.orange)
            }
            if !updatePlan.ambiguous.isEmpty {
                Text("Профилей с таким названием несколько, строки пропущены: \(ProfileCsvImport.lineList(updatePlan.ambiguous))").font(.caption).foregroundStyle(.orange)
            }
            Text("Пустые ячейки ничего не меняют. Куки, устройство и стартовая страница при обновлении не трогаются. Перед записью — вопрос; потом можно вернуть.")
                .font(.caption).foregroundStyle(.secondary).summaryLineText()
        }
    }

    private func runUpdate() {
        guard ProfileCsvImport.confirmUpdate(updatePlan.updates.count) else { return }
        let (changed, proxyFailed) = ProfileCsvImport.applyUpdatesChecked(updatePlan, model: ProfilesWindow.model)
        done(changed)
        if changed.isEmpty { Toast.showError(String(localized: "Ничего не обновлено"), details: String(localized: "База не приняла правку или профилей уже нет."), in: ControlCenter.window) }
        else if !proxyFailed.isEmpty {
            Toast.showError(String(localized: "Обновлено не всё: прокси не сохранился"), details: ProfileCsvImport.proxyFailedText(proxyFailed), in: ControlCenter.window)
        }
    }

    private func run() async {
        busy = true
        progress = String(localized: "Создание профилей…")
        await Task.yield()
        let out = ProfileCsvImport.apply(plan)
        var loaded: Int?
        if !out.cookieJobs.isEmpty {
            loaded = await ProfileCsvImport.importCookies(out.cookieJobs) { n, total in progress = String(localized: "Загрузка куки: \(n) из \(total)") }
        }
        let (title, info) = ProfileCsvImport.summary(out, cookiesLoaded: loaded)
        busy = false
        done(out.created)
        // Итог — плашкой на пульте (новые профили уже выделены), подробности — по кнопке.
        let w = ControlCenter.window
        if out.failed || out.created.isEmpty { Toast.showError(title, details: info, in: w) }
        else if info.isEmpty { Toast.show(verbatim: title, in: w) }
        else {
            Toast.show(verbatim: title, in: w, action: Toast.Action(String(localized: "Подробнее")) {
                let a = NSAlert(); a.messageText = title; a.informativeText = info; a.runModal()
            })
        }
    }
}

/// Слова и расчёты листа импорта таблицы — отдельно от окна, чтобы их можно было проверить без него.
enum ProfileCsvPreview {
    static let dots = "••••••"

    /// Планы листа одним расчётом: все строки, без уже существующих профилей и (в режиме обновления) «было → стало».
    struct Plans: Sendable {
        var all: ProfileCsvImport.Plan
        var fresh: ProfileCsvImport.Plan
        var update: ProfileCsvImport.UpdatePlan?
    }

    static func plans(_ table: ProfileCsvImport.Table, mapping: [ProfileCsvField], existing: [ProfileCsvImport.Existing],
                      current: [ProfileCsvImport.Current]?) -> Plans {
        let all = ProfileCsvImport.plan(table, mapping: mapping)
        return Plans(all: all, fresh: ProfileCsvImport.skippingExisting(all, existing), update: current.map { ProfileCsvImport.updates(all, $0) })
    }

    /// Ячейка предпросмотра. Открытым текстом в окно не попадают: пароль прокси; логин и пароль внутри строки прокси
    /// (в том числе когда вся строка лежит в столбце «Адрес прокси»); ссылка смены адреса (в ней ключ доступа
    /// у поставщика) — от неё остаётся только сайт; столбцы, чей заголовок похож на секрет («Пароль», «TOTP»),
    /// пока они не загружаются или идут в заметку; логин с паролем внутри любого адреса («https://имя:пароль@сайт»).
    static func cell(_ row: [String], _ i: Int, mapping: [ProfileCsvField], headers: [String]) -> String {
        let v = i < row.count ? row[i] : ""
        let field = i < mapping.count ? mapping[i] : .ignore
        guard !v.isEmpty else { return "" }
        switch field {
        case .proxyPassword: return dots
        case .proxy, .proxyHost:
            if field == .proxyHost, ProxyParser.validHost(v) { return v }
            // Тип — из столбца «Тип прокси», если он есть (AdsPower пишет тип отдельно от адреса).
            let typeCol = mapping.firstIndex(of: .proxyType)
            let typed = typeCol.flatMap { $0 < row.count ? ProfileCsvImport.proxyType(row[$0]) : nil } ?? nil
            if v == ProfileJsonImport.lostProxy { return String(localized: "нет в файле") }
            guard let p = ProxyParser.parse(v, defaultProtocol: typed ?? .http) else { return String(localized: "не распознан") }
            return "\(p.proto.rawValue) \(p.host):\(p.port)" + (p.username.isEmpty ? "" : " · \(p.username)")
        case .proxyChangeURL: return linkSite(v)
        case .cookies: return String(localized: "куки: \(v.count) знаков")
        case .ignore, .toNote:
            if i < headers.count, ProfileCsvField.looksSecret(headers[i]) { return dots }
            return withoutCredentials(v)
        default: return withoutCredentials(v)
        }
    }

    /// От ссылки — только «https://сайт/…»: путь и параметры ссылки смены адреса — ключ к прокси.
    static func linkSite(_ link: String) -> String {
        let t = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme, let host = u.host else { return dots }
        return "\(scheme)://\(host)/…"
    }

    /// Текст ячейки одной строкой; «схема://имя:пароль@сайт» в нём — без имени и пароля.
    static func withoutCredentials(_ value: String) -> String {
        let one = value.replacingOccurrences(of: "\n", with: " ")
        guard one.contains("://"), one.contains("@") else { return one }
        return one.replacingOccurrences(of: #"(?<=://)[^/\s@]+@"#, with: "•••@", options: .regularExpression)
    }
}
