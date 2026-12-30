// Редактор заметки: свой `NSTextView` (TextKit 1) поверх общего хранилища текста. Открытая заметка — один
// `NoteDocument` на всю программу: два окна правят один и тот же текст и видят правки друг друга сразу, поэтому
// «кто сохранил последним» не бывает. Сохранение само: через `saveDelay` после правки, при уходе из заметки, при
// запирании и выходе.
import AppKit

@MainActor
final class NoteDocument: NSObject, NSTextStorageDelegate {
    /// Через сколько секунд после правки текст уходит на диск.
    static var saveDelay: TimeInterval = 0.8

    let id: NoteID
    let storage = NSTextStorage()
    let undo = UndoManager()
    /// Редактор, в котором сейчас курсор (строки с курсором показывают знаки разметки).
    weak var focused: NoteTextView?
    fileprivate(set) var users = 0
    private(set) var isDirty = false
    /// Последняя запись не вышла (диск полон, папка недоступна): текст жив в памяти, запись повторится.
    private(set) var failed = false
    /// Рядом сохранена чужая версия этой заметки (её изменили мимо этого окна) — сказать человеку один раз.
    var onKept: ((NoteID) -> Void)?
    private var savedText: String
    /// Последний содержательный текст заметки: с которым её открыли, который писали на диск или который стоял перед
    /// большой заменой (⌘A и пробел). По нему решается, можно ли пустую заметку убрать без «Вернуть», и его «Вернуть» отдаёт.
    private(set) var lastText: String
    private var savedDate: Date?
    private var timer: Timer?
    private var styling = false
    /// Заметку удалили или перенесли: этот текст на диск больше не пишется (иначе запись вернула бы удалённую).
    private var gone = false

    init(id: NoteID, text: String, date: Date?) {
        self.id = id
        savedText = text
        lastText = text
        savedDate = date
        super.init()
        storage.setAttributedString(NSAttributedString(string: text, attributes: NoteLook.base))
        styleAll()
        storage.delegate = self
        undo.levelsOfUndo = 200
    }

    var text: String { storage.string }

    /// Название для плашки «Не удалось сохранить»: первая строка текста.
    var title: String {
        let t = NoteMarkdown.summary(of: String(text.prefix(4096))).title
        return t.isEmpty ? String(localized: "Без названия") : t
    }

    /// Сколько знаков оформляется сразу при открытии; остальное — кусками на следующих витках (длинная заметка не
    /// держит главный поток дольше кадра). Срез одного витка — `sliceSeconds`.
    static var firstChunk = 12_000, chunk = 6_000
    static var sliceSeconds = 0.006
    /// Откуда продолжать оформление; nil — всё оформлено.
    private(set) var pendingStyle: Int?

    func styleAll() {
        pendingStyle = nil
        styleChunks(from: 0, size: Self.firstChunk, timed: false)
    }

