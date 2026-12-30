import AppKit
import Combine
import SwiftUI

// Таблица раздела пульта на `NSTableView` с ячейками из «кусков» (`GridPiece`): строятся только видимые строки.
// На ней «Прокси», «Куки», «Данные сайтов» и «Пароли». Таблица «Профилей» богаче (правка в строке, наведение, перетаскивание) — у неё своя, `Grid/`.
// `Table` из SwiftUI держит виды всех когда-либо показанных строк: на тысячах строк это сотни мегабайт.

@MainActor
extension GridPiece {
    /// Кнопка-значок таблицы; `title` — подсказка и подпись для чтения с экрана.
    static func button(_ symbol: String, _ title: String, _ press: @escaping @MainActor () -> Void) -> GridPiece {
        let size = GridPaint.symbolSize(symbol, size: 13)
        var b = GridPiece(kind: .symbol(symbol, 13, .secondary), natural: ceil(size.width), height: ceil(size.height))
        b.gap = 8
        b.tip = title
        b.glows = true
        b.press = press
        return b
    }
}

/// Чем заполнена ячейка: строчки текста, крутилка или одно поле, из которого можно выделить и скопировать.
struct PieceFill {
    var lines: [[GridPiece]] = []
    var spinner = false
    var selectable: String?
    /// Поле с секретом: ⌘C кладёт выделенное в буфер с пометкой «скрытое».
    var concealed = false
    /// Шрифт поля; nil — обычный текст.
    var font: NSFont?
    /// Кнопки-значки у правого края. Видны под указателем и в выделенной строке, `pinned` — всегда; с экрана читаются всегда.
    var buttons: [GridPiece] = []
    var pinned = false
    /// Подсказка на всю ячейку; считается, когда указатель задержался.
    var tip: (@MainActor () -> String)?
    /// Меню по щелчку в ячейку (вместо действия куска).
    var menu: (@MainActor () -> NSMenu)?

    /// Одна строчка обычного текста.
    @MainActor static func text(_ s: String, _ font: NSFont? = nil, _ ink: GridPaint.Ink = .primary) -> PieceFill {
        PieceFill(lines: [[.text(s, font, ink)]])
    }
}

/// Столбец. `id` — имя столбца в сортировке таблицы (`TableSort`); нет его там — по столбцу не сортируют.
struct PieceColumn<Row> {
    let id: String
    let title: String
    let min: CGFloat
    let ideal: CGFloat
    var max = ProfileGridColumn.unlimited
    let fill: @MainActor (Row) -> PieceFill
}

struct PieceTable<Row: Identifiable, Menu: View>: NSViewRepresentable {
    let rows: [Row]
    /// Заголовки групп: место в таблице → слова.
    var titles: [Int: String] = [:]
    let columns: [PieceColumn<Row>]
    let rowHeight: CGFloat
    let label: String
    var sort = TableSort<Row>(settingKey: "", columns: [])
    var order: Binding<TableSort<Row>.Order> = .constant([])
    @Binding var selection: Set<Row.ID>
    /// Двойной щелчок и Ввод; ⌫ — выделенные строки, которые видны в таблице.
    var primary: (Row.ID) -> Void = { _ in }
    let delete: ([Row.ID]) -> Void
    /// Имя, под которым готовая таблица переживает уход из раздела (`PieceTableShelf`): вернулись — та же таблица,
    /// с той же прокруткой. nil — таблица строится на каждый показ.
    var keep: String?
    /// Чьи это строки (профиль). Сменился, пока таблица лежала в запасе, — она показывается с начала.
    var scope = ""
    /// С чем таблица нарисована (`stamp`) и какие строки изменились с прошлого раза (`touched` от прошлой отметки).
    /// Заданы оба — `sync` заполняет заново только эти строки, а не все видимые; `touched` вернул nil — все.
    var stamp: AnyHashable?
    var touched: ((AnyHashable) -> Set<Row.ID>?)?
    @ViewBuilder let menu: ([Row.ID]) -> Menu

