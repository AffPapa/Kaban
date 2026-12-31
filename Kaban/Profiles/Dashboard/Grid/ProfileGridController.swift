// Своя таблица профилей на NSTableView: строки, выделение, меню, клавиши, перетаскивание.
import AppKit
import Combine
import SwiftUI

/// Строка своей таблицы: помнит, что на ней нарисовано, — без изменений её ячейки не трогаются.
final class ProfileGridRowView: NSTableRowView {
    var state: ProfileGridRowState?

    /// Поля подсветки от краёв таблицы и её скругление — как у системной строки вида «с отступами».
    static let selectionInset: CGFloat = 10, selectionRadius: CGFloat = 8

    override func drawSeparator(in dirtyRect: NSRect) {}

    /// Чередование строк только у настоящих строк: нечётные — серая полоса, чётные — фон таблицы.
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard let table = superview as? NSTableView else { return }
        let row = table.row(for: self)
        guard row >= 0, row % 2 == 1, NSColor.alternatingContentBackgroundColors.count > 1 else { return }
        NSColor.alternatingContentBackgroundColors[1].setFill()
        bounds.fill()
    }

    /// Подсветка выделенной строки. Системная строка рисует между соседними выделенными строками тонкую черту
    /// (и пустой `drawSeparator` её не убирает). Поэтому подсветка своя: та же фигура и те же цвета, что у системы,
    /// только без черты. Соседние выделенные строки сливаются в один блок: скругляются лишь внешние углы.
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none, let ctx = NSGraphicsContext.current?.cgContext else { return }
        (isEmphasized ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        let top = isPreviousRowSelected ? 0 : Self.selectionRadius, bottom = isNextRowSelected ? 0 : Self.selectionRadius
        let shape = UnevenRoundedRectangle(cornerRadii: .init(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top),
                                           style: .continuous)
        ctx.addPath(shape.path(in: bounds.insetBy(dx: Self.selectionInset, dy: 0)).cgPath)
        ctx.fillPath()
    }
}

/// Системная колонка может изменить отступы без изменения рамки scroll или clip.
/// Сверяем после раскладки, чтобы не менять столбцы посреди установки отступов.
private final class ProfileGridScroll: NSScrollView {
    weak var grid: ProfileGridController?
    private var scheduled = false

    override var contentInsets: NSEdgeInsets {
        didSet {
            if oldValue.left != contentInsets.left || oldValue.right != contentInsets.right { reconcile() }
        }
    }

    func reconcile() {
        guard !scheduled, grid != nil else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard self.window != nil else { return }
            self.grid?.widthChanged()
        }
    }
}

/// Хозяин своей таблицы профилей: строки, выделение, сортировка, столбцы, меню, клавиши.
///
/// Правило обновления одно: `sync()` сверяет таблицу с моделью (`ProfilesModel`) и меняет только то, что разошлось.
/// Строки модели пересчитаны — число строк сообщается таблице, а видимые строки перерисовываются на месте
/// (`refreshVisible`): таблица не разбирается и не собирается заново, прокрутка остаётся где была.
/// Выделение пишет в модель только действие человека в самой таблице; всё, что таблица сообщает, пока её меняет
/// сама программа, пропускается (`applying`).
@MainActor
final class ProfileGridController: NSObject, PieceTableOwner, NSMenuDelegate {
    let model: ProfilesModel
    private let viewport = ProfileGridScroll()
    var scroll: NSScrollView { viewport }
    let table = ProfileGridTableView()
    /// Выбор столбцов человеком (поверх него — спрятанное нами): см. `ProfilesTableColumns`.
    var columns: Binding<TableColumnCustomization<ProfileRow>> = .constant(TableColumnCustomization())
    /// Столбец, спрятанный по смыслу раздела (в группе — «Группа», в теге — «Теги»): из меню заголовка его не включить.
    var forcedHidden: String?
    /// Профиль «Личный», если у него сейчас приписка «обычный браузер».
    var personal: UUID?

    private(set) var rows: [ProfileRow] = []
    private var rowsStamp = -1
    private var shownSelection = Set<UUID>()
    private var counts: [UUID: Int] = [:]
    private var launching = Set<UUID>()
    private var one: UUID?
    private var noteShown = false
    private var mask = false
    private var hover: UUID?
    private weak var hoverCell: ProfileGridCell?
    /// Таблицу меняет сама программа: её сообщения о выделении, сортировке и ширинах — не действия человека.
    private var applying = false
    private var layout = ProfileGridLayout.load()
    /// Чьи порядок и ширины столбцов сейчас на таблице: nil — общие (настройки программы), иначе — открытого своего
    /// списка (`ProfileListColumns`): правка столбцов в списке остаётся в списке.
    private var layoutOwner: UUID?
    /// Таблица, которую отдали разделу последней (окошко «Столбцы» правит её).
    static weak var shown: ProfileGridController?
    private var layoutSave: DispatchWorkItem?
    private var watchers: [AnyCancellable] = []
    private var cached: (row: Int, state: ProfileGridRowState)?
    private let headerMenu = NSMenu()
    private var menuWatch: AnyCancellable?
    /// Сколько раз строки перерисовывались на месте и сколько строк при этом изменилось (для проверок скорости).
    private(set) var refreshes = 0
    private(set) var rowsRepainted = 0
    /// Сколько раз таблица сверялась с моделью (для проверок).
    private(set) var syncs = 0