    /// Оформить кусок строк с места `location`; с `timed` — и ещё куски, пока не вышло время витка. Остаток — на следующем витке.
    private func styleChunks(from location: Int, size: Int, timed: Bool) {
        let s = storage.mutableString
        let t0 = DispatchTime.now().uptimeNanoseconds
        var at = location
        repeat {
            let r = s.lineRange(for: NSRange(location: at, length: min(size, s.length - at)))
            let before = r.location > 0 && storage.attribute(.noteCodeOpen, at: r.location - 1, effectiveRange: nil) != nil
            let parsed = NoteMarkdown.parse(s, range: r, inCode: before)
            storage.beginEditing()
            NoteStyler.apply(parsed.lines, inCode: before, to: storage) { _ in false }
            storage.endEditing()
            at = NSMaxRange(r)
        } while timed && at < s.length && Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 < Self.sliceSeconds
        pendingStyle = at < s.length ? at : nil
        if pendingStyle != nil { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.styleNext() } } }
    }

    private func styleNext() {
        guard !gone, let p = pendingStyle, p < storage.length else { pendingStyle = nil; return }
        styleChunks(from: storage.mutableString.lineRange(for: NSRange(location: p, length: 0)).location, size: Self.chunk, timed: true)
    }

    // Протокол хранилища не привязан к главному потоку, а правим мы его только на нём.
    nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { edited(editedRange, delta: delta) }
    }

    private func edited(_ range: NSRange, delta: Int) {
        // Правка выше места, до которого дошло оформление, сдвигает это место вместе с текстом.
        if let p = pendingStyle, range.location < p { pendingStyle = max(0, p + delta) }
        guard !styling else { return }
        styling = true
        defer { styling = false }
        let s = storage.mutableString
        let lines = s.lineRange(for: NSRange(location: min(range.location, s.length), length: min(range.length, s.length - min(range.location, s.length))))
        let cursor = focused != nil
        // Правка в первой строке могла сделать названием другую строку (ввод посреди названия, строка, вставленная
        // выше): следующая за ней оформляется заново — иначе бывшее название осталось бы крупным.
        var styled = lines
        if lines.location == 0, NSMaxRange(lines) < s.length {
            styled = NSUnionRange(lines, s.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0)))
        }
        // Правят там, где курсор: строка правки остаётся «как есть», со знаками разметки.
        restyle(styled) { cursor && $0.location >= lines.location && ($0.location < NSMaxRange(lines) || lines.length == 0) }
        guard !gone else { return }
        isDirty = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.flush() } }
    }

    /// Оформить строки заново. Если правка открыла или закрыла блок кода, оформление идёт до конца заметки.
    private func restyle(_ range: NSRange, raw: (NSRange) -> Bool) {
        let s = storage.mutableString
        guard s.length > 0 else { return }
        var r = s.lineRange(for: range)
        let before = r.location > 0 && storage.attribute(.noteCodeOpen, at: r.location - 1, effectiveRange: nil) != nil
        var parsed = NoteMarkdown.parse(s, range: r, inCode: before)
        if NSMaxRange(r) < s.length {
            let at = NSMaxRange(r)
            let next = NoteMarkdown.parse(s, range: NSRange(location: at, length: 0), inCode: parsed.inCode)
            let styledCode = (storage.attribute(.noteDecor, at: at, effectiveRange: nil) as? Int) == NoteDecor.code.rawValue
            let styledOpen = storage.attribute(.noteCodeOpen, at: at, effectiveRange: nil) != nil
            let wantCode = next.lines.first.map { $0.block == .code || $0.block == .fence } ?? false
            if styledCode != wantCode || styledOpen != next.inCode {
                r = NSRange(location: r.location, length: s.length - r.location)
                parsed = NoteMarkdown.parse(s, range: r, inCode: before)
            }
        }
        NoteStyler.apply(parsed.lines, inCode: before, to: storage, raw: raw)
    }

    /// Курсор встал в другие строки: прежние прячут знаки разметки, новые показывают. Пустой список — курсора нет.
    func refreshRaw(_ selection: [NSRange]) {
        let s = storage.mutableString, whole = NSRange(location: 0, length: s.length)
        var old: [NSRange] = []
        storage.enumerateAttribute(.noteRaw, in: whole) { v, r, _ in if v != nil { old.append(r) } }
        let new = selection.map { s.lineRange(for: NSRange(location: min($0.location, s.length), length: min($0.length, s.length - min($0.location, s.length)))) }
        func inNew(_ line: NSRange) -> Bool {
            new.contains { $0.length == 0 ? $0.location == line.location : line.location >= $0.location && line.location < NSMaxRange($0) }
        }
        let fresh = new.filter { n in
            guard n.length > 0 else { return false }
            var covered = NSRange()
            return storage.attribute(.noteRaw, at: n.location, longestEffectiveRange: &covered, in: n) == nil || NSMaxRange(covered) < NSMaxRange(n)
        }
        let stale = old.filter { o in
            var gone = false
            s.enumerateSubstrings(in: o, options: [.byLines, .substringNotRequired]) { _, _, enclosing, stop in if !inNew(enclosing) { gone = true; stop.pointee = true } }
            return gone
        }
        guard !fresh.isEmpty || !stale.isEmpty else { return }
        styling = true
        storage.beginEditing()
        for r in stale { restyle(r, raw: inNew) }
        for r in fresh { restyle(r) { _ in true } }
        storage.endEditing()
        styling = false
    }

    /// Записать на диск, если есть что. Зовут таймер, уход из заметки, запирание, выход, экспорт.
    func flush() {
        timer?.invalidate()
        timer = nil
        guard isDirty, !gone else { return }
        let t = text
        if !t.isBlankNote { lastText = t }
        do {
            let r = try NoteStore.shared.save(id, t, known: (savedDate ?? .distantPast, savedText))
            (savedText, savedDate, isDirty, failed) = (t, r.date, false, false)
            if let kept = r.kept { onKept?(kept) }
            NoteDocuments.shared.reap(self)
        } catch { failed = true }
        NoteDocuments.shared.objectWillChange.send()
    }

    /// Сейчас заменят большой кусок текста (⌘A и клавиша, вставка поверх всего): запомнить, что было, — если заметка
    /// после этого окажется пустой, «Вернуть» отдаст и набранное за последние секунды, ещё не записанное.
    func rememberText() {
        let t = text
        if !t.isBlankNote { lastText = t }
    }

    /// Убрать разметку страниц редакторов, которых уже нет (редактор умер, не уходя из окна).
    func prune() {
        for lm in storage.layoutManagers where lm.firstTextView == nil { storage.removeLayoutManager(lm) }
    }

    /// Заметки больше нет: отложенная запись отменена, новых не будет.
    func discard() {
        timer?.invalidate()
        (timer, gone, isDirty) = (nil, true, false)
    }

    /// Дописать текст в конец (пункт «В заметку» меню страницы) — как правку, которую можно отменить.
    func append(_ addition: String) -> Bool {
        let s = text
        let glue = s.isEmpty ? "" : s.hasSuffix("\n\n") ? "" : s.hasSuffix("\n") ? "\n" : "\n\n"
        guard (s + glue + addition).utf16.count <= NoteLimit.characters else { return false }
        replaceTail(from: storage.length, with: glue + addition)
        return true
    }

    /// Заменить хвост текста с места `at` — правкой, которую можно и отменить (⌘Z), и повторить (⇧⌘Z): каждая замена
    /// записывает обратную себе, вместе с точным прежним хвостом.
    private func replaceTail(from at: Int, with tail: String) {
        let from = min(at, storage.length), r = NSRange(location: from, length: storage.length - from)
        let old = storage.mutableString.substring(with: r)
        undo.registerUndo(withTarget: self) { doc in MainActor.assumeIsolated { doc.replaceTail(from: from, with: old) } }
        storage.replaceCharacters(in: r, with: tail)
    }
}

