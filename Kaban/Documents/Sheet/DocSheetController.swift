import AppKit
import Combine

/// Что выбрано в таблице. `anchor` — откуда тянули, `head` — куда дотянули, `active` — белая ячейка, куда идёт ввод.
struct DocSelection: Equatable {
    enum Mode { case cells, rows, columns, all }
    var anchor = CellRef(0, 0), head = CellRef(0, 0), active = CellRef(0, 0)
    var mode = Mode.cells
    init() {}
    init(_ r: CellRef) { anchor = r; head = r; active = r }
    init(_ r: DocRange, active: CellRef? = nil) { anchor = r.first; head = CellRef(r.bottom, r.right); self.active = active ?? r.first }

    var range: DocRange {
        let r = DocRange(anchor, head)
        return switch mode {
        case .cells: r
        case .rows: DocRange(r.top, 0, r.bottom, DocRefs.maxColumns - 1)
        case .columns: DocRange(0, r.left, DocRefs.maxRows - 1, r.right)
        case .all: DocRange(0, 0, DocRefs.maxRows - 1, DocRefs.maxColumns - 1)
        }
    }
    var isSingle: Bool { mode == .cells && anchor == head }
}

enum DocMove { case up, down, left, right }

extension DocCell {
    /// Ячейка показана галочкой: одно правило для рисования, мыши, пробела и VoiceOver.
    var ticks: Bool { style.format == .checkbox && (value == .empty || value == .bool(true) || value == .bool(false)) }
}

/// Работа таблицы: выделение, правка, буфер, строки и столбцы. Рисует `DocGridView`, панели вокруг — `DocSheetEditor`.
/// Любая правка книги идёт через `perform`: там отмена с названием, пересчёт формул и `model.touch()`.
@MainActor
final class DocSheetController: ObservableObject {
    let model: DocBookModel
    var locale = DocLocale.current
    /// В тестах — именованный: общий буфер человека не трогаем.
    var pasteboard = NSPasteboard.general
    weak var view: DocGridView?

    @Published private(set) var index = 0
    @Published private(set) var selection = DocSelection()
    /// Идёт правка ячейки: набранный текст. nil — не правим.
    @Published private(set) var editText: String?
    private(set) var editRef = CellRef(0, 0)
    /// Правку начали печатью поверх: стрелки тогда завершают её, а не ходят по тексту.
    private(set) var editByTyping = false
    /// Короткое сообщение внизу («Формула не разобрана…»).
    @Published var notice: String?
    @Published private(set) var summary = Summary()
    @Published private(set) var findShown = false
    @Published private(set) var findText = ""
    @Published private(set) var hits: [CellRef] = []
    @Published private(set) var hit = 0

    struct Summary: Equatable { var sum = 0.0, numbers = 0, filled = 0 }

    static let clipType = NSPasteboard.PasteboardType("app.kaban.browser.doc-cells")
    /// Больше за один раз не вставляем и не красим.
    static let maxAtOnce = 500_000
    private static var clip: DocClip?

    private var usedCache: (rows: Int, columns: Int)?
    private var ownRevision = -1
    private var follow: AnyCancellable?
    private var news: AnyCancellable?
    private var liveStamp: [Int]?
    private var later: DispatchWorkItem?
    private var tabStart: Int?
    /// Последняя вставка легла не вся: часть места заняли живые ячейки.
    private var placedPartly = false
    /// Сколько ячеек записала в шаг последняя вставка (смотрят тесты: пустое поверх пустого в шаг не идёт).
    private(set) var placedCells = 0

