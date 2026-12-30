// Почта, экран: список писем системной таблицей (`NSTableView`). Строки переиспользуются: при 5000 писем строится только
// видимое, прокрутка не зависит от длины списка (прежний столбец SwiftUI на длинном списке давал рывки — замер Q-ПРОГ).
// Таблица только показывает и принимает мышь: выделение, курсор и клавиши живут в модели (`MailModel`), как и раньше.
import AppKit
import SwiftUI

struct MailTable: NSViewRepresentable {
    @ObservedObject var model: MailModel
    let look: MailRowLook

    func makeCoordinator() -> MailTableKeeper { MailTableKeeper(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = MailTableView()
        table.keeper = context.coordinator
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mail"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.usesAutomaticRowHeights = false
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false
        table.floatsGroupRows = true
        table.focusRingType = .none
        table.gridStyleMask = []
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel(MailWords.listLabel)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        context.coordinator.table = table
        context.coordinator.sync(look)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.sync(look)
    }
}

/// Таблица писем: мышь отдаёт модели, ввод с клавиатуры не берёт (клавиши списка ловит `MailKeyView`).
final class MailTableView: NSTableView {
    weak var keeper: MailTableKeeper?

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        let at = row(at: convert(event.locationInWindow, from: nil))
        guard at >= 0 else { return }
        keeper?.click(at, flags: event.modifierFlags)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        keeper?.menu(row(at: convert(event.locationInWindow, from: nil)))
    }
}