/// Открытые заметки: одна на идентификатор, сколько бы окон её ни показывало.
@MainActor
final class NoteDocuments: ObservableObject {
    static let shared = NoteDocuments()
    private var open: [NoteID: NoteDocument] = [:]
    private var watch: [NSObjectProtocol] = []

    init() {
        // Перед запиранием, выходом и уходом программы в фон несохранённого не остаётся.
        watch = NotificationCenter.watch([.kabanLockChanged, NSApplication.willTerminateNotification, NSApplication.didResignActiveNotification]) { [weak self] in
            self?.flushAll()
            if NoteStore.shared.isLocked() { NoteTransfer.cleanDragFiles() }   // запертый Kaban не оставляет копий заметок во временной папке
        }
    }

    func existing(_ id: NoteID) -> NoteDocument? { open[id] }

    /// Текст заметки как он есть сейчас: у открытой — из редактора (на диске может лежать старый, если запись не
    /// вышла), у закрытой — с диска. Экспорт и перетаскивание берут текст только отсюда. Запертый Kaban не отдаёт.
    func current(_ id: NoteID) -> String? {
        guard !NoteStore.shared.isLocked() else { return nil }
        return open[id]?.text ?? NoteStore.shared.text(id)
    }

    /// Перед выходом: всё дописывается; что не записалось (диск, папка) — вопрос человеку, пока выход ещё можно
    /// отменить. false — человек остаётся (плашка в заметках даст «Сохранить как файл…»). Система выключается —
    /// вопроса нет: держать выключение нельзя.
    func confirmsQuit(systemGoesDown: Bool = UnsentTextGuard.isSystemGoingDown, ask: (String) -> Bool = { text in
        KabanLock.shared.ask(NSAlert(String(localized: "Заметки не сохранены"), text, buttons: [String(localized: "Не выходить"), String(localized: "Выйти")])) == .alertSecondButtonReturn
    }) -> Bool {
        flushAll()
        let lost = open.values.filter { $0.isDirty }.count
        guard lost > 0, !systemGoesDown else { return true }
        return ask(String(localized: "Диск заполнен или недоступен. Если выйти сейчас, набранное в заметках пропадёт (заметок: \(lost)). Останьтесь и нажмите «Сохранить как файл…» на плашке в заметках — текст сохранится отдельным файлом."))
    }

    /// Взять заметку в работу (редактор показан). nil — заметки нет или Kaban заперт.
    func retain(_ id: NoteID) -> NoteDocument? {
        if let d = open[id] { d.users += 1; return d }
        guard let text = NoteStore.shared.text(id) else { return nil }
        let d = NoteDocument(id: id, text: text, date: NoteStore.shared.card(id)?.modified)
        d.users = 1
        open[id] = d
        return d
    }