    func makeCoordinator() -> PieceTableController<Row, Menu> {
        keep.flatMap { PieceTableShelf.take($0) as? PieceTableController<Row, Menu> } ?? PieceTableController(self)
    }

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        context.coordinator.scroll.frame = box.bounds
        box.addSubview(context.coordinator.scroll)
        return box
    }

    func updateNSView(_ box: NSView, context: Context) { context.coordinator.sync(self) }

    static func dismantleNSView(_ box: NSView, coordinator: PieceTableController<Row, Menu>) { coordinator.park() }
}

/// Готовые таблицы разделов пульта между показами («Куки», «Пароли», «Прокси»): раздел закрыли — таблица лежит здесь
/// со своими строками и прокруткой, вернулись — встаёт на место, а не строится заново. По одной на имя.
@MainActor
enum PieceTableShelf {
    private static var kept: [String: AnyObject] = [:]

    static func take(_ key: String) -> AnyObject? { kept.removeValue(forKey: key) }
    /// Запертый Kaban таблиц не копит: в их строках значения куки и логины.
    static func put(_ table: AnyObject, _ key: String) {
        guard !KabanLock.shared.isLocked else { return }
        watchProfiles()
        kept[key] = table
    }
    /// Забыть запас: Kaban заперли (`KabanLock.lock`) — строки с куки и логинами в памяти не остаются; и для проверок.
    static func forget() { kept = [:] }
    /// Сколько таблиц в запасе (для проверок).
    static var count: Int { kept.count }

    private static var profileWatch: [NSObjectProtocol] = []
    /// Профиль удалили — его таблица («Куки», «Пароли») из запаса уходит вместе со строками.
    private static func watchProfiles() {
        guard profileWatch.isEmpty else { return }
        profileWatch = NotificationCenter.watch([.kabanProfilesChanged]) { dropGone() }
    }
    static func dropGone() {
        let profiles = BrowserApp.shared.profiles
        kept = kept.filter { _, table in
            guard let scope = (table as? ShelvedTable)?.shelvedProfile else { return true }
            return profiles.profile(scope) != nil
        }
    }
}

/// Таблица в запасе знает, чьи в ней строки.
@MainActor
protocol ShelvedTable: AnyObject {
    /// Профиль строк таблицы; nil — строки общие (все профили, прокси).
    var shelvedProfile: UUID? { get }
}

extension PieceTableController: ShelvedTable {
    var shelvedProfile: UUID? { shelvedScope.flatMap(UUID.init(uuidString:)) }
}

