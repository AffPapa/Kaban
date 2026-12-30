// Рамка выбора на «Главной»: ходьба стрелками по плиткам и строкам.
import AppKit
import SwiftUI

/// Строка или плитка «Главной»: на ней стоит выделение клавиатуры. Один профиль бывает в двух блоках сразу.
struct HomeSpot: Hashable {
    enum Kind: Hashable { case profile(UUID), newProfile, attention, task(UUID), news(String), idle(Int), action(String), doc(UUID), mail(MailMessageKey), note(NoteID)
        /// Таблица профилей блоком: рамка вокруг неё, клавиши уходят в саму таблицу.
        case table
        /// Блок одной строкой (и «Сводка по ящикам»): Ввод открывает раздел блока.
        case fold
    }
    /// Ряд плиток действий наверху страницы (по выбору в «Настроить»).
    static let actions = "actions"
    let block: String
    let kind: Kind
}

/// Клавиатура на «Главной»: стрелки ходят по плиткам и строкам, Ввод открывает. Клавиши приходят из окна пульта
/// (`ControlCenterWindow.sendEvent`), как у таблицы профилей. «Главная» слушает их, пока выделение не в боковом меню:
/// оттуда на неё ведут → и Tab, обратно — ← из левого столбца и ⇧Tab.
@MainActor
final class HomeCursor: ObservableObject {
    static let shared = HomeCursor()

    enum Move { case left, right, up, down }
    struct Row: Equatable {
        var spots: [HomeSpot]
        /// Сколько столбцов в сетке блока (строка бывает неполной).
        var columns = 1
    }

    /// Клавиши у «Главной» и по ней уже ходили стрелками или Tab — рамка видна.
    @Published private(set) var active = false
    /// По «Главной» ходят клавишами (U9): рамка не появляется сама при показе страницы и гаснет от щелчка мышью.
    private(set) var walked = false
    private var mouseWatch: Any?