    /// Редактор убран. Последний — заметка сохраняется и уходит из памяти. Не записалась (диск, папка) — документ
    /// остаётся в памяти с текстом, колонка показывает «Не удалось сохранить заметку» (`unsaved`).
    /// Пустая заметка, в которой текста не было никогда, не остаётся в списке; стёртая подчистую — удаляется с
    /// «Вернуть» (и с последним содержательным текстом, в том числе набранным в этот раз); с цветом или
    /// закреплением, но пустая с самого начала, — остаётся как есть. В файле оказался чужой текст — не удаляется.
    func release(_ d: NoteDocument, window: NSWindow? = nil) {
        d.users -= 1
        guard d.users <= 0, open[d.id] === d else { return }
        d.flush()
        if d.isDirty { objectWillChange.send(); return }
        open[d.id] = nil
        guard d.text.isBlankNote else { return }
        // В пустую заметку записали мимо этого окна (другая копия Kaban): её текст остаётся, карточка обновляется.
        if let disk = NoteStore.shared.text(d.id), !disk.isBlankNote { NoteStore.shared.refresh(d.id); return }
        let card = NoteStore.shared.card(d.id), labelled = card?.pinned == true || card?.color != nil || card?.labels.isEmpty == false || card?.archived == true
        if d.lastText.isBlankNote {
            if !labelled { NoteStore.shared.delete(d.id) }
            return
        }
        guard let gone = NoteStore.shared.delete(d.id) else { return }
        let back = NoteStore.Removed(id: gone.id, text: d.lastText, pinned: gone.pinned, color: gone.color, labels: gone.labels, archived: gone.archived)
        NotesActions.offerRestore(back, in: window, until: UndoCenter.now().addingTimeInterval(120), String(localized: "Заметка удалена"))
    }

    /// Заметки, которые не записались и ждут человека, — только из разделов этого окна.
    func unsaved(in scopes: [NoteScope]) -> [NoteDocument] {
        open.values.filter { $0.isDirty && $0.failed && scopes.contains($0.id.scope) }.sorted { $0.id.id.uuidString < $1.id.id.uuidString }
    }

    /// Документ без редактора записан — из памяти он уходит (так же уходит запоздало записанный после сбоя).
    func reap(_ d: NoteDocument) {
        if d.users <= 0, !d.isDirty, open[d.id] === d { open[d.id] = nil }
    }

    /// Текст не записался, но человек сохранил его файлом сам: документ без редактора больше не нужен.
    func exported(_ d: NoteDocument) {
        guard d.users <= 0, open[d.id] === d else { return }
        d.discard()
        open[d.id] = nil
        objectWillChange.send()
    }

    func flush(_ id: NoteID) { open[id]?.flush() }
    func flushAll() { open.values.forEach { $0.flush() } }

    /// Заметку удалили или перенесли: открытый текст на диск больше не пишется.
    func drop(_ id: NoteID) {
        open[id]?.discard()
        open[id] = nil
        NotesPlace.shared.forget { $0 == id }
        objectWillChange.send()
    }

    func dropAll(in scope: NoteScope) {
        for (id, d) in open where id.scope == scope { d.discard() }
        open = open.filter { $0.key.scope != scope }
        NotesPlace.shared.forget { $0.scope == scope }
        objectWillChange.send()
    }
}

extension String {
    /// В заметке нет ничего, кроме пробелов и пустых строк.
    var isBlankNote: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Чем оформляют выделенное: кнопки над текстом и клавиши.
enum NoteFormat: Equatable {
    case bold, italic, underline, strike, code, link, rule, bullet, ordered, task, quote
    case heading(Int)
    /// Основной текст: строка без заголовка, списка и цитаты.
    case body
}

@MainActor
final class NoteTextView: NSTextView {
    let document: NoteDocument
    /// Правке отказано (предел размера) — слова для человека.
    var onRefusal: ((String) -> Void)?
    private var rawPending = false

    init(document: NoteDocument) {
        self.document = document
        let container = NSTextContainer(size: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let lm = NoteLayoutManager()
        lm.addTextContainer(container)
        document.prune()
        document.storage.addLayoutManager(lm)
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 200), textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        NoteMenuPolicy.harden(self)
        isContinuousSpellCheckingEnabled = true   // проверка правописания системная и локальная — остаётся
        smartInsertDeleteEnabled = false
        drawsBackground = false
        textContainerInset = NSSize(width: 9, height: 12)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        typingAttributes = NoteLook.base
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        insertionPointColor = .controlAccentColor
        setAccessibilityLabel(String(localized: "Текст заметки"))
    }

    required init?(coder: NSCoder) { fatalError() }

    // Текст заметки общий и живёт дольше редактора, поэтому редактор сам цепляется к нему и отцепляется.
    // В `deinit` отцепляться нельзя: отцепление ставит выделение, а умирающему объекту слабую ссылку взять не дают (падение).
    // Поэтому: ушёл из окна — отцепился, вернулся — прицепился; редактор, который умер без окна, убирает следующий (`prune`).
    private var layout: NSLayoutManager?