@MainActor
final class MailTableKeeper: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    enum Item: Equatable {
        case group(String, Int)
        /// Письмо: место в `rows`.
        case letter(Int)
        case tail
    }

    let model: MailModel
    weak var table: NSTableView?
    private(set) var rows: [MailHeader] = []
    private(set) var items: [Item] = []
    private var place: [MailMessageKey: Int] = [:]
    private var names: [UUID: String] = [:]
    private var look = MailRowLook()
    private var version = -1
    private var grouping = MailGrouping.none
    private var tail = false
    private var selection: Set<MailMessageKey> = []
    private var cursor: MailMessageKey?
    private var copied: MailMessageKey?
    private var syncing = false

    init(model: MailModel) { self.model = model }

    // MARK: Сверка с моделью

    /// Привести таблицу к модели. Зовётся на каждое изменение модели, поэтому сначала дешёвые сравнения.
    func sync(_ look: MailRowLook) {
        guard let table else { return }
        let lookChanged = look != self.look
        self.look = look
        let wantsTail = model.hasMore
        if model.rowsVersion != version || model.settings.grouping != grouping || wantsTail != tail {
            let old = rows, oldItems = items.count, hadTail = tail
            (rows, version, grouping, tail) = (model.rows, model.rowsVersion, model.settings.grouping, wantsTail)
            names = Dictionary(model.boxes.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
            rebuild()
            let flat = grouping == .none
            if lookChanged || !flat || old.isEmpty {
                table.reloadData()
            } else if old.count == rows.count, hadTail == tail, sameKeys(old, rows, upTo: old.count) {
                refreshVisible()   // те же письма: сменились отметки
            } else if old.count < rows.count, sameKeys(old, rows, upTo: old.count) {
                // Догрузилась страница: строки добавились в конец, прокрутка остаётся на месте.
                table.noteNumberOfRowsChanged()
                if hadTail, oldItems > 0 { table.reloadData(forRowIndexes: [oldItems - 1], columnIndexes: [0]) }
                refreshVisible()
            } else {
                table.reloadData()
            }
        } else if lookChanged {
            table.reloadData()
        }
        if model.selection != selection {
            selection = model.selection
            syncing = true
            table.selectRowIndexes(IndexSet(selection.compactMap { place[$0] }), byExtendingSelection: false)
            syncing = false
        }
        if model.cursor != cursor {
            cursor = model.cursor
            if let cursor, let at = place[cursor] { table.scrollRowToVisible(at) }
        }
        if model.copied != copied {
            copied = model.copied
            refreshVisible()
        }
    }

    private func sameKeys(_ a: [MailHeader], _ b: [MailHeader], upTo count: Int) -> Bool {
        for i in 0..<count where a[i].key != b[i].key { return false }
        return true
    }

    private func rebuild() {
        items.removeAll(keepingCapacity: true)
        place.removeAll(keepingCapacity: true)
        if grouping == .none {
            for i in rows.indices { place[rows[i].key] = i; items.append(.letter(i)) }
        } else {
            // Группы идут в порядке первого появления, письма группы в общем списке стоят не подряд: место ищем по ключу.
            var index: [MailMessageKey: Int] = [:]
            for i in rows.indices { index[rows[i].key] = i }
            for section in model.sections {
                if let title = section.title { items.append(.group(title, section.rows.count)) }
                for row in section.rows {
                    guard let i = index[row.key] else { continue }
                    place[row.key] = items.count
                    items.append(.letter(i))
                }
            }
        }
        if tail { items.append(.tail) }
    }

    private func refreshVisible() {
        guard let table else { return }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for at in visible.location..<(visible.location + visible.length) where at < items.count {
            if case .letter(let i) = items[at], let cell = table.view(atColumn: 0, row: at, makeIfNecessary: false) as? MailRowCell { fill(cell, i) }
        }
    }

    private func fill(_ cell: MailRowCell, _ i: Int) {
        let h = rows[i]
        cell.fill(h, look: look, boxName: names[h.box] ?? "", pinned: model.isSenderPinned(h), copied: model.copied == h.key)
    }

    // MARK: Таблица

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch items[row] {
        case .letter: look.height
        case .group: MailRowLook.groupHeight
        case .tail: MailRowLook.tailHeight
        }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = items[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .group = items[row] { return nil }
        let id = NSUserInterfaceItemIdentifier("mail.row")
        if let ready = tableView.makeView(withIdentifier: id, owner: nil) as? MailRowView { return ready }
        let view = MailRowView()
        view.identifier = id
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case .letter(let i):
            let cell = tableView.makeView(withIdentifier: MailRowCell.reuse, owner: nil) as? MailRowCell ?? MailRowCell()
            cell.onStar = { [weak self] h in
                guard let model = self?.model else { return }
                Task { await model.setImportant(!h.isImportant, [h.key]) }
            }
            cell.onCode = { [weak self] h in self?.model.copyCode(h) }
            fill(cell, i)
            return cell
        case .group(let title, let count):
            let cell = tableView.makeView(withIdentifier: MailGroupCell.reuse, owner: nil) as? MailGroupCell ?? MailGroupCell()
            cell.fill(title, count)
            return cell
        case .tail:
            let cell = tableView.makeView(withIdentifier: MailTailCell.reuse, owner: nil) as? MailTailCell ?? MailTailCell()
            cell.fill(note: model.isCut ? MailWords.cutNote(rows.count) : nil)
            // Хвост показался — список докручен до конца: просим следующую страницу.
            if !model.isCut { Task { [model] in await model.loadMore() } }
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .letter = items[row] { true } else { false }
    }

    /// Выделение сменили не мы (VoiceOver, «Команды»): отдать его модели.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, let table else { return }
        let keys = table.selectedRowIndexes.compactMap { at -> MailMessageKey? in
            guard at < items.count, case .letter(let i) = items[at] else { return nil }
            return rows[i].key
        }
        guard Set(keys) != model.selection else { return }
        selection = Set(keys)
        if keys.count == 1 { model.click(keys[0]) } else { model.selection = selection }
    }

    // MARK: Мышь

    func click(_ at: Int, flags: NSEvent.ModifierFlags) {
        guard at < items.count, case .letter(let i) = items[at] else { return }
        model.focusList()
        model.click(rows[i].key, command: flags.contains(.command), shift: flags.contains(.shift))
    }

    /// Меню правой кнопки: по своей строке, а если она среди выбранных — по всем выбранным.
    func menu(_ at: Int) -> NSMenu? {
        guard at >= 0, at < items.count, case .letter(let i) = items[at] else { return nil }
        let h = rows[i], model = model
        let keys = model.selection.contains(h.key) ? Array(model.selection) : [h.key]
        let menu = NSMenu()
        if let code = h.found.code, !code.isEmpty { menu.addItem(ClosureMenuItem(plain: MailWords.copyCode(code)) { model.copyCode(h) }) }
        if let link = h.found.link { menu.addItem(ClosureMenuItem(plain: MailWords.openLinkInProfile) { model.openLink(link, box: h.box) }) }
        menu.addItem(ClosureMenuItem(plain: h.isRead ? MailWords.markUnread : MailWords.markRead) { Task { await model.setRead(!h.isRead, keys) } })
        menu.addItem(ClosureMenuItem(plain: h.isImportant ? MailWords.unmarkImportant : MailWords.markImportant) {
            Task { await model.setImportant(!h.isImportant, keys) }
        })
        let pinned = model.isSenderPinned(h)
        let always = ClosureMenuItem(plain: MailWords.senderAlwaysImportant(h.from.shown)) { model.pinSender(h, !pinned) }
        always.state = pinned ? .on : .off
        menu.addItem(always)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(plain: MailWords.saveAsk) { MailSave.askAndSave(model, h) })
        return menu
    }
}
