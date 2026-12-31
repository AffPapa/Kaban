// Разделы пульта «Документы» и «Таблицы»: один список с параметром типа (создать, открыть, найти, перетащить)
// и открытый документ на весь раздел.
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Слова

enum DocWords {
    /// Что за документ — словом для человека.
    static func kind(_ c: DocCard) -> String {
        switch c.kind {
        case .sheet: return String(localized: "Таблица")
        case .text: return String(localized: "Текст")
        case .file:
            return switch c.ext {
            case "pdf": "PDF"
            case "xls", "xlsx", "numbers", "csv", "tsv", "ods": String(localized: "Таблица, только просмотр")
            case "pages", "docx": String(localized: "Текст, только просмотр")
            case "pptx", "key": String(localized: "Презентация")
            default: String(localized: "Картинка")
            }
        }
    }

    static func symbol(_ c: DocCard) -> String {
        switch c.kind {
        case .sheet: "tablecells"
        case .text: "doc.text"
        case .file: ["pdf": "doc.richtext", "xls": "tablecells", "xlsx": "tablecells", "numbers": "tablecells", "csv": "tablecells", "tsv": "tablecells", "ods": "tablecells", "pages": "doc.text", "docx": "doc.text", "pptx": "play.rectangle", "key": "play.rectangle"][c.ext] ?? "photo"
        }
    }

    static func why(_ r: DocRefusal) -> String {
        switch r {
        case .web: String(localized: "внутри страница, письмо или рисунок со ссылками. При показе такой файл сам обращается к сайтам и выдал бы ваш настоящий адрес, поэтому Kaban его не открывает")
        case .program: String(localized: "это программа, а не документ")
        case .archive: String(localized: "это архив. Распакуйте его в Finder и откройте нужный файл")
        case .unknown: String(localized: "такие файлы Kaban не открывает")
        case .mismatch: String(localized: "внутри не то, что обещает расширение файла")
        case .tooBig: String(localized: "файл слишком большой")
        case .unreadable: String(localized: "файл не удалось прочитать: он перемещён или к нему нет доступа")
        case .damaged: String(localized: "файл повреждён")
        case .unsupported: String(localized: "этот вид файла Kaban пока не умеет править")
        case .password: String(localized: "файл закрыт паролем. Снимите пароль в программе, где он сделан, и откройте снова")
        case .tooMany: String(localized: "в разделе уже \(DocLimit.count) документов — удалите лишние")
        case .locked: String(localized: "Kaban заперт")
        case .disk: String(localized: "не удалось записать на диск. Проверьте, есть ли свободное место")
        }
    }

    static func output(_ o: DocOutput, _ c: DocCard) -> String {
        guard case .format(let e) = o else { return String(localized: "Исходный файл без изменений (.\(c.ext))") }
        return switch e {
        case "xlsx": String(localized: "Таблица Excel (.xlsx)")
        case "csv": String(localized: "Таблица CSV (.csv)")
        case "docx": String(localized: "Документ Word (.docx)")
        case "rtf": String(localized: "Текст с оформлением (.rtf)")
        case "pdf": "PDF (.pdf)"
        case "txt": String(localized: "Простой текст (.txt)")
        default: "." + e
        }
    }

    static func failure(_ e: Error) -> String {
        switch e {
        case DocStoreError.locked: String(localized: "Kaban заперт.")
        case DocStoreError.tooMany: String(localized: "В разделе уже \(DocLimit.count) документов — удалите лишние.")
        case DocFileError.unsupported: String(localized: "Сохранять в этом виде Kaban пока не умеет.")
        case DocFileError.tooBig: String(localized: "Документ слишком большой для этого вида файла.")
        default: String(localized: "Не удалось записать на диск. Проверьте, есть ли свободное место.")
        }
    }

    // MARK: Пустой раздел

    static var newSheet: String { String(localized: "Новая таблица") }
    static var newText: String { String(localized: "Новый текст") }
    static var openFile: String { String(localized: "Открыть файл…") }
    /// Одна строка пустого раздела: какие файлы открываются и что берётся копия.
    static var emptyNote: String {
        String(localized: "Открываются файлы Excel, Word, CSV, PDF и картинки: нажмите «Открыть файл…» или перетащите файл сюда. Kaban берёт копию — ваш файл не меняется.")
    }

    // MARK: Копия, сохранность, потери

    /// Документ взят из файла и правится в Kaban: у названия стоит подпись, что это копия.
    static func isCopy(_ c: DocCard) -> Bool { c.kind != .file && !c.ext.isEmpty }
    static var copyNote: String { String(localized: "Копия в Kaban · файл на Mac не меняется") }
    static var saved: String { String(localized: "Сохранено в Kaban") }
    /// ⌘S на повреждённой копии: «Сохранено» было бы неправдой.
    static func brokenNotSaved(_ c: DocCard) -> String {
        c.ext.isEmpty ? String(localized: "Документ не читается: сохранять нечего.")
            : String(localized: "Документ не читается: сохранять нечего. Исходный файл можно получить через «Сохранить как…».")
    }

    /// Слово о сохранности рядом с названием. О сбое записи здесь молчим: о нём говорит полоса ниже.
    /// `readable: false` — копия повреждена или ещё читается: «Сохранено» о ней не говорим.
    static func status(_ c: DocCard, dirty: Bool, failed: Bool, saving: Bool, readable: Bool = true) -> String? {
        if c.kind == .file { return String(localized: "Только просмотр") }
        guard readable else { return nil }
        if saving || (dirty && !failed) { return String(localized: "Сохраняется…") }
        return failed ? nil : saved
    }