@MainActor
final class PieceTableController<Row: Identifiable, Menu: View>: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    let table = PieceTableView()
    private var spec: PieceTable<Row, Menu>
    /// Таблицу меняет программа: сообщения о выделении, сортировке и ширинах — не действия человека.
    private var applying = false
    /// Ширины, какими их выставил человек (или обычные): от них считается подгонка под окно.
    private var desired: [CGFloat]
    private var fittedWidth: CGFloat = 0
    /// Чьи строки были в таблице, когда она ушла в запас; nil — таблица на экране.
    fileprivate var shelvedScope: String?
    /// Сколько раз таблицу ставили на место из запаса (для проверок).
    private(set) var reuses = 0
    /// Отметка прошлого `sync` (`PieceTable.stamp`).
    private var syncedStamp: AnyHashable?
    /// Сколько строк `sync` заполнил заново и сколько оставил как есть (для проверок).
    private(set) var fills = 0, kept = 0

    init(_ spec: PieceTable<Row, Menu>) {
        self.spec = spec
        desired = spec.columns.map(\.ideal)
        super.init()
        table.allowsColumnReordering = false
        table.doubleAction = #selector(doubleClicked)
        table.setUp(self, rowHeight: spec.rowHeight, label: spec.label, in: scroll, columns: spec.columns.map { c in
            let column = NSTableColumn(identifier: .init(c.id))
            column.title = c.title
            column.minWidth = c.min
            column.maxWidth = c.max
            column.width = c.ideal
            if spec.sort.comparator(c.id, .forward) != nil { column.sortDescriptorPrototype = NSSortDescriptor(key: c.id, ascending: true) }
            return column
        })
    }

    // MARK: Сверка с моделью

    func sync(_ fresh: PieceTable<Row, Menu>) {
        applying = true
        defer { applying = false }
        let regrouped = spec.titles != fresh.titles
        // Только изменившиеся строки — если таблица та же (не из запаса, группы на месте) и раздел знает, что менялось.
        var only = syncedStamp.flatMap { was in fresh.touched?(was) }
        if regrouped || shelvedScope != nil { only = nil }
        syncedStamp = fresh.stamp
        spec = fresh
        if regrouped { table.reloadData() } else if table.numberOfRows != total { table.noteNumberOfRowsChanged() }
        if let was = shelvedScope {
            shelvedScope = nil
            reuses += 1
            if was != fresh.scope, total > 0 { table.scrollRowToVisible(0) }
        }
        table.showSort(spec.sort.names(spec.order.wrappedValue))
        var selected = IndexSet()
        if !spec.selection.isEmpty { for i in 0..<total { if let r = item(i), spec.selection.contains(r.id) { selected.insert(i) } } }
        if selected != table.selectedRowIndexes { table.selectRowIndexes(selected, byExtendingSelection: false) }
        table.enumerateAvailableRowViews { view, row in
            guard let r = self.item(row) else { return }
            let id = AnyHashable(r.id)
            // Строка не менялась и показывает ту же запись (порядок не сдвинулся) — её ячейки уже верны.
            if let only, !only.contains(r.id), (view.view(atColumn: 0) as? PieceCell)?.rowID == id { self.kept += 1; return }
            self.fills += 1
            for (c, column) in self.spec.columns.enumerated() {
                guard let cell = view.view(atColumn: c) as? PieceCell else { continue }
                cell.apply(column.fill(r))
                cell.rowID = id
            }
        }
        widthChanged()
    }

    /// Раздел закрыли: таблица уходит в запас. Содержимое ячеек стирается — в нём бывают показанные пароли;
    /// при возврате видимые строки заполняет `sync`.
    func park() {
        guard let key = spec.keep else { return }
        table.dropMenu()
        scroll.removeFromSuperview()
        table.enumerateAvailableRowViews { view, row in
            guard self.item(row) != nil else { return }
            for c in self.spec.columns.indices {
                guard let cell = view.view(atColumn: c) as? PieceCell else { continue }
                cell.apply(PieceFill())
                cell.rowID = nil
            }
        }
        shelvedScope = spec.scope
        PieceTableShelf.put(self, key)
    }

    private var total: Int { spec.rows.count + spec.titles.count }

    /// Запись в строке таблицы; заголовок группы и место вне таблицы — nil.
    private func item(_ row: Int) -> Row? {
        guard row >= 0, row < total, spec.titles[row] == nil else { return nil }
        return spec.rows[row - spec.titles.keys.count { $0 < row }]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { total }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { spec.titles[row] != nil }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { spec.titles[row] == nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let title = spec.titles[row] {
            let cell = PieceCell()
            cell.apply(.text(title, GridPaint.heading, .secondary))
            return cell
        }
        guard let id = tableColumn?.identifier, let r = item(row), let column = spec.columns.first(where: { $0.id == id.rawValue }) else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PieceCell ?? PieceCell()
        cell.identifier = id
        cell.apply(column.fill(r))
        cell.rowID = AnyHashable(r.id)
        return cell
    }

    // MARK: Действия человека

    /// Выделенные строки, которые видны в таблице, по порядку.
    private var selectedIDs: [Row.ID] { table.selectedRowIndexes.compactMap { item($0)?.id } }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !applying { spec.selection = Set(selectedIDs) }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applying else { return }
        spec.order.wrappedValue = tableView.sortDescriptors.compactMap { d in d.key.flatMap { spec.sort.comparator($0, d.ascending ? .forward : .reverse) } }
    }

    @objc private func doubleClicked() { if let r = item(table.clickedRow) { spec.primary(r.id) } }

    func primaryKey() { if let id = selectedIDs.first { spec.primary(id) } }

    func deleteKey() { if case let ids = selectedIDs, !ids.isEmpty { spec.delete(ids) } }

    /// Меню строки: для выделенных, а щёлкнули по невыделенной — только для неё. Собирается на каждый показ:
    /// постоянное меню SwiftUI пересобиралось бы при каждом изменении модели.
    func prepareRowMenu(row: Int) -> NSMenu? {
        item(row).map { NSHostingMenu(rootView: spec.menu(table.selectedRowIndexes.contains(row) ? selectedIDs : [$0.id])) }
    }

    // MARK: Ширины столбцов

    func widthChanged() {
        let visible = scroll.contentSize.width - scroll.contentInsets.left - scroll.contentInsets.right
        guard table.window != nil, visible > 1, visible != fittedWidth else { return }
        fittedWidth = visible
        let room = visible - 2 * ProfileGridController.edge - table.intercellSpacing.width * CGFloat(spec.columns.count - 1)
        let widths = ProfileGridController.fitted(zip(desired, spec.columns).map { ($0, $1.min, $1.max) }, room: room)
        let was = applying
        applying = true
        for (c, w) in zip(table.tableColumns, widths) where c.width != w { c.width = w }
        applying = was
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        if !applying { desired = table.tableColumns.map(\.width) }
    }
}

