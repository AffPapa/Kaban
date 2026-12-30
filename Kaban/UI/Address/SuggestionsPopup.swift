import AppKit

/// Выпадающий список подсказок под адресной строкой. Вид (высота строки, отступы, скругление) — в `SuggestionsStyle`.
@MainActor
final class SuggestionsPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var panel: NSPanel?
    private let table = NSTableView()
    private var items: [Suggestion] = []
    var onPick: ((Suggestion) -> Void)?
    var isVisible: Bool { panel?.isVisible ?? false }
    var selected: Suggestion? { table.selectedRow >= 0 && table.selectedRow < items.count ? items[table.selectedRow] : nil }

    var selectedIndex: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }

    func show(_ items: [Suggestion], below view: NSView, select: Int? = nil) {
        self.items = items
        guard let win = view.window, !items.isEmpty else { close(); return }
        let p = panel ?? makePanel()
        table.reloadData()
        if let select, items.indices.contains(select) { table.selectRowIndexes([select], byExtendingSelection: false) } else { table.deselectAll(nil) }
        p.setFrame(Self.frame(rows: items.count, bar: win.convertToScreen(view.convert(view.bounds, to: nil)), window: win.frame), display: true)
        let appearing = p.parent == nil
        if appearing {
            // Лёгкое проявление, как у Safari; при «Уменьшить движение» — сразу.
            p.alphaValue = Motion.allowed(in: win) ? 0 : 1
            win.addChildWindow(p, ordered: .above)
        }
        p.orderFront(nil)
        p.invalidateShadow()   // форма панели меняется с числом строк: без этого тень остаётся от прежней формы или пропадает
        if appearing, p.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = Motion.fade; p.animator().alphaValue = 1 }
        }
    }

    /// Место списка на экране: под строкой, шире её на `sideOutset` с каждой стороны, но не шире окна.
    static func frame(rows: Int, bar: NSRect, window: NSRect) -> NSRect {
        let h = CGFloat(rows) * SuggestionsStyle.rowHeight + 2 * SuggestionsStyle.verticalPadding
        let room = max(0, min(bar.minX - window.minX, window.maxX - bar.maxX) - SuggestionsStyle.windowMargin)
        let out = min(SuggestionsStyle.sideOutset, room)
        return NSRect(x: bar.minX - out, y: bar.minY - h - SuggestionsStyle.gapBelowBar, width: bar.width + 2 * out, height: h)
    }

    func move(_ d: Int) {
        guard isVisible, !items.isEmpty else { return }
        let next = max(0, min(items.count - 1, table.selectedRow + d))
        table.selectRowIndexes([next], byExtendingSelection: false)
    }

    func close() {
        table.deselectAll(nil)   // спрятанная подсказка не должна открыться по Вводу
        if let p = panel { p.parent?.removeChildWindow(p); p.orderOut(nil) }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        let col = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = SuggestionsStyle.rowHeight
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.on(self, #selector(clicked))
        let holder = NSView()
        holder.place(table, top: SuggestionsStyle.verticalPadding, leading: 0, bottom: SuggestionsStyle.verticalPadding, trailing: 0)
        // macOS 26+: системное стекло; раньше — материал меню.
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = SuggestionsStyle.cornerRadius
            glass.contentView = holder
            p.contentView = glass
        } else {
            let fx = NSVisualEffectView()
            fx.material = SuggestionsStyle.material
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = SuggestionsStyle.cornerRadius
            fx.layer?.masksToBounds = true
            holder.frame = fx.bounds
            holder.autoresizingMask = [.width, .height]
            fx.addSubview(holder)
            p.contentView = fx
        }
        panel = p
        return p
    }

    @objc private func clicked() { if let s = selected { onPick?(s) } }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SuggestionRowView() }

    /// Строка списка: значок вида подсказки в плитке, заголовок, серая подпись (адрес) мельче.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let s = items[row]
        let tile = SuggestionTileView()
        tile.place(NSImageView.symbol(s.symbol, nil, SuggestionsStyle.iconSymbol, tint: SuggestionsStyle.iconTint), centerX: 0, centerY: 0)
        tile.fix(width: SuggestionsStyle.tileSize, height: SuggestionsStyle.tileSize)
        let title = NSTextField.label(s.title, SuggestionsStyle.titleFont, cut: .byTruncatingTail)
        let detail = NSTextField.label(s.detail, SuggestionsStyle.detailFont, SuggestionsStyle.detailColor, cut: .byTruncatingMiddle)
        title.squeeze(.defaultHigh)
        detail.squeeze(.defaultLow)
        let side = SuggestionsStyle.rowSideInset
        return NSStackView.row([tile, title, detail], spacing: SuggestionsStyle.rowSpacing, insets: NSEdgeInsets(top: 0, left: side, bottom: 0, right: side))
    }
}

/// Строка списка подсказок: выделение — скруглённая плашка с отступами от краёв (как в Safari), всегда «активного» цвета:
/// список — не ключевое окно, без этого выделение было бы серым.
final class SuggestionRowView: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        let r = bounds.insetBy(dx: SuggestionsStyle.selectionInset, dy: 1)
        NSBezierPath(roundedRect: r, xRadius: SuggestionsStyle.selectionRadius, yRadius: SuggestionsStyle.selectionRadius).fill()
    }
}

/// Плитка под значком подсказки; цвет берётся при каждой перерисовке — следует светлой и тёмной теме.
final class SuggestionTileView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = SuggestionsStyle.tileRadius
        layer?.backgroundColor = SuggestionsStyle.tileFill.cgColor
    }
}