    /// Что сказать после ⌘S. У документа из файла первый раз добавляется, что сам файл не тронут и как его получить.
    static func savedNow(_ c: DocCard, first: Bool) -> String {
        isCopy(c) && first ? String(localized: "Сохранено в Kaban. Файл на Mac не изменился: чтобы получить файл, нажмите ⌥⇧⌘S — «Сохранить как…».") : saved
    }

    /// Короткая строка полосы о потерях: первые два пункта и сколько ещё. Целиком — по кнопке «Что именно».
    static func lossSummary(_ items: [String]) -> String {
        let head = items.prefix(2).joined(separator: ", ")
        return items.count > 2 ? String(localized: "Из файла не перенеслось: \(head) и ещё \(items.count - 2). Исходный файл цел.")
            : String(localized: "Из файла не перенеслось: \(head). Исходный файл цел.")
    }

    /// Вопрос перед записью в файл: сначала то, чего в файле не будет из-за чтения, потом — из-за вида файла.
    static func saveQuestion(_ q: DocSaveQuestion) -> String {
        let write = q.write.joined(separator: ", ")
        guard !q.read.isEmpty else { return String(localized: "В этом виде файла не сохранится: \(write). В самом документе Kaban всё останется.") }
        var parts = [String(localized: "В новом файле не будет: \(q.read.joined(separator: ", ")). Kaban не перенёс это из исходного файла при открытии.")]
        if !q.write.isEmpty { parts.append(String(localized: "Ещё в этом виде файла не сохранится: \(write).")) }
        parts.append(String(localized: "Исходный файл цел, его отдаёт «Сохранить как…» → «Исходный файл без изменений». Не сохраняйте новый файл поверх исходного."))
        return parts.joined(separator: " ")
    }

    /// Почему файл только показывается и что сделать, чтобы его править. nil — объяснять нечего (PDF, картинка).
    static func viewOnlyHint(_ c: DocCard) -> String? {
        guard c.kind == .file else { return nil }
        return switch c.ext {
        case "xls": String(localized: "Старый файл Excel (.xls) Kaban только показывает. Щелчки внутри просмотра не работают, листы не переключаются: может быть виден только первый лист. Чтобы править, сохраните файл в Excel как .xlsx и откройте его в Kaban.")
        case "numbers": String(localized: "Файл Numbers Kaban только показывает. Щелчки внутри просмотра не работают, листы не переключаются: может быть виден только первый лист. Чтобы править, в Numbers выберите «Файл» → «Экспортировать в» → «Excel» и откройте полученный .xlsx в Kaban.")
        case "pages": String(localized: "Файл Pages Kaban только показывает, щелчки внутри просмотра не работают. Чтобы править, в Pages выберите «Файл» → «Экспортировать в» → «Word» и откройте полученный .docx в Kaban.")
        case "xlsx": String(localized: "Эта таблица открыта только для просмотра. Щелчки внутри просмотра не работают, листы не переключаются: может быть виден только первый лист.")
        case "docx": String(localized: "Этот текст открыт только для просмотра: щелчки внутри просмотра не работают.")
        case "pptx", "key": String(localized: "Презентации Kaban только показывает: щелчки внутри просмотра не работают, листайте прокруткой.")
        default: nil
        }
    }
}

// MARK: - Состояние раздела

@MainActor
final class DocumentsModel: ObservableObject {
    static let shared = DocumentsModel()
    let store: DocStore
    @Published private(set) var opened: DocOpen? { didSet { watchOpened() } }
    private var contentWatch: AnyCancellable?
    /// Про какие документы после ⌘S уже сказано, что файл на Mac не тронут.
    private var toldAboutFile: Set<UUID> = []
    @Published var query = ""
    /// Какой тип отдаёт `shown`: все, документы или таблицы. Разделы пульта его не читают — у каждого свой тип
    /// (`shown(_:)`); остался для общих списков и запоминается, как раньше.
    @Published var filter: DocFilter = DocShelf.savedFilter() { didSet { if filter != oldValue { UserDefaults.standard.set(filter.rawValue, forKey: DocShelf.filterKey) } } }
    /// Порядок списка. Выбор запоминается.
    @Published var sort: DocSort = DocShelf.savedSort() { didSet { if sort != oldValue { UserDefaults.standard.set(sort.rawValue, forKey: DocShelf.sortKey) } } }
    /// Вид раздела: список или карточки с предпросмотром. Выбор запоминается.
    @Published var layout: DocLayout = DocShelf.savedLayout() { didSet { if layout != oldValue { UserDefaults.standard.set(layout.rawValue, forKey: DocShelf.layoutKey) } } }
    /// Миниатюры для карточек.
    let thumbs: DocThumbs
    /// Когда документ появился в Kaban: дата его папки. Спрашивается у диска один раз.
    private var born: [UUID: Date] = [:]
    @Published var selection: UUID?
    @Published private(set) var importing = false
    /// Идёт запись файла наружу: большая таблица пишется секунды.
    @Published private(set) var saving = false
    private var intake: Task<DocStore.Report, Never>?
    /// Файлы, которые принесли, пока читались предыдущие: берутся следом, а не пропадают молча.
    private var waiting: [(urls: [URL], previewOnly: Bool)] = []
    @Published var refused: [DocRefused] = []
    @Published var skipped = 0
    @Published var renaming: DocCard?
    @Published var newTitle = ""