    /// Нажата клавиша ходьбы: с этого момента рамка видна.
    private func walk() {
        walked = true
        if mouseWatch == nil {
            mouseWatch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
                MainActor.assumeIsolated { if let w = e.window, w === ControlCenter.window { HomeCursor.shared.rest(w) } }
                return e
            }
        }
    }

    /// Щелчок мышью: рамка гаснет до следующей клавиши.
    func rest(_ w: NSWindow) {
        guard walked else { return }
        walked = false
        sync(w)
    }
    @Published private(set) var spot: HomeSpot?
    /// Ширина содержимого: от неё зависит число столбцов.
    var width: CGFloat = 660
    /// «Главная» с таблицей: столбцов в плитках (ставит полоса) и хватает ли высоты на второй ряд (ставит таблица).
    @Published private(set) var stripColumns = 4
    @Published private(set) var tall = true
    /// Какой список раскрыт в полосе над таблицей: «Дела», «Новое» или «Давно не открывали».
    @Published var opened: HomeBlock?

    func fit(width: CGFloat) { let n = HomeStrip.columns(width); if n != stripColumns { stripColumns = n } }
    func fit(tall on: Bool) { if on != tall { tall = on } }

    static func grid(_ spots: [HomeSpot], _ n: Int) -> [Row] {
        stride(from: 0, to: spots.count, by: n).map { Row(spots: Array(spots[$0..<min($0 + n, spots.count)]), columns: n) }
    }

    /// Блоки, которые сейчас стоят на странице, сверху вниз: включённые и те, которым есть что показать.
    static func visible(_ d: HomeData, layout: HomeLayout, tasks: Bool, news: Bool) -> [HomeBlock] {
        layout.blocks.filter { b in
            guard HomeBlock.page(quiet: d.quiet).contains(b), layout.shows(b) else { return false }
            switch b {
            case .tasks: return tasks
            case .news: return news
            case .stale: return !d.quiet && d.idle7 > 0
            default: return true
            }
        }
    }

    /// Всё, что есть на странице, строками сверху вниз — в том же порядке, что рисует `HomeView`: блок за блоком,
    /// в паре «в половину ширины» — сначала левый. `width` — ширина содержимого страницы (`HomeGrid.content`).
    /// `later` — в «Делах» только будущие: блок стоит одной строкой без мест для рамки.
    static func rows(_ d: HomeData, layout: HomeLayout, attention: Int, tasks: [UUID], news: [String], docs: [UUID] = [], sheets: [UUID] = [],
                     mail: [MailMessageKey] = [], notes: [NoteID] = [], boxes: Int? = nil, later: Bool = false, width: CGFloat) -> [Row] {
        var out = grid(layout.tileActions.map { HomeSpot(block: HomeSpot.actions, kind: .action($0.rawValue)) }, HomeGrid.tiles(width))
        let shown = visible(d, layout: layout, tasks: attention > 0 || !tasks.isEmpty || later, news: !news.isEmpty)
        for row in layout.rows(shown, width: width) {
            let w = row.count == 2 ? HomeLayout.halfWidth(width) : width
            for b in row {
                let id = b.rawValue, look = layout.look(b), tile = HomeGrid.tiles(w), file = HomeGrid.files(w)
                func lines(_ kinds: [HomeSpot.Kind]) -> [Row] { kinds.map { Row(spots: [HomeSpot(block: id, kind: $0)]) } }
                func cards(_ kinds: [HomeSpot.Kind], _ n: Int) -> [Row] { look == .list ? lines(kinds) : grid(kinds.map { HomeSpot(block: id, kind: $0) }, n) }
                if look == .folded { out += lines([.fold]); continue }
                switch b {
                case .pinned: out += look == .table ? (d.active == 0 ? [] : lines([.table])) : cards(d.cards(layout.limit(b)).map { .profile($0.id) }, tile)
                case .tasks: out += lines((attention > 0 ? [.attention] : []) + tasks.map { .task($0) })
                case .docs: out += cards(docs.map { .doc($0) }, file)
                case .sheets: out += cards(sheets.map { .doc($0) }, file)
                case .notes: out += cards(notes.map { .note($0) }, file)
                case .mail: out += look == .summary ? ((boxes ?? mail.count) > 0 ? lines([.fold]) : []) : lines(mail.map { .mail($0) })
                case .news: out += lines(news.map { .news($0) })
                case .stale: out += lines(HomeIdleCard.lines(d.idle7, d.idle30).map { .idle($0.days) })
                case .open, .recent: break
                }
            }
        }
        return out
    }

    static func currentRows(width: CGFloat) -> [Row] {
        let t = ProfileReminders.shared.today, inbox = InboxModel.shared
        if HomeTable.full {
            let layout = HomeLayout.current, n = shared.stripColumns, limit = HomeStrip.listLimit
            return HomeStrip.rows(HomeStrip(.current(), layout: layout, columns: n, tall: shared.tall), folded: layout.folded, columns: n,
                                  tasks: shared.opened == .tasks && layout.shows(.tasks, table: true) ? (t.overdue + t.today).prefix(limit).map(\.id) : [],
                                  news: shared.opened == .news && layout.shows(.news, table: true) && inbox.enabled ? inbox.rows.prefix(limit).map(\.id) : [],
                                  idle: shared.opened == .stale && layout.shows(.stale, table: true) && !HomeData.current().quiet ? HomeIdleCard.lines(HomeData.current().idle7, HomeData.current().idle30).map(\.days) : [])
        }
        if HomeLock.isLocked() { return [] }   // запертая «Главная» пуста
        let layout = HomeLayout.current
        return rows(.current(), layout: layout, attention: ProfileHealthBook.shared.attentionCount,
                    tasks: (t.overdue + t.today).prefix(layout.limit(.tasks)).map(\.id),
                    news: inbox.enabled ? inbox.rows.prefix(layout.limit(.news)).map(\.id) : [],
                    docs: HomeFiles.latest(.docs, limit: layout.limit(.docs)).map(\.id), sheets: HomeFiles.latest(.sheets, limit: layout.limit(.sheets)).map(\.id),
                    mail: HomeMail.shared.boxes == 0 ? [] : HomeMail.shared.latest.prefix(layout.limit(.mail)).map(\.key),
                    notes: layout.shows(.notes) ? HomeNotes.recent(layout.limit(.notes)).map(\.id) : [], boxes: HomeMail.shared.boxes,
                    later: !t.later.isEmpty, width: width)
    }

    /// Где выделение на самом деле: строка исчезла (дело сделано, профиль в архиве) — оно снова в начале.
    /// Начало — первый профиль, даже если выше стоят «Дела»: на «Главную» приходят открыть профиль.
    static func place(_ s: HomeSpot?, in rows: [Row]) -> HomeSpot? {
        if let s, rows.contains(where: { $0.spots.contains(s) }) { return s }
        let spots = rows.lazy.flatMap(\.spots)
        return spots.first { if case .profile = $0.kind { true } else { false } } ?? spots.first
    }

    /// Куда уйдёт выделение; nil — влево идти некуда, дальше боковое меню.
    static func next(_ s: HomeSpot, _ move: Move, in rows: [Row]) -> HomeSpot? {
        guard let r = rows.firstIndex(where: { $0.spots.contains(s) }), let c = rows[r].spots.firstIndex(of: s) else { return rows.first?.spots.first }
        switch move {
        case .left: return c > 0 ? rows[r].spots[c - 1] : nil
        case .right: return c + 1 < rows[r].spots.count ? rows[r].spots[c + 1] : s
        case .up, .down:
            let to = move == .up ? r - 1 : r + 1
            guard rows.indices.contains(to) else { return s }
            // В блоке другое число столбцов — встаём под тем же местом страницы.
            let col = Int((Double(c) + 0.5) / Double(rows[r].columns) * Double(rows[to].columns))
            return rows[to].spots[min(col, rows[to].spots.count - 1)]
        }
    }

    // MARK: Окно пульта

    private static var onHome: Bool { ControlCenter.model.pane == .today && !ControlCenter.model.remindersShown }

    /// Профиль под рамкой, пока клавиши у плиток: команды меню (⌘O, ⌘D) — про него, а не про выделенное в таблице.
    var tile: UUID? {
        guard let w = ControlCenter.window, w.firstResponder === w, HomeTable.isOn, case .profile(let id) = Self.place(spot, in: Self.currentRows(width: width))?.kind else { return nil }
        return id
    }

    /// Отдать клавиши «Главной». `pick` — человек пришёл стрелкой или Tab: в таблице без выделения отметить первую строку.
    static func enter(_ w: NSWindow, pick: Bool = false) {
        guard onHome else { return }
        // Плиток над таблицей нет — выделению место сразу в таблице.
        if HomeTable.isOn, currentRows(width: shared.width).isEmpty, focusTable(w, pick ? .ifNone : .never) { return }
        w.makeFirstResponder(nil)
        shared.sync(w)
    }

    private enum FirstRow { case always, ifNone, never }

    /// Из плиток — в таблицу под ними, стрелкой ↓ — на первую строку. Выделено несколько профилей — выделение не трогаем.
    @discardableResult
    private static func focusTable(_ w: NSWindow, _ first: FirstRow = .always) -> Bool {
        guard HomeTable.isOn, let t = HomeTable.grid(w), w.makeFirstResponder(t) else { return false }
        let n = t.numberOfSelectedRows
        if t.numberOfRows > 0, first == .always ? n < 2 : first == .ifNone && n == 0 {
            t.selectRowIndexes([0], byExtendingSelection: false)
            t.scrollRowToVisible(0)
        }
        return true
    }

    /// В таблицу; у таблицы-блока рамка «Главной» запоминает её место, чтобы вернуться к соседям.
    private static func intoTable(_ w: NSWindow, _ first: FirstRow) -> Bool {
        guard focusTable(w, first) else { return false }
        if !HomeTable.full, let s = currentRows(width: shared.width).lazy.flatMap(\.spots).first(where: { $0.kind == .table }) { shared.spot = s }
        return true
    }

    /// Выделение ушло в другое место окна или сменился раздел.
    func sync(_ w: NSWindow) {
        let on = Self.onHome && w.firstResponder === w && walked
        if on != active { active = on }
    }

    /// true — нажатие обработано.
    static func key(_ e: NSEvent, in w: NSWindow) -> Bool {
        guard onHome, w.attachedSheet == nil, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let shift = e.modifierFlags.contains(.shift), tab = e.keyCode == 48
        // Включено «Управление с клавиатуры» — Tab ходит по кнопкам сам.
        if tab, NSApp.isFullKeyboardAccessEnabled { return false }
        if let t = w.firstResponder as? ProfileGridTableView, !HomeTable.full {
            // Таблица-блок: из первой строки ↑ и ⇧Tab — к тому, что стоит над таблицей, Tab — к тому, что под ней.
            let rows = currentRows(width: shared.width)
            guard let i = rows.firstIndex(where: { $0.spots.contains { $0.kind == .table } }) else { return false }
            let up = e.keyCode == 126 && !shift && t.selectedRow <= 0 && t.numberOfSelectedRows < 2
            guard up || tab else { return false }
            let to = up || shift ? i - 1 : i + 1
            guard rows.indices.contains(to) else { return tab && shift ? focusSidebar(w) : false }
            shared.spot = rows[to].spots.first
            shared.walk()
            w.makeFirstResponder(nil)
            shared.sync(w)
            return true
        }
        if let t = w.firstResponder as? ProfileGridTableView {
            // Из первой строки ↑ и из любой ⇧Tab — в плитки; нет плиток — ↑ остаётся у таблицы.
            let up = e.keyCode == 126 && !shift && t.selectedRow <= 0 && t.numberOfSelectedRows < 2
            guard up || (tab && shift) else { return false }
            guard let last = currentRows(width: shared.width).last else { return up ? false : focusSidebar(w) }
            if !last.spots.contains(where: { $0 == shared.spot }) { shared.spot = last.spots.first }
            shared.walk()
            w.makeFirstResponder(nil)
            shared.sync(w)
            return true
        }
        if w.firstResponder is NSTableView {
            guard !shift, tab || e.keyCode == 124 else { return false }
            shared.walk()
            enter(w, pick: true)
            return true
        }
        // Начали набирать название — это поиск строки в таблице, где бы ни стояло выделение.
        if HomeTable.isOn, w.firstResponder === w, let c = e.characters?.first, c.isLetter || c.isNumber {
            guard let t = HomeTable.grid(w), w.makeFirstResponder(t) else { return false }
            return ControlCenterMenus.tableKey(e, in: w)
        }
        guard w.firstResponder === w, tab || !shift else { return false }
        let move: Move
        switch e.keyCode {
        case 48:
            guard shift else { return intoTable(w, .ifNone) }
            return focusSidebar(w)
        case 36, 76:
            // Рамки не видно (пришли мышью) — Ввод не открывает невидимо выбранное.
            guard shared.walked else { return false }
            if !e.isARepeat { shared.open() }
            return true
        case 49:   // пробел — карточка, как в таблице
            guard let id = shared.tile else { return false }
            let m = ProfilesWindow.model
            if m.inspectorShown, m.selectedVisible == [id] { m.inspectorShown = false } else { HomeTable.show(id) }
            return true
        case 123: move = .left
        case 124: move = .right
        case 125: move = .down
        case 126: move = .up
        default: return false
        }
        let rows = currentRows(width: shared.width)
        // Первая стрелка после мыши только показывает рамку на прежнем месте.
        let seen = shared.walked
        shared.walk()
        guard let at = place(shared.spot, in: rows) else {
            return move == .down ? focusTable(w) : move == .left ? focusSidebar(w) : false
        }
        shared.sync(w)
        if !seen, at.kind != .table { return true }
        if HomeTable.full, move == .down, rows.last?.spots.contains(at) == true, focusTable(w) { return true }
        guard let to = next(at, move, in: rows) else { return focusSidebar(w) }
        // Дошли до таблицы-блока — клавиши уходят в неё.
        if to.kind == .table, to != at, intoTable(w, .ifNone) { return true }
        shared.spot = to
        return true
    }

    private static func focusSidebar(_ w: NSWindow) -> Bool {
        // Простой обход: ленивое `compactMap(table).first` удваивало работу на каждом уровне вложенности (L4).
        func table(_ v: NSView) -> NSTableView? {
            if let t = v as? NSTableView { return t }
            for s in v.subviews { if let t = table(s) { return t } }
            return nil
        }
        guard let t = w.contentView.flatMap(table) else { return false }
        return w.makeFirstResponder(t)
    }

    /// Ввод — то же, что щелчок.
    private func open() {
        let at = Self.place(spot, in: Self.currentRows(width: width))
        switch at?.kind {
        case .profile(let id): ProfilesWindow.model.openAsking([id])
        case .newProfile: ControlCenterMenus.newProfile()
        case .attention: ControlCenter.model.sidebarSelection = .attention
        case .task(let id): if let r = ProfileReminders.shared.active.first(where: { $0.id == id }) { ReminderActions.open(r.profileID) }
        case .news(let id): if let r = InboxModel.shared.rows.first(where: { $0.id == id }) { InboxModel.shared.open(r) }
        case .idle(let days): HomeIdle.open(days: days)
        case .action(let a): HomeAction(rawValue: a)?.run()
        case .doc(let id): HomeFiles.open(id)
        case .mail: ControlCenter.show(.mail)
        case .note(let id): NotesHome.open(id)
        case .fold: at.flatMap { HomeBlock(rawValue: $0.block) }?.openSection()
        case .table: if let w = ControlCenter.window { _ = Self.intoTable(w, .ifNone) }
        case nil: break
        }
    }

    /// Проверка начинает с чистой страницы. Не наследовать управление стрелками от предыдущего окна.
    func reset() {
        spot = nil
        show(false)
    }
    /// Для картинок и проверок: рамка видна и без настоящего окна пульта, как после ходьбы клавишами.
    func show(_ on: Bool) { walked = on; active = on }
}

extension View {
    /// Рамка выделения и имя места, к которому прокручивает страница.
    func homeSpot(_ s: HomeSpot, at current: HomeSpot?, radius: CGFloat) -> some View {
        overlay {
            if s == current { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
        }
        .id(s)
    }
}
