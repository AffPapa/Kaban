import AppKit

/// Часть листа с ячейками: прокручиваемая или закреплённая. Мышь, клавиатура, рисование, чтение с экрана.
final class DocGridPane: NSView, NSMenuItemValidation {
    private let controller: DocSheetController
    private let isFrozen: Bool
    weak var grid: DocGridView?

    private enum Drag { case select, fill, address(from: CellRef, range: NSRange) }
    private var drag: Drag?
    private var timer: Timer?
    private var mouse = NSPoint.zero

    init(_ c: DocSheetController, isFrozen: Bool) {
        controller = c
        self.isFrozen = isFrozen
        super.init(frame: .zero)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    // Щелчок, который впишет адрес в набираемую формулу, не должен забрать клавиатуру у поля правки.
    override var acceptsFirstResponder: Bool { !DocSheetController.wantsAddress(controller.editText ?? "") }
    // Заголовки едут вслед за листом; при «упреждающей» прокрутке системы они отставали бы на кадр.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    /// Строка, с которой начинается эта часть.
    var first: Int { isFrozen ? 0 : grid?.geometry.frozen ?? 0 }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !isFrozen, window != nil else { stopDrag(); return }
        // Открыли таблицу — клавиатура сразу в ней, если её не держит другое поле.
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, w.firstResponder === w else { return }
            w.makeFirstResponder(self)
        }
    }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; grid?.redraw(); return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { grid?.redraw(); return super.resignFirstResponder() }

    // MARK: Рисование

    override func draw(_ dirty: NSRect) {
        let area = dirty.intersection(bounds)
        NSColor.textBackgroundColor.setFill()
        area.fill()
        guard let grid, !area.isEmpty else { return }
        let g = grid.geometry, h = DocGridGeometry.rowHeight
        let last = isFrozen ? g.frozen - 1 : g.lines - 1
        let l0 = first + Int(max(0, area.minY) / h), l1 = min(last, first + Int(max(0, area.maxY - 0.01) / h))
        guard l0 <= l1, area.minX < g.width else { return }
        // При фильтре показанные строки идут не подряд: рисуем их по списку.
        let rows = g.shown == nil ? Array(l0...l1) : (l0...l1).map { g.row(line: $0) }
        let r0 = rows[0], r1 = rows[rows.count - 1]
        let c0 = g.column(at: max(0, area.minX)), c1 = g.column(at: area.maxX - 0.01)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let editing = controller.editText != nil
        let sheet = controller.sheet
        if sheet.hasLive {
            // Живые ячейки чуть подкрашены: видно, что их заполняет профиль.
            DocGridPaint.accent.withAlphaComponent(dark ? 0.13 : 0.06).setFill()
            for c in sheet.live.keys where c >= c0 && c <= c1 { for r in rows where sheet.profiles[r] != nil { g.rect(DocRange(CellRef(r, c)), first: first).fill(using: .sourceOver) } }
        }
        DocGridPaint.cells(sheet, g, rows: rows, cols: c0...c1, first: first, dark: dark,
                           hits: controller.findShown ? Set(controller.hits.count > 5000 ? controller.hits.filter { $0.row >= r0 && $0.row <= r1 } : controller.hits) : [],
                           hidden: editing ? controller.editRef : nil, locale: controller.locale) { [controller] in controller.isDoubtful($0, $1) }
        if editing, grid.cellEditor == nil, let t = controller.editText, controller.editRef.row >= r0, controller.editRef.row <= r1, g.isShown(controller.editRef.row) {
            // Правят в строке формулы — в ячейке видно, что получается.
            let box = g.rect(DocRange(controller.editRef), first: first)
            NSGraphicsContext.saveGraphicsState()
            box.clip()
            (t as NSString).draw(at: NSPoint(x: box.minX + 5, y: box.minY + 3), withAttributes: [.font: DocGridPaint.font(bold: false), .foregroundColor: NSColor.labelColor])
            NSGraphicsContext.restoreGraphicsState()
        }
        drawSelection(g)
        if isFrozen {
            NSColor.tertiaryLabelColor.setFill()
            NSRect(x: area.minX, y: bounds.maxY - 1, width: area.width, height: 1).fill()
        }
    }

    private func drawSelection(_ g: DocGridGeometry) {
        guard let grid, let r = controller.selection.range.clipped(rows: g.rows, columns: g.columns) else { return }
        let active = controller.selection.active
        let focused = window?.firstResponder === self || controller.editText != nil || window?.firstResponder === (isFrozen ? grid.body : grid.frozen)
        let accent = focused ? DocGridPaint.accent : NSColor.secondaryLabelColor
        var box = g.rect(r, first: first)
        if !controller.selection.isSingle {
            let fill = NSBezierPath(rect: box)
            if r.contains(active) { fill.append(NSBezierPath(rect: g.rect(DocRange(active), first: first))); fill.windingRule = .evenOdd }
            accent.withAlphaComponent(0.13).setFill()
            fill.fill()
        }
        box.size.width -= 1; box.size.height -= 1
        let edge = NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = controller.selection.isSingle ? 2 : 1.5
        accent.setStroke()
        edge.stroke()
        if let to = grid.fillPreview {
            let p = NSBezierPath(rect: g.rect(to, first: first).insetBy(dx: 1, dy: 1))
            p.setLineDash([4, 3], count: 2, phase: 0)
            p.lineWidth = 1.5
            p.stroke()
        }
        if let dot = grid.handle(in: self) {
            NSColor.textBackgroundColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            accent.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    // MARK: Мышь

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .arrow)
        if let h = grid?.handle(in: self) { addCursorRect(h.insetBy(dx: -4, dy: -4), cursor: .crosshair) }
    }

    override func mouseDown(with e: NSEvent) {
        guard let grid else { return }
        let p = convert(e.locationInWindow, from: nil), ref = grid.cell(atWindow: e.locationInWindow)
        mouse = e.locationInWindow
        if let text = controller.editText {
            if DocSheetController.wantsAddress(text), ref != controller.editRef, let r = grid.insertAddress(DocShow.address(ref), replacing: nil) {
                drag = .address(from: ref, range: r)
                startTimer()
                return
            }
            controller.finishEdit()
        }
        if window?.firstResponder !== grid.body { grid.takeFocus() }
        if let h = grid.handle(in: self), h.insetBy(dx: -5, dy: -5).contains(p) {
            if e.clickCount == 2 { drag = nil; stopDrag(); controller.fillDown(); return }
            drag = .fill
            startTimer()
            return
        }
        if e.modifierFlags.contains(.shift) { controller.extend(to: ref) } else {
            controller.select(ref)
            let cell = controller[ref]
            if cell.ticks, DocGridPaint.checkboxRect(in: grid.rect(ref), align: cell.style.align).insetBy(dx: -5, dy: -4).contains(p) {
                controller.toggleCheckbox(ref)
                return
            }
            if e.clickCount == 2 { if !controller.openLinkedProfile(at: ref) { controller.beginEdit() }; return }
        }
        drag = .select
        startTimer()
    }
    override func mouseDragged(with e: NSEvent) {
        guard drag != nil else { return }
        mouse = e.locationInWindow
        dragged()
    }
    override func mouseUp(with e: NSEvent) {
        if case .fill? = drag { grid?.endFill() }
        stopDrag()
        window?.invalidateCursorRects(for: self)
    }
    private func dragged() {
        guard let grid, let drag else { return }
        let c = grid.cell(atWindow: mouse)
        switch drag {
        case .select: if c != controller.selection.head { controller.extend(to: c, reveal: false) }
        case .fill: grid.previewFill(to: c)
        case .address(let from, let range):
            let text = c == from ? DocShow.address(from) : DocShow.address(DocRange(from, c).first) + ":" + DocShow.address(CellRef(max(from.row, c.row), max(from.column, c.column)))
            if let r = grid.insertAddress(text, replacing: range) { self.drag = .address(from: from, range: r) }
        }
    }
    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.03, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Мышь стоит за краем — лист едет сам.
    @objc private func tick() { if grid?.scrollToward(mouse) == true { dragged() } }
    private func stopDrag() { drag = nil; timer?.invalidate(); timer = nil }

    override func scrollWheel(with e: NSEvent) { if isFrozen { grid?.scroll.scrollWheel(with: e) } else { super.scrollWheel(with: e) } }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard let grid else { return nil }
        controller.finishEdit()
        grid.takeFocus()
        let ref = grid.cell(atWindow: e.locationInWindow)
        if !controller.selection.range.contains(ref) { controller.select(ref) }
        return DocGridMenu.make(controller)
    }

    // MARK: Клавиатура

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard let w = window, w.firstResponder === self else { return super.performKeyEquivalent(with: e) }
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if f == .command || f == [.command, .shift] || f == [.command, .option, .shift] {
            if [.upArrow, .downArrow, .leftArrow, .rightArrow, .home, .end].contains(e.specialKey) { return key(e) }
            // По месту клавиши, а не по букве: в русской раскладке ⌘F — это «А».
            switch (e.keyCode, f) {
            case (1, .command): DocumentsModel.shared.saveNow(); return true          // ⌘S
            case (1, [.command, .option, .shift]): DocumentsModel.shared.saveAs(); return true   // ⌥⇧⌘S
            case (3, .command): controller.showFind(); return true
            case (5, .command) where controller.findShown: controller.findNext(); return true
            case (5, [.command, .shift]) where controller.findShown: controller.findNext(-1); return true
            case (11, .command): controller.toggleBold(); return true
            case (34, .command): controller.toggleItalic(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) {
        if key(e) { return }
        let f = e.modifierFlags
        guard !f.contains(.command), !f.contains(.control), let ch = e.characters?.unicodeScalars.first ?? (e.type == .keyDown ? " " : nil),
              ch.value >= 0x20, ch.value != 0x7F, !(0xF700...0xF8FF).contains(ch.value) else { super.keyDown(with: e); return }
        if e.characters == " ", controller[controller.selection.active].ticks { controller.toggleCheckbox(controller.selection.active); return }
        controller.beginEdit(typing: true)
        // Первую букву набирает само поле: так работают и ударения, и ввод иероглифов.
        (grid?.cellEditor)?.keyDown(with: e)
    }

    private func key(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags, shift = f.contains(.shift), cmd = f.contains(.command)
        if e.keyCode == 53 {
            if controller.findShown { controller.hideFind(); return true }
            if !controller.selection.isSingle { controller.select(controller.selection.active) }
            return true
        }
        let page = grid?.page ?? 20
        switch e.specialKey {
        case .upArrow?: controller.move(.up, extend: shift, toEdge: cmd)
        case .downArrow?: controller.move(.down, extend: shift, toEdge: cmd)
        case .leftArrow?: controller.move(.left, extend: shift, toEdge: cmd)
        case .rightArrow?: controller.move(.right, extend: shift, toEdge: cmd)
        case .home?: controller.home(extend: shift, all: cmd)
        case .end?: controller.end(extend: shift, all: cmd)
        case .pageUp?: controller.move(.up, extend: shift, by: page)
        case .pageDown?: controller.move(.down, extend: shift, by: page)
        case .tab?: controller.step(shift ? .left : .right)
        case .backTab?: controller.step(.left)
        case .carriageReturn?, .enter?, .newline?: controller.step(shift ? .up : .down)
        case .f2?: controller.beginEdit()
        case .delete?, .deleteForward?: controller.clear()
        default: return false
        }
        return true
    }

    // Меню «Правка» обращается к тому, кто держит клавиатуру.
    @objc func copy(_ sender: Any?) { controller.copy() }
    @objc func cut(_ sender: Any?) { controller.copy(cut: true) }
    @objc func paste(_ sender: Any?) { controller.paste() }
    @objc func pasteAsPlainText(_ sender: Any?) { controller.paste(valuesOnly: true) }
    @objc func delete(_ sender: Any?) { controller.clear() }
    override func selectAll(_ sender: Any?) { controller.selectAll() }
    @objc func undo(_ sender: Any?) { controller.undo() }
    @objc func redo(_ sender: Any?) { controller.redo() }
    @objc func showFind(_ sender: Any?) { controller.showFind() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let u = controller.model.undo
        switch item.action {
        case #selector(undo(_:)): item.title = u.canUndo ? u.undoMenuItemTitle : String(localized: "Отменить"); return u.canUndo
        case #selector(redo(_:)): item.title = u.canRedo ? u.redoMenuItemTitle : String(localized: "Повторить"); return u.canRedo
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)): return controller.canPaste
        default: return true
        }
    }

    // MARK: Чтение с экрана

    /// Выбранная ячейка для VoiceOver: адрес и значение.
    private lazy var cellElement: DocCellElement = {
        let e = DocCellElement()
        e.setAccessibilityRole(.cell)
        e.setAccessibilityParent(grid?.body ?? self)
        e.pane = self
        return e
    }()
    override func isAccessibilityElement() -> Bool { !isFrozen }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { String(localized: "Таблица, лист «\(controller.sheet.name)»") }
    override func accessibilityValue() -> Any? { spoken }
    override func accessibilityChildren() -> [Any]? { isFrozen ? nil : [updatedElement()] }

    /// Чем показать меню (в проверках подменяется: настоящее меню ждёт человека). Показ — следующим шагом, чтобы
    /// VoiceOver получил ответ сразу, а не когда меню закроют.
    static var popUp: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, at, view in
        DispatchQueue.main.async { menu.popUp(positioning: nil, at: at, in: view) }
    }
    /// «Показать меню» для VoiceOver и управления голосом: то же меню, что по правой кнопке, у выбранной ячейки.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let grid else { return false }
        controller.finishEdit()
        grid.takeFocus()
        let ref = controller.selection.active, pane = grid.pane(for: ref), r = grid.rect(ref)
        Self.popUp(DocGridMenu.make(controller), NSPoint(x: r.minX, y: r.maxY), pane)
        return true
    }
    override var accessibilityFocusedUIElement: Any? {
        // Система спрашивает только на главном потоке, но в её описании этого не сказано.
        nonisolated(unsafe) var e: Any?
        MainActor.assumeIsolated { e = updatedElement() }
        return e
    }

    /// Что прочесть: «B3, 1 234,56» или «Выделено B3:D9».
    var spoken: String {
        let s = controller.selection
        guard s.isSingle else { return String(localized: "Выделено \(controller.address)") }
        let cell = controller[s.active]
        let t = cell.ticks && cell.formula == nil
            ? (cell.value == .bool(true) ? String(localized: "отмечено") : String(localized: "не отмечено"))
            : DocShow.text(cell, controller.locale)
        let what = t.isEmpty ? String(localized: "пусто") : t
        return "\(DocShow.address(s.active)), \(what)" + (cell.formula == nil ? "" : ", " + String(localized: "формула")) + controller.spokenLink + (controller.remark.map { ". " + $0 } ?? "")
    }
    private func updatedElement() -> DocCellElement {
        let e = cellElement
        e.setAccessibilityLabel(spoken)
        if let grid, let w = window {
            let ref = controller.selection.active
            e.setAccessibilityFrame(w.convertToScreen(grid.pane(for: ref).convert(grid.rect(ref), to: nil)))
        }
        return e
    }
    func announce() {
        guard window != nil, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: updatedElement(), notification: .focusedUIElementChanged)
    }
}