    init(store: DocStore = .shared, thumbs: DocThumbs? = nil) {
        self.store = store
        self.thumbs = thumbs ?? (store === DocStore.shared ? .shared : DocThumbs(store: store))
    }

    private var window: NSWindow? { ControlCenter.window }

    /// Меню «Таблица» стоит в главном меню, только пока в разделе открыта таблица (она дочитывается не сразу).
    private func watchOpened() {
        guard self === Self.shared else { return }
        contentWatch = opened?.$content.sink { c in
            if case .sheet = c { DocTableMenu.set(shown: true) } else { DocTableMenu.set(shown: false) }
        }
        if opened == nil { DocTableMenu.set(shown: false) }
    }

    /// Сведения об открытом документе: от них зависят пункты «Файла».
    var openCard: DocCard? { opened.flatMap { store.card($0.id) } }

    /// Чем сказать о сохранении (в проверках подменяется).
    static var announce: @MainActor (String, Bool, NSWindow?) -> Void = { text, bad, window in Toast.show(verbatim: text, in: window, isError: bad) }

    /// ⌘S: записать открытую таблицу или текст сразу и сказать об этом. Файл на Mac при этом не меняется.
    func saveNow() {
        settleTitle()
        guard let d = opened, let c = store.card(d.id), c.kind != .file else { return }
        guard !d.isBroken else { Self.announce(DocWords.brokenNotSaved(c), true, window); return }
        d.saveNow { [weak self] ok in
            guard let self else { return }
            let text = ok ? DocWords.savedNow(c, first: self.toldAboutFile.insert(c.id).inserted)
                : String(localized: "Не сохранено: диск заполнен или недоступен. Kaban повторит запись сам.")
            Self.announce(text, !ok, self.window)
        }
    }

    /// Название, которое человек набрал, но не подтвердил: живёт здесь, а не на странице — страница исчезает при
    /// запирании, и набранное пропадало. Kaban заперт — ждёт отпирания.
    private(set) var titleDraft: (id: UUID, text: String)?
    func draftTitle(_ id: UUID, _ text: String) { titleDraft = !store.isLocked() && store.card(id)?.title == text ? nil : (id, text) }
    /// Записать набранное название. false — записать не вышло (о сбое сказано); пустое и запертое — не сбой.
    @discardableResult
    func settleTitle() -> Bool {
        guard let t = titleDraft, !store.isLocked() else { return true }
        titleDraft = nil
        return rename(t.id, t.text)
    }

    /// Чем сказать, что сведения документа не записались (в проверках подменяется).
    static var complain: @MainActor (String, NSWindow?) -> Void = { text, window in Toast.show(verbatim: text, in: window, isError: true) }

    /// Переименовать и сказать, если на диск не легло: иначе после перезапуска вернулось бы старое название.
    @discardableResult
    func rename(_ id: UUID, _ title: String) -> Bool {
        guard let c = store.card(id) else { return true }
        let ok = store.rename(id, title)
        if !ok, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, store.card(id)?.title == c.title {
            Self.complain(String(localized: "Название не сохранено: диск заполнен или недоступен."), window)
        }
        return ok
    }

    func setPinned(_ id: UUID, _ on: Bool) {
        if !store.setPinned(id, on), store.card(id) != nil {
            Self.complain(String(localized: "Не получилось закрепить документ: диск заполнен или недоступен."), window)
        }
    }

    /// ⌥⇧⌘S: окно «Сохранить как…» в том виде, из которого документ пришёл (свой — .xlsx или .docx).
    func saveAs() {
        guard !saving, let c = openCard, let o = store.defaultOutput(c) else { return }
        save(c, o)
    }

    func duplicate(_ id: UUID) {
        do { selection = try store.duplicate(id) } catch { Toast.show(verbatim: DocWords.failure(error), in: window, isError: true) }
    }

    /// Список по выбранному типу (`filter`).
    var shown: [DocCard] { shown(filter.group) }