    init(_ model: DocBookModel) {
        self.model = model
        // Каждая правка — отдельный шаг отмены, даже если две пришлись на один такт.
        model.undo.groupsByEvent = false
        model.undo.levelsOfUndo = 200
        ownRevision = model.revision
        // Прежняя сетка этой книги ещё может жить (её держат обработчики меню), но хозяйка теперь эта: расчёт прежней
        // останавливаем, иначе его итог лёг бы поверх новой правки. Недосохранённое берём на себя.
        let unsaved = (model.editor as? DocSheetController)?.retire() ?? false
        model.editor = self
        model.finishEditing = { [weak self] in self?.finishEdit() }
        // Книгу поменял кто-то другой (отмена после повторного открытия, живые столбцы) — перерисовать.
        // Свои правки приходят сюда с опозданием: пока весть о первой шла, фоновый расчёт успевал записать вторую, и первая
        // казалась чужой — открытый поиск перебирал лист заново. Чужая правка всегда новее последней своей.
        follow = model.$revision.receive(on: RunLoop.main).sink { [weak self] r in
            guard let self, r > self.ownRevision else { return }
            self.ownRevision = r
            self.formulaCount = nil
            self.stale = nil
            self.matched = nil
            self.refresh()
        }
        news = Publishers.MergeMany(DocLive.news.map { NotificationCenter.default.publisher(for: $0) })
            .debounce(for: .seconds(0.2), scheduler: RunLoop.main).sink { [weak self] _ in self?.refreshLive() }
        let fresh = !takeLive().isEmpty
        // Книга открыта: СЕГОДНЯ() и формулы из файла — свежие. Это не правка человека, сохранять её незачем.
        calculate(nil, save: unsaved)
        // Живые значения сменились, пока таблица была закрыта, — записать. Не сразу: сейчас ещё строится экран.
        if fresh { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.tell() } } }
    }
    private func tell() { ownRevision = model.revision + 1; model.touch() }

    // MARK: Живые столбцы

    /// Свежие значения из профилей — сразу в книгу, мимо отмены: это не правка человека. Отдаёт, что сменилось: лист → ячейки.
    private func takeLive() -> [Int: Set<CellRef>] {
        guard model.book.sheets.contains(where: \.hasLive), !KabanLock.shared.isLocked else { return [:] }
        liveStamp = DocLive.stamp
        var out: [Int: Set<CellRef>] = [:]
        for i in model.book.sheets.indices {
            let new = DocLive.changes(model.book.sheets[i])
            guard !new.isEmpty else { continue }
            for (ref, cell) in new {
                // Живое значение легло поверх формулы — число формул уже другое.
                if model.book.sheets[i].cells[ref]?.formula != nil { formulaCount = nil }
                model.book.sheets[i].cells[ref] = cell
            }
            out[i] = Set(new.keys)
            touched(i, new.keys)
        }
        return out
    }
    /// Профили изменились: обновить живые ячейки и формулы, которые на них смотрят.
    func refreshLive() {
        guard model.book.sheets.contains(where: \.hasLive) else { return }
        // Название профиля в подсказке и точка у строки берутся при рисовании: их достаточно перерисовать.
        guard liveStamp != DocLive.stamp else { view?.redraw(); return }
        let changed = takeLive()
        guard !changed.isEmpty else { view?.redraw(); return }
        stopCalculation()
        // Считаем только формулы, которые смотрят на сменившиеся ячейки; перемены сразу на нескольких листах — всю книгу.
        calculate(changed.count == 1 ? changed.first.map { Dirty(sheet: $0.key, cells: $0.value) } : nil, save: true)
        tell()
        refresh()
    }

    static var whyEdge: String { String(localized: "Это край таблицы: дальше вставить нельзя.") }
    static var whyLive: String { String(localized: "Живой столбец: значение меняется в самом профиле. Чтобы вписать своё, отвяжите строку.") }
    /// Правка без живых ячеек: их значение приходит из профиля. `freed` — строки, которые заменяются целиком вместе со связью.
    private func sparingLive(_ new: [CellRef: DocCell?], freed: Set<Int> = []) -> (cells: [CellRef: DocCell?], spared: Bool) {
        let s = sheet
        guard s.hasLive else { return (new, false) }
        let kept = new.filter { !s.isLive($0.key) || freed.contains($0.key.row) }
        return (kept, kept.count < new.count)
    }

    // MARK: Чтение

    var sheet: DocSheet { model.book.sheets[index] }
    subscript(_ r: CellRef) -> DocCell { model.book.sheets[index].cells[r] ?? DocCell() }
    var used: (rows: Int, columns: Int) {
        if let u = usedCache { return u }
        var u = sheet.used
        u.rows = max(u.rows, (sheet.profiles.keys.max() ?? -1) + 1)
        usedCache = u
        return u
    }
    /// Сколько строк и столбцов показывать: занятое с запасом, дальше растёт вслед за курсором.
    var extent: (rows: Int, columns: Int) {
        (min(max(used.rows + 100, 200, selection.head.row + 40, selection.active.row + 40), DocRefs.maxRows),
         min(max(used.columns + 10, 26, selection.head.column + 6, selection.active.column + 6), DocRefs.maxColumns))
    }
    /// Выделенное в пределах занятой части; всегда содержит хотя бы выбранную ячейку, когда выделена она одна.
    private var work: DocRange? {
        let r = selection.range
        if selection.mode == .cells, r.area <= Self.maxAtOnce { return r }
        return r.clipped(rows: max(used.rows, 1), columns: max(used.columns, 1))
    }
    /// Заполненные ячейки куска: идёт по тому, что короче, — по куску или по всему листу.
    private func filled(_ r: DocRange, _ body: (CellRef, DocCell) -> Void) {
        let cells = sheet.cells
        if r.area < cells.count {
            for row in r.top...r.bottom { for c in r.left...r.right { let k = CellRef(row, c); if let v = cells[k] { body(k, v) } } }
        } else { for (k, v) in cells where r.contains(k) { body(k, v) } }
    }

    var address: String {
        let r = selection.range
        switch selection.mode {
        case .cells: return selection.isSingle ? DocShow.address(selection.active) : DocShow.address(r.first) + ":" + DocShow.address(CellRef(r.bottom, r.right))
        case .rows: return "\(r.top + 1):\(r.bottom + 1)"
        case .columns: return DocShow.column(r.left) + ":" + DocShow.column(r.right)
        case .all: return DocShow.address(selection.active)
        }
    }
    var barText: String { editText ?? DocShow.edit(self[selection.active], locale) }
    var activeStyle: DocCellStyle { self[selection.active].style }

    // MARK: Правка с отменой

    private struct Place { var index: Int; var selection: DocSelection }

    /// Выполнить шаги одной правкой. `select` — что выделить после; отмена вернёт прежнее выделение.
    func perform(_ name: String, _ steps: [DocStep], select: DocSelection? = nil, sheet: Int? = nil, recalc: Bool = true) {
        guard !steps.isEmpty else { return }
        let back = Place(index: index, selection: selection)
        Self.run(model, name, steps, recalc, to: Place(index: sheet ?? index, selection: select ?? selection), back: back)
    }

    /// Правка таблицы, которую сейчас может никто не показывать («В таблицу»): та же отмена и тот же пересчёт.
    static func perform(on model: DocBookModel, _ name: String, sheet: Int, _ steps: [DocStep], select: DocSelection) {
        guard !steps.isEmpty else { return }
        let me = model.editor as? DocSheetController
        me?.finishEdit()
        run(model, name, steps, true, to: Place(index: sheet, selection: select), back: Place(index: me?.index ?? sheet, selection: me?.selection ?? DocSelection()))
        me?.view?.show(select.active)
    }

    private static func run(_ model: DocBookModel, _ name: String, _ steps: [DocStep], _ recalc: Bool, to: Place, back: Place) {
        // Сетку могли закрыть и открыть заново: спрашиваем нынешнюю, а не ту, что делала правку.
        let me = model.editor as? DocSheetController
        me?.stopCalculation()
        var backs: [[DocStep]] = []
        for s in steps { backs.append(s.apply(to: &model.book)) }
        // Живые ячейки догоняют правку тем же шагом: отмена вернёт и то, что было на их месте.
        let live = DocLive.steps(after: steps, in: model.book)
        for s in live { backs.append(s.apply(to: &model.book)) }
        let recalc = recalc || !live.isEmpty
        let dirty = Dirty(steps + live)
        if let me {
            if recalc { me.formulaCount = nil }
            // Строки вставили, удалили или переставили — фильтр отбирает заново; правка значения отобранное не трогает (как в Excel).
            if let dirty { me.touched(dirty.sheet, dirty.cells) } else { me.stale = nil; me.matched = nil }
        }
        if recalc {
            if let me { me.calculate(dirty, save: true) } else { DocFormula.recalculate(&model.book, sheet: dirty?.sheet ?? 0, changed: dirty?.cells) }
        } else { me?.resumeCalculation() }
        let undoSteps = backs.reversed().flatMap { $0 }
        let undo = model.undo
        undo.beginUndoGrouping()
        // Цель — сама книга: закрытая сетка отмену не уносит.
        undo.registerUndo(withTarget: model) { model in
            MainActor.assumeIsolated { run(model, name, undoSteps, recalc, to: back, back: to) }
        }
        undo.setActionName(name)
        undo.endUndoGrouping()
        if let me {
            me.index = min(to.index, model.book.sheets.count - 1)
            me.selection = to.selection
            me.ownRevision = model.revision + 1
        }
        model.touch()
        me?.refresh()
    }

    // MARK: Расчёт формул

    /// Что пересчитать: правленые ячейки одного листа. Вместо него nil — вся книга.
    struct Dirty {
        var sheet: Int
        var cells: Set<CellRef>
        init(sheet: Int, cells: Set<CellRef>) { self.sheet = sheet; self.cells = cells }
        init?(_ steps: [DocStep]) {
            var all = Set<CellRef>(), at: Int?
            for s in steps {
                if case .profiles = s { continue }
                if case .live = s { continue }
                if case .styles(let i, let looks) = s, at == nil || at == i { at = i; all.formUnion(looks.keys); continue }
                guard case .cells(let i, let cells) = s, at == nil || at == i else { return nil }
                at = i
                all.formUnion(cells.keys)
            }
            guard let at else { return nil }
            sheet = at
            cells = all
        }
    }

    /// До стольких формул считаем сразу; больше — в стороне, сетка при этом не ждёт.
    var calculateAtOnce = 2000
    /// И до стольких ячеек во всей книге: расчёт раскладывает по столбцам их все, даже если формула одна.
    /// 50 тыс. — это до 25 мс в отладочной сборке; таблица на 5000 профилей (около 30 тыс. ячеек) считается сразу, как раньше.
    var calculateCellsAtOnce = 50_000
    /// И до стольких действий: одна «СУММПРОИЗВ» по миллиону строк — это мало формул и мало ячеек, но много работы.
    /// Упёрлись — посчитанное остаётся, остальное досчитывается в стороне. Миллион действий — десятки миллисекунд.
    var calculateWorkAtOnce = 1_000_000
    /// Снимок книги, который ещё не забрала фоновая задача: при новой правке отпускаем его сами, чтобы книга не копировалась.
    private var snapshot: DocOnce<DocBook>?
    /// Считается в стороне.
    @Published private(set) var calculating = false
    /// Сколько формул в книге; nil — не считали после правки.
    private var formulaCount: Int?
    private var calculation: Task<Void, Never>?
    /// Номер расчёта: итог прежнего расчёта поверх более новой правки не ложится.
    private var turn = 0
    /// Что ещё не досчитано: новый расчёт берёт это на себя.
    private var waiting: (dirty: Dirty?, save: Bool)?
    /// Формулы, на которые не хватило предела работы: номер листа → места.
    private var unfinished: [Int: Set<CellRef>] = [:]

    /// Книга сейчас изменится — идущий расчёт устарел. Недосчитанное остаётся в `waiting`.
    private func stopCalculation() {
        turn += 1
        calculation?.cancel()
        calculation = nil
        _ = snapshot?.take()
        snapshot = nil
    }
    private func resumeCalculation() { if let w = waiting { waiting = nil; calculate(w.dirty, save: w.save) } }
    /// Книгу взяла новая сетка. true — шёл расчёт, итоги которого надо было сохранить.
    private func retire() -> Bool {
        let save = waiting?.save ?? false
        stopCalculation()
        waiting = nil
        calculating = false
        return save
    }
    /// Итоги нужны прямо сейчас (копирование, сортировка), а расчёт ещё идёт в стороне: досчитать на месте.
    /// Иначе в буфер и в порядок строк попали бы числа, которые были до последней правки.
    private func settle() {
        guard calculating, let w = waiting else { return }
        stopCalculation()
        waiting = nil
        let report = DocFormula.recalculate(&model.book, sheet: w.dirty?.sheet ?? 0, changed: w.dirty?.cells)
        for (s, refs) in report.updated { touched(s, refs) }
        note(report, all: w.dirty == nil)
        calculating = false
        if w.save, !report.updated.isEmpty { ownRevision = model.revision + 1; model.touch() }
        refresh()
    }

    private func calculate(_ new: Dirty?, save: Bool) {
        var dirty = new, save = save
        if let w = waiting {
            if var a = w.dirty, let b = new, a.sheet == b.sheet { a.cells.formUnion(b.cells); dirty = a } else { dirty = nil }
            save = save || w.save
        }
        waiting = nil
        let count = formulaCount ?? model.book.sheets.reduce(0) { $0 + $1.cells.values.reduce(0) { $0 + ($1.formula == nil ? 0 : 1) } }
        formulaCount = count
        guard count > 0 else { unfinished = [:]; calculating = false; return }
        let sheet = dirty?.sheet ?? 0, cells = dirty?.cells
        let size = model.book.sheets.reduce(0) { $0 + $1.cells.count }
        if count <= calculateAtOnce, size <= calculateCellsAtOnce {
            let report = DocFormula.recalculate(&model.book, sheet: sheet, changed: cells, limit: calculateWorkAtOnce)
            for (s, refs) in report.updated { touched(s, refs) }
            if report.stop != .limit {
                note(report, all: cells == nil)
                calculating = false
                return
            }
        }
        stopCalculation()
        waiting = (dirty, save)
        calculating = true
        let mine = turn, once = DocOnce(model.book)
        snapshot = once
        calculation = Task.detached(priority: .userInitiated) { [weak self] in
            // Задача книгу не правит: берёт снимок из коробки, отпускает его до начала счёта и приносит готовые значения.
            guard !Task.isCancelled, let done = DocFormula.results(once, sheet: sheet, changed: cells), done.report.stop != .cancelled else { return }
            await self?.finish(mine, done, all: cells == nil)
        }
    }
    private func finish(_ mine: Int, _ done: DocFormula.Results, all: Bool) {
        guard mine == turn, model.editor === self else { return }
        let save = waiting?.save ?? false
        waiting = nil
        calculation = nil
        snapshot = nil
        for (s, list) in done.values where model.book.sheets.indices.contains(s) {
            // Словарь забираем из книги на время записи: вторую ссылку задача уже отпустила, он правится на месте.
            var cells = model.book.sheets[s].cells
            model.book.sheets[s].cells = [:]
            for (ref, value) in list { cells[ref]?.value = value }
            model.book.sheets[s].cells = cells
            touched(s, list.lazy.map(\.0))
        }
        note(done.report, all: all)
        calculating = false
        if save, !done.values.isEmpty { ownRevision = model.revision + 1; model.touch() }
        refresh()
    }
    private func note(_ r: DocFormula.Report, all: Bool) {
        if all { unfinished = r.unfinished } else { unfinished.merge(r.unfinished) { $0.union($1) } }
    }

    private static var unknownFormulas: [String: Bool] = [:]
    /// Формула, которой Kaban не считает (в ячейке — сохранённое значение), или не досчитанная: в сетке у неё уголок.
    func isDoubtful(_ ref: CellRef, _ cell: DocCell) -> Bool {
        guard let f = cell.formula else { return false }
        return unfinished[index]?.contains(ref) == true || Self.isUnknown(f)
    }
    private static func isUnknown(_ f: String) -> Bool {
        if let u = unknownFormulas[f] { return u }
        if unknownFormulas.count > 5000 { unknownFormulas = [:] }
        let u = DocFormula.isUnknown(f)
        unknownFormulas[f] = u
        return u
    }
    /// Что не так с выбранной ячейкой — словами, внизу окна.
    var remark: String? {
        guard selection.isSingle else { return nil }
        let cell = self[selection.active]
        if case .error(let e) = cell.value, let words = DocFormula.explain(e) { return words }
        if let id = sheet.profiles[selection.active.row] {
            switch DocRowProfile(id) {
            case .active: break
            case let dead: return dead.words
            }
        }
        guard let f = cell.formula else { return nil }
        if unfinished[index]?.contains(selection.active) == true { return String(localized: "Формула не досчитана: таблица слишком большая. Значение может быть неверным.") }
        return Self.isUnknown(f) ? String(localized: "Такую формулу Kaban не считает. Показано сохранённое значение.") : nil
    }

    /// Книга поменялась: забыть посчитанное и перерисовать.
    private func refresh() {
        usedCache = nil
        if index >= model.book.sheets.count { index = max(0, model.book.sheets.count - 1); selection = DocSelection() }
        if filter != nil, filterSheet != index { filter = nil; matched = nil }
        objectWillChange.send()
        view?.reload()
        summarize()
        let changed = stale
        stale = [:]
        if findShown { research(changed) }
    }

    func undo() { finishEdit(); if model.undo.canUndo { model.undo.undo() } }
    func redo() { finishEdit(); if model.undo.canRedo { model.undo.redo() } }

    // MARK: Выделение

    func select(_ s: DocSelection, reveal: Bool = true) {
        if s != selection {
            selection = s
            if notice != nil { notice = nil }
            summarize()
        }
        view?.selectionChanged(reveal: reveal ? s.head : nil)
    }
    func select(_ r: CellRef) { tabStart = nil; select(DocSelection(r)) }
    func extend(to r: CellRef, reveal: Bool = true) {
        var s = selection
        s.head = r
        // Выделение сузили, а рабочая ячейка (её двигал Tab) осталась снаружи: набор шёл в неё, Delete — в выделенное.
        if !s.range.contains(s.active) { s.active = s.anchor }
        select(s, reveal: reveal)
    }
    func selectRows(_ row: Int, extend: Bool = false) {
        var s = selection
        if extend { s.head = CellRef(row, s.head.column) } else { s = DocSelection(CellRef(row, 0)) }
        s.mode = .rows
        select(s, reveal: false)
    }
    func selectColumns(_ column: Int, extend: Bool = false) {
        var s = selection
        if extend { s.head = CellRef(s.head.row, column) } else { s = DocSelection(CellRef(0, column)) }
        s.mode = .columns
        select(s, reveal: false)
    }
    func selectAll() {
        var s = selection
        s.mode = .all
        select(s, reveal: false)
    }

    func move(_ d: DocMove, extend: Bool = false, toEdge: Bool = false, by step: Int = 1) {
        let from = extend ? selection.head : selection.active
        var to = from
        if toEdge { to = edge(from, d) } else {
            switch d {
            case .up: to.row = max(0, from.row - step)
            case .down: to.row = min(DocRefs.maxRows - 1, from.row + step)
            case .left: to.column = max(0, from.column - step)
            case .right: to.column = min(DocRefs.maxColumns - 1, from.column + step)
            }
        }
        // Скрытые фильтром строки стрелки проходят мимо.
        if d == .up || d == .down { to.row = visible(to.row, up: d == .up) }
        go(to, extend: extend)
    }
    func go(_ to: CellRef, extend: Bool) {
        let to = CellRef(min(max(to.row, 0), DocRefs.maxRows - 1), min(max(to.column, 0), DocRefs.maxColumns - 1))
        if extend { self.extend(to: to) } else { select(to) }
    }

    /// ⌘ со стрелкой: до конца заполненного куска, из пустоты — до ближайшего заполненного, иначе до края таблицы.
    private func edge(_ from: CellRef, _ d: DocMove) -> CellRef {
        let cells = sheet.cells, u = used
        let vertical = d == .up || d == .down, step = d == .up || d == .left ? -1 : 1
        let last = max(0, (vertical ? u.rows : u.columns) - 1)
        func ref(_ i: Int) -> CellRef { vertical ? CellRef(i, from.column) : CellRef(from.row, i) }
        func full(_ i: Int) -> Bool { cells[ref(i)].map { $0.value != .empty || $0.formula != nil } ?? false }
        var i = vertical ? from.row : from.column
        guard step < 0 ? i > 0 : i < last else { return step < 0 ? ref(0) : ref(max(i, last)) }
        if i > last { i = last; if full(i) { return ref(i) } }
        // После прижатия к занятой части шагать может быть уже некуда: из A2 пустого листа выходила строка «0».
        guard step < 0 ? i > 0 : i < last else { return ref(i) }
        if full(i), full(i + step) {
            while (step < 0 ? i > 0 : i < last), full(i + step) { i += step }
        } else {
            i += step
            while step < 0 ? i > 0 : i < last, !full(i) { i += step }
        }
        return ref(i)
    }

    func home(extend: Bool, all: Bool) { go(CellRef(all ? 0 : (extend ? selection.head : selection.active).row, 0), extend: extend) }
    func end(extend: Bool, all: Bool) {
        let from = extend ? selection.head : selection.active
        if all { go(CellRef(max(0, used.rows - 1), max(0, used.columns - 1)), extend: extend); return }
        var last = 0
        for c in stride(from: used.columns - 1, through: 0, by: -1) where sheet.cells[CellRef(from.row, c)]?.value ?? .empty != .empty { last = c; break }
        go(CellRef(from.row, last), extend: extend)
    }

    /// Tab и Enter: внутри выделенного куска ходят по кругу, иначе — на соседнюю ячейку; Enter после Tab возвращает к началу ряда.
    func step(_ d: DocMove) {
        let r = selection.range
        if selection.mode == .cells, r.area > 1 {
            var a = selection.active
            switch d {
            case .right: a.column += 1; if a.column > r.right { a.column = r.left; a.row = a.row < r.bottom ? a.row + 1 : r.top }
            case .left: a.column -= 1; if a.column < r.left { a.column = r.right; a.row = a.row > r.top ? a.row - 1 : r.bottom }
            case .down: a.row += 1; if a.row > r.bottom { a.row = r.top; a.column = a.column < r.right ? a.column + 1 : r.left }
            case .up: a.row -= 1; if a.row < r.top { a.row = r.bottom; a.column = a.column > r.left ? a.column - 1 : r.right }
            }
            var s = selection
            s.active = a
            selection = s
            view?.selectionChanged(reveal: a)
            return
        }
        let start = tabStart ?? selection.active.column
        if d == .down, tabStart != nil { select(CellRef(min(selection.active.row + 1, DocRefs.maxRows - 1), start)); return }
        move(d)
        if d == .right || d == .left { tabStart = start }
    }

    // MARK: Правка ячейки

    /// Начать правку. `typing` — поверх прежнего содержимого.
    func beginEdit(typing: Bool = false, inBar: Bool = false) {
        guard editText == nil else { return }
        guard !sheet.isLive(selection.active) else { notice = Self.whyLive; return }
        editRef = selection.active
        editByTyping = typing
        editText = typing ? "" : DocShow.edit(self[editRef], locale)
        notice = nil
        if inBar { view?.redraw() } else { view?.showEditor() }
    }
    func editChanged(_ text: String) {
        guard editText != nil, editText != text else { return }
        editText = text
        view?.editTextChanged()
    }
    func cancelEdit() {
        guard editText != nil else { return }
        editText = nil
        view?.hideEditor()
    }
    /// Сохранить набранное; `then` — куда идти дальше.
    func commitEdit(then: DocMove? = nil) {
        guard let text = editText else { return }
        let ref = editRef
        editText = nil
        view?.hideEditor()
        enter(text, at: ref)
        if let then { step(then) }
    }
    /// Перед любым другим действием (отмена, щелчок по листу) недописанное сохраняется.
    func finishEdit() { commitEdit() }

    /// Записать набранный текст в ячейку.
    func enter(_ text: String, at ref: CellRef) {
        // Места за пределами листа нет: такую ячейку не считают формулы и не пишет .xlsx.
        guard ref.row >= 0, ref.column >= 0, ref.row < DocRefs.maxRows, ref.column < DocRefs.maxColumns else { return }
        let old = self[ref]
        guard text != DocShow.edit(old, locale) else { return }
        guard !sheet.isLive(ref) else { notice = Self.whyLive; return }
        let (new, bad) = DocInput.cell(text, over: old, locale)
        if new != old {
            perform(new.value == .empty && new.formula == nil ? String(localized: "Очистка ячеек") : String(localized: "Ввод"), [.cells(sheet: index, [ref: new])])
        }
        if bad { notice = String(localized: "Формула не разобрана и сохранена как текст. Проверьте скобки и названия.") }
    }

    /// Правим формулу, и место перед курсором ждёт адрес: щелчок по ячейке впишет его.
    static func wantsAddress(_ text: String) -> Bool {
        guard text.hasPrefix("="), let last = text.last(where: { $0 != " " }) else { return false }
        return "=+-*/^&(;,:<>".contains(last)
    }

    // MARK: Содержимое

    /// Delete: содержимое стирается, вид остаётся.
    func clear(style: Bool = false) {
        // Команда из меню приходит и посреди набора: недописанное сначала сохраняется, иначе оно вернулось бы в очищенную ячейку.
        finishEdit()
        guard let r = work else { return }
        // При фильтре стирается и красится только то, что на экране, — как в Excel.
        let all = filter == nil
        if style {
            var looks: [CellRef: DocCellStyle] = [:]
            filled(r) { ref, cell in if cell.style != .plain, all || isShown(row: ref.row) { looks[ref] = .plain } }
            if !looks.isEmpty { perform(String(localized: "Обычный вид"), [.styles(sheet: index, looks)], recalc: false) }
            return
        }
        var new: [CellRef: DocCell?] = [:]
        filled(r) { ref, cell in
            var c = cell
            c.value = .empty; c.formula = nil
            if c != cell, all || isShown(row: ref.row) { new[ref] = .some(c) }
        }
        let (cells, spared) = sparingLive(new)
        if !cells.isEmpty { perform(String(localized: "Очистка ячеек"), [.cells(sheet: index, cells)]) }
        if spared { notice = Self.whyLive }
    }

    func toggleCheckbox(_ ref: CellRef) {
        var c = self[ref]
        // Галочка — только там, где она нарисована: текст и число под видом «Галочка» щелчок не стирает.
        guard c.ticks, c.formula == nil else { return }
        guard !sheet.isLive(ref) else { notice = Self.whyLive; return }
        c.value = .bool(c.value != .bool(true))
        perform(String(localized: "Галочка"), [.cells(sheet: index, [ref: c])])
    }

    func restyle(_ name: String, _ change: (inout DocCellStyle) -> Void) {
        finishEdit()
        guard let r = work, r.area <= Self.maxAtOnce else { tooMany(); return }
        // Шаг хранит только вид: отмена оформления не возвращает ячейке прежний итог формулы.
        var new: [CellRef: DocCellStyle] = [:]
        let all = filter == nil
        // Снимок ячеек живёт только здесь: пока он жив, правка книги копировала бы словарь целиком.
        do {
            let cells = sheet.cells
            for row in r.top...r.bottom where all || isShown(row: row) {
                for col in r.left...r.right {
                    let ref = CellRef(row, col), old = cells[ref]?.style ?? .plain
                    var look = old
                    change(&look)
                    if look != old { new[ref] = look }
                }
            }
        }
        guard !new.isEmpty else { return }
        perform(name, [.styles(sheet: index, new)], recalc: false)
    }
    private func tooMany() { notice = String(localized: "Слишком много ячеек сразу. Выделите кусок поменьше.") }

    func toggleBold() { let on = !activeStyle.bold; restyle(String(localized: "Жирный")) { $0.bold = on } }
    func toggleItalic() { let on = !activeStyle.italic; restyle(String(localized: "Курсив")) { $0.italic = on } }
    func setAlign(_ a: DocCellStyle.Align) { let new = activeStyle.align == a ? .natural : a; restyle(String(localized: "Выравнивание")) { $0.align = new } }
    func setFill(_ c: String?) { restyle(String(localized: "Заливка")) { $0.fill = c } }
    func setColor(_ c: String?) { restyle(String(localized: "Цвет текста")) { $0.color = c } }
    func setFormat(_ f: DocCellStyle.Format, currency: String? = nil) {
        restyle(String(localized: "Вид значения")) { $0.format = f; $0.currency = currency; $0.decimals = nil; $0.pattern = nil }
    }
    /// Больше или меньше знаков после запятой: считаем от того, что видно сейчас.
    func changeDecimals(_ by: Int) {
        let cell = self[selection.active]
        let shown = DocShow.text(cell, locale).split(separator: locale.decimal, omittingEmptySubsequences: false)
        let seen = cell.style.decimals ?? (shown.count == 2 ? shown[1].prefix { $0.isNumber }.count : 0)
        let new = min(max(seen + by, 0), 10)
        restyle(String(localized: "Знаки после запятой")) {
            $0.decimals = new
            if $0.format == .date || $0.format == .dateTime || $0.format == .checkbox { $0.decimals = nil }
        }
    }

    // MARK: Буфер

    @discardableResult
    func copy(cut: Bool = false) -> Bool {
        finishEdit()
        settle()
        guard let r = work, r.area <= 2_000_000 else { tooMany(); return false }
        var cells: [CellRef: DocCell] = [:]
        filled(r) { cells[$0] = $1 }
        let text = (r.top...r.bottom).map { row in (r.left...r.right).map { c in cells[CellRef(row, c)].map { DocShow.text($0, locale) } ?? "" } }
        var clip = DocClip(token: UUID().uuidString, origin: r.first, rows: r.rows, columns: r.columns, cells: cells, cut: cut)
        // Строки взяты целиком — с ними едет связь с профилем; столбцы целиком — их живой вид.
        let mode = selection.mode
        if mode == .rows || mode == .all { for (row, id) in sheet.profiles where row >= r.top && row <= r.bottom { clip.profiles[row - r.top] = id } }
        if mode == .columns || mode == .all { for (c, kind) in sheet.live where c >= r.left && c <= r.right { clip.live[c - r.left] = kind } }
        Self.clip = clip
        pasteboard.clearContents()
        let flat = DocTabText.write(text)
        pasteboard.setString(flat, forType: .string)
        pasteboard.setString(flat, forType: .tabularText)
        pasteboard.setString(clip.token, forType: Self.clipType)
        if cut {
            guard !hidesRows(r) else { return true }
            let whole = !clip.live.isEmpty || mode == .columns || mode == .all
            let (gone, spared) = whole ? (cells.mapValues { _ in DocCell?.none }, false)
                : sparingLive(cells.mapValues { _ in DocCell?.none }, freed: Set(clip.profiles.keys.map { $0 + r.top }))
            var steps: [DocStep] = gone.isEmpty ? [] : [.cells(sheet: index, gone)]
            if !clip.profiles.isEmpty { steps.append(.profiles(sheet: index, Dictionary(uniqueKeysWithValues: clip.profiles.keys.map { ($0 + r.top, UUID?.none) }))) }
            if !clip.live.isEmpty { steps.append(.live(sheet: index, Dictionary(uniqueKeysWithValues: clip.live.keys.map { ($0 + r.left, DocLiveColumn?.none) }))) }
            perform(String(localized: "Вырезать"), steps)
            if spared { notice = Self.whyLive }
        }
        return true
    }

    var canPaste: Bool { pasteboard.availableType(from: [Self.clipType, .tabularText, .string]) != nil }

    func paste(valuesOnly: Bool = false) {
        finishEdit()
        if let token = pasteboard.string(forType: Self.clipType), let clip = Self.clip, clip.token == token { paste(clip, valuesOnly: valuesOnly); return }
        guard let text = pasteboard.string(forType: .tabularText) ?? pasteboard.string(forType: .string), !text.isEmpty else { return }
        let rows = DocTabText.read(text), columns = rows.map(\.count).max() ?? 0
        guard columns > 0, rows.count * columns <= Self.maxAtOnce else { tooMany(); return }
        var bad = false
        // Прежнее читаем прямо из книги, а не из снимка: живой снимок заставил бы правку копировать весь словарь ячеек.
        let placed = place(rows: rows.count, columns: columns) { r, c, ref in
            let old = self[ref]
            let typed = c < rows[r].count ? rows[r][c] : ""
            var (new, wrong) = DocInput.cell(typed, over: old, locale)
            // «Только значения» — и для чужого буфера: формула не заводится, вид места остаётся своим.
            if valuesOnly {
                if new.formula != nil { new.formula = nil; new.value = .text(typed) }
                new.style = old.style
                wrong = false
            }
            bad = bad || wrong
            return new
        }
        if placed, bad { notice = String(localized: "Часть формул не разобрана: они вставлены как текст.") }
    }

    private func paste(_ clip: DocClip, valuesOnly: Bool) {
        // Обходятся только заполненные ячейки куска: почти пустая область 5000 × 400 заводила два миллиона записей.
        let source = clip.cells.keys.map { (row: $0.row - clip.origin.row, column: $0.column - clip.origin.column) }
        let placed = place(rows: clip.rows, columns: clip.columns, profiles: valuesOnly ? [:] : clip.profiles, live: valuesOnly ? [:] : clip.live, source: source) { r, c, ref in
            let from = CellRef(clip.origin.row + r, clip.origin.column + c)
            var cell = clip.cells[from] ?? DocCell()
            if valuesOnly { cell.formula = nil; cell.style = self[ref].style }
            else if let f = cell.formula, !clip.cut {
                cell.formula = DocFormula.shifted(f, rows: ref.row - from.row, columns: ref.column - from.column)
                if cell.formula != f { cell.value = .empty }       // прежний итог к новым ссылкам не относится
            }
            return cell
        }
        // Вырезанное вставлено — вторая вставка уже копия. Не поместилось — вырезанное ждёт другого места.
        // Часть куска не легла (живые ячейки): он остаётся вырезанным, иначе вторая попытка сдвинула бы ссылки формул.
        if placed, !placedPartly, clip.cut, Self.clip?.token == clip.token { Self.clip?.cut = false }
    }

    /// Положить кусок в выделенное место; кусок поменьше повторяется, если выделенное кратно ему.
    /// false — ничего не вставлено.
    /// `source` — какие ячейки куска заполнены (смещения); без него кусок считается заполненным целиком.
    @discardableResult
    private func place(rows: Int, columns: Int, profiles: [Int: UUID] = [:], live: [Int: DocLiveColumn] = [:], source: [(row: Int, column: Int)]? = nil,
                       _ cell: (Int, Int, CellRef) -> DocCell) -> Bool {
        placedPartly = false
        // Выбраны строка или столбец за краем заполненного: кусок ложится от их начала.
        let r = work ?? DocRange(selection.range.first)
        let tile = r.rows % rows == 0 && r.columns % columns == 0 && r.area <= Self.maxAtOnce
        let height = tile ? r.rows : rows, width = tile ? r.columns : columns
        // Кусок кладётся целиком или никак: обрезанный по краю листа молча терял данные, а вырезанные — насовсем.
        guard r.top >= 0, r.left >= 0, r.top + height <= DocRefs.maxRows, r.left + width <= DocRefs.maxColumns else {
            notice = String(localized: "Вставка не помещается: до края таблицы не хватает места. Ничего не изменено.")
            return false
        }
        let bottom = r.top + height - 1, right = r.left + width - 1
        guard !hidesRows(DocRange(r.top, r.left, bottom, right)) else { return false }
        // В шаг идут только ячейки, которые меняются: пустое поверх пустого не записывается ни в шаг, ни в отмену.
        var new: [CellRef: DocCell?] = [:]
        // Снимок ячеек живёт до конца подсчёта и не дольше: при живом снимке запись шага копировала бы словарь целиком.
        do {
        let before = sheet.cells
        if let source, height == rows, width == columns {
            guard source.count <= Self.maxAtOnce else { tooMany(); return false }
            new.reserveCapacity(source.count)
            for at in source {
                let ref = CellRef(r.top + at.row, r.left + at.column), c = cell(at.row, at.column, ref)
                if !c.isBlank || before[ref] != nil { new[ref] = .some(c) }
            }
            // Занятое на месте вставки, чему в куске отвечает пустота, стирается (или остаётся при своём виде).
            filled(DocRange(r.top, r.left, bottom, right)) { ref, _ in
                if new.index(forKey: ref) == nil { new[ref] = .some(cell(ref.row - r.top, ref.column - r.left, ref)) }
            }
        } else {
            guard height * width <= Self.maxAtOnce else { tooMany(); return false }
            for row in r.top...bottom {
                for col in r.left...right {
                    let ref = CellRef(row, col), c = cell((row - r.top) % rows, (col - r.left) % columns, ref)
                    if !c.isBlank || before[ref] != nil { new[ref] = .some(c) }
                }
            }
        }
        }
        // Связи — только когда строки ложатся с первого столбца, живой вид — с первой строки: иначе это уже другой кусок.
        var links: [Int: UUID?] = [:], kinds: [Int: DocLiveColumn?] = [:]
        // В закреплённые строки (заголовок, «Итого») связь не едет — как и при ручной привязке: иначе живые столбцы переписали бы их.
        var fixed = false
        if r.left == 0, !profiles.isEmpty {
            let free = sheet.frozenRows
            for (at, id) in profiles {
                var row = r.top + at
                while row <= bottom { if row >= free { links[row] = .some(id) } else { fixed = true }; row += rows }
            }
        }
        if r.top == 0, !live.isEmpty {
            for (at, kind) in live { var col = r.left + at; while col <= right { kinds[col] = .some(kind); col += columns } }
        }
        let (cells, spared) = sparingLive(new, freed: Set(links.keys))
        var steps: [DocStep] = cells.isEmpty ? [] : [.cells(sheet: index, cells)]
        if !links.isEmpty { steps.append(.profiles(sheet: index, links)) }
        if !kinds.isEmpty { steps.append(.live(sheet: index, kinds)) }
        perform(String(localized: "Вставка"), steps, select: DocSelection(DocRange(r.top, r.left, bottom, right)))
        placedPartly = spared
        placedCells = cells.count
        if spared { notice = Self.whyLive } else if fixed { notice = String(localized: "Связь с профилем в закреплённые строки не перенесена: там заголовок и итоги.") }
        // Не легло ничего (всё место занято живыми ячейками) — вставки не было.
        return !(spared && steps.isEmpty)
    }

    // MARK: Строки и столбцы

    func insertRows(below: Bool = false) {
        finishEdit()
        let r = selection.range
        guard selection.mode != .columns, selection.mode != .all else { return }
        let at = below ? r.bottom + 1 : r.top
        // Ниже последней строки листа места нет: выделение за краем роняло следующую вставку из буфера.
        guard at < DocRefs.maxRows else { notice = Self.whyEdge; return }
        let n = min(r.rows, DocRefs.maxRows - at)
        var steps: [DocStep] = [.shift(sheet: index, rows: true, at: at, count: n, adjust: true)]
        // Новые строки — в том же виде, что соседняя сверху (но не как заголовок).
        let like = at > sheet.frozenRows ? at - 1 : at, cells = sheet.cells
        if n <= 200 {
            var new: [CellRef: DocCell?] = [:]
            for c in 0..<max(used.columns, 1) {
                guard let s = cells[CellRef(like, c)]?.style, s != .plain else { continue }
                for i in 0..<n { new[CellRef(at + i, c)] = DocCell(style: s) }
            }
            if !new.isEmpty { steps.append(.cells(sheet: index, new)) }
        }
        var s = DocSelection(CellRef(at, 0))
        s.head = CellRef(at + n - 1, 0)
        s.mode = .rows
        perform(String(localized: "Вставка строк"), steps, select: s)
    }
    func insertColumns(after: Bool = false) {
        finishEdit()
        let r = selection.range
        guard selection.mode != .rows, selection.mode != .all else { return }
        let at = after ? r.right + 1 : r.left
        guard at < DocRefs.maxColumns else { notice = Self.whyEdge; return }
        let n = min(r.columns, DocRefs.maxColumns - at)
        var s = DocSelection(CellRef(0, at))
        s.head = CellRef(0, at + n - 1)
        s.mode = .columns
        perform(String(localized: "Вставка столбцов"), [.shift(sheet: index, rows: false, at: at, count: n, adjust: true)], select: s)
    }
    func deleteRows() {
        finishEdit()
        let r = selection.range
        guard selection.mode != .columns, selection.mode != .all, !hidesRows(r) else { return }
        perform(String(localized: "Удаление строк"), [.shift(sheet: index, rows: true, at: r.top, count: -r.rows, adjust: true)],
                select: DocSelection(CellRef(r.top, selection.active.column)))
    }
    func deleteColumns() {
        finishEdit()
        let r = selection.range
        guard selection.mode != .rows, selection.mode != .all else { return }
        perform(String(localized: "Удаление столбцов"), [.shift(sheet: index, rows: false, at: r.left, count: -r.columns, adjust: true)],
                select: DocSelection(CellRef(selection.active.row, r.left)))
    }

    nonisolated static let defaultWidth = 100.0, minWidth = 24.0, maxWidth = 800.0

    /// Столбцы, которых касается перетягивание края: сам столбец или все выделенные целиком.
    func columnsForResize(_ c: Int) -> [Int] {
        let r = selection.range
        return selection.mode == .columns && c >= r.left && c <= r.right ? Array(r.left...r.right) : [c]
    }
    func setWidth(_ width: Double, columns: [Int]) {
        let w = min(max(width, Self.minWidth), Self.maxWidth).rounded()
        perform(String(localized: "Ширина столбца"), [.widths(sheet: index, Dictionary(uniqueKeysWithValues: columns.map { ($0, .some(w)) }))], recalc: false)
    }
    func fitWidth(columns: [Int]) {
        var new: [Int: Double?] = [:]
        for c in columns {
            // Меряем только самые длинные: на двухстах тысячах строк мерить каждую незачем.
            var longest: [(count: Int, text: String, bold: Bool)] = []
            filled(DocRange(0, c, max(used.rows - 1, 0), c)) { _, cell in
                let t = DocShow.text(cell, locale), n = t.utf16.count
                if longest.count < 60 { longest.append((n, t, cell.style.bold)); longest.sort { $0.count > $1.count } }
                else if n > longest[59].count { longest[59] = (n, t, cell.style.bold); longest.sort { $0.count > $1.count } }
            }
            let w = longest.map { DocGridPaint.width(String($0.text.prefix(300)), bold: $0.bold) }.max() ?? Self.defaultWidth - 14
            new[c] = .some(min(max((w + 14).rounded(.up), 40), Self.maxWidth))
        }
        perform(String(localized: "Ширина столбца"), [.widths(sheet: index, new)], recalc: false)
    }

    var hasHeader: Bool { sheet.frozenRows > 0 }
    /// Первая строка — заголовок: стоит на месте при прокрутке, жирная и не участвует в сортировке.
    func toggleHeader() {
        finishEdit()
        let on = !hasHeader
        var new: [CellRef: DocCellStyle] = [:]
        filled(DocRange(0, 0, 0, max(used.columns - 1, 0))) { ref, cell in
            var look = cell.style
            look.bold = on
            if look != cell.style { new[ref] = look }
        }
        var steps: [DocStep] = [.frozen(sheet: index, on ? 1 : 0)]
        if !new.isEmpty { steps.append(.styles(sheet: index, new)) }
        perform(String(localized: "Первая строка — заголовок"), steps, recalc: false)
    }
    /// Закрепить всё выше строки (0 — открепить).
    func freeze(above row: Int) { finishEdit(); perform(String(localized: "Закрепление строк"), [.frozen(sheet: index, row)], recalc: false) }

    /// Сортировка всей таблицы по столбцу: строки переезжают целиком, с профилями; пустые — в конец.
    func sort(column: Int, ascending: Bool) {
        finishEdit()
        settle()
        let cells = sheet.cells, top = min(sheet.frozenRows, used.rows), bottom = max(used.rows, (sheet.profiles.keys.max() ?? -1) + 1)
        guard bottom - top > 1 else { return }
        enum Key { case number(Double), text(String), bool(Bool), error, empty
            var rank: Int { switch self { case .number: 0; case .text: 1; case .bool: 2; case .error: 3; case .empty: 4 } }
        }
        let keys: [Key] = (top..<bottom).map { r in
            switch cells[CellRef(r, column)]?.value ?? .empty {
            case .number(let n): .number(n)
            case .text(let t): t.isEmpty ? .empty : .text(t)
            case .bool(let b): .bool(b)
            case .error: .error
            case .empty: .empty
            }
        }
        func before(_ a: Int, _ b: Int) -> Bool {
            let x = keys[a], y = keys[b]
            if x.rank != y.rank { return x.rank == 4 || y.rank == 4 ? x.rank < y.rank : (x.rank < y.rank) == ascending }
            let o: ComparisonResult = switch (x, y) {
            case (.number(let p), .number(let q)): p < q ? .orderedAscending : p > q ? .orderedDescending : .orderedSame
            case (.text(let p), .text(let q)): p.localizedStandardCompare(q)
            case (.bool(let p), .bool(let q)): p == q ? .orderedSame : q ? .orderedAscending : .orderedDescending
            default: .orderedSame
            }
            return o == .orderedSame ? a < b : (o == .orderedAscending) == ascending
        }
        let order = keys.indices.sorted(by: before).map { $0 + top }
        guard order != Array(top..<bottom) else { return }
        var formulas: [CellRef: DocCell?] = [:]
        var place = [Int](repeating: 0, count: order.count)
        for (new, old) in order.enumerated() { place[old - top] = top + new }
        for (ref, cell) in cells where ref.row >= top {
            guard let f = cell.formula else { continue }
            let to = place[ref.row - top], new = DocFormula.shifted(f, rows: to - ref.row, columns: 0)
            if new != f { var c = cell; c.formula = new; formulas[CellRef(to, ref.column)] = .some(c) }
        }
        var steps: [DocStep] = [.permute(sheet: index, top: top, order: order)]
        if !formulas.isEmpty { steps.append(.cells(sheet: index, formulas)) }
        perform(String(localized: "Сортировка"), steps)
    }

    /// Протяжка угла: `to` — исходный кусок вместе с новым.
    func fill(from: DocRange, to: DocRange) {
        finishEdit()
        guard to != from, to.area <= Self.maxAtOnce, !hidesRows(to) else { return }
        var new: [CellRef: DocCell?] = [:]
        let vertical = to.left == from.left && to.right == from.right
        let back = vertical ? to.top < from.top : to.left < from.left
        let count = vertical ? to.rows - from.rows : to.columns - from.columns
        // Снимок ячеек живёт только до конца подсчёта: при живом снимке запись шага копировала бы словарь целиком.
        do {
        let cells = sheet.cells
        for line in vertical ? from.left...from.right : from.top...from.bottom {
            func ref(_ i: Int) -> CellRef { vertical ? CellRef(i, line) : CellRef(line, i) }
            let lo = vertical ? from.top : from.left, hi = vertical ? from.bottom : from.right
            let source = (lo...hi).map { cells[ref($0)] ?? DocCell() }
            for (i, cell) in DocSeries.next(source, count: count, back: back).enumerated() {
                let target = ref(back ? lo - 1 - i : hi + 1 + i)
                var c = cell
                if let f = c.formula {
                    let n = i % source.count, origin = ref(back ? hi - n : lo + n)
                    c.formula = DocFormula.shifted(f, rows: target.row - origin.row, columns: target.column - origin.column)
                    if c.formula != f { c.value = .empty }
                }
                new[target] = .some(c)
            }
        }
        }
        let (kept, spared) = sparingLive(new)
        if !kept.isEmpty { perform(String(localized: "Заполнение"), [.cells(sheet: index, kept)], select: DocSelection(to)) }
        if spared { notice = Self.whyLive }
    }
    /// Двойной щелчок по уголку: вниз до конца соседнего столбца.
    func fillDown() {
        guard selection.mode == .cells else { return }
        let r = selection.range, cells = sheet.cells
        for c in [r.left - 1, r.right + 1] where c >= 0 {
            var row = r.bottom
            while cells[CellRef(row + 1, c)].map({ $0.value != .empty }) ?? false { row += 1 }
            if row > r.bottom { fill(from: r, to: DocRange(r.top, r.left, row, r.right)); return }
        }
    }

    // MARK: Фильтр

    /// Фильтр по столбцу: показаны строки, где текст ячейки этого столбца — один из `values`. Закреплённые строки и
    /// пустые строки под таблицей видны всегда. Это вид, а не правка: в книгу и в файл не пишется, отмены не занимает.
    struct Filter: Equatable { var column: Int; var values: Set<String> }
    @Published private(set) var filter: Filter?
    private var filterSheet = 0
    /// Отобранные строки; nil — отобрать заново.
    private var matched: [Int]?
    /// Где кончались данные, когда отбирали: строки ниже показаны все.
    private(set) var shownTail = 0
    /// Больше значений в меню фильтра не показываем.
    static let maxFilterChoices = 40

    /// Строки с данными, которые показаны (ниже закреплённых, по возрастанию); nil — фильтра нет.
    var shownRows: [Int]? {
        guard let f = filter else { return nil }
        if let m = matched { return m }
        let cells = sheet.cells, top = sheet.frozenRows, end = max(used.rows, top)
        var m: [Int] = []
        for r in top..<end where f.values.contains(cells[CellRef(r, f.column)].map { DocShow.text($0, locale) } ?? "") { m.append(r) }
        matched = m
        shownTail = end
        return m
    }
    /// Показанная строка: сама, а скрытая — ближайшая показанная в сторону движения.
    private func visible(_ row: Int, up: Bool) -> Int {
        guard let m = shownRows else { return row }
        let top = sheet.frozenRows
        guard row >= top, row < shownTail else { return row }
        var lo = 0, hi = m.count
        while lo < hi { let k = (lo + hi) / 2; if m[k] < row { lo = k + 1 } else { hi = k } }
        if lo < m.count, m[lo] == row { return row }
        if up { return lo > 0 ? m[lo - 1] : top > 0 ? top - 1 : m.first ?? shownTail }
        return lo < m.count ? m[lo] : shownTail
    }
    /// Строка на экране (фильтра нет — на экране все).
    func isShown(row: Int) -> Bool { filter == nil || visible(row, up: false) == row }
    /// В кусок попали строки, скрытые фильтром: действие, которое задело бы и их, не выполняется — человек их не видит.
    private func hidesRows(_ r: DocRange) -> Bool {
        guard let m = shownRows else { return false }
        let top = max(r.top, sheet.frozenRows), bottom = min(r.bottom, shownTail - 1)
        guard top <= bottom else { return false }
        var lo = 0, hi = m.count
        while lo < hi { let k = (lo + hi) / 2; if m[k] < top { lo = k + 1 } else { hi = k } }
        var n = 0
        while lo + n < m.count, m[lo + n] <= bottom { n += 1 }
        guard n < bottom - top + 1 else { return false }
        notice = String(localized: "В выделенное попали строки, скрытые фильтром. Сначала покажите все строки.")
        return true
    }

    /// Разные значения столбца для меню фильтра: по алфавиту, с числом строк; не больше `maxFilterChoices`.
    func filterChoices(column: Int) -> [(text: String, count: Int)] {
        let cells = sheet.cells, top = sheet.frozenRows, end = max(used.rows, top)
        var counts: [String: Int] = [:]
        for r in top..<end { counts[cells[CellRef(r, column)].map { DocShow.text($0, locale) } ?? "", default: 0] += 1 }
        var list = counts.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { (text: $0.key, count: $0.value) }
        guard list.count > Self.maxFilterChoices else { return list }
        // Значений много: в меню — самые частые и то, что уже выбрано; остальное отбирают через «как в выбранной ячейке».
        let chosen = filter?.column == column ? filter?.values ?? [] : []
        let often = Set(counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(Self.maxFilterChoices).map(\.key))
        list.removeAll { !often.contains($0.text) && !chosen.contains($0.text) }
        return list
    }
    func setFilter(column: Int, values: Set<String>) {
        finishEdit()
        guard column >= 0, column < DocRefs.maxColumns, !values.isEmpty else { clearFilter(); return }
        filter = Filter(column: column, values: values)
        filterSheet = index
        matched = nil
        // Выбранная ячейка скрылась — выбор переходит на первую показанную строку.
        let active = selection.active, row = visible(active.row, up: false)
        if row != active.row || !selection.isSingle { selection = DocSelection(CellRef(row, active.column)); summarize() }
        view?.reload()
        view?.show(selection.active)
    }
    /// Одно значение: включить в показанные или убрать из них. Фильтра по этому столбцу ещё нет — остаются только такие строки.
    func toggleFilter(column: Int, value: String) {
        var values = filter?.column == column ? filter?.values ?? [] : []
        if values.contains(value) { values.remove(value) } else { values.insert(value) }
        setFilter(column: column, values: values)
    }
    /// «Только такие, как в выбранной ячейке».
    func filterByActive() { setFilter(column: selection.active.column, values: [DocShow.text(self[selection.active], locale)]) }
    func clearFilter() {
        guard filter != nil else { return }
        filter = nil
        matched = nil
        view?.reload()
        view?.show(selection.active)
    }
    /// «Фильтр: 12 из 340 строк» — в строку итогов.
    var filterWords: String? {
        guard let m = shownRows else { return nil }
        return String(localized: "Фильтр: \(String(m.count)) из \(String(max(shownTail - sheet.frozenRows, 0))) строк")
    }

    // MARK: Листы

    func show(sheet i: Int) {
        finishEdit()
        guard i != index, model.book.sheets.indices.contains(i) else { return }
        index = i
        selection = DocSelection()
        usedCache = nil
        filter = nil
        matched = nil
        view?.reload(toTop: true)
        summarize()
        // Находки прежнего листа на новом не показываем, пока ищется.
        if findShown { startSearch(keep: false, clear: true) }
    }
    func addSheet() {
        finishEdit()
        let names = model.book.sheets.map(\.name)
        let numeric = names.allSatisfy { Int($0) != nil }
        var n = names.count + 1
        func name() -> String { numeric ? String(n) : String(localized: "Лист \(String(n))") }
        // Имена листов различаются без учёта регистра — так их ищут формулы и .xlsx: рядом с «лист 2» не бывает «Лист 2».
        let taken = Set(names.map { $0.lowercased() })
        while taken.contains(name().lowercased()) { n += 1 }
        let at = model.book.sheets.count
        perform(String(localized: "Новый лист"), [.insertSheet(at, DocSheet(name: name()))], select: DocSelection(), sheet: at, recalc: false)
    }
    func removeSheet(_ i: Int) {
        finishEdit()
        guard model.book.sheets.count > 1, model.book.sheets.indices.contains(i) else { return }
        let next = index > i ? index - 1 : min(index, model.book.sheets.count - 2)
        perform(String(localized: "Удаление листа"), [.removeSheet(i)], select: index == i ? DocSelection() : selection, sheet: next)
    }
    /// Имя листа как в Excel: до 31 знака, без \ / ? * [ ] : и без повторов.
    func renameSheet(_ i: Int, _ typed: String) {
        let name = String(typed.filter { !"\\/?*[]:".contains($0) && !$0.isNewline }.trimmingCharacters(in: CharacterSet(charactersIn: " '")).prefix(31))
        guard model.book.sheets.indices.contains(i), !name.isEmpty, name != model.book.sheets[i].name else { return }
        guard !model.book.sheets.indices.contains(where: { $0 != i && model.book.sheets[$0].name.caseInsensitiveCompare(name) == .orderedSame }) else {
            notice = String(localized: "Лист с таким названием уже есть.")
            return
        }
        perform(String(localized: "Название листа"), [.rename(i, name)])
    }

    // MARK: Поиск

    /// До стольких ячеек на листе ищем сразу; больше — в стороне по снимку, окно при этом не ждёт.
    var searchAtOnce = 20_000
    /// Ищется в стороне: находки на экране пока прежние.
    private(set) var searching = false
    private var searchTask: Task<Void, Never>?
    /// Номер поиска: итог прежнего поиска поверх нового запроса, другого листа или правки не ложится.
    private var searchTurn = 0
    private var searchKeep = true
    /// Для чего посчитаны `hits`; nil — находки устарели.
    private var found: (sheet: Int, needle: String, locale: DocLocale)?
    /// Что сменилось в книге с прошлой перерисовки: лист → ячейки; nil — неизвестно. Нужно только открытому поиску.
    private var stale: [Int: Set<CellRef>]? = [:]
    private var findNeedle: String { findText.trimmingCharacters(in: .whitespaces) }

    func showFind() { finishEdit(); findShown = true; stale = [:]; search(keep: true) }
    func hideFind() { stopSearch(); found = nil; findShown = false; hits = []; view?.redraw(); view?.takeFocus() }
    func find(_ text: String) {
        findText = text
        later(0.15) { [weak self] in self?.search() }
    }
    /// Найти сейчас же, не дожидаясь паузы в наборе.
    func search(keep: Bool = false) { startSearch(keep: keep, clear: false) }

    private func stopSearch() { searchTurn += 1; searchTask?.cancel(); searchTask = nil; searching = false }
    private func startSearch(keep: Bool, clear: Bool) {
        later?.cancel()
        stopSearch()
        let needle = findNeedle
        guard !needle.isEmpty else { hits = []; hit = 0; found = nil; view?.redraw(); return }
        let cells = sheet.cells, was = hits.indices.contains(hit) ? hits[hit] : nil
        if cells.count <= searchAtOnce {
            take(DocSheetFind.scan(cells, needle, locale) { false } ?? [], needle, keep: keep, from: was)
            return
        }
        if clear { hits = []; hit = 0; view?.redraw() }
        searching = true
        searchKeep = keep
        let mine = searchTurn, at = index, locale = locale
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let list = DocSheetFind.scan(cells, needle, locale) else { return }
            await self?.searched(mine, list, sheet: at, needle, keep: keep, from: clear ? was : nil)
        }
    }
    private func searched(_ mine: Int, _ list: [CellRef], sheet: Int, _ needle: String, keep: Bool, from: CellRef?) {
        guard mine == searchTurn else { return }
        searchTask = nil
        searching = false
        // Пока искали, сменился запрос или лист — этот итог уже не про то, что на экране.
        guard findShown, sheet == index, needle == findNeedle else { found = nil; return }
        take(list, needle, keep: keep, from: from ?? (hits.indices.contains(hit) ? hits[hit] : nil))
    }
    private func take(_ list: [CellRef], _ needle: String, keep: Bool, from was: CellRef?) {
        hits = list
        hit = was.flatMap { w in hits.firstIndex { $0 >= w } } ?? 0
        found = (index, needle, locale)
        if !keep, editText == nil, hits.indices.contains(hit) { select(hits[hit]) }
        view?.redraw()
    }
    /// Книга поменялась при открытом поиске: перепроверить только сменившиеся ячейки; какие — неизвестно, или их много — искать заново.
    private func research(_ changed: [Int: Set<CellRef>]?) {
        guard let changed, !searching, let f = found, f.sheet == index, f.needle == findNeedle, f.locale == locale else {
            startSearch(keep: searching ? searchKeep : true, clear: false)
            return
        }
        guard let cells = changed[index], !cells.isEmpty else { return }
        let was = hits.indices.contains(hit) ? hits[hit] : nil
        let new = DocSheetFind.patched(hits, changed: cells, in: sheet.cells, f.needle, locale)
        if new != hits { hits = new }
        hit = was.flatMap { w in hits.firstIndex { $0 >= w } } ?? 0
        view?.redraw()
    }
    /// Запомнить для открытого поиска, какие ячейки сменились.
    private func touched<S: Sequence>(_ sheet: Int, _ cells: S) where S.Element == CellRef {
        guard findShown, stale != nil else { return }
        if cells.underestimatedCount > searchAtOnce { stale = nil; return }
        stale?[sheet, default: []].formUnion(cells)
        if (stale?[sheet]?.count ?? 0) > searchAtOnce { stale = nil }
    }
    func findNext(_ by: Int = 1) {
        guard !hits.isEmpty else { return }
        hit = (hit + by + hits.count) % hits.count
        select(hits[hit])
    }

    // MARK: Итоги выделенного

    private func later(_ delay: Double, _ body: @escaping @MainActor () -> Void) {
        later?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated(body) }
        later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
    private var summaryLater: DispatchWorkItem?

    private func summarize() {
        summaryLater?.cancel()
        // Большой кусок считаем, когда мышь остановилась: протяжка не должна ждать суммы.
        if min(selection.range.area, sheet.cells.count) <= 20_000 { countSummary(); return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.countSummary() } }
        summaryLater = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
    func countSummary() {
        var s = Summary()
        let all = filter == nil
        filled(selection.range) { ref, c in
            // При фильтре в итоги идут только строки на экране.
            guard all || isShown(row: ref.row) else { return }
            if c.value != .empty { s.filled += 1 }
            if case .number(let n) = c.value { s.sum += n; s.numbers += 1 }
        }
        if s != summary { summary = s }
    }
}