    func detach() {
        guard let lm = layoutManager, lm.textStorage === document.storage else { return }
        layout = lm
        document.storage.removeLayoutManager(lm)
    }

    private func attach() {
        guard let lm = layout, lm.textStorage == nil else { return }
        layout = nil
        document.storage.addLayoutManager(lm)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, window != nil { detach() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { attach() }
    }

    override var undoManager: UndoManager? { document.undo }

    // MARK: Курсор и знаки разметки

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { document.focused = self; scheduleRaw() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok, document.focused === self { document.focused = nil; scheduleRaw() }
        return ok
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if document.focused === self { scheduleRaw() }
    }

    /// Смена строк с курсором — на следующем витке: в этот миг хранилище может ещё принимать правку.
    private func scheduleRaw() {
        guard !rawPending else { return }
        rawPending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refreshRawNow() } }
    }

    func refreshRawNow() {
        rawPending = false
        document.refreshRaw(document.focused === self ? selectedRanges.map(\.rangeValue) : [])
        typingAttributes = NoteLook.base
    }

    // MARK: Правка с отменой и пределом

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if let s = replacementString, document.storage.length - affectedCharRange.length + (s as NSString).length > NoteLimit.characters {
            onRefusal?(NoteWords.refusal(.tooLong))
            return false
        }
        if affectedCharRange.length > 0, affectedCharRange.length * 2 >= document.storage.length { document.rememberText() }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    @discardableResult
    func edit(_ range: NSRange, _ text: String, select: NSRange? = nil) -> Bool {
        guard shouldChangeText(in: range, replacementString: text) else { return false }
        document.storage.replaceCharacters(in: range, with: text)
        didChangeText()
        if let select { setSelectedRange(select) }
        return true
    }

    private var ns: NSString { string as NSString }

    /// Разбор строки, в которой стоит место `at`.
    func line(at location: Int) -> NoteLine? {
        let s = ns, r = s.lineRange(for: NSRange(location: min(location, s.length), length: 0))
        let inCode = r.location > 0 && document.storage.attribute(.noteCodeOpen, at: r.location - 1, effectiveRange: nil) != nil
        return NoteMarkdown.parse(s, range: r, inCode: inCode).lines.first
    }

    // MARK: Галочки

    /// Место буквы между скобками у галочки под точкой (в координатах вида); nil — там не галочка.
    func checkIndex(at point: NSPoint) -> Int? {
        guard let lm = layoutManager as? NoteLayoutManager, let container = textContainer, document.storage.length > 0 else { return nil }
        let origin = textContainerOrigin, p = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = lm.glyphIndex(for: p, in: container, fractionOfDistanceThroughGlyph: nil)
        let at = lm.characterIndexForGlyph(at: glyph)
        var r = NSRange()
        guard at < document.storage.length, let raw = document.storage.attribute(.noteDecor, at: at, effectiveRange: &r) as? Int,
              let d = NoteDecor(rawValue: raw), d == .checkOn || d == .checkOff else { return nil }
        return lm.decorBox(d, r, in: container).insetBy(dx: -5, dy: -4).contains(p) ? NSMaxRange(r) - 2 : nil
    }

    /// Рамки галочек в координатах вида — для тестов и подсказок.
    func checkBoxes() -> [(index: Int, box: NSRect)] {
        guard let lm = layoutManager as? NoteLayoutManager, let container = textContainer else { return [] }
        lm.ensureLayout(for: container)
        var out: [(Int, NSRect)] = []
        let origin = textContainerOrigin
        document.storage.enumerateAttribute(.noteDecor, in: NSRange(location: 0, length: document.storage.length)) { v, r, _ in
            if let raw = v as? Int, let d = NoteDecor(rawValue: raw), d == .checkOn || d == .checkOff {
                out.append((NSMaxRange(r) - 2, lm.decorBox(d, r, in: container).offsetBy(dx: origin.x, dy: origin.y)))
            }
        }
        return out
    }

    /// Поставить или снять галочку: меняется одна буква между скобками, курсор остаётся где был.
    func toggleCheck(at index: Int) {
        guard index < ns.length else { return }
        let sel = selectedRanges
        edit(NSRange(location: index, length: 1), ns.character(at: index) == 0x20 ? "x" : " ")
        selectedRanges = sel
    }

    override func mouseDown(with event: NSEvent) {
        if let i = checkIndex(at: convert(event.locationInWindow, from: nil)) { toggleCheck(at: i); return }
        super.mouseDown(with: event)
    }