    /// Список раздела: его тип (nil — все), поиск внутри него, выбранный порядок.
    func shown(_ group: DocGroup?) -> [DocCard] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var all = store.list()
        if let g = group { all = all.filter { DocGroup.of($0) == g } }
        if !q.isEmpty { all = all.filter { $0.title.localizedStandardContains(q) || $0.ext.localizedStandardContains(q) || DocWords.kind($0).localizedStandardContains(q) } }
        return sort == .modified ? all : DocShelf.sorted(all, by: sort) { self.created($0) }
    }

    /// Сколько документов выбранного типа всего, без поиска: по нему видно, пуст тип или ничего не нашлось.
    func count(_ f: DocFilter) -> Int {
        guard let g = f.group else { return store.list().count }
        return store.list().count { DocGroup.of($0) == g }
    }

    func created(_ c: DocCard) -> Date? {
        if let d = born[c.id] { return d }
        let d = (try? store.folder(c.id).resourceValues(forKeys: [.creationDateKey]))?.creationDate
        if let d { born[c.id] = d }
        return d
    }

    func open(_ id: UUID) {
        guard opened?.id != id else { follow(id); return }
        close()
        opened = store.open(id)
        if opened != nil { selection = id; follow(id) }
    }

    /// Открытый документ виден только в разделе своего типа. Открыли из соседнего («Открыть файл…» с таблицей
    /// в «Документах», копия версии, перетащенный файл) — пульт переходит в нужный, иначе документ открылся бы не на виду.
    private func follow(_ id: UUID) {
        guard self === Self.shared, let c = store.card(id), let here = ControlCenter.model.pane.docGroup else { return }
        let g = DocGroup.of(c)
        if g != here { ControlCenter.model.go(g.pane) }
    }

    /// Открытый документ, если пульт стоит на разделе его типа: только он на экране.
    var openedHere: DocOpen? {
        guard let d = opened, let c = store.card(d.id), ControlCenter.model.pane.docGroup == DocGroup.of(c) else { return nil }
        return d
    }

    /// Показать документ в разделе его типа и открыть (⌘K, «Главная», закреплённое в меню, заметка, ставшая документом).
    func reveal(_ id: UUID) {
        guard let c = store.card(id) else { AppFocus.beep(); return }
        ControlCenter.show(DocGroup.of(c).section)
        open(id)
    }

    /// Создать в разделе нужного типа («+ Создать» на «Главной»).
    func createShown(_ kind: DocKind) {
        ControlCenter.show(kind == .sheet ? .sheets : .documents)
        create(kind)
    }

    /// Несколько файлов не открываются, а ложатся в списки. Те, что легли в соседний раздел, не пропадают молча.
    static var tellMoved: @MainActor (String, NSWindow?) -> Void = { text, window in Toast.show(verbatim: text, in: window) }
    private func tellElsewhere(_ added: [UUID]) {
        guard self === Self.shared, let here = ControlCenter.model.pane.docGroup else { return }
        let there: DocGroup = here == .sheets ? .docs : .sheets
        let n = added.count { id in store.card(id).map { DocGroup.of($0) == there } ?? false }
        guard n > 0 else { return }
        Self.tellMoved(there == .sheets ? String(localized: "Таблицы из этих файлов — в разделе «Таблицы»: \(n)")
                       : String(localized: "Тексты и файлы — в разделе «Документы»: \(n)"), window)
    }
    func close() {
        guard let d = opened else { return }
        opened = nil
        store.close(d)
    }

    func create(_ kind: DocKind) {
        do { open(try store.create(kind)) } catch { Toast.show(verbatim: DocWords.failure(error), in: window, isError: true) }
    }

    /// Окно выбора файлов (в проверках подменяется).
    static var pickFiles: @MainActor (NSWindow?, @escaping @MainActor ([URL]) -> Void) -> Void = { window, done in
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.message = String(localized: "Таблицы, тексты, PDF, картинки и презентации. Kaban возьмёт копию, сам файл не изменится.")
        run(p, window) { done(p.urls) }
    }
    static var pickPlace: @MainActor (String, String, NSWindow?, @escaping @MainActor (URL) -> Void) -> Void = { name, ext, window, done in
        let p = NSSavePanel()
        p.nameFieldStringValue = name + "." + ext
        if let t = UTType(filenameExtension: ext) { p.allowedContentTypes = [t] }
        p.canCreateDirectories = true
        run(p, window) { if let u = p.url { done(u) } }
    }
    static var pickFolder: @MainActor (NSWindow?, @escaping @MainActor (URL) -> Void) -> Void = { window, done in
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.message = String(localized: "Куда выгрузить документы: внутри будет создана новая папка")
        p.prompt = String(localized: "Выгрузить")
        run(p, window) { if let u = p.url { done(u) } }
    }
    private static func run(_ p: NSSavePanel, _ window: NSWindow?, _ ok: @escaping @MainActor () -> Void) {
        let done: (NSApplication.ModalResponse) -> Void = { r in MainActor.assumeIsolated { if r == .OK { ok() } } }
        if let window { p.beginSheetModal(for: window, completionHandler: done) } else { p.begin(completionHandler: done) }
    }

    func openFiles() { Self.pickFiles(window) { urls in Task { await self.take(urls) } } }

    /// Взять файлы. Один открывается сразу, несколько — остаются в списке. Неоткрытые — полосой с причиной.
    func take(_ urls: [URL], previewOnly: Bool = false) async {
        guard !urls.isEmpty else { return }
        guard !importing else { waiting.append((urls, previewOnly)); return }
        importing = true
        var next: (urls: [URL], previewOnly: Bool)? = (urls, previewOnly), skippedAll = 0
        while let batch = next {
            refused.removeAll { r in batch.urls.contains(r.url) }
            let job = Task { await store.importFiles(batch.urls, previewOnly: batch.previewOnly) }
            intake = job
            let r = await job.value
            intake = nil
            refused += r.refused
            skippedAll += r.skipped
            skipped = skippedAll
            if let one = r.added.last { selection = one }
            next = waiting.isEmpty ? nil : waiting.removeFirst()
            guard next == nil else { continue }
            importing = false
            if batch.urls.count == 1, let one = r.added.first { open(one) } else { tellElsewhere(r.added) }
        }
    }

    /// «Отменить» во время чтения: недочитанное не остаётся ни в списке, ни на диске; ждавшие очереди файлы не берутся.
    func cancelIntake() {
        waiting = []
        intake?.cancel()
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty, !store.isLocked() else { return false }
        Task {
            var urls: [URL] = []
            for p in files {
                let u: URL? = await withCheckedContinuation { done in _ = p.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) } }
                if let u { urls.append(u) }
            }
            await take(urls)
        }
        return true
    }

    func askRename(_ c: DocCard) { (newTitle, renaming) = (c.title, c) }

    func delete(_ id: UUID) {
        do {
            let c = try store.delete(id)
            if opened?.id == id { opened = nil }
            thumbs.forget(id)   // миниатюра удалённого не остаётся; вернут — построится заново
            Self.offerRestore(c, store, in: window, until: UndoCenter.now().addingTimeInterval(DocStore.undoSeconds), String(localized: "«\(c.title)» удалён"))
        } catch { Toast.show(verbatim: String(localized: "Документ не удалось переместить в корзину. Проверьте свободное место на диске."), in: window, isError: true) }
    }

    /// «Вернуть» говорит, что вышло на самом деле. Не вернулось — возврат предлагается снова, пока не вышел срок:
    /// документ всё это время лежит в скрытой папке.
    private static func offerRestore(_ c: DocCard, _ store: DocStore, in window: NSWindow?, until: Date, _ message: String) {
        let ticket = UndoCenter.offerReporting(message, actionName: String(localized: "удаление документа"), in: window, lifetime: max(1, until.timeIntervalSince(UndoCenter.now()))) {
            if store.restore(c) { return .restored }
            let words = restoreFailure(c.title, limit: store.restoreBlockedByLimit)
            guard until.timeIntervalSince(UndoCenter.now()) > 1 else { return .failed(words.final) }
            offerRestore(c, store, in: window, until: until, words.again)
            return .handled
        }
        store.trackRestore(ticket, for: c.id)
    }

    /// Что сказать, когда «Вернуть» не вышло: упёрлись в предел числа документов — так и говорим, а не про диск.
    static func restoreFailure(_ title: String, limit: Bool) -> (final: String, again: String) {
        if limit {
            let why = DocWords.failure(DocStoreError.tooMany)
            return (why, String(localized: "«\(title)» не возвращён. \(why)"))
        }
        return (String(localized: "Документ не возвращён: диск заполнен или недоступен."),
                String(localized: "«\(title)» не возвращён: диск заполнен или недоступен. Попробуйте ещё раз."))
    }

    /// Согласие на то, что в новом файле будет не всё (в проверках подменяется): и потери вида файла, и то, что
    /// не перенеслось ещё при открытии.
    static var agree: @MainActor (DocSaveQuestion) -> Bool = { q in
        NSAlert.ask(q.read.isEmpty ? String(localized: "Сохранить не всё?") : String(localized: "В новом файле будет не всё"),
                    DocWords.saveQuestion(q), yes: String(localized: "Сохранить"))
    }

    /// Вторая выгрузка, пока идёт первая, не пропадает молча: человеку сказано до окна выбора места.
    private func busy() -> Bool {
        guard saving else { return false }
        Self.complain(String(localized: "Сейчас сохраняется другой документ. Дождитесь конца и повторите."), window)
        return true
    }

    func save(_ c: DocCard, _ o: DocOutput) {
        guard !busy() else { return }
        Self.pickPlace(store.suggestedName(c, o), store.fileExtension(o, c), window) { url in Task { await self.write(c, o, to: url) } }
    }

    func write(_ c: DocCard, _ o: DocOutput, to url: URL) async {
        guard !busy() else { return }
        saving = true
        defer { saving = false }
        do {
            if try await store.export(c, o, to: url, ask: Self.agree) { Toast.showSaved(String(localized: "Документ сохранён в файл"), files: [url], in: window) }
        } catch { Toast.show(verbatim: DocWords.failure(error), in: window, isError: true) }
    }

    func exportAll() { if !busy() { Self.pickFolder(window) { url in Task { await self.exportAll(into: url) } } } }

    func exportAll(into parent: URL) async {
        guard !busy() else { return }
        saving = true
        defer { saving = false }
        do {
            let r = try await store.exportAll(into: parent)
            var notes: [String] = []
            if !r.failed.isEmpty { notes.append(String(localized: "Не выгрузились: \(r.failed.joined(separator: ", "))")) }
            if !r.lost.isEmpty { notes.append(String(localized: "Сохранилось не всё:\n\(r.lost.joined(separator: "\n"))")) }
            if notes.isEmpty { Toast.showSaved(String(localized: "Выгружено документов: \(r.count)"), files: [r.folder], in: window) } else {
                Toast.showError(String(localized: "Выгружено документов: \(r.count). Есть замечания"), details: notes.joined(separator: "\n\n"), in: window)
            }
        } catch { Toast.show(verbatim: DocWords.failure(error), in: window, isError: true) }
    }
}