/// Сама таблица: общая настройка, слежение за шириной, Ввод, ⌫ и меню строки. От неё же — таблица профилей.
@MainActor
class PieceTableView: NSTableView {
    private weak var owner: (any PieceTableOwner)?
    private var watchers: [AnyCancellable] = []

    /// Вид и поведение, общие для обеих таблиц; столбцы; место в области прокрутки.
    func setUp(_ owner: any PieceTableOwner, rowHeight: CGFloat, label: String, in scroll: NSScrollView, columns: [NSTableColumn]) {
        self.owner = owner
        dataSource = owner
        delegate = owner
        target = owner
        style = .inset
        self.rowHeight = rowHeight
        usesAutomaticRowHeights = false
        rowSizeStyle = .custom
        intercellSpacing = NSSize(width: 17, height: 0)
        usesAlternatingRowBackgroundColors = true
        allowsMultipleSelection = true
        allowsTypeSelect = false   // набор букв — в окне пульта (`ControlCenterMenus.tableKey`)
        columnAutoresizingStyle = .noColumnAutoresizing   // ширины под окно подгоняет хозяин (`widthChanged`)
        focusRingType = .none
        setAccessibilityLabel(label)
        columns.forEach(addTableColumn)
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]
        // Ширина видимой части меняется с окном, боковым меню и постоянной полосой прокрутки (её 17 точек).
        for view in [scroll, scroll.contentView] {
            view.postsFrameChangedNotifications = true
            watchers.append(NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: view)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.owner?.widthChanged() } })
        }
    }

    /// Стрелка в заголовке — по сортировке модели (щелчок по заголовку, возврат из памяти, свой список).
    func showSort(_ want: [(name: String, ascending: Bool)]) {
        let have = sortDescriptors
        guard want.count != have.count || zip(want, have).contains(where: { $0.name != $1.key || $0.ascending != $1.ascending }) else { return }
        sortDescriptors = want.map { NSSortDescriptor(key: $0.name, ascending: $0.ascending) }
    }

    /// Таблица встала в окно уже с готовым размером (раздел переключили в открытом пульте) — расставить столбцы.

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { owner?.widthChanged() }
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        switch event.keyCode {
        case 36 where plain, 76 where plain: owner?.primaryKey()
        // Зажатая ⌫ не должна удалять (убирать в архив) строку за строкой: автоповтор пропускаем.
        case 51 where plain, 117 where plain: if !event.isARepeat { owner?.deleteKey() }
        default: super.keyDown(with: event)
        }
    }

    /// «Удалить» из меню «Правка».
    @objc func delete(_ sender: Any?) { owner?.deleteKey() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(delete(_:)) ? selectedRow >= 0 : super.validateUserInterfaceItem(item)
    }

    private var menuWatch: AnyCancellable?

    override func menu(for event: NSEvent) -> NSMenu? {
        menu = owner?.prepareRowMenu(row: row(at: convert(event.locationInWindow, from: nil)))
        // Меню держит строки, для которых открыто (у куки и паролей — вместе со значениями): после закрытия оно
        // отпускается, иначе удалённая кука жила бы в памяти до следующего меню этой таблицы.
        menuWatch = menu.map { shown in
            NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification, object: shown).sink { [weak self, weak shown] _ in
                // Не сразу: выбранный пункт срабатывает уже после закрытия меню.
                DispatchQueue.main.asyncAfter(deadline: .now() + PieceTableView.menuLinger) {
                    MainActor.assumeIsolated { if let self, let shown, self.menu === shown { self.dropMenu() } }
                }
            }
        }
        return menu == nil ? nil : super.menu(for: event)   // системная таблица сама обводит строку, для которой открыто меню
    }

    /// Сколько меню живёт после закрытия.
    static var menuLinger: TimeInterval = 1

    func dropMenu() { menu = nil; menuWatch = nil }
}