    static let rowID = NSUserInterfaceItemIdentifier("profile-grid-row")

    init(model: ProfilesModel) {
        self.model = model
        super.init()
        buildTable()
        // Правка названия и заметки в строке, непрочитанное: меняются мимо модели таблицы — перерисовать видимое.
        watchers.append(ProfileRename.shared.$id.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisible() } })
        watchers.append(ProfileNoteEdit.shared.$id.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshVisible() } })
        watchers.append(NotificationCenter.default.publisher(for: .kabanUnreadChanged).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVisible() })
        // Строки уехали из-под неподвижной мыши (прокрутка) — наведённая строка другая.
        scroll.contentView.postsBoundsChangedNotifications = true
        watchers.append(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.pointerAfterScroll() } })
    }

    // MARK: Запас между показами раздела

    /// Таблицы, оставшиеся от закрытого раздела «Профили»: при возврате в раздел готовая таблица (со строками на
    /// экране) ставится на место, а не строится заново. По одной на модель.
    private static var parked: [ObjectIdentifier: ProfileGridController] = [:]

    static func take(for model: ProfilesModel) -> ProfileGridController {
        let grid = parked.removeValue(forKey: ObjectIdentifier(model)) ?? ProfileGridController(model: model)
        shown = grid
        return grid
    }

    func park() {
        endSlide()
        pointerMoved(nil)
        scroll.removeFromSuperview()
        Self.parked[ObjectIdentifier(model)] = self
    }

    /// Забыть запас (проверки: «первый показ» должен строить таблицу с нуля).
    static func forgetParked() { parked = [:] }

    // MARK: Постройка

    private func buildTable() {
        viewport.grid = self
        table.grid = self
        table.doubleAction = #selector(doubleClicked(_:))
        table.setDraggingSourceOperationMask([.copy, .generic, .move], forLocal: true)
        let specs = ProfileGridColumn.all
        let byID = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0) })
        // Ширины столбцов расставляются, когда таблица впервые получила место на экране (`widthChanged`).
        table.setUp(self, rowHeight: ProfilesDashboard.rowHeight, label: String(localized: "Профили"), in: scroll, columns: layout.ordered(specs.map(\.id)).compactMap { id in
            guard let spec = byID[id] else { return nil }
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            c.title = spec.title
            c.minWidth = spec.min
            c.maxWidth = spec.max
            c.width = min(spec.max, max(spec.min, layout.widths[spec.id] ?? spec.ideal))
            c.resizingMask = [.autoresizingMask, .userResizingMask]
            if let key = spec.sortKey { c.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true) }
            c.isHidden = ProfilesTableColumns.hiddenByDefault.contains(spec.id)
            return c
        })
        headerMenu.delegate = self
        table.headerView?.menu = headerMenu
    }

    private func column(_ id: String) -> NSTableColumn? { table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) }

    // MARK: Сверка с моделью

    /// Привести таблицу к модели. Зовётся на каждую перерисовку раздела; без изменений почти ничего не стоит.
    func sync() {
        applying = true
        defer { applying = false }
        syncs += 1
        cached = nil
        let height = ProfileRowSize.current.height
        if table.rowHeight != height { table.rowHeight = height }
        adoptLayout()
        applyColumns()
        table.showSort(model.sortOrder.compactMap { c in ProfileViewMemory.column(c.keyPath).map { ($0, c.order == .forward) } })

        let fresh = model.rows   // пересчитываются здесь, если устарели
        var rowsChanged = false
        if model.rowsBuilt != rowsStamp {
            let was = rows.count
            rows = fresh
            rowsStamp = model.rowsBuilt
            // `tile()` сразу: иначе высота содержимого остаётся прежней до следующей раскладки,
            // и короткую таблицу после поиска можно прокрутить в пустоту (H4, 29.12.2026).
            if was != rows.count { table.noteNumberOfRowsChanged(); table.tile() }
            // Серые полосы рисует сама строка (`ProfileGridRowView.drawBackground`): системные идут и ниже последней строки
            // и выглядят пустыми профилями. Ниже строк — ровный фон.
            table.usesAlternatingRowBackgroundColors = false
            table.enumerateAvailableRowViews { v, _ in v.needsDisplay = true }
            rowsChanged = true
        }
        let selection = model.selection
        if rowsChanged || selection != shownSelection {
            shownSelection = selection
            var wanted = IndexSet()
            if !selection.isEmpty { for (i, r) in rows.enumerated() where selection.contains(r.id) { wanted.insert(i) } }
            if wanted != table.selectedRowIndexes { table.selectRowIndexes(wanted, byExtendingSelection: false) }
        }
        counts = model.windowCounts
        launching = model.launching
        one = selection.count == 1 ? selection.first : nil
        mask = LoginMask.isOn
        repaint()
        everSynced = true
        widthChanged()
    }

    // MARK: Место в списке («Назад» в пульте)

    /// Первая видимая строка. Список в самом начале — место без строки: новый профиль сверху его не сдвинет.
    var scrollPlace: PultPlace.Scroll {
        let clip = scroll.contentView, top = clip.bounds.minY + clip.contentInsets.top
        guard top > 0.5 else { return PultPlace.Scroll() }
        let i = table.row(at: NSPoint(x: 1, y: top))
        guard i >= 0, i < rows.count else { return PultPlace.Scroll() }
        return PultPlace.Scroll(row: rows[i].id, index: i, offset: top - table.rect(ofRow: i).minY)
    }

    /// Прокрутить туда, куда просит модель. Таблицы ещё нет на экране — просьба ждёт следующей сверки.
    private func scrollIfAsked() {
        if let id = model.revealRow {
            if model.selection != [id] {
                model.revealRow = nil   // человек уже выделил другое — не дёргаем список
            } else if table.window != nil, let i = rows.firstIndex(where: { $0.id == id }) {
                model.revealRow = nil
                table.scrollRowToVisible(i)
            }
        }
        guard let to = model.scrollTo, table.window != nil, scroll.contentView.bounds.height > 0, !rows.isEmpty else { return }
        model.scrollTo = nil
        let i = to.row.flatMap { id in rows.firstIndex { $0.id == id } } ?? min(to.index, rows.count - 1)
        table.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        var b = clip.bounds
        b.origin.y = table.rect(ofRow: i).minY + to.offset - clip.contentInsets.top
        clip.scroll(to: clip.constrainBoundsRect(b).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// Перерисовать видимые строки, у которых что-то поменялось (наведение, правка в строке, непрочитанное).
    func refreshVisible() {
        cached = nil
        repaint()
    }

    private func repaint() {
        refreshes += 1
        let count = rows.count
        let columns = table.numberOfColumns
        table.enumerateAvailableRowViews { view, row in
            guard row >= 0, row < count, let rv = view as? ProfileGridRowView else { return }
            let s = self.state(row)
            guard rv.state != s else { return }
            rv.state = s
            self.rowsRepainted += 1
            for c in 0..<columns { (rv.view(atColumn: c) as? ProfileGridCell)?.apply(s) }
        }
    }

    private func state(_ i: Int) -> ProfileGridRowState {
        if let cached, cached.row == i { return cached.state }
        let r = rows[i]
        var s = ProfileGridRowState(row: r)
        s.windows = counts[r.id] ?? 0
        s.launching = launching.contains(r.id)
        s.selected = shownSelection.contains(r.id)
        s.hovered = hover == r.id
        s.onlySelected = one == r.id
        s.noteColumnShown = noteShown
        s.personal = personal == r.id
        s.renaming = ProfileRename.shared.id == r.id
        s.editingNote = ProfileNoteEdit.shared.id == r.id
        s.unread = UnreadCenter.shared.count(forProfile: r.id)
        s.maskLogins = mask
        cached = (i, s)
        return s
    }

    // MARK: Строки и ячейки

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = (tableView.makeView(withIdentifier: Self.rowID, owner: nil) as? ProfileGridRowView) ?? {
            let v = ProfileGridRowView()
            v.identifier = Self.rowID
            // Ячейки рисуют себя сами (`ProfileGridCell.draw`): пусть рисуют в слой строки. Иначе у каждой ячейки свой слой —
            // около 270 слоёв на экран таблицы, и их заведение на входе в раздел стоит дороже самого рисования (съёмка D10).
            v.wantsLayer = true
            v.canDrawSubviewsIntoLayer = true
            return v
        }()
        rv.state = row < rows.count ? state(row) : nil
        return rv
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, row < rows.count else { return nil }
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ProfileGridCell) ?? ProfileGridCell(column: id.rawValue)
        cell.grid = self
        if cell.alphaValue != 1 { cell.alphaValue = 1 }   // AppKit прячет столбец с затуханием, и ячейка из запаса бывает прозрачной
        cell.apply(state(row))
        return cell
    }

    // MARK: Выделение

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applying else { return }
        var ids = Set<UUID>()
        for i in table.selectedRowIndexes where i < rows.count { ids.insert(rows[i].id) }
        model.tableSelection = ids
        // Сразу, не дожидаясь перерисовки раздела: кнопка «Открыть» выделенной строки, щелчок по заметке.
        shownSelection = model.selection
        one = shownSelection.count == 1 ? shownSelection.first : nil
        refreshVisible()
    }

    /// Выделенные строки в порядке таблицы; щёлкнули по невыделенной — только она.
    private func ids(around row: Int) -> [UUID] {
        guard row >= 0, row < rows.count else { return [] }
        if table.selectedRowIndexes.contains(row) { return table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil } }
        return [rows[row].id]
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let ids = ids(around: table.clickedRow)
        if !ids.isEmpty { model.primaryAction(ids) }
    }

    /// Ввод: то же, что двойной щелчок по выделенным строкам.
    func primaryKey() {
        let ids = model.selectedVisible
        if !ids.isEmpty { model.primaryAction(ids) }
    }

    // MARK: Сортировка

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applying else { return }
        let order = tableView.sortDescriptors.compactMap { d in d.key.flatMap { ProfileViewMemory.comparator($0, d.ascending ? .forward : .reverse) } }
        if model.sortOrder != order { model.sortOrder = order }
    }

    // MARK: Столбцы

    /// true — набор столбцов сменился, и они уже подогнаны под окно.
    @discardableResult
    private func applyColumns() -> Bool {
        let shown = columns.wrappedValue
        var changed = false
        crowdedOut = columnsWithoutRoom(shown)
        if let name = column("name"), let spec = ProfileGridColumn.all.first(where: { $0.id == "name" }) {
            let least = crowdedOut.isEmpty ? spec.min : Self.crowdedNameMin
            if name.minWidth != least { name.minWidth = least; changed = true }
        }
        for c in table.tableColumns {
            let id = c.identifier.rawValue
            let hide = ProfileGridColumn.isHidden(id, in: shown) || crowdedOut.contains(id)
            if c.isHidden != hide {
                c.isHidden = hide
                changed = true
            }
        }
        noteShown = column("note")?.isHidden == false
        // Появился столбец (первый тег, девятый профиль, включили в меню) — остальные ужимаются, чтобы таблица
        // помещалась; столбец спрятан — остальные занимают его место.
        if changed { fitColumns() }
        return changed
    }

    /// Столбцы, которые сейчас уступили место открытой карточке: выбор человека при этом не меняется.
    private(set) var crowdedOut = Set<String>()
    /// Кто уступает первым. Всё это есть в самой карточке; «Профиль» и «Прокси» остаются всегда.
    static let givesWay = ["lastOpened", "note", "number", "tags", "group", "accounts", "status", "launch"]
    /// Наименьшая ширина «Профиля» рядом с карточкой: в окне 980 с постоянной полосой прокрутки обычная не помещается.
    /// 104, а не 140: полоса панели сайтов справа (KK37) отнимает у раздела 40 точек, а постоянная полоса прокрутки (17) — ещё столько; в окне 980 с карточкой и 20+ профилями иначе не хватало 11 точек (замер 27.12).
    static let crowdedNameMin: CGFloat = 104

    /// Рядом с карточкой столбцы не помещаются даже самыми узкими — лишние уходят, чтобы «Прокси» не уезжал под карточку.
    private func columnsWithoutRoom(_ shown: TableColumnCustomization<ProfileRow>) -> Set<String> {
        guard model.inspectorShown, table.window != nil, let visible = fitWidth else { return [] }
        var left = Dictionary(uniqueKeysWithValues: ProfileGridColumn.all.filter { !ProfileGridColumn.isHidden($0.id, in: shown) }.map { ($0.id, $0.min) })
        var out = Set<String>()
        for id in Self.givesWay {
            let need = left.values.reduce(0, +) + table.intercellSpacing.width * CGFloat(left.count - 1) + 2 * Self.edge
            if need <= visible { break }
            if left.removeValue(forKey: id) != nil { out.insert(id) }
        }
        return out
    }

    /// Поля таблицы слева и справа от столбцов (вид «с отступами»).
    static let edge: CGFloat = 16

    /// Ширина видимой части таблицы: область прокрутки без отступов под боковое меню и карточку профиля
    /// (раздел пульта лежит под ними целиком, а место им отдаёт отступами).
    var visibleWidth: CGFloat? {
        let w = scroll.contentSize.width - scroll.contentInsets.left - scroll.contentInsets.right
        return w > 1 ? w : nil
    }

    /// Ширина, под которую встают столбцы: видимая, а пока карточка профиля в пути — та, что будет в конце (`slideTo`).
    private var fitWidth: CGFloat? { slideTo ?? visibleWidth }

    /// Сколько места есть под сами столбцы: видимая ширина без полей и промежутков. nil — таблица ещё не на экране.
    private func room(for count: Int) -> CGFloat? {
        guard table.window != nil, count > 0, let visible = fitWidth else { return nil }
        return visible - 2 * Self.edge - table.intercellSpacing.width * CGFloat(count - 1)
    }

    /// Подогнать ширины столбцов под видимую часть таблицы. Считается от ширин, которые выставил человек (`desired`),
    /// а не от нынешних: окно сузили и вернули — столбцы встают как были. Лишнее или свободное место столбцы делят
    /// поровну, уже наименьшей и шире наибольшей ширины никто не становится.
    func fitColumns() {
        let shown = table.tableColumns.filter { !$0.isHidden }
        guard let room = room(for: shown.count) else {
            // Таблица убрана с экрана (другой раздел пульта): подгонка отложена до возврата — `widthChanged`.
            fittedWidth = 0
            return
        }
        let visible = fitWidth ?? 0
        let widths = Self.fitted(shown.map { c in
            (desired[c.identifier.rawValue] ?? c.width, c.minWidth, c.maxWidth)
        }, room: room)
        let was = applying
        applying = true
        for (i, c) in shown.enumerated() where c.width != widths[i] { c.width = widths[i] }
        applying = was
        fittedWidth = visible
        columnFits += 1
        placeCellsSoon()
        // Ширина сменилась, пока столбцы вставали (окно ещё доезжает): они подогнаны под прежнюю — ещё раз, но не по кругу.
        if !refitting, fitWidth != visible {
            refitting = true
            fitColumns()
            refitting = false
        }
    }

    private var placing = false
    /// Столбцы сменили место посреди раскладки окна (открылась карточка, поехало окно) — AppKit может не переставить
    /// ячейки строк, которые уже на экране: «Прокси» остаётся под карточкой, «Этап» пропадает. Сверить после раскладки.
    private func placeCellsSoon() {
        guard !placing else { return }
        placing = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.placing = false
                self.placeCells()
            }
        }
    }

    /// Таблица целиком не перезагружается: в строке может идти правка названия (новый профиль открывает карточку сам).
    private func placeCells() {
        guard table.window != nil else { return }
        var lostRows = IndexSet(), lostColumns = IndexSet()
        table.enumerateAvailableRowViews { rv, row in
            guard row >= 0, row < self.rows.count else { return }
            for (c, column) in self.table.tableColumns.enumerated() {
                let cell = rv.view(atColumn: c) as? ProfileGridCell
                if column.isHidden {
                    if let cell, cell.superview === rv { cell.removeFromSuperview() }
                } else if let cell {
                    if cell.superview !== rv { rv.addSubview(cell) }
                    if cell.alphaValue != 1 { cell.alphaValue = 1 }
                    let place = rv.convert(self.table.frameOfCell(atColumn: c, row: row), from: self.table)
                    if cell.frame != place { cell.frame = place }
                } else {
                    lostRows.insert(row)
                    lostColumns.insert(c)
                }
            }
        }
        if !lostRows.isEmpty { table.reloadData(forRowIndexes: lostRows, columnIndexes: lostColumns) }
    }

    /// Ширины столбцов, вместе занимающие ровно `room` (если это возможно в их границах): разницу столбцы делят поровну,
    /// упёршийся в границу выбывает, остальные делят остаток. Ширины целые.
    nonisolated static func fitted(_ columns: [(width: CGFloat, min: CGFloat, max: CGFloat)], room: CGFloat) -> [CGFloat] {
        var w = columns.map { Swift.min($0.max, Swift.max($0.min, $0.width)).rounded(.down) }
        let room = room.rounded(.down)
        for _ in 0..<columns.count + 1 {
            let delta = room - w.reduce(0, +)
            guard abs(delta) >= 1 else { break }
            let open = columns.indices.filter { delta > 0 ? w[$0] < columns[$0].max : w[$0] > columns[$0].min }
            guard !open.isEmpty else { break }
            let share = (abs(delta) / CGFloat(open.count)).rounded(.down)
            if share >= 1 {
                for i in open { w[i] = delta > 0 ? Swift.min(columns[i].max, w[i] + share) : Swift.max(columns[i].min, w[i] - share) }
            } else {
                // Меньше пункта на столбец — по пункту первым по порядку.
                for i in open.prefix(Int(abs(delta))) { w[i] += delta > 0 ? 1 : -1 }
            }
        }
        return w
    }
    /// Сколько раз ширины подгонялись (для проверок).
    private(set) var columnFits = 0

    /// Видимая ширина таблицы могла смениться (окно, боковое меню, карточка профиля): подогнать столбцы.
    func widthChanged() {
        defer { scrollIfAsked() }
        guard restored else { return restoreWidthsIfNeeded() }
        cardMoved()
        guard let visible = fitWidth, table.window != nil, visible != fittedWidth else { return }
        let was = noteShown
        if !applyColumns() { fitColumns() }
        if noteShown != was { refreshVisible() }
    }

    // MARK: Карточка профиля в пути

    /// Карточка открывается и закрывается с анимацией: около двадцати кадров, и на каждом ширина таблицы другая.
    /// Подгонять столбцы на каждом кадре — двадцать раскладок и перерисовок всех видимых ячеек (около 200 мс работы
    /// главного потока на одно нажатие, замер KK30). Поэтому столбцы сразу встают под ширину, которая будет в конце,
    /// кадры в пути пропускаются, а когда карточка встала, ширина сверяется с настоящей.
    private(set) var slideTo: CGFloat?
    private var cardShown = false
    private var slideSeen: CGFloat = 0
    private var slideEnd: DispatchWorkItem?
    /// Ширина карточки вместе с разделителем: какой она была в прошлый раз (в первый — обычная, см. `ProfilesDashboard`).
    var cardWidth: CGFloat = 400

    /// Сколько места справа от таблицы до края окна: карточка открыта — её ширина, закрыта — ноль.
    private var cardGap: CGFloat? {
        guard let window = table.window else { return nil }
        // Справа от таблицы в пульте может стоять полоса или колонка панели сайтов: это не карточка.
        let panel = window === ControlCenter.window ? PultSidePanel.occupiedWidth : 0
        return max(0, window.frame.width - scroll.convert(scroll.bounds, to: nil).maxX - panel)
    }

    /// Заметить, что карточку открыли или закрыли, и следить за её путём. Зовётся при каждой смене ширины и сверке.
    private func cardMoved() {
        guard let visible = visibleWidth, let gap = cardGap else { return }
        if model.inspectorShown != cardShown {
            cardShown = model.inspectorShown
            // Таблицу показали при уже открытой карточке: пути нет.
            if cardShown, gap >= 300 { cardWidth = min(gap, 600); return }
            // Считается от ширины без карточки: так цель верна и когда карточку развернули обратно на полпути.
            let to = visible + gap - (cardShown ? cardWidth : 0)
            if to >= 200, to != visible {
                slideTo = to
                slideSeen = visible
                // Закрытие: столбцы уже широкие, а таблица ещё узкая — полоса прокрутки на эти кадры не нужна.
                if !cardShown { scroll.hasHorizontalScroller = false }
                slideEnds(after: 0.4)
            }
            return
        }
        guard let to = slideTo else {
            if cardShown, gap >= 300, gap <= 600 { cardWidth = gap }
            return
        }
        if visible == to {
            endSlide()
        } else if visible != slideSeen {
            slideSeen = visible
            slideEnds(after: 0.1)   // ширина встала не там, где ждали (карточку тянули за край) — сверить, когда затихнет
        }
    }

    private func slideEnds(after delay: TimeInterval) {
        slideEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.slideTo != nil else { return }
                self.endSlide()
                self.widthChanged()
            }
        }
        slideEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func endSlide() {
        slideEnd?.cancel()
        slideEnd = nil
        let finished = slideTo != nil
        slideTo = nil
        if !scroll.hasHorizontalScroller { scroll.hasHorizontalScroller = true }
        if finished { viewport.reconcile() }
    }
    /// Видимая ширина, под которую столбцы подогнаны в последний раз.
    private var fittedWidth: CGFloat = 0
    private var refitting = false

    /// Таблица впервые получила место на экране: расставить запомненные ширины (или обычные) и подогнать их под окно.
    /// Дальше столбцы подгоняются при смене видимой ширины и набора столбцов; человек тянет их мышью.
    private func restoreWidthsIfNeeded() {
        guard !restored, everSynced, room(for: 1) != nil else { return }
        restored = true
        let was = applying
        applying = true
        for c in table.tableColumns {
            guard let spec = ProfileGridColumn.all.first(where: { $0.id == c.identifier.rawValue }) else { continue }
            let w = min(spec.max, max(spec.min, layout.widths[spec.id] ?? spec.ideal))
            desired[spec.id] = w
            c.width = w
        }
        applying = was
        fitColumns()
        if layoutOwner != nil { layout = currentLayout() }   // список получит запись, только когда столбцы поменяет человек
    }
    private var restored = false
    /// Ширины столбцов, какими их выставил человек (или обычные): от них считается подгонка под окно.
    private var desired: [String: CGFloat] = [:]
    private var everSynced = false

    func tableViewColumnDidResize(_ notification: Notification) {
        guard !applying, restored else { return }
        // Человек потянул границу столбца: нынешние ширины видимых столбцов — теперь «как он выставил».
        for c in table.tableColumns where !c.isHidden { desired[c.identifier.rawValue] = c.width }
        rememberLayoutSoon()
    }
    func tableViewColumnDidMove(_ notification: Notification) { if !applying { rememberLayoutSoon() } }

    /// Порядок и ширины столбцов запоминаются с небольшой задержкой: при растягивании окна ширины меняются десятки раз.
    private func rememberLayoutSoon() {
        layoutSave?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rememberLayout() } }
        layoutSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func rememberLayout() {
        layoutSave?.cancel()
        layoutSave = nil
        guard restored else { return }
        let l = currentLayout()
        guard l != layout else { return }
        layout = l
        if let owner = layoutOwner { ProfileColumnsMemory.setLayout(owner, l, model: model) } else { l.save() }
    }

    /// Порядок и ширины, какие сейчас на таблице.
    private func currentLayout() -> ProfileGridLayout {
        var l = ProfileGridLayout()
        l.order = table.tableColumns.map(\.identifier.rawValue)
        l.widths = desired
        if l.order == ProfileGridColumn.all.map(\.id) { l.order = [] }   // порядок «как с завода» не храним
        return l
    }

    /// Открыли свой список или вышли из него: на таблицу встают его порядок и ширины столбцов (у списка без своих
    /// столбцов и у разделов — общие). Несохранённое перед этим уходит прежнему хозяину.
    private func adoptLayout(force: Bool = false) {
        let owner = ProfileColumnsMemory.openList(model)
        guard force || owner?.id != layoutOwner else { return }
        if !force { rememberLayout() }
        layoutOwner = owner?.id
        let fresh = owner?.columns?.layout ?? ProfileGridLayout.load()
        if fresh != layout {
            layout = fresh
            placeLayout()
        }
        if layoutOwner != nil, restored { layout = currentLayout() }
    }

    /// Столбцы хозяина поменяли со стороны («Общие столбцы», «Обычные столбцы»): перечитать и расставить.
    func reloadLayout() {
        layoutSave?.cancel()
        layoutSave = nil
        adoptLayout(force: true)
        sync()
    }

    /// Расставить столбцы по `layout`: порядок — сразу, ширины — если таблица уже получила место на экране.
    private func placeLayout() {
        let was = applying
        applying = true
        defer { applying = was }
        for (to, id) in layout.ordered(ProfileGridColumn.all.map(\.id)).enumerated() {
            let from = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
            if from >= 0, from != to, to < table.numberOfColumns { table.moveColumn(from, toColumn: to) }
        }
        guard restored else { return }
        for c in table.tableColumns {
            guard let spec = ProfileGridColumn.all.first(where: { $0.id == c.identifier.rawValue }) else { continue }
            let w = min(spec.max, max(spec.min, layout.widths[spec.id] ?? spec.ideal))
            desired[spec.id] = w
            c.width = w
        }
        fitColumns()
    }

    /// Сдвинуть столбец на одно место (кнопки окошка «Столбцы») — как перетаскивание заголовка: порядок запомнится.
    func moveColumn(_ id: String, by step: Int) {
        let from = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id)), to = from + step
        guard from >= 0, to >= 0, to < table.numberOfColumns else { return }
        table.moveColumn(from, toColumn: to)
        rememberLayoutSoon()
    }

    // MARK: Меню заголовка: какие столбцы показывать

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === headerMenu else { return }
        menu.removeAllItems()
        let shown = columns.wrappedValue
        for c in table.tableColumns where c.identifier.rawValue != ProfileGridColumn.alwaysShown {
            let id = c.identifier.rawValue
            let item = NSMenuItem(title: c.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = ProfileGridColumn.isHidden(id, in: shown) ? .off : .on
            // В разделе группы «Группа» не показывается, рядом с карточкой столбцу нет места — пункт серый.
            if id == forcedHidden || crowdedOut.contains(id) { item.action = nil }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let usual = NSMenuItem(title: ProfilesModel.usualOrderTitle, action: model.sortOrder.isEmpty ? nil : #selector(usualOrder(_:)), keyEquivalent: "")
        usual.target = self
        menu.addItem(usual)
    }

    @objc private func usualOrder(_ sender: NSMenuItem) { model.sortOrder = [] }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setColumn(id, shown: sender.state != .on)
    }

    /// Показать или спрятать столбец — как галочка в меню заголовка.
    func setColumn(_ id: String, shown: Bool) {
        var c = columns.wrappedValue
        c[visibility: id] = shown ? .visible : .hidden
        columns.wrappedValue = c
        sync()
        rememberLayoutSoon()
    }

    // MARK: Меню строки

    /// Меню для строки `row` (−1 — пустое место таблицы). nil — показывать нечего.
    ///
    /// Меню собирается на каждый показ и убирается после закрытия: живое меню SwiftUI пересобиралось бы при каждом
    /// изменении в пульте — вместе с подменю на все прокси и теги (на 5000 профилей это 150 мс на любое действие).
    func prepareRowMenu(row: Int) -> NSMenu? {
        table.menu = nil
        menuWatch = nil
        let ids = ids(around: row)
        guard !ProfileGridRowMenu.entries(ids, model).isEmpty else { return nil }
        let menu = HostedMenu.make(ProfileGridRowMenu(ids: ids, model: model))
        table.menu = menu
        menuWatch = NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification, object: menu).sink { [weak self, weak menu] _ in
            // Не сразу: выбранный пункт срабатывает уже после закрытия меню.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { if let self, let menu, self.table.menu === menu { self.table.menu = nil } }
            }
        }
        return menu
    }

    // MARK: Клавиши

    /// ⌫ и «Удалить» из меню: в архив, а в архиве — удалить навсегда (с вопросом).
    func deleteKey() { model.deleteKey() }

    // MARK: Перетаскивание на группу или тег в боковом меню

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard row < rows.count else { return nil }
        // Каждая строка несёт только себя: выделенные строки таблица тянет все разом.
        return (ProfilesModel.dragPrefix + rows[row].id.uuidString) as NSString
    }

    // MARK: Наведение

    /// Указатель в точке таблицы (nil — ушёл с неё): ▶ «Открыть» у наведённой строки ярче, подсветка — под кнопкой.
    func pointerMoved(_ p: NSPoint?) {
        var id: UUID?
        var cell: ProfileGridCell?
        if let p {
            let row = table.row(at: p)
            if row >= 0, row < rows.count {
                id = rows[row].id
                let col = table.column(at: p)
                if col >= 0 { cell = table.view(atColumn: col, row: row, makeIfNecessary: false) as? ProfileGridCell }
            }
        }
        if id != hover {
            hover = id
            refreshVisible()
        }
        if hoverCell !== cell { hoverCell?.pointer(nil) }
        hoverCell = cell
        if let cell, let p { cell.pointer(cell.convert(p, from: table)) }
    }

    private func pointerAfterScroll() {
        guard hover != nil, let w = table.window else { return }
        let p = table.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        pointerMoved(table.visibleRect.contains(p) ? p : nil)
    }

    /// Наведённая строка (для проверок).
    var hoveredID: UUID? { hover }
}