// MARK: - Раздел

struct DocumentsPane: View {
    @ObservedObject var model: DocumentsModel
    @ObservedObject private var store: DocStore

    /// Тип раздела: «Документы» — тексты и файлы, «Таблицы» — таблицы. Список, верх и пустое состояние — общие.
    let group: DocGroup
    init(model: DocumentsModel, group: DocGroup = .docs) { self.model = model; self.group = group; store = model.store }
    var body: some View {
        // Верх списка — в строке окна (`PaneTop`, G6): «+ Создать» и поиск. У открытого документа своя строка
        // (назад, название, «Сохранить как…») — в строку окна он ничего не кладёт.
        // Верх каждого из двух разделов объявлен своей строкой (сторож `WPaneTopK6Tests` ищет её по имени раздела).
        switch group {
        case .docs: content.paneTop(.documents, Self.top(model, .docs))
        case .sheets: content.paneTop(.sheets, Self.top(model, .sheets))
        }
    }

    private var content: some View {
        Group {
            if store.isLocked() {
                EmptyPane("Kaban заперт", "lock", group == .sheets ? "Отоприте Kaban, чтобы увидеть таблицы." : "Отоприте Kaban, чтобы увидеть документы.") {}
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let d = model.opened, let c = store.card(d.id), DocGroup.of(c) == group {
                // Открытый документ занимает раздел своего типа; в соседнем остаётся список.
                DocumentPage(model: model, open: d, card: c).id(d.id)
            } else {
                DocumentsList(model: model, store: store, group: group)
            }
        }
    }

    /// Что «Документы» кладут в строку окна: поиск и «+ Создать» (таблица, текст, файл с Mac). «Выгрузить все…» — в строке
    /// переключателей раздела: отдельная кнопка «…» ради одного редкого действия — ещё 20–40 мс при входе (замер G6).
    static func top(_ model: DocumentsModel, _ group: DocGroup = .docs) -> PaneTop {
        let store = model.store
        if store.isLocked() { return .none }
        if let d = model.opened, let c = store.card(d.id), DocGroup.of(c) == group { return .none }
        // «+ Документ» создаёт текст, «+ Таблица» — таблицу; стрелка рядом — ещё и файл с Mac.
        let sheets = group == .sheets
        let create = PaneTop.Create.split(sheets ? String(localized: "Таблица") : String(localized: "Документ"),
                                          help: sheets ? String(localized: "Новая таблица или файл с этого Mac") : String(localized: "Новый текст или файл с этого Mac"),
                                          action: { model.create(group.kind) }) {
            PaneTop.menu([
                sheets ? .item(DocWords.newSheet, symbol: "tablecells") { model.create(.sheet) } : .item(DocWords.newText, symbol: "doc.text") { model.create(.text) },
                .separator,
                .item(DocWords.openFile, symbol: "folder", enabled: !model.importing) { model.openFiles() },
            ])
        }
        let search = PaneTop.Search(Binding(get: { model.query }, set: { model.query = $0 }),
                                    prompt: sheets ? String(localized: "Поиск в таблицах") : String(localized: "Поиск в документах"))
        return PaneTop(search: search, create: create)
    }
}

private struct DocumentsList: View {
    @ObservedObject var model: DocumentsModel
    @ObservedObject var store: DocStore
    let group: DocGroup
    @State private var dropping = false