    // MARK: Клавиши

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // По коду клавиши, а не по букве: при русской раскладке ⌘B приходит как «⌘И».
        switch (flags, event.keyCode) {
        case (.command, 11): apply(.bold)
        case (.command, 34): apply(.italic)
        case (.command, 32): apply(.underline)
        case (.command, 40): apply(.link)
        case ([.command, .shift], 7): apply(.strike)
        case (.command, 3): find(.showFindInterface)
        case (.command, 5): find(.nextMatch)
        case ([.command, .shift], 5): find(.previousMatch)
        case (.command, 6): document.undo.undo()
        case ([.command, .shift], 6): document.undo.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    /// Ввод продолжает список, нумерацию, галочки и цитату; на пустом пункте — выходит из списка.
    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        guard let line = line(at: sel.location), line.block.isList || line.block == .quote, sel.location >= NSMaxRange(line.marker) else {
            super.insertNewline(sender)
            return
        }
        if ns.substring(with: line.content).trimmingCharacters(in: .whitespaces).isEmpty, sel.length == 0 {
            edit(NSRange(location: line.range.location, length: line.range.length), "", select: NSRange(location: line.range.location, length: 0))
            return
        }
        let marker = ns.substring(with: line.marker), lead = String(marker.prefix { $0 == " " || $0 == "\t" })
        let next: String
        switch line.block {
        case .ordered(let n): next = lead + "\(n + 1). "
        case .task: next = lead + String(marker.dropFirst(lead.count).prefix(1)) + " [ ] "
        case .quote: next = "> "
        default: next = lead + String(marker.dropFirst(lead.count).prefix(1)) + " "
        }
        insertText("\n" + next, replacementRange: sel)
    }

    /// Tab в списке — вложенность (четыре пробела), ⇧Tab — обратно. Вне списка Tab — обычная табуляция.
    override func insertTab(_ sender: Any?) { if !shift(by: 4) { super.insertTab(sender) } }
    override func insertBacktab(_ sender: Any?) { if !shift(by: -4) { super.insertBacktab(sender) } }

    private func shift(by step: Int) -> Bool {
        let s = ns, sel = selectedRange(), block = s.lineRange(for: sel)
        let lines = NoteMarkdown.parse(s, range: block).lines
        guard lines.contains(where: { $0.block.isList }) else { return false }
        var out = "", total = 0, moves: [(at: Int, d: Int)] = []
        for (i, l) in lines.enumerated() {
            var t = s.substring(with: l.range), d = 0
            if l.block.isList {
                if step > 0 { t = String(repeating: " ", count: step) + t; d = step } else {
                    let n = min(-step, t.prefix { $0 == " " }.count)
                    t.removeFirst(n); d = -n
                }
            }
            if d != 0 { moves.append((l.range.location, d)) }
            total += d
            out += t + (i < lines.count - 1 ? "\n" : "")
        }
        guard total != 0 else { return true }
        let body = NSRange(location: block.location, length: NSMaxRange(lines[lines.count - 1].range) - block.location)
        // Начало и конец выделения считаются порознь: каждый край сдвигается на отступы, добавленные или снятые левее него
        // (край внутри снятого отступа встаёт в начало строки), — иначе выделение захватывало бы соседний абзац.
        func moved(_ p: Int) -> Int {
            moves.reduce(p) { q, m in m.d > 0 ? (p >= m.at ? q + m.d : q) : (p > m.at ? q - min(-m.d, p - m.at) : q) }
        }
        let start = moved(sel.location), end = moved(NSMaxRange(sel))
        edit(body, out, select: NSRange(location: start, length: max(0, end - start)))
        return true
    }

    // MARK: Оформление

    func apply(_ format: NoteFormat) {
        switch format {
        case .bold: wrap("**")
        case .italic: wrap("*")
        case .underline: wrapTag("<u>", "</u>")
        case .strike: wrap("~~")
        case .code: if ns.substring(with: selectedRange()).contains("\n") { fence() } else { wrap("`") }
        case .link: link()
        case .rule: rule()
        case .heading, .bullet, .ordered, .task, .quote, .body: prefix(format)
        }
    }

    /// Стиль из меню «Стиль»: в отличие от кнопки, повторный выбор уже стоящего заголовка строку не меняет.
    func setStyle(_ format: NoteFormat) {
        let sel = selectedRange()
        if case .heading(let n) = format, sel.length == 0, line(at: sel.location)?.block == .heading(n) { return }
        apply(format)
    }