/// Меню строки — не больше 12 пунктов (`ProfileRowMenu`); редкое — в подменю «Ещё». Всё есть и в строке меню, и в ⌘K.
struct ProfileGridRowMenu: View {
    let ids: [UUID]
    let model: ProfilesModel

    @MainActor static func entries(_ ids: [UUID], _ model: ProfilesModel) -> [ProfileRowMenu.Entry] {
        let app = BrowserApp.shared
        return ProfileRowMenu.entries(count: ids.count, archived: model.section == .archived,
                                      anyOpen: ids.contains { model.isOpen($0) },
                                      allPinned: ids.allSatisfy { app.profiles.profile($0)?.pinned == true })
    }

    var body: some View {
        ForEach(Array(Self.entries(ids, model).enumerated()), id: \.offset) { _, e in
            ProfileRowMenuItem(entry: e, ids: ids, model: model)
        }
    }
}

/// Сама таблица: к общей (`PieceTableView`: клавиши, меню строки) — вставка прокси, правка в строке, слежение за мышью.
@MainActor
final class ProfileGridTableView: PieceTableView {
    weak var grid: ProfileGridController?
    private var tracking: NSTrackingArea?

    /// ⌘V: строки прокси — на выделенные профили, по порядку таблицы и всегда с вопросом.
    @objc func paste(_ sender: Any?) {
        guard let model = grid?.model else { return }
        ProxyPasteAssign.paste(on: model.rows.map(\.id).filter(model.selection.contains))
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(paste(_:)) ? selectedRow >= 0 : super.validateUserInterfaceItem(item)
    }