    var body: some View {
        let shown = model.shown(group), empty = model.count(group.filter) == 0
        VStack(spacing: 0) {
            if !empty {
                // Название, поиск и «+ Создать» — в строке окна; в разделе — одна строка переключателей и «Выгрузить все…».
                DocumentsKindBar(model: model)
                    .padding(.horizontal, DocCardGrid.padding).padding(.vertical, 8)
                Divider()
            }
            DocumentsNotices(model: model, store: store)
            if model.importing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Открываем файл…")
                    Button("Отменить") { model.cancelIntake() }.controlSize(.small)
                }
                .padding(8)
            } else if model.saving { ProgressView("Сохраняется…").controlSize(.small).padding(8) }
            if empty, group == .sheets {
                EmptyPane("Таблиц пока нет", "tablecells", "Создайте новую таблицу или откройте готовую: файлы Excel, CSV и Numbers.") {
                    // Кнопки столбиком, одной ширины, по центру: так ровно при любой ширине раздела.
                    DocumentButtonColumn {
                        DocumentButtons(model: model, wide: true, only: [.sheet, .file])
                        DocTrashButton(model: model, compact: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if empty {
                EmptyPane("Документов пока нет", "doc.text", "Создайте текст или откройте файл Word, PDF или картинку. Таблицы — в разделе «Таблицы».") {
                    DocumentButtonColumn {
                        DocumentButtons(model: model, wide: true, only: [.text, .file])
                        DocTrashButton(model: model, compact: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: model.query).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.layout == .cards {
                DocumentCards(model: model, store: store, shown: shown, plain: true)
            } else {
                List(selection: $model.selection) {
ForEach(shown) { c in DocumentRow(model: model, card: c, selected: model.selection == c.id) }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let c = store.card(id) { DocumentMenu(model: model, card: c) }
                } primaryAction: { ids in
                    if let id = ids.first { model.open(id) }
                }
                .onKeyPress(.return) {
                    guard let id = model.selection else { return .ignored }
                    model.open(id)
                    return .handled
                }
                .onDeleteCommand { if let id = model.selection { model.delete(id) } }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { model.drop($0) }
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false) }
        }
        .alert("Название документа", isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.renaming = nil } })) {
            TextField("Название", text: $model.newTitle)
            Button("Переименовать") { if let c = model.renaming { model.rename(c.id, model.newTitle) } }
            Button("Отмена", role: .cancel) {}
        }
    }
}

/// Три главных действия: одни и те же в пустом разделе и над списком.
private struct DocumentButtons: View {
    @ObservedObject var model: DocumentsModel
    /// Кнопка на всю ширину столбика (пустой раздел): все кнопки одной ширины.
    var wide = false
    /// Какие кнопки показать: в пустом типе — только его «Новая…» и «Открыть файл…».
    var only: Set<DocKind> = [.sheet, .text, .file]

    var body: some View {
        if only.contains(.sheet) { Button { model.create(.sheet) } label: { label(DocWords.newSheet, "tablecells") }.leading(wide).fixedSize(horizontal: !wide, vertical: true).help("Создать новую таблицу") }
        if only.contains(.text) { Button { model.create(.text) } label: { label(DocWords.newText, "doc.text") }.leading(wide && !only.contains(.sheet)).fixedSize(horizontal: !wide, vertical: true).help("Создать новый текст") }
        if only.contains(.file) {
            Button { model.openFiles() } label: { label(DocWords.openFile, "folder") }.fixedSize(horizontal: !wide, vertical: true)
                .disabled(model.importing).help("Excel, Word, CSV, PDF, картинки и другие файлы с этого Mac")
        }
    }