    /// Обернуть выделенное знаками; уже обёрнутое — развернуть. Без выделения — пара знаков и курсор между ними.
    private func wrap(_ m: String) {
        let s = ns, r = selectedRange(), n = (m as NSString).length, mark = (m as NSString).character(at: 0)
        func run(from i: Int, step: Int) -> Int {
            var k = 0, j = i
            while j >= 0, j < s.length, s.character(at: j) == mark { k += 1; j += step }
            return k
        }
        let before = run(from: r.location - 1, step: -1), after = run(from: NSMaxRange(r), step: 1), around = min(before, after)
        if n == 1 && mark == 0x2A ? around % 2 == 1 : around >= n {
            edit(NSRange(location: r.location - n, length: r.length + 2 * n), s.substring(with: r), select: NSRange(location: r.location - n, length: r.length))
            return
        }
        let text = s.substring(with: r)
        if text.contains("\n") {   // несколько строк — каждая оборачивается сама: знаки не действуют через строку
            // Повтор снимает знаки тоже построчно (общая проверка «начинается и кончается знаком» сняла бы только крайние).
            func wrapped(_ line: String) -> Bool {
                let u = Array(line.utf16), lead = u.prefix { $0 == mark }.count, k = min(lead, u.reversed().prefix { $0 == mark }.count)
                guard lead < u.count, u.count >= 2 * n else { return false }
                return n == 1 && mark == 0x2A ? k % 2 == 1 : k >= n
            }
            // Знак списка, галочки, цитаты и заголовка остаётся снаружи: «- **пункт**», а не «**- пункт**» (иначе пункт перестал бы быть пунктом).
            let lines = text.components(separatedBy: "\n").map(Self.markerSplit), filled = lines.compactMap { $0.body }
            let off = !filled.isEmpty && filled.allSatisfy(wrapped)
            let out = lines.map { l in l.body.map { l.head + (off ? String($0.dropFirst(m.count).dropLast(m.count)) : m + $0 + m) } ?? l.head }.joined(separator: "\n")
            edit(r, out, select: NSRange(location: r.location, length: (out as NSString).length))
            return
        }
        if r.length >= 2 * n, text.hasPrefix(m), text.hasSuffix(m), !(n == 1 && text.hasPrefix(m + m)) {
            let inner = String(text.dropFirst(m.count).dropLast(m.count))
            edit(r, inner, select: NSRange(location: r.location, length: (inner as NSString).length))
            return
        }
        edit(r, m + text + m, select: NSRange(location: r.location + n, length: r.length))
    }

    /// Строка выделения: знаки начала строки и то, что оформляется. `body` nil — строка не оформляется (пустая, черта, код).
    static func markerSplit(_ line: String) -> (head: String, body: String?) {
        let n = line as NSString
        guard let l = NoteMarkdown.parse(n).lines.first, l.block != .rule, l.block != .fence else { return (line, nil) }
        let body = n.substring(from: l.marker.length)
        return body.trimmingCharacters(in: .whitespaces).isEmpty ? (line, nil) : (n.substring(to: l.marker.length), body)
    }

    /// Обернуть выделенное парой «<u>…</u>»; уже обёрнутое — развернуть. Без выделения — пара и курсор внутри.
    private func wrapTag(_ open: String, _ close: String) {
        let s = ns, r = selectedRange(), no = (open as NSString).length, nc = (close as NSString).length
        if r.location >= no, NSMaxRange(r) + nc <= s.length,
           s.substring(with: NSRange(location: r.location - no, length: no)).lowercased() == open,
           s.substring(with: NSRange(location: NSMaxRange(r), length: nc)).lowercased() == close {
            edit(NSRange(location: r.location - no, length: r.length + no + nc), s.substring(with: r), select: NSRange(location: r.location - no, length: r.length))
            return
        }
        let text = s.substring(with: r)
        func on(_ t: String) -> Bool { (t as NSString).length >= no + nc && t.lowercased().hasPrefix(open) && t.lowercased().hasSuffix(close) }
        func strip(_ t: String) -> String { (t as NSString).substring(with: NSRange(location: no, length: (t as NSString).length - no - nc)) }
        guard text.contains("\n") else {
            if on(text) {
                edit(r, strip(text), select: NSRange(location: r.location, length: r.length - no - nc))
            } else {
                edit(r, open + text + close, select: NSRange(location: r.location + no, length: r.length))
            }
            return
        }
        let lines = text.components(separatedBy: "\n").map(Self.markerSplit), filled = lines.compactMap { $0.body }
        let off = !filled.isEmpty && filled.allSatisfy(on)
        let out = lines.map { l in l.body.map { l.head + (off ? strip($0) : open + $0 + close) } ?? l.head }.joined(separator: "\n")
        edit(r, out, select: NSRange(location: r.location, length: (out as NSString).length))
    }