/// Хозяин таблицы: её данные и то, что она делает по клавишам, по правой кнопке и при смене ширины.
@MainActor
protocol PieceTableOwner: NSTableViewDataSource, NSTableViewDelegate {
    func widthChanged()
    func primaryKey()
    func deleteKey()
    func prepareRowMenu(row: Int) -> NSMenu?
}
extension PieceTableController: PieceTableOwner {}

/// Общая основа ячеек обеих таблиц (`PieceCell` и `ProfileGridCell`): область нажатия, нажатие «по отпусканию», крутилка,
/// подсказки и куски для чтения с экрана. Сами куски и их раскладка — у наследников.
@MainActor
class GridCell: NSTableCellView, NSViewToolTipOwner {
    private var spinner: NSProgressIndicator?
    /// Готовые куски для чтения с экрана; раскладка их сбрасывает.
    var spokenCache: [Any]?

    override var isFlipped: Bool { true }

    /// Показать или убрать крутилку посреди ячейки.
    func setSpinner(_ on: Bool) {
        if on, spinner == nil {
            let s = NSProgressIndicator()
            s.style = .spinning
            s.controlSize = .small
            s.startAnimation(nil)
            addSubview(s)
            spinner = s
        } else if !on {
            spinner?.removeFromSuperview()
            spinner = nil
        }
    }

    /// Раскладка сменилась: крутилка — посередине, куски для чтения с экрана — заново, ячейку перерисовать.
    func laidOut() {
        spinner?.frame = NSRect(x: ((bounds.width - 16) / 2).rounded(.down), y: ((bounds.height - 16) / 2).rounded(.down), width: 16, height: 16)
        spokenCache = nil
        needsDisplay = true
    }

    /// Область нажатия куска — не меньше 24×24 (`HitArea`); `leading` и `trailing` — предел расширения в эту сторону.
    func grown(_ rect: NSRect, leading: CGFloat? = nil, trailing: CGFloat? = nil) -> NSRect {
        let o = HitArea.outset(for: rect.size, leading: leading, trailing: trailing, vertical: nil)
        return NSRect(x: rect.minX - o.leading, y: rect.minY - o.top, width: rect.width + o.leading + o.trailing, height: rect.height + o.top + o.bottom)
    }

    /// Как у кнопки: действие — по отпусканию внутри области; увели мышь — ничего не произошло. Ждёт отпускания,
    /// true — отпустили внутри `area`; `moved` — на каждое движение: внутри ли указатель.
    func released(in area: NSRect, moved: (Bool) -> Void = { _ in }) -> Bool {
        var inside = true
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            inside = area.contains(convert(e.locationInWindow, from: nil))
            moved(inside)
            if e.type == .leftMouseUp { break }
        }
        return inside
    }

    /// Что сказать в подсказке в этой точке (спрашивает система, когда указатель задержался).
    func tip(at p: NSPoint) -> String { "" }

    nonisolated func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated { tip(at: point) }
    }

    /// Кусок ячейки для чтения с экрана. Надпись без значения читается значением, остальное — подписью.
    func spoken(_ role: NSAccessibility.Role, _ label: String, _ value: String?, _ rect: NSRect, press: (@MainActor () -> Void)? = nil) -> GridSpoken {
        let e = GridSpoken()
        e.setAccessibilityParent(self)
        e.setAccessibilityRole(role)
        if role == .staticText, value == nil { e.setAccessibilityValue(label) } else { e.setAccessibilityLabel(label); e.setAccessibilityValue(value) }
        e.setAccessibilityFrameInParentSpace(NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        e.press = press
        return e
    }
}