    @ViewBuilder private func label(_ title: String, _ symbol: String) -> some View {
        // В столбике значки стоят один под другим, подписи начинаются с одной линии.
        if wide {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
                Text(verbatim: title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

private extension View {
    /// Главная кнопка пустого раздела — одна, первая в столбике (U5): остальные обычные.
    @ViewBuilder func leading(_ on: Bool) -> some View {
        if on { buttonStyle(.borderedProminent) } else { self }
    }
}

/// Столбик кнопок пустого раздела: ширина — по самой длинной, остальные растянуты до неё; сам столбик по центру.
private struct DocumentButtonColumn<B: View>: View {
    @ViewBuilder let buttons: B
    var body: some View {
        VStack(spacing: 8) { buttons }.controlSize(.large).fixedSize()
    }
}

/// Единственная полоса над списком: вид, порядок списка и «Выгрузить все…».
private struct DocumentsKindBar: View {
    @ObservedObject var model: DocumentsModel

    var body: some View {
        HStack(spacing: 8) {
            Picker("Вид раздела", selection: $model.layout) {
                ForEach(DocLayout.allCases) { l in Image(systemName: l.symbol).accessibilityLabel(l.title).help(l.title).tag(l) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Показать документы списком или карточками с предпросмотром")
            Menu {
                Picker("Сортировка", selection: $model.sort) {
                    ForEach(DocSort.allCases) { s in Text(verbatim: s.title).tag(s) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(model.sort.title, systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .help("Порядок списка. Закреплённые всегда сверху")
            .accessibilityLabel("Сортировка")
            DocTrashButton(model: model, compact: true)
            Button("Выгрузить все…") { model.exportAll() }.fixedSize().help("Сохранить все документы файлами в новую папку")
        }
    }
}

/// Полосы над списком: что не открылось и что не записалось.
private struct DocumentsNotices: View {
    @ObservedObject var model: DocumentsModel
    @ObservedObject var store: DocStore

    var body: some View {
        ForEach(store.unsaved) { d in
            strip("exclamationmark.triangle.fill", String(localized: "«\(store.card(d.id)?.title ?? "")» не сохраняется: диск заполнен или недоступен. Правки пока только в памяти.")) {
                Button("Открыть") { model.open(d.id) }
                Button("Записать ещё раз") { d.flush() }
            }
        }
        ForEach(model.refused.prefix(5)) { r in
            strip("xmark.octagon", String(localized: "«\(r.url.lastPathComponent)» не открыт: \(DocWords.why(r.why)).")) {
                if r.preview { Button("Только посмотреть") { Task { await model.take([r.url], previewOnly: true) } } }
                Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
                Button("Понятно") { model.refused.removeAll { $0.id == r.id } }
            }
        }
        if model.refused.count > 5 {
            strip("xmark.octagon", String(localized: "И ещё не открыто файлов: \(model.refused.count - 5).")) { Button("Понятно") { model.refused = [] } }
        }
        if model.skipped > 0 {
            strip("info.circle", String(localized: "За один раз Kaban берёт \(DocLimit.importFiles) файлов. Не взято: \(model.skipped).")) { Button("Понятно") { model.skipped = 0 } }
        }
    }

    private func strip<B: View>(_ symbol: String, _ text: String, @ViewBuilder _ buttons: () -> B) -> some View {
        DocumentStrip(symbol: symbol, text: text, buttons: buttons())
    }
}

private struct DocumentStrip<B: View>: View {
    let symbol: String, text: String
    let buttons: B
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            buttons.fixedSize()
        }
        .barStrip()
        Divider()
    }
}

private struct DocumentRow: View {
    let model: DocumentsModel
    let card: DocCard
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            DocTypeBadge(card: card)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(card.title).lineLimit(1)
                    if card.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Закреплён") }
                }
                Text(verbatim: "\(DocWords.kind(card)) · \(card.modified.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected { Button("Открыть") { model.open(card.id) }.controlSize(.small) }   // двойное нажатие и Ввод — то же
        }
        .padding(.vertical, 4)
    }
}

struct DocumentMenu: View {
    let model: DocumentsModel
    let card: DocCard

    var body: some View {
        Button("Открыть") { model.open(card.id) }
        Button("Переименовать…") { model.askRename(card) }
        Button(card.pinned ? "Открепить" : "Закрепить вверху") { model.setPinned(card.id, !card.pinned) }
        Button("Дублировать") { model.duplicate(card.id) }
        Divider()
        Menu("Сохранить как…") { DocumentSaveItems(model: model, card: card) }
        Divider()
        Button("Удалить") { model.delete(card.id) }
    }
}

private struct DocumentSaveItems: View {
    let model: DocumentsModel
    let card: DocCard
    var body: some View {
        ForEach(model.store.outputs(card), id: \.self) { o in Button(DocWords.output(o, card)) { model.save(card, o) } }
    }
}

// MARK: - Открытый документ

private struct DocumentPage: View {
    @ObservedObject var model: DocumentsModel
    @ObservedObject var open: DocOpen
    let card: DocCard
    @State private var title = ""
    @State private var lossShown = false
    @FocusState private var naming: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.close() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).frame(width: DocBar.cell.width, height: DocBar.cell.height)
                }
                .buttonStyle(.hitBorderless).help("Назад к списку").accessibilityLabel("Назад к списку")
                Image(systemName: DocWords.symbol(card)).font(.system(size: 14))
                    .foregroundStyle(card.kind == .sheet ? Color.green : Color.accentColor).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    TextField("Название", text: $title)
                        .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).focused($naming).accessibilityLabel("Название документа")
                        .onSubmit { naming = false }
                        .onChange(of: naming) { _, on in if !on { commit() } }
                        .onChange(of: title) { _, new in model.draftTitle(card.id, new) }
                        .onAppear {
                            // Название, набранное до запирания, возвращается в поле и дописывается.
                            if let t = model.titleDraft, t.id == card.id { title = t.text; commit() } else { title = card.title }
                        }
                        .onDisappear { commit() }
                    if DocWords.isCopy(card) {
                        // Человек правит копию, а не свой файл: об этом сказано всегда, пока документ открыт.
                        HStack(spacing: 8) {
                            Text(verbatim: DocWords.copyNote).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            if card.loss.isEmpty, !card.fileLoss.isEmpty {
                                Button("Что не перенеслось") { lossShown = true }
                                    .buttonStyle(.hitLink).font(.caption2).fixedSize()
                                    .popover(isPresented: $lossShown, arrowEdge: .bottom) { DocLossDetails(items: card.fileLoss) }
                            }
                        }
                    }
                }
                HStack(spacing: 2) {
                    DocBarButton(card.pinned ? "pin.fill" : "pin", card.pinned ? "Открепить" : "Закрепить вверху", on: card.pinned) { model.setPinned(card.id, !card.pinned) }
                    if card.kind != .file { DocHistoryButton(model: model, card: card) }
                    DocBarButton("plus.square.on.square", "Дублировать") {
                        // Копия снимается с того, что на диске: недописанное сначала записывается.
                        if open.isDirty { open.flush() }
                        model.duplicate(card.id)
                        Toast.show(verbatim: String(localized: "Копия документа — в списке"), in: ControlCenter.window)
                    }
                }
                Menu("Сохранить как…") { DocumentSaveItems(model: model, card: card) }.fixedSize().disabled(model.saving)
            }
            .padding(.horizontal, 12).frame(height: DocBar.head)
            Divider()
            if open.failed {
                DocumentStrip(symbol: "exclamationmark.triangle.fill", text: String(localized: "Правки не сохраняются: диск заполнен или недоступен. Kaban повторяет запись сам. Не выходите из программы или сохраните документ в другое место."),
                              buttons: Button("Записать ещё раз") { open.flush() })
            }
            if model.store.versionIssues.contains(card.id) {
                DocumentStrip(symbol: "exclamationmark.triangle.fill", text: String(localized: "Не удалось сохранить предыдущую версию. Проверьте место на диске и размер документа."),
                              buttons: Button("Понятно") { model.store.acknowledgeVersionIssue(card.id) })
            }
            if !card.loss.isEmpty { DocLossStrip(card: card) { model.store.lossSeen(card.id) } }
            if let hint = DocWords.viewOnlyHint(card) { DocumentStrip(symbol: "info.circle", text: hint, buttons: EmptyView()) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.docSaveStatus, status)
        }
    }