/// Точка внимания VoiceOver на выбранной ячейке.
final class DocCellElement: NSAccessibilityElement {
    /// Сетка этой ячейки: «показать меню» у ячейки открывает меню сетки.
    weak var pane: DocGridPane?
    override func isAccessibilityFocused() -> Bool { true }
    override func accessibilityPerformShowMenu() -> Bool {
        let pane = pane
        return MainActor.assumeIsolated { pane?.accessibilityPerformShowMenu() ?? false }
    }
}

/// Команды таблицы: всё, чего нет в короткой панели. Одни и те же пункты — по правой кнопке и в меню «Таблица»
/// главного меню (`DocTableMenu`).
@MainActor
enum DocGridMenu {
    static func make(_ c: DocSheetController) -> NSMenu {
        let m = NSMenu()
        fill(m, c)
        return m
    }

    /// Столбец, по которому сортируют: выделенный целиком или тот, где выбранная ячейка.
    static func sortColumn(_ c: DocSheetController) -> Int { c.selection.mode == .columns ? c.selection.range.left : c.selection.active.column }

    /// `clipboard: false` — без «Вырезать, Скопировать, Вставить»: в главном меню они стоят в «Правке».
    static func fill(_ m: NSMenu, _ c: DocSheetController, clipboard: Bool = true) {
        let mode = c.selection.mode, r = c.selection.range
        m.autoenablesItems = false
        DocRowLinkMenu.addLinked(to: m, c)
        func add(_ title: String.LocalizationValue, _ on: Bool = true, _ go: @escaping @MainActor () -> Void) {
            let i = ClosureMenuItem(title: title, action: go)
            i.isEnabled = on
            m.addItem(i)
        }
        if clipboard {
            add("Вырезать") { c.copy(cut: true) }
            add("Скопировать") { c.copy() }
            add("Вставить", c.canPaste) { c.paste() }
            add("Вставить только значения", c.canPaste) { c.paste(valuesOnly: true) }
            m.addItem(.separator())
        }
        DocRowLinkMenu.addFree(to: m, c)
        if mode == .cells || mode == .rows {
            add("Вставить строки выше") { c.insertRows() }
            add("Вставить строки ниже") { c.insertRows(below: true) }
        }
        if mode == .cells || mode == .columns {
            add("Вставить столбцы слева") { c.insertColumns() }
            add("Вставить столбцы справа") { c.insertColumns(after: true) }
        }
        if mode == .cells || mode == .columns { DocRowLinkMenu.addLive(to: m, c) }
        if mode == .cells || mode == .rows { add("Удалить строки") { c.deleteRows() } }
        if mode == .cells || mode == .columns { add("Удалить столбцы") { c.deleteColumns() } }
        m.addItem(.separator())
        if mode == .cells || mode == .columns {
            let column = sortColumn(c)
            add("Сортировать по возрастанию") { c.sort(column: column, ascending: true) }
            add("Сортировать по убыванию") { c.sort(column: column, ascending: false) }
            let sub = NSMenu()
            sub.autoenablesItems = false
            let only = ClosureMenuItem(title: "Только такие, как в выбранной ячейке") { c.filterByActive() }
            only.isEnabled = mode == .cells
            sub.addItem(only)
            sub.addItem(.separator())
            for choice in c.filterChoices(column: column) {
                let name = choice.text.isEmpty ? String(localized: "(пусто)") : String(choice.text.prefix(40))
                let i = ClosureMenuItem(plain: "\(name) — \(choice.count)") { c.toggleFilter(column: column, value: choice.text) }
                i.state = c.filter?.column == column && c.filter?.values.contains(choice.text) == true ? .on : .off
                sub.addItem(i)
            }
            let item = NSMenuItem(title: String(localized: "Фильтр по столбцу \(DocShow.column(column))"), action: nil, keyEquivalent: "")
            item.submenu = sub
            m.addItem(item)
            add("Показать все строки", c.filter != nil) { c.clearFilter() }
        }
        if mode == .columns { add("Ширина по содержимому") { c.fitWidth(columns: Array(r.left...min(r.right, max(r.left, c.used.columns - 1)))) } }
        add("Первая строка — заголовок") { c.toggleHeader() }
        m.items.last?.state = c.hasHeader ? .on : .off
        if mode != .columns, mode != .all, r.top > 0, r.top <= 50 { add("Закрепить строки выше") { c.freeze(above: r.top) } }
        if c.sheet.frozenRows > 1 { add("Открепить строки") { c.freeze(above: 0) } }
        m.addItem(.separator())
        add("Очистить содержимое") { c.clear() }
        add("Вернуть обычный вид") { c.clear(style: true) }
    }
}
