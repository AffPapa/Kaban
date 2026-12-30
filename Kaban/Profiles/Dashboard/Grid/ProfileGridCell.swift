// Ячейка своей таблицы профилей: рисует все столбцы, правка в строке, слова для VoiceOver.
import AppKit
import SwiftUI

/// Поле правки прямо в строке: название профиля или первая строка заметки.
enum GridEditor: Equatable { case name, note }

/// Ячейка своей таблицы профилей. Рисует себя сама из «кусков» (`GridPiece`): текст, кружки, значки, плашка статуса —
/// без видов SwiftUI внутри, поэтому тысяча перестановок строк стоит как перерисовка одного экрана.
/// Виды SwiftUI появляются в ячейке только на время правки названия или заметки (одно поле на всю таблицу).
@MainActor
final class ProfileGridCell: GridCell {
    let column: String
    weak var grid: ProfileGridController?
    private(set) var state: ProfileGridRowState?
    private(set) var pieces: [GridPiece] = []
    /// Подсказка и подпись для чтения с экрана на всю ячейку (когда ячейка читается одним куском).
    private var cellTip: String?
    private var cellSpoken: (label: String, value: String?)?
    /// Действие по щелчку в любом месте ячейки (заметка выделенной строки) и то же действие для чтения с экрана.
    private var cellPress: (@MainActor () -> Void)?
    private var cellAction: (name: String, run: @MainActor () -> Void)?
    private var centered = false
    private var pressed: Int? { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var hoverPiece: Int?
    private var editor: (kind: GridEditor, id: UUID, view: NSView)?
    private var tipRects: [NSRect] = []

    init(column: String) {
        self.column = column
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(column)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let scale = window?.backingScaleFactor, scale > 0, GridPaint.pixel != 1 / scale else { return }
        GridPaint.pixel = 1 / scale
        relayout()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if oldValue != backgroundStyle { needsDisplay = true } }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        pressed = nil
        hoverPiece = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if old != newSize { relayout() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Состояние

    /// Показать строку. Без изменений ничего не делает.
    func apply(_ s: ProfileGridRowState) {
        guard s != state else { return }
        // Выделение и наведение видны только в «Открыть» (кнопка становится ярче и бледнее), остальные ячейки ради них
        // заново не собираются: «Отметить все» меняет выделение у всех строк на экране разом.
        if column != "launch", var old = state {
            old.selected = s.selected
            old.hovered = s.hovered
            if old == s { state = s; return }
        }
        state = s
        build(s)
        relayout()
    }

    private func build(_ s: ProfileGridRowState) {
        cellTip = nil; cellSpoken = nil; cellPress = nil; cellAction = nil; centered = false
        var showSpinner = false
        let r = s.row
        let id = r.id
        switch column {
        case "number":
            var p = GridPiece.text(r.number > 0 ? "\(r.number)" : "", GridPaint.digits, .secondary)
            p.spoken = String(localized: "Номер \(r.number)")
            pieces = [p]
        case "name":
            pieces = nameSet(s)
        case "launch":
            centered = true
            let open = s.windows > 0
            if s.launching {
                pieces = []
                showSpinner = true
                cellTip = String(localized: "Открывается…")
                cellSpoken = (String(localized: "Профиль «\(r.name)» открывается"), nil)
            } else if r.profile.state == .archived {
                pieces = []
            } else {
                let name = open ? "stop.circle" : "play.fill"
                let size = GridPaint.symbolSize(name, size: 13)
                var b = GridPiece(kind: .symbol(name, 13, .secondary), natural: ceil(size.width), height: ceil(size.height))
                b.glows = true
                // ▶ есть у каждой строки: бледная, а под указателем и у выделенной — в полную силу, как и ◻︎ открытого.
                b.dim = open || s.hovered || s.selected ? 1 : GridPiece.restingDim
                b.role = .button
                b.tip = open ? String(localized: "Закрыть все окна профиля") : String(localized: "Открыть профиль")
                b.spoken = open ? String(localized: "Закрыть окна профиля «\(r.name)»") : String(localized: "Открыть профиль «\(r.name)»")
                b.press = { [weak self] in
                    guard let model = self?.grid?.model else { return }
                    if open { model.closeWindows([id]) } else { model.open([id]) }
                }
                pieces = [b]
            }
        case "accounts":
            if r.accountFirst.isEmpty {
                pieces = []
            } else {
                var first = GridPiece.text(LoginMask.shown(r.accountFirst), style: GridPaint.middle)
                first.gap = 5
                pieces = [first]
                if r.accountsMore > 0 { pieces.append(.text("+\(r.accountsMore)", GridPaint.digits, .secondary, flexible: false)) }
                cellTip = LoginMask.shown(r.accountsHelp)
                cellSpoken = (String(localized: "Аккаунты: \(LoginMask.shown(r.accounts))"), nil)
            }
        case "proxy":
            if r.proxyWaits {
                // Не цветом одним: слово «Нет прокси» и значок; щелчок — что сделать.
                let size = GridPaint.symbolSize("exclamationmark.triangle.fill", size: 10)
                var sign = GridPiece(kind: .symbol("exclamationmark.triangle.fill", 10, .tint(.systemOrange)), natural: ceil(size.width), height: ceil(size.height))
                sign.gap = 5
                var mark = GridPiece.text(String(localized: "Нет прокси"), nil, .tint(.systemOrange))
                mark.role = .button
                mark.spoken = String(localized: "Нет прокси")
                mark.spokenValue = r.proxyStateTitle
                mark.tip = r.proxyStateTitle + "\n" + String(localized: "Щёлкните — покажем, что сделать")
                mark.press = { ProxyStateMenu.popUp(profile: id) }
                pieces = [sign, mark]
                cellTip = r.proxyStateTitle
                cellSpoken = (String(localized: "Нет прокси"), r.proxyStateTitle)
            } else if r.proxyState == .none {
                var p = GridPiece.text(String(localized: "Без прокси"), nil, .secondary)
                p.spoken = String(localized: "Без прокси")
                pieces = [p]
            } else {
                let color: NSColor = r.proxyState == .ok ? .systemGreen : r.proxyState == .fail ? .systemRed : .secondaryLabelColor
                var dot = GridPiece(kind: .dot(color, 7, r.proxyState == .unchecked ? 0.4 : 1), natural: 7, height: 7)
                dot.gap = 6
                let title = "\(r.proxyFlag) \(r.proxyName)"
                pieces = [dot, .text(title, nil, r.proxyState == .fail ? .tint(.systemRed) : .primary)]
                cellTip = r.proxyHelp
                if r.proxyState == .fail {
                    // Красный прокси нажимается: причина и что сделать — сразу под рукой.
                    pieces[1].role = .button
                    pieces[1].tip = r.proxyHelp + "\n" + String(localized: "Щёлкните — покажем, что сделать")
                    pieces[1].spoken = title
                    pieces[1].spokenValue = r.proxyStateTitle
                    pieces[1].press = { ProxyStateMenu.popUp(profile: id) }
                }
                cellSpoken = (title, r.proxyStateTitle)
            }
        case "group":
            var p = GridPiece.text(r.groupName.isEmpty ? "—" : r.groupName, nil, .secondary)
            p.spoken = r.groupName.isEmpty ? "—" : r.groupName
            pieces = [p]
        case "tags":
            let t = r.tags.joined(separator: ", ")
            var p = GridPiece.text(t, nil, .secondary)
            p.spoken = t
            pieces = [p]
        case "status":
            let shown = r.status
            var p: GridPiece
            if shown.isEmpty {
                p = .text("—", nil, .tertiary, flexible: false)
            } else {
                let color = ProfileStages.stage(r.profile.status).map { ProfileColorPalette.color($0.color) }
                p = GridPiece(kind: .pill(shown, color), natural: GridPaint.width(shown, GridPaint.captionMedium) + 14,
                              height: GridPaint.lineHeight(GridPaint.captionMedium) + 4, flexible: true)
            }
            p.role = .button
            p.tip = String(localized: "Щёлкните, чтобы сменить этап")
            p.spoken = shown.isEmpty ? String(localized: "Этап не задан") : String(localized: "Этап: \(shown)")
            p.press = { [weak self] in self?.grid?.model.statusMenu(for: r) }
            pieces = [p]
        case "note":
            if s.editingNote {
                pieces = [GridPiece(kind: .slot(.note), natural: .greatestFiniteMagnitude, height: 22, flexible: true)]
            } else {
                // «Скрывать логины» действует и на логин, который список аккаунтов записал в заметку («Логин: …»).
                let note = AccountNote.shown(r.profile.note)
                let line = ProfileNote.firstLine(note)
                pieces = [.text(line, nil, .secondary)]
                cellTip = ProfileNote.help(note: note, canEdit: s.onlySelected)
                cellSpoken = (line.isEmpty ? String(localized: "Заметки нет") : String(localized: "Заметка: \(line)"), nil)
                cellAction = (String(localized: "Изменить заметку"), { ProfilesWindow.model.editNote(id) })
                if s.onlySelected { cellPress = { ProfileNoteEdit.shared.clicked(id) } }
            }
        case "lastOpened":
            let t = r.profile.lastOpenedAt.map { $0.formatted(.relative(presentation: .named)) } ?? "—"
            var p = GridPiece.text(t, nil, .secondary)
            p.spoken = t
            pieces = [p]
        default:
            pieces = []
        }
        setSpinner(showSpinner)
    }

    /// Ячейка «Профиль»: светофор, значок в кружке цвета профиля, название (или поле правки), приписки и значки.
    private func nameSet(_ s: ProfileGridRowState) -> [GridPiece] {
        let r = s.row
        var out: [GridPiece] = []
        // Светофор здоровья: зелёный, жёлтый, красный; причина словами — в подсказке. В архиве его нет.
        if r.profile.state == .active {
            let level = r.health.level
            let color: NSColor = level == .ok ? .systemGreen : level == .warn ? .systemYellow : .systemRed
            // Зелёных — сотни: они спокойнее, чтобы глаз цеплялся за жёлтые и красные.
            var d = GridPiece(kind: .dot(color, 8, level == .ok ? 0.55 : 1), natural: 8, height: 8)
            d.role = .image
            d.tip = r.health.help
            d.spoken = String(localized: "Состояние профиля")
            d.spokenValue = r.health.spoken
            out.append(d)
        }
        out.append(GridPiece(kind: .icon(r.profile.icon, ProfileColorPalette.color(r.profile.color)), natural: 20, height: 20))
        if s.renaming {
            out.append(GridPiece(kind: .slot(.name), natural: .greatestFiniteMagnitude, height: 22, flexible: true))
        } else {
            var n = GridPiece.text(r.name, GridPaint.medium)
            n.spoken = r.name
            out.append(n)
        }
        // «Личный» — обычный браузер человека: пока профилей мало, это сказано прямо в строке (`PultScale`).
        if s.personal {
            var c = GridPiece.text(String(localized: "обычный браузер"), GridPaint.caption, .secondary)
            c.tip = String(localized: "Без маскировки, как Safari. Для клиентов и аккаунтов заведите отдельные профили")
            c.spoken = String(localized: "обычный браузер")
            out.append(c)
        }
        if r.pinned {
            let size = GridPaint.symbolSize("pin.fill", size: 10)
            var p = GridPiece(kind: .symbol("pin.fill", 10, .secondary), natural: ceil(size.width), height: ceil(size.height))
            p.role = .image
            p.tip = String(localized: "Закреплён наверху")
            p.spoken = String(localized: "Закреплён")
            out.append(p)
        }
        if let text = UnreadCenter.tabText(s.unread) {
            let w = max(TabStripMetrics.unreadHeight, GridPaint.width(text, TabStripMetrics.unreadFont) + 2 * TabStripMetrics.unreadPadX)
            var b = GridPiece(kind: .badge(text), natural: w, height: TabStripMetrics.unreadHeight)
            b.tip = ProfileRow.unreadSpoken(s.unread)
            b.spoken = ProfileRow.unreadSpoken(s.unread)
            out.append(b)
        }
        if s.windows > 1 {
            let t = ProfileRow.windowsTitle(s.windows)
            var w = GridPiece.text(t, GridPaint.captionDigits, .secondary)
            w.spoken = t
            out.append(w)
        }
        // Столбец «Заметка» скрыт: правка заметки («Заметка…» в меню строки) идёт здесь, рядом с названием.
        if !s.noteColumnShown, s.editingNote {
            out.append(GridPiece(kind: .slot(.note), natural: .greatestFiniteMagnitude, height: 22, flexible: true))
        }
        return out
    }

    // MARK: Раскладка

    private func relayout() {
        GridPiece.layout(&pieces, width: bounds.width, height: bounds.height, centered: centered)
        var slot: (GridEditor, NSRect)?
        for i in pieces.indices {
            let rect = pieces[i].rect
            if case .slot(let kind) = pieces[i].kind { slot = (kind, rect) }
            guard pieces[i].press != nil else { continue }
            // Область нажатия — не меньше 24×24 (`HitArea`): у «Открыть» поровну во все стороны, у «Статуса» — вправо.
            var grown = grown(rect, leading: column == "status" ? 0 : nil)
            // Значок стоит с точностью до точки экрана, и область могла на полпункта выйти за строку: сдвинуть её
            // внутрь, а не обрезать, — иначе она станет ниже 24.
            grown.origin.y = max(bounds.minY, min(grown.minY, bounds.maxY - grown.height))
            pieces[i].hit = grown.intersection(bounds)
        }
        placeEditor(slot)
        laidOut()
        registerTips()
    }

    /// Поле правки (вид SwiftUI — то же поле, что и в прежней таблице) стоит на месте куска «место под поле».
    private func placeEditor(_ slot: (kind: GridEditor, rect: NSRect)?) {
        guard let slot, let id = state?.id, let row = state?.row else { removeEditor(); return }
        if editor?.kind != slot.kind || editor?.id != id {
            removeEditor()
            func hosted(_ field: some View) -> NSView {
                let h = NSHostingView(rootView: field)
                h.sizingOptions = []
                return h
            }
            let host = slot.kind == .name ? hosted(ProfileNameEditField(id: id, name: row.name)) : hosted(ProfileNoteEditField(id: id, line: ProfileNote.editorLine(row.profile.note)))
            addSubview(host)
            editor = (slot.kind, id, host)
        }
        guard let view = editor?.view else { return }
        let h = min(bounds.height, max(22, view.fittingSize.height))
        view.frame = NSRect(x: slot.rect.minX, y: ((bounds.height - h) / 2).rounded(.down), width: max(40, slot.rect.width), height: h)
    }

    private func removeEditor() {
        guard let e = editor else { return }
        editor = nil
        // Поле держало ввод с клавиатуры — вернуть его таблице, чтобы стрелки и буквы работали сразу после правки.
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: e.view) == true
        e.view.removeFromSuperview()
        if hadFocus, let table = grid?.table, table.window != nil { window?.makeFirstResponder(table) }
    }

    /// Идёт ли в ячейке правка названия или заметки (для проверок).
    var editing: GridEditor? { editor?.kind }

    // MARK: Рисование

    override func draw(_ dirtyRect: NSRect) {
        let emphasized = backgroundStyle == .emphasized
        for (i, p) in pieces.enumerated() {
            p.draw(emphasized: emphasized, pressed: pressed == i, hovering: hoverPiece == i || (p.glows && HitArea.glowAlways))
        }
    }

    // MARK: Мышь

    private func pressable(at p: NSPoint) -> Int? {
        pieces.firstIndex { $0.press != nil && ($0.hit ?? $0.rect).contains(p) }
    }

    /// Указатель над ячейкой (nil — ушёл): подсветка под кнопкой-значком.
    func pointer(_ p: NSPoint?) {
        let now = p.flatMap(pressable).flatMap { pieces[$0].glows ? $0 : nil }
        if now != hoverPiece { hoverPiece = now; needsDisplay = true }
    }

    /// Щелчок в точке ячейки: нажать кнопку, которая там есть. false — кнопки нет, щелчок достаётся таблице (выделение).
    @discardableResult
    func click(at p: NSPoint, plain: Bool = true) -> Bool {
        if let i = pressable(at: p), let press = pieces[i].press { press(); return true }
        if plain, let cellPress, editor == nil { cellPress(); return true }
        return false
    }

    /// Области нажатия кнопок ячейки (для проверок: не меньше 24×24).
    var hitRects: [NSRect] { pieces.compactMap { $0.press != nil ? $0.hit ?? $0.rect : nil } }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let plain = event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
        let piece = pressable(at: p)
        guard piece != nil || (plain && cellPress != nil && editor == nil) else { super.mouseDown(with: event); return }
        pressed = piece
        let inside = released(in: piece.map { pieces[$0].hit ?? pieces[$0].rect } ?? bounds) { pressed = $0 ? piece : nil }
        pressed = nil
        if inside { click(at: p, plain: plain) }
    }