/// Ячейка: рисует свои куски сама. Куски строчки идут слева направо, место достаётся сперва первым.
@MainActor
final class PieceCell: GridCell {
    /// Чья запись в ячейке сейчас (номер строки данных); nil — заголовок группы или стёртая ячейка.
    var rowID: AnyHashable?
    private(set) var fill = PieceFill()
    private var field: NSTextField?
    private var pointerArea: NSTrackingArea?
    /// Стрелочка у правого края: по щелчку откроется список.
    private var arrow: GridPiece?

    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    /// Раскладка — один раз перед рисованием, сколько бы раз ни сменились размер и содержимое.
    override func layout() {
        super.layout()
        relayout()
    }

    func apply(_ fill: PieceFill) {
        self.fill = fill
        spokenCache = nil
        setSpinner(fill.spinner)
        if let text = fill.selectable {
            if let old = field, (old is SecretLabel) != fill.concealed { old.removeFromSuperview(); field = nil }
            let f = field ?? (fill.concealed ? SecretLabel(labelWithString: "") : NSTextField(labelWithString: ""))
            if field == nil {
                f.isSelectable = true
                f.lineBreakMode = .byTruncatingTail
                addSubview(f)
                field = f
                textField = f   // системная таблица сама перекрасит текст выделенной строки
            }
            if f.stringValue != text { f.stringValue = text }
            if case let font = fill.font ?? GridPaint.body, f.font != font { f.font = font }
        } else {
            field?.removeFromSuperview()
            field = nil
        }
        if fill.buttons.isEmpty == (pointerArea != nil) {
            pointerArea.map(removeTrackingArea)
            pointerArea = fill.buttons.isEmpty ? nil : NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
            pointerArea.map(addTrackingArea)
        }
        needsLayout = true
    }

    private func relayout() {
        let height = fill.lines.reduce(CGFloat(fill.lines.count - 1)) { $0 + ($1.map(\.height).max() ?? 0) }   // между строчками — 1
        // Кнопки стоят от правого края; область нажатия каждой — до следующей.
        var edge = bounds.width
        for i in fill.buttons.indices.reversed() {
            let b = fill.buttons[i]
            let rect = NSRect(x: edge - b.natural, y: ((bounds.height - b.height) / 2).rounded(.down), width: b.natural, height: b.height), hit = grown(rect, trailing: 0)
            fill.buttons[i].rect = rect
            fill.buttons[i].hit = hit
            edge = Swift.min(rect.minX - b.gap, hit.minX)
        }
        let room = edge - (fill.menu == nil ? 0 : 20)
        arrow = fill.menu.map { _ in
            var a = GridPiece(kind: .symbol("chevron.down", 9, .primary), natural: 10, height: 10)
            a.rect = NSRect(x: bounds.width - 14, y: ((bounds.height - 10) / 2).rounded(.down), width: 10, height: 10)
            return a
        }
        var y = ((bounds.height - height) / 2 / GridPaint.pixel).rounded(.down) * GridPaint.pixel
        for l in fill.lines.indices {
            let h = fill.lines[l].map(\.height).max() ?? 0
            var x: CGFloat = 0
            for i in fill.lines[l].indices {
                let p = fill.lines[l][i]
                let w = Swift.min(p.natural, Swift.max(0, room - x))
                fill.lines[l][i].rect = NSRect(x: x, y: y + (h - p.height) / 2, width: w, height: p.height)
                x += w + p.gap
            }
            y += h + 1
        }
        // Поле рисует текст с отступом в 2 точки — сдвинуть, чтобы он стоял вровень с соседними строками.
        if let field { field.frame = NSRect(x: -2, y: ((bounds.height - 16) / 2).rounded(.down), width: room + 4, height: 16) }
        removeAllToolTips()
        if fill.tip != nil || pieces.contains(where: { $0.tip != nil }) { addToolTip(bounds, owner: self, userData: nil) }
        laidOut()
    }

