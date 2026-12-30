import AppKit

/// Вертикальные вкладки (как в Arc/Edge): список слева, включается в Настройках или меню «Вид».
/// Размеры — в `VerticalTabsMetrics` (`UI/Design/TabStripStyle.swift`); ширину и состояние (полное, значки, скрыто) задаёт
/// `TabSidebar` окна. В виде «значки» тот же список рисует узкие строки `TabRailCell`: выбор, меню, перетаскивание, клавиши общие.
@MainActor
final class VerticalTabsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    enum Look { case full, rail }

    weak var controller: BrowserWindowController? { didSet { grip.controller = controller } }
    private(set) var look = Look.full
    /// Меню всплыло над страницей: вид полный, но место у страницы прежнее.
    private(set) var isPeeking = false
    private let scroll = OverlayScrollView()   // без постоянной дорожки прокрутки, как у Safari
    private let table = TabListTable()
    private let header = NSView()
    private let footer = NSView()
    private let newButton = NSButton(title: String(localized: "  Новая вкладка"), image: .symbol("plus"), target: nil, action: nil)
    private let collapse = TabRailButton(symbol: "chevron.left.2", label: String(localized: "Сжать до значков"),
                                         tip: String(localized: "Сжать до значков"), plate: NSSize(width: 26, height: 26), pointSize: 11)
    private let plus = TabRailButton(symbol: "plus", label: String(localized: "Новая вкладка"),
                                     tip: String(localized: "Новая вкладка (⌘T)"), plate: NSSize(width: 34, height: 34), pointSize: 14)
    private let expand = TabRailButton(symbol: "chevron.right.2", label: String(localized: "Развернуть вкладки"),
                                       tip: String(localized: "Развернуть вкладки"), plate: NSSize(width: 34, height: 34), pointSize: 11)
    private let grip = TabSidebarGrip()
    private let hairline = NSView()
    private var headerHeight: NSLayoutConstraint!
    private var footerHeight: NSLayoutConstraint!
    private(set) var widthConstraint: NSLayoutConstraint!
    private(set) var leadingConstraint: NSLayoutConstraint!
    private var usualSpacing = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        let fx = NSVisualEffectView()
        fx.material = VerticalTabsMetrics.material
        fx.blendingMode = .behindWindow
        fill(with: fx)
        let col = NSTableColumn(identifier: .init("t"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = VerticalTabsMetrics.rowHeight
        table.style = .sourceList
        usualSpacing = table.intercellSpacing
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.on(self, #selector(clicked))
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.registerForDraggedTypes([TabDragPayload.type])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setAccessibilityLabel(String(localized: "Вкладки"))
        table.onMove = { [weak self] in self?.moveSelection($0) }
        table.onActivate = { [weak self] in self?.activateSelection() }
        table.onDelete = { [weak self] in self?.closeSelection() }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false   // иначе в виде «значки» за строками темнее шапки
        scroll.hasVerticalScroller = true
        newButton.isBordered = false
        newButton.alignment = .left
        newButton.on(self, #selector(newTab))
        newButton.menu = TabClipboard.plusMenu { [weak self] in self?.controller }
        collapse.onPress = { [weak self] in self?.controller?.sidebar.collapseOrPin() }
        plus.alwaysPlate = true
        plus.onPress = { [weak self] in self?.newTab() }
        expand.onPress = { [weak self] in self?.controller?.sidebar.set(.full) }

        header.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header); addSubview(footer)
        headerHeight = header.heightAnchor.constraint(equalToConstant: Self.fullHeader)
        footerHeight = footer.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor), header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor), headerHeight,
            footer.bottomAnchor.constraint(equalTo: bottomAnchor), footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor), footerHeight,
        ])
        header.place(newButton, top: VerticalTabsMetrics.newButtonTop, leading: VerticalTabsMetrics.newButtonLeading)
        header.place(collapse, top: VerticalTabsMetrics.newButtonTop - 1, trailing: 10)
        header.place(plus, top: 6, centerX: 0)
        footer.place(expand, top: 2, centerX: 0)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
        ])
        hairline.wantsLayer = true
        place(hairline, top: 0, bottom: 0, trailing: 0, width: 1)
        place(grip, top: 0, bottom: 0, trailing: 0, width: TabSidebarMetrics.grip)
        wantsLayer = true
        layer?.masksToBounds = false
        applyLook(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Подсветка выбранной строки списка слева («sourceList»; одноимённое имя в SDK помечено устаревшим, а с `style` она не возвращается).
    private static let sourceListHighlight = NSTableView.SelectionHighlightStyle(rawValue: 1) ?? .regular
    private static let fullHeader: CGFloat = 40
    private static let railHeader: CGFloat = 46

    override func updateLayer() { hairline.layer?.backgroundColor = NSColor.separatorColor.cgColor }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); hairline.layer?.backgroundColor = NSColor.separatorColor.cgColor }

    /// Положить список в окно: слева, во всю высоту; ширину и сдвиг ведёт `TabSidebar`.
    func install(in root: NSView, above anchor: NSView?) {
        translatesAutoresizingMaskIntoConstraints = false
        if let anchor { root.addSubview(self, positioned: .above, relativeTo: anchor) } else { root.addSubview(self, positioned: .below, relativeTo: nil) }
        widthConstraint = widthAnchor.constraint(equalToConstant: TabSidebarMetrics.fullWidth)
        leadingConstraint = leadingAnchor.constraint(equalTo: root.leadingAnchor)
        NSLayoutConstraint.activate([topAnchor.constraint(equalTo: root.topAnchor), bottomAnchor.constraint(equalTo: root.bottomAnchor), leadingConstraint, widthConstraint])
    }

    /// Какой вид нарисован: узкая полоса (`rail`) или полный список; всплывшее над страницей меню всегда полное.
    func setLook(_ new: Look, peeking: Bool) {
        let changed = look != new
        look = new
        let peekChanged = isPeeking != peeking
        isPeeking = peeking
        if changed { applyLook(animated: false) }
        if changed || peekChanged { refreshControls() }
        grip.isHidden = peeking
        layer?.shadowOpacity = peeking ? 0.28 : 0
        layer?.shadowRadius = 14
        layer?.shadowOffset = .zero
        layer?.shadowColor = NSColor.black.cgColor
    }

    private func refreshControls() {
        let pinning = isPeeking
        collapse.toolTip = pinning ? String(localized: "Закрепить меню") : String(localized: "Сжать до значков")
        collapse.setAccessibilityLabel(collapse.toolTip)
    }

    private func applyLook(animated: Bool) {
        let rail = look == .rail
        newButton.isHidden = rail; collapse.isHidden = rail
        plus.isHidden = !rail; expand.isHidden = !rail
        headerHeight.constant = rail ? Self.railHeader : Self.fullHeader
        footerHeight.constant = rail ? 40 : 0
        footer.isHidden = !rail
        table.rowHeight = rail ? TabSidebarMetrics.railRow : VerticalTabsMetrics.rowHeight
        table.style = rail ? .fullWidth : .sourceList
        table.selectionHighlightStyle = rail ? .none : Self.sourceListHighlight
        table.intercellSpacing = rail ? .zero : usualSpacing
        refreshControls()
        guard window != nil || superview != nil else { return }
        reloadAll()
    }

    // MARK: Список

    @objc private func newTab() { controller?.newTab(url: nil, select: true) }
    @objc private func clicked() {
        guard let c = controller, table.clickedRow >= 0, table.clickedRow < c.tabs.count else { return }
        c.select(index: table.clickedRow)
    }

    private func reloadAll() {
        table.reloadData()
        if let i = controller?.selectedIndex, i >= 0, look == .full { table.selectRowIndexes([i], byExtendingSelection: false) }
    }

    func reload() {
        guard !isHidden else { return }
        reloadAll()
    }

    /// Сменилась только выбранная вкладка: строки те же, меняется выделение.
    func selectionChanged() {
        guard !isHidden, let c = controller else { return }
        guard table.numberOfRows == c.tabs.count else { reload(); return }
        if look == .rail {
            // Подложка выбранной рисуется самой ячейкой: перерисовать видимые.
            let rows = table.rows(in: table.visibleRect)
            for r in rows.location..<(rows.location + rows.length) { (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? TabRailCell)?.needsDisplay = true }
            if c.selectedIndex >= 0 { table.scrollRowToVisible(c.selectedIndex) }
        } else if c.selectedIndex >= 0, table.selectedRow != c.selectedIndex {
            table.selectRowIndexes([c.selectedIndex], byExtendingSelection: false)
            table.scrollRowToVisible(c.selectedIndex)   // ⌃Tab, ⌘1–9 на длинном списке: выбранная не остаётся за краем
        }
    }

    func update(_ tab: BrowserTab) {
        guard !isHidden, let i = controller?.tabs.firstIndex(where: { $0 === tab }) else { return }
        table.reloadData(forRowIndexes: [i], columnIndexes: [0])
    }

    /// Значок булавки в строке закреплённой вкладки (для проверок).
    static let pinMarkID = NSUserInterfaceItemIdentifier("kaban.vtab.pin")

    func numberOfRows(in tableView: NSTableView) -> Int { controller?.tabs.count ?? 0 }

    /// Число строк, которые таблица реально построила (для проверки «1000 вкладок — построено только видимые»).
    var builtRowViews: Int {
        let rows = table.rows(in: table.visibleRect.insetBy(dx: 0, dy: -1))
        return (rows.location..<(rows.location + rows.length)).filter { table.view(atColumn: 0, row: $0, makeIfNecessary: false) != nil }.count
    }

    /// Ячейка полосы значков в строке (nil — строки нет или полный вид); для проверок.
    func railCell(at row: Int) -> TabRailCell? { table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TabRailCell }
    var rowCount: Int { table.numberOfRows }
    var tableForTests: NSTableView { table }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let c = controller, c.tabs.indices.contains(row) else { return nil }
        let tab = c.tabs[row]
        if look == .rail {
            let cell = (tableView.makeView(withIdentifier: TabRailCell.reuseID, owner: nil) as? TabRailCell) ?? TabRailCell(frame: .zero)
            let next = row + 1 < c.tabs.count ? c.tabs[row + 1] : nil
            cell.show(tab, in: c, divider: tab.pinned && next?.pinned == false)
            return cell
        }
        let icon = NSImageView()
        icon.image = TabItemView.iconImage(for: tab)
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = .secondaryLabelColor
        icon.fix(width: VerticalTabsMetrics.iconSize, height: VerticalTabsMetrics.iconSize)
        let title = NSTextField.label(tab.reloadMark + UnreadCenter.shared.shownTitle(for: tab), nil, tab.isHibernated ? .secondaryLabelColor : .labelColor, cut: .byTruncatingTail)
        title.squeeze(.defaultLow)
        var views: [NSView] = [icon, title]
        let unread = UnreadCenter.shared.shownCount(for: tab)
        if unread > 0 { views.append(UnreadBadgeView(count: unread)) }   // число непрочитанного — сразу после названия
        if tab.pinned {   // закреплённая — системный значок булавки справа от названия
            let pin = NSImageView.symbol("pin.fill", String(localized: "Закреплена"), VerticalTabsMetrics.pinSymbol, tint: .tertiaryLabelColor)
            pin.identifier = Self.pinMarkID
            views.append(pin)
        }
        if tab.isSilenced {   // звук выключен — как в полосе сверху
            views.append(NSImageView.symbol("speaker.slash.fill", String(localized: "Звук выключен"), VerticalTabsMetrics.pinSymbol, tint: .tertiaryLabelColor))
        }
        if tab.isHibernated {   // спящая — луна, чтобы было видно, почему название серое
            views.append(NSImageView.symbol("moon.fill", String(localized: "Спит"), VerticalTabsMetrics.pinSymbol, tint: .tertiaryLabelColor))
        }
        if c.split.contains(tab) {   // пара «рядом» — значок двух половин
            views.append(NSImageView.symbol("rectangle.split.2x1", String(localized: "рядом"), VerticalTabsMetrics.pinSymbol, tint: .tertiaryLabelColor))
        }
        let side = VerticalTabsMetrics.rowSideInset
        let rowView = NSStackView.row(views, spacing: VerticalTabsMetrics.rowSpacing, insets: NSEdgeInsets(top: 0, left: side, bottom: 0, right: side))
        rowView.toolTip = TabRailCell.tip(for: tab)
        rowView.setAccessibilityElement(true)
        rowView.setAccessibilityRole(.radioButton)
        rowView.setAccessibilityLabel(TabRailCell.label(for: tab, beside: c.split.contains(tab)))
        rowView.setAccessibilityValue(NSNumber(value: c.selectedTab === tab))
        return rowView
    }

    // MARK: Клавиши

    private func moveSelection(_ delta: Int) {
        guard let c = controller, !c.tabs.isEmpty else { return }
        let target = max(0, min(c.tabs.count - 1, (c.selectedIndex < 0 ? 0 : c.selectedIndex) + delta))
        c.select(index: target, takesFocus: false)   // клавиатура остаётся в списке: можно идти дальше
        table.scrollRowToVisible(target)
    }

    private func activateSelection() {
        guard let c = controller, c.selectedIndex >= 0 else { return }
        c.select(index: c.selectedIndex)   // Return — на страницу
    }

    private func closeSelection() {
        guard let c = controller, let t = c.selectedTab else { return }
        c.close(t)
    }

    // MARK: Перетаскивание

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let c = controller, c.tabs.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(TabDragPayload.write(c.tabs[row], from: c), forType: TabDragPayload.type)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        controller?.sidebar.hold()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        controller?.sidebar.release()
    }

    /// Что за вкладку несут: из этого окна или из окна того же профиля.
    private func dragged(_ info: any NSDraggingInfo) -> (from: BrowserWindowController, tab: BrowserTab)? {
        TabDragPayload.accepted(info, by: controller)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard dragged(info) != nil else { return [] }
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }   // «на» вкладку = «над» ней: так легче попасть
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let c = controller, let d = dragged(info) else { return false }
        return c.drop(d.tab, from: d.from, above: row)
    }

    // MARK: Наведение (всплытие меню)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { controller?.sidebar.pointerEntered() }
    override func mouseExited(with event: NSEvent) { controller?.sidebar.pointerExited() }
}

extension VerticalTabsView: NSMenuDelegate {
    /// Окно закрылось: пункты прошлого правого щелчка из постоянного меню таблицы убираются.
    func windowClosed() { table.menu?.removeAllItems() }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, row: table.clickedRow) }

    // Открытое меню правой кнопки держит всплывшее левое меню: иначе оно свернулось бы вместе с вкладкой под рукой.
    func menuWillOpen(_ menu: NSMenu) { if menu === table.menu { controller?.sidebar.hold() } }
    func menuDidClose(_ menu: NSMenu) { if menu === table.menu { controller?.sidebar.release() } }

    /// Пункты меню для вкладки в строке `row` (правый щелчок по ней).
    func fill(_ menu: NSMenu, row: Int) {
        menu.removeAllItems()
        guard let c = controller, row >= 0, row < c.tabs.count else { return }
        for item in TabMenu.build(for: c.tabs[row], controller: c).items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }
}