    // MARK: Подсказки

    private func registerTips() {
        var rects = pieces.compactMap { $0.tip != nil ? $0.hit ?? $0.rect : nil }
        if cellTip != nil { rects.append(bounds) }
        guard rects != tipRects else { return }
        tipRects = rects
        removeAllToolTips()
        for r in rects { addToolTip(r, owner: self, userData: nil) }
    }

    override func tip(at p: NSPoint) -> String {
        if let piece = pieces.first(where: { $0.tip != nil && ($0.hit ?? $0.rect).contains(p) }) { return piece.tip ?? "" }
        return cellTip ?? ""
    }

    // MARK: Чтение с экрана

    override func accessibilityChildren() -> [Any]? {
        if let spokenCache { return spokenCache }
        var out: [Any] = []
        if let c = cellSpoken {
            // Ячейка целиком и есть кнопка (красный прокси): отдаём её кнопкой с нажатием, а не текстом — иначе
            // VoiceOver называет неисправный прокси, но открыть «что сделать» не может.
            let button = pieces.first { $0.role == .button && $0.press != nil && $0.spoken == c.label }
            let e = spoken(button == nil ? .staticText : .button, c.label, c.value, bounds, press: button?.press)
            if let tip = button?.tip { e.setAccessibilityHelp(tip) }
            if c.value == nil { e.setAccessibilityLabel(c.label); e.setAccessibilityValue(nil) }
            if let a = cellAction {
                e.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: a.name) { a.run(); return true }])
            }
            out.append(e)
        } else {
            for p in pieces {
                guard let label = p.spoken else { continue }
                let e = spoken(p.role, label, p.spokenValue, p.hit ?? p.rect, press: p.press)
                if p.role == .button, let tip = p.tip { e.setAccessibilityHelp(tip) }
                out.append(e)
            }
        }
        if let v = editor?.view { out.append(contentsOf: NSAccessibility.unignoredChildren(from: [v])) }
        spokenCache = out
        return out
    }

    /// Что ячейка говорит при чтении с экрана — одной строкой на кусок (для проверок).
    var spokenLines: [String] {
        (accessibilityChildren() ?? []).compactMap { $0 as? GridSpoken }.map { e in
            [e.accessibilityLabel(), e.accessibilityValue() as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        }
    }
}

/// Кусок ячейки для чтения с экрана: кнопку можно «нажать» с VoiceOver.
final class GridSpoken: NSAccessibilityElement {
    var press: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        MainActor.assumeIsolated { press() }
        return true
    }
}