    var pieces: [GridPiece] { fill.lines.flatMap { $0 } + fill.buttons }

    /// Где указатель в этой ячейке: спрашивается в миг рисования, поэтому не отстаёт от прокрутки и подмены строк.
    private var pointer: NSPoint? {
        guard !fill.buttons.isEmpty, let window else { return nil }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return visibleRect.contains(p) ? p : nil
    }

    override func mouseEntered(with event: NSEvent) { needsDisplay = true }
    override func mouseExited(with event: NSEvent) { needsDisplay = true }
    override func mouseMoved(with event: NSEvent) { needsDisplay = true }

    /// Видны ли кнопки сейчас.
    var showsButtons: Bool { fill.pinned || pointer != nil || (superview as? NSTableRowView)?.isSelected == true }

    override func draw(_ dirtyRect: NSRect) {
        let emphasized = backgroundStyle == .emphasized
        let pointer = pointer
        if showsButtons { for b in fill.buttons { b.draw(emphasized: emphasized, pressed: false, hovering: HitArea.glowAlways || pointer.map(area(b).contains) == true) } }
        for var p in fill.lines.joined() {
            // Синяя ссылка на синей выделенной строке не читается — там она белая.
            if emphasized, p.press != nil, case .text(let s, let font, _, let mode) = p.kind { p.kind = .text(s, font, .primary, mode) }
            p.draw(emphasized: emphasized, pressed: false, hovering: false)
        }
        arrow?.draw(emphasized: emphasized, pressed: false, hovering: false)
    }

    // MARK: Нажатия

    /// Область нажатия куска — не ниже 24 точек (`HitArea`).
    func area(_ p: GridPiece) -> NSRect { (p.hit ?? grown(p.rect)).intersection(bounds) }

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        guard let p = (pieces + [arrow].compactMap { $0 }).first(where: { ($0.press != nil || fill.menu != nil) && area($0).contains(at) }) else { return super.mouseDown(with: event) }
        if fill.menu != nil { return openMenu() }
        if released(in: area(p)) { p.press?() }
    }

    func openMenu() { fill.menu?().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self) }

    // MARK: Подсказки и чтение с экрана

    override func tip(at p: NSPoint) -> String { pieces.first { $0.tip != nil && area($0).contains(p) }?.tip ?? fill.tip?() ?? "" }

    override func accessibilityChildren() -> [Any]? {
        layoutSubtreeIfNeeded()
        if let spokenCache { return spokenCache }
        let text = field.map { NSAccessibility.unignoredChildren(from: [$0]) } ?? []
        let all: [GridSpoken] = pieces.compactMap { p in
            // Кусок без слов (кнопка, кружок состояния) читается своей подсказкой или подсказкой ячейки.
            let text = if case .text(let s, _, _, _) = p.kind { s } else { p.tip ?? fill.tip?() ?? "" }
            guard !text.isEmpty else { return nil }
            let role: NSAccessibility.Role = fill.menu != nil ? .popUpButton : p.press != nil ? .button : .staticText
            let e = spoken(role, text, nil, p.rect, press: p.press)
            if fill.menu != nil { e.press = { [weak self] in self?.openMenu() } }
            e.setAccessibilityHelp(p.tip ?? fill.tip?())
            return e
        }
        spokenCache = text + all
        return spokenCache
    }
}

/// Подпись с секретом: выделять можно, а копируется и вырезается только с пометкой «скрытое».
final class SecretLabel: NSTextField {
    override class var cellClass: AnyClass? { get { SecretLabelCell.self } set {} }
}

private final class SecretLabelCell: NSTextFieldCell {
    private var editor: SecretEditor?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        if let editor { return editor }
        let made = SecretEditor()
        made.isFieldEditor = true
        editor = made
        return made
    }
}

private final class SecretEditor: NSTextView {
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else { return }
        NSPasteboard.general.putConcealed((string as NSString).substring(with: range))
    }

    override func cut(_ sender: Any?) { copy(sender) }

    /// Перетаскивание и «Службы» отдали бы пароль открытым текстом.
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool { false }
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
}