    /// Слово о сохранности для нижней строки редактора.
    private var status: DocSaveStatus? {
        DocWords.status(card, dirty: open.isDirty, failed: open.failed, saving: model.saving, readable: open.isEditable || card.kind == .file).map {
            DocSaveStatus(text: $0, symbol: card.kind == .file ? "eye" : $0 == DocWords.saved ? "checkmark.circle" : "arrow.triangle.2.circlepath", hint: DocWords.viewOnlyHint(card) ?? "")
        }
    }

    private func commit() {
        if title != card.title { model.draftTitle(card.id, title) }
        model.settleTitle()
        title = model.store.card(card.id)?.title ?? title
    }

    @ViewBuilder private var content: some View {
        switch open.content {
        case .loading: ProgressView("Открываем документ…")
        case .sheet(let m): DocSheetEditor(model: m)
        case .text(let m): DocTextEditor(model: m)
        case .file(let url): VStack(spacing: 0) { DocPreview(url: url); Divider(); DocStatusLine() }
        case .broken:
            EmptyPane("Документ не читается", "exclamationmark.triangle", "Его файл внутри Kaban повреждён.") {
                if !card.ext.isEmpty { Button("Сохранить исходный файл…") { model.save(card, .original) } }
            }
        }
    }
}

// MARK: - Что не перенеслось из файла

/// Полоса о потерях при открытии: коротко, в две строки. Полный список — по «Что именно»; «Понятно» прячет полосу,
/// но список остаётся в сведениях документа (`DocCard.fileLoss`).
private struct DocLossStrip: View {
    let card: DocCard
    let seen: () -> Void
    @State private var details = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.orange).accessibilityHidden(true)
            Text(verbatim: DocWords.lossSummary(card.loss)).summaryLineText().textSelection(.enabled)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Что именно") { details = true }
                    .popover(isPresented: $details, arrowEdge: .bottom) { DocLossDetails(items: card.fileLoss.isEmpty ? card.loss : card.fileLoss) }
                Button("Понятно", action: seen)
            }
            .fixedSize()
        }
        .barStrip()
        Divider()
    }
}

/// Весь список того, что не перенеслось, и где взять исходный файл. Длинный список прокручивается.
private struct DocLossDetails: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Из файла не перенеслось").font(.headline)
            if items.count > 12 { ScrollView { list }.frame(height: 220) } else { list }
            Text("Исходный файл сохранён целиком: «Сохранить как…» → «Исходный файл без изменений». Новый файл лучше сохранить рядом, а не поверх исходного.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(width: 340, alignment: .leading)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in Text(verbatim: "• " + item).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}