    /// Поле правки названия или заметки в строке принимает ввод сразу, без второго щелчка.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        var v = responder as? NSView
        while let cur = v, cur !== self {
            if cur is ProfileGridCell { return true }
            v = cur.superview
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        grid?.pointerMoved(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        grid?.pointerMoved(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        grid?.pointerMoved(nil)
    }
}

/// Место своей таблицы в разделе «Профили» (SwiftUI): берёт готовую таблицу из запаса или строит новую,
/// на каждую перерисовку раздела сверяет её с моделью.
struct ProfileGridHost: NSViewRepresentable {
    @ObservedObject var model: ProfilesModel
    /// У каждого места таблицы свой владелец. Пока строится колонка карточки,
    /// старое и новое места могут существовать одновременно только у одного владельца.
    final class Owner {
        weak var grid: ProfileGridController?
        var refocus = false
    }
    let owner: Owner
    /// Профиль «Личный» с припиской «обычный браузер» (пока профилей мало).
    var personal: UUID?
    var forcedHidden: String?
    var columns: Binding<TableColumnCustomization<ProfileRow>>

    final class Container: NSView {
        var grid: ProfileGridController?
        weak var owner: Owner?
        /// Модель менялась, пока таблицу не было видно (спрятанная «Главная», H11): сверка — одна, при показе.
        var stale = false

        override func viewDidUnhide() {
            super.viewDidUnhide()
            guard stale, !isHiddenOrHasHiddenAncestor else { return }
            stale = false
            grid?.sync()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, owner?.refocus == true else { return }
            owner?.refocus = false
            DispatchQueue.main.async { [weak self] in
                guard let self, let grid = self.grid, let w = self.window, grid.model.inspectorShown,
                      grid.scroll.superview === self, !(w.firstResponder is NSText) else { return }
                w.makeFirstResponder(grid.table)
            }
        }
    }

    func makeNSView(context: Context) -> Container {
        let box = Container()
        let grid: ProfileGridController
        if let live = owner.grid, live.model === model, live.scroll.superview != nil {
            grid = live
            if let w = live.table.window, w.firstResponder === live.table { owner.refocus = true }
        } else {
            grid = ProfileGridController.take(for: model)
        }
        owner.grid = grid
        box.owner = owner
        box.grid = grid
        grid.scroll.frame = box.bounds
        box.addSubview(grid.scroll)
        return box
    }

    func updateNSView(_ box: Container, context: Context) {
        guard let grid = box.grid else { return }
        grid.columns = columns
        grid.forcedHidden = forcedHidden
        grid.personal = personal
        if box.isHiddenOrHasHiddenAncestor { box.stale = true; return }
        box.stale = false
        grid.sync()
    }

    static func dismantleNSView(_ box: Container, coordinator: ()) {
        // Таблицу уже забрало новое место (`take`) — в запас её не убирать: она на экране.
        if let grid = box.grid, grid.scroll.superview === box || grid.scroll.superview == nil {
            if let w = grid.table.window, w.firstResponder === grid.table { box.owner?.refocus = true }
            grid.rememberLayout()
            grid.park()
        }
        box.grid = nil
    }
}
