import AppKit

/// Связь строк таблицы с профилями: связать, открыть, показать, отвязать; живые столбцы.
extension DocSheetController {
    /// Строк за один раз: связать с одним профилем сразу весь лист можно только по ошибке.
    static let maxLinkRows = 500

    /// Чем открывать профили (в проверках подменяется).
    static var openAll: @MainActor ([UUID]) -> Void = { ProfilesWindow.model.openAsking($0) }

    /// Выделенные строки, если их можно связывать: выделен кусок или строки целиком. Строка заголовков и другие
    /// закреплённые строки («Итого») — не профили: они пропускаются, даже когда попали в выделение.
    var rowsToLink: ClosedRange<Int>? {
        guard selection.mode == .cells || selection.mode == .rows else { return nil }
        let r = selection.range, top = max(r.top, sheet.frozenRows)
        return r.rows <= Self.maxLinkRows && top <= r.bottom ? top...r.bottom : nil
    }
    /// Связанные из выделенных строк, по порядку.
    var linkedRows: [Int] {
        guard selection.mode != .columns else { return [] }
        let r = selection.range
        return sheet.profiles.keys.filter { $0 >= r.top && $0 <= r.bottom }.sorted()
    }
    /// Связь строки, где стоит выбранная ячейка.
    var activeLink: UUID? { sheet.profiles[selection.active.row] }

    func link(_ rows: ClosedRange<Int>, to id: UUID) {
        finishEdit()
        guard BrowserApp.shared.workingProfile(id) != nil else { return }
        let now = sheet.profiles, fixed = sheet.frozenRows
        let new = rows.filter { $0 >= fixed && now[$0] != id }
        guard !new.isEmpty else { return }
        perform(String(localized: "Связь с профилем"), [.profiles(sheet: index, Dictionary(uniqueKeysWithValues: new.map { ($0, UUID?.some(id)) }))])
    }
    /// Отвязать: последние значения живых столбцов остаются обычными.
    func unlink(_ rows: [Int]) {
        finishEdit()
        guard !rows.isEmpty else { return }
        perform(String(localized: "Отвязка от профиля"), [.profiles(sheet: index, Dictionary(uniqueKeysWithValues: rows.map { ($0, UUID?.none) }))])
    }

    /// Открыть профили строк тем же путём, что таблица профилей: вопрос при большом числе окон, замок и предел — там же.
    func openProfiles(_ rows: [Int]) {
        finishEdit()
        var seen = Set<UUID>()
        let all = rows.compactMap { sheet.profiles[$0] }.filter { seen.insert($0).inserted }
        let ready = all.filter { BrowserApp.shared.workingProfile($0) != nil }
        guard !ready.isEmpty else { notice = all.first.map { DocRowProfile($0).words }; return }
        Self.openAll(ready)
    }
    /// Двойной щелчок по имени в живом столбце «Профиль» открывает профиль этой строки, как в списке профилей.
    /// false — ячейка не такая: двойной щелчок, как обычно, начинает правку.
    func openLinkedProfile(at ref: CellRef) -> Bool {
        guard sheet.live[ref.column] == .name, sheet.profiles[ref.row] != nil else { return false }
        openProfiles([ref.row])
        return true
    }
    func showInProfiles(_ row: Int) {
        finishEdit()
        guard let id = sheet.profiles[row] else { return }
        guard BrowserApp.shared.usableProfile(id) != nil else { notice = DocRowProfile(id).words; return }
        ControlCenter.show(.profiles(select: id))
    }

    /// Живой столбец на месте выбранного, если тот пуст, иначе — новым столбцом слева от него.
    func addLive(_ kind: DocLiveColumn) {
        finishEdit()
        let c = selection.active.column, s = sheet
        let busy = s.live[c] != nil || s.cells.contains { $0.key.column == c && ($0.value.value != .empty || $0.value.formula != nil) }
        var steps: [DocStep] = busy ? [.shift(sheet: index, rows: false, at: c, count: 1, adjust: true)] : []
        steps.append(.live(sheet: index, [c: .some(kind)]))
        if s.frozenRows > 0 {
            let title = CellRef(0, c)
            steps.append(.cells(sheet: index, [title: DocCell(value: .text(kind.title), style: DocCellStyle(bold: true))]))
        }
        perform(String(localized: "Живой столбец"), steps, select: DocSelection(CellRef(selection.active.row, c)))
    }
    /// Живой столбец становится обычным: значения остаются на месте.
    func removeLive(_ column: Int) {
        finishEdit()
        guard sheet.live[column] != nil else { return }
        perform(String(localized: "Обычный столбец"), [.live(sheet: index, [column: DocLiveColumn?.none])])
    }

    /// Что сказать вслух о связи выбранной ячейки.
    var spokenLink: String {
        guard let id = activeLink else { return "" }
        let profile = switch DocRowProfile(id) {
        case .active(let p): String(localized: "строка профиля «\(p.name)»")
        case let dead: dead.words
        }
        return ", " + profile + (sheet.live[selection.active.column] == nil ? "" : ", " + String(localized: "живой столбец"))
    }
}

/// Пункты о профиле в меню таблицы.
@MainActor
enum DocRowLinkMenu {
    /// Верх меню у связанной строки: открыть профиль — первым пунктом.
    static func addLinked(to m: NSMenu, _ c: DocSheetController) {
        let rows = c.linkedRows
        guard let first = rows.first, let id = c.sheet.profiles[first] else { return }
        let state = DocRowProfile(id), some = Set(rows.compactMap { c.sheet.profiles[$0] }).count
        let ready = rows.contains { c.sheet.profiles[$0].flatMap(BrowserApp.shared.workingProfile) != nil }
        let open = ClosureMenuItem(plain: some > 1 ? String(localized: "Открыть профили: \(some)") : String(localized: "Открыть профиль")) { c.openProfiles(rows) }
        open.isEnabled = ready
        m.addItem(open)
        if some == 1 {
            let show = ClosureMenuItem(title: "Показать в «Профилях»") { c.showInProfiles(first) }
            show.isEnabled = state.profile != nil
            m.addItem(show)
        }
        add(c, String(localized: "Связать с другим профилем…"), to: m)
        m.addItem(ClosureMenuItem(title: "Отвязать") { c.unlink(rows) })
        m.addItem(.separator())
    }
    static func addFree(to m: NSMenu, _ c: DocSheetController) {
        guard c.linkedRows.isEmpty, c.selection.mode == .cells || c.selection.mode == .rows else { return }
        add(c, String(localized: "Связать с профилем…"), to: m)
        m.addItem(.separator())
    }
    private static func add(_ c: DocSheetController, _ title: String, to m: NSMenu) {
        let rows = c.rowsToLink
        let i = ClosureMenuItem(plain: title) { if let rows { DocProfilePicker.show(c, rows: rows) } }
        i.isEnabled = rows != nil
        m.addItem(i)
    }

    static func addLive(to m: NSMenu, _ c: DocSheetController) {
        let column = c.selection.mode == .columns ? c.selection.range.left : c.selection.active.column
        let sub = NSMenu()
        sub.autoenablesItems = false
        for kind in DocLiveColumn.allCases { sub.addItem(ClosureMenuItem(plain: kind.title) { c.addLive(kind) }) }
        let i = NSMenuItem(title: String(localized: "Добавить живой столбец"), action: nil, keyEquivalent: "")
        i.submenu = sub
        m.addItem(i)
        if c.sheet.live[column] != nil { m.addItem(ClosureMenuItem(title: "Сделать столбец обычным") { c.removeLive(column) }) }
    }
}