    private func fence() {
        let r = selectedRange(), text = ns.substring(with: r)
        let out = "```\n" + text + (text.hasSuffix("\n") ? "" : "\n") + "```"
        edit(r, out, select: NSRange(location: r.location + 4, length: (text as NSString).length))
    }

    /// ⌘K: выделенный текст становится подписью ссылки, выделенный адрес — её адресом.
    private func link() {
        let r = selectedRange(), text = ns.substring(with: r)
        if NoteLinks.url(text) != nil {
            edit(r, "[](" + text + ")", select: NSRange(location: r.location + 1, length: 0))
        } else if text.isEmpty {
            edit(r, "[](https://)", select: NSRange(location: r.location + 1, length: 0))
        } else {
            edit(r, "[" + text + "](https://)", select: NSRange(location: r.location + r.length + 3, length: 8))
        }
    }

    private func rule() {
        let s = ns, r = selectedRange(), line = s.lineRange(for: NSRange(location: r.location, length: 0))
        var end = 0, contentsEnd = 0
        s.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: r.location, length: 0))
        if contentsEnd == line.location {
            edit(NSRange(location: line.location, length: 0), "---\n", select: NSRange(location: line.location + 4, length: 0))
        } else {
            // Разделитель — отдельной строкой после текущей; пустая строка перед ним, чтобы он не стал заголовком.
            edit(NSRange(location: contentsEnd, length: 0), "\n\n---" + (end == contentsEnd ? "\n" : ""), select: NSRange(location: contentsEnd + 6, length: 0))
        }
    }

    /// Заголовок, список, нумерация, галочки, цитата — знак в начале каждой выделенной строки; повтор снимает.
    /// «Основной текст» снимает любой такой знак.
    private func prefix(_ format: NoteFormat) {
        let s = ns, sel = selectedRange(), block = s.lineRange(for: sel)
        let lines = NoteMarkdown.parse(s, range: block).lines
        func same(_ b: NoteBlock) -> Bool {
            switch (format, b) {
            case (.heading(let n), .heading(let m)): n == m
            case (.bullet, .bullet), (.task, .task), (.quote, .quote), (.ordered, .ordered): true
            default: false
            }
        }
        let filled = lines.filter { $0.range.length > 0 || lines.count == 1 }
        let off = format == .body || (!filled.isEmpty && filled.allSatisfy { same($0.block) })
        var out = "", number = 0
        for (i, l) in lines.enumerated() {
            let marker = s.substring(with: l.marker), lead = String(marker.prefix { $0 == " " || $0 == "\t" })
            let content = s.substring(with: l.content)
            var t: String
            if l.block == .fence || l.block == .code || l.block == .rule || (l.range.length == 0 && lines.count > 1) { t = s.substring(with: l.range) } else if off { t = format == .body ? content : lead + content } else {
                number += 1
                switch format {
                case .heading(let n): t = String(repeating: "#", count: n) + " " + content
                case .bullet: t = lead + "- " + content
                case .ordered: t = lead + "\(number). " + content
                case .task: t = lead + "- [ ] " + content
                case .quote: t = "> " + content
                default: t = s.substring(with: l.range)
                }
            }
            out += t + (i < lines.count - 1 ? "\n" : "")
        }
        let body = NSRange(location: block.location, length: NSMaxRange(lines[lines.count - 1].range) - block.location)
        let length = (out as NSString).length
        edit(body, out, select: sel.length == 0 ? NSRange(location: block.location + length, length: 0) : NSRange(location: block.location, length: length))
    }

    // MARK: Меню правой кнопки и жесты

    /// Меню без пунктов, через которые текст или адрес ссылки могут уйти наружу (`NoteMenuPolicy`).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        NoteMenuPolicy.clean(menu)
        return menu
    }

    /// Предпросмотр ссылки (Force Click, три пальца) сам ходит в сеть мимо прокси профиля — не нужен.
    override func quickLook(with event: NSEvent) {}
    /// «Службы» из меню программы получили бы выделенный текст (в том числе для поиска в сети мимо прокси).
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func showDefinition(for attrString: NSAttributedString?, at textBaselineOrigin: NSPoint) {}
}

/// Редактор с прокруткой и строкой «Найти» (⌘F).
@MainActor
final class NoteEditorScroll: NSScrollView {
    let editor: NoteTextView

    init(document: NoteDocument) {
        editor = NoteTextView(document: document)
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
        findBarPosition = .aboveContent
        documentView = editor
    }

    required init?(coder: NSCoder) { fatalError() }
}
