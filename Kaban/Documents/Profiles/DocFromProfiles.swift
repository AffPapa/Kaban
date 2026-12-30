import AppKit
import SwiftUI

/// «В таблицу»: из выделенных профилей — новая таблица учёта или строки в уже заведённую.
@MainActor
enum DocFromProfiles {
    /// Номера обычных столбцов новой таблицы; перед ними — живые.
    private static let first = DocLiveColumn.allCases.count

    /// Заголовок, под ним закреплённый «Итого», дальше строки профилей. Итог сверху: он на виду при любой длине таблицы,
    /// не уезжает при сортировке, и новые строки попадают в него сами.
    static func book(_ ids: [UUID]) -> DocBook {
        var s = DocSheet(name: String(localized: "Лист 1"))
        let bold = DocCellStyle(bold: true), names = DocLive.Names()
        let money = DocCellStyle(format: .number, decimals: 2), date = DocCellStyle(format: .date)
        let own = [String(localized: "Расход"), String(localized: "Доход"), String(localized: "Срок"), String(localized: "Заметка")]
        for (c, kind) in DocLiveColumn.allCases.enumerated() {
            s.live[c] = kind
            s[CellRef(0, c)] = DocCell(value: .text(kind.title), style: bold)
        }
        for (i, title) in own.enumerated() { s[CellRef(0, first + i)] = DocCell(value: .text(title), style: bold) }
        s[CellRef(1, 0)] = DocCell(value: .text(String(localized: "Итого")), style: bold)
        for c in [first, first + 1] {
            let letter = DocShow.column(c)
            var style = money
            style.bold = true
            s[CellRef(1, c)] = DocCell(formula: "SUM(\(letter)3:\(letter)\(DocRefs.maxRows))", value: .number(0), style: style)
        }
        var row = 1
        for id in ids {
            // Профиль пропал, пока собирали таблицу: строка под него не оставляется.
            guard let p = BrowserApp.shared.usableProfile(id) else { continue }
            row += 1
            s.profiles[row] = id
            for (c, kind) in DocLiveColumn.allCases.enumerated() {
                s[CellRef(row, c)] = DocCell(value: DocLive.value(kind, p, names), style: kind == .opened ? DocCellStyle(format: .dateTime) : .plain)
            }
            s[CellRef(row, first)] = DocCell(style: money)
            s[CellRef(row, first + 1)] = DocCell(style: money)
            s[CellRef(row, first + 2)] = DocCell(style: date)
        }
        s.widths = [0: 180, 1: 110, 2: 120, 3: 140, 4: 140, first + 3: 240]
        s.frozenRows = 2
        return DocBook(sheets: [s])
    }

    /// Сколько ячеек оформления заводит одно добавление. Выходит больше — строки добавляются без оформления, и об этом
    /// говорится словами: широкая таблица на тысячах профилей иначе заняла бы главный поток и память на миллионы ячеек.
    static var styleBudget = 200_000
    /// Сказать, что добавилось не всё или не добавилось ничего (в проверках подменяется).
    static var say: @MainActor (String) -> Void = { Toast.show(verbatim: $0, in: ControlCenter.window, isError: true) }

    /// Дописать строки под последней занятой, в том же виде, что у последней связанной строки. nil — свободных строк нет.
    /// `left` — сколько профилей не поместилось, `plain` — оформление не перенесено (слишком много ячеек).
    static func adding(_ all: [UUID], to sheet: DocSheet, index: Int) -> (steps: [DocStep], select: DocSelection, left: Int, plain: Bool)? {
        // Связь, которую сдвиг строк вытолкнул за край листа, строкой таблицы не считается.
        let last = sheet.profiles.keys.filter { $0 < DocRefs.maxRows }.max(), top = max(sheet.used.rows, (last ?? -1) + 1), columns = sheet.used.columns
        let ids = Array(all.prefix(max(0, DocRefs.maxRows - top)))
        guard !ids.isEmpty else { return nil }
        var cells: [CellRef: DocCell?] = [:], plain = false
        if let last {
            let styles = (0..<columns).compactMap { c in sheet.cells[CellRef(last, c)].flatMap { $0.style == .plain ? nil : (c, $0.style) } }
            plain = styles.count > styleBudget / ids.count
            if !plain { for (c, style) in styles { for i in ids.indices { cells[CellRef(top + i, c)] = DocCell(style: style) } } }
        }
        // Живого «Профиль» в таблице нет — имя пишется обычным текстом, иначе строки были бы безымянными.
        if !sheet.live.values.contains(.name), sheet.live[0] == nil {
            for (i, id) in ids.enumerated() { cells[CellRef(top + i, 0)] = DocCell(value: .text(BrowserApp.shared.profiles.profile(id)?.name ?? "")) }
        }
        var steps: [DocStep] = cells.isEmpty ? [] : [.cells(sheet: index, cells)]
        steps.append(.profiles(sheet: index, Dictionary(uniqueKeysWithValues: ids.enumerated().map { (top + $0.offset, UUID?.some($0.element)) })))
        return (steps, DocSelection(DocRange(top, 0, top + ids.count - 1, max(columns, 1) - 1)), all.count - ids.count, plain)
    }

    // MARK: Действия меню

    enum Repeats { case onlyNew, all, cancel }
    /// Часть профилей в таблице уже есть (в проверках подменяется).
    static var ask: @MainActor (_ old: Int, _ new: Int) -> Repeats = { old, new in
        let again = String(localized: "Добавить все"), cancel = String(localized: "Отмена")
        let title = String(localized: "Уже есть в таблице: \(old)")
        if new == 0 {
            let a = NSAlert(title, String(localized: "Все выбранные профили в этой таблице уже есть. Добавить для них ещё по строке?"), buttons: [cancel, again])
            return a.runModal() == .alertSecondButtonReturn ? .all : .cancel
        }
        let a = NSAlert(title, String(localized: "Добавить только тех, кого в таблице ещё нет, или все выбранные профили? У повторных будет ещё одна строка."),
                        buttons: [String(localized: "Только новые: \(new)"), again, cancel])
        return switch a.runModal() { case .alertFirstButtonReturn: .onlyNew; case .alertSecondButtonReturn: .all; default: .cancel }
    }
    /// Показать раздел «Документы» (в проверках подменяется).
    static var reveal: @MainActor () -> Void = { ControlCenter.show(.documents) }

    /// Таблицы, где уже есть связанные строки: недавние первыми.
    static func tables(_ store: DocStore = .shared) -> [DocCard] { Array(store.list().filter { $0.kind == .sheet && $0.linked }.prefix(12)) }

    static func create(_ ids: [UUID], model: DocumentsModel = .shared) async {
        guard !ids.isEmpty else { return }
        do {
            let id = try await model.store.create(book(ids), title: String(localized: "Учёт профилей"))
            reveal()
            model.open(id)
        } catch { Toast.show(verbatim: DocWords.failure(error), in: ControlCenter.window, isError: true) }
    }

    static func add(_ ids: [UUID], to card: UUID, model: DocumentsModel = .shared) async {
        guard !ids.isEmpty else { return }
        reveal()
        model.open(card)
        guard let d = model.opened, d.id == card else { return }
        // Таблица читается в стороне: ждём её, а не время.
        for await c in d.$content.values {
            switch c {
            case .loading: continue
            case .sheet(let m):
                // Пока таблица читалась, с её страницы ушли: документ уже отпущен из памяти, и строки до диска не дошли бы.
                guard model.opened?.id == card, model.store.existing(card) === d else {
                    say(String(localized: "Профили не добавлены: таблицу закрыли раньше, чем она открылась. Повторите «В таблицу»."))
                    return
                }
                put(ids, into: m)
            case .broken, .text, .file: break
            }
            return
        }
    }

    static func put(_ ids: [UUID], into m: DocBookModel) {
        // Пока таблица открывалась или шёл вопрос, профиль могли удалить: строки без профиля не заводятся.
        let all = ids.count
        let ids = ids.filter { BrowserApp.shared.usableProfile($0) != nil }
        let missing = all - ids.count
        guard !ids.isEmpty else { say(String(localized: "Профили не добавлены: их уже нет в Kaban.")); return }
        // «Уже есть» — по всей книге, как и сказано в вопросе, а не только по листу, куда добавляем.
        let i = m.book.sheets.firstIndex { !$0.profiles.isEmpty } ?? 0, there = Set(m.book.sheets.flatMap { $0.profiles.values })
        let new = ids.filter { !there.contains($0) }
        var take = ids
        if new.count < ids.count {
            switch ask(ids.count - new.count, new.count) {
            case .onlyNew: take = new
            case .all: break
            case .cancel: return
            }
        }
        take = take.filter { BrowserApp.shared.usableProfile($0) != nil }      // вопрос модальный: за его время профиль тоже могли удалить
        guard !take.isEmpty else { return }
        m.finishEditing()
        guard let got = adding(take, to: m.book.sheets[i], index: i) else {
            say(String(localized: "Профили не добавлены: в таблице не осталось свободных строк."))
            return
        }
        DocSheetController.perform(on: m, String(localized: "Добавление профилей"), sheet: i, got.steps, select: got.select)
        var notes: [String] = []
        if missing > 0 { notes.append(String(localized: "Пропущено профилей, которых уже нет в Kaban: \(missing).")) }
        if got.left > 0 { notes.append(String(localized: "Не поместилось профилей: \(got.left) — в таблице кончились строки.")) }
        if got.plain { notes.append(String(localized: "Оформление новых строк не перенесено: в таблице слишком много оформленных столбцов.")) }
        if !notes.isEmpty { say(notes.joined(separator: " ")) }
    }
}

extension DocStore {
    /// Готовая таблица новым документом. Кодируется в стороне: на тысячах строк это заметное время.
    func create(_ book: DocBook, title: String) async throws -> UUID {
        let id = UUID(), dir = try stage(id)
        do {
            let file = dir.appendingPathComponent(Self.workName(.sheet))
            try await Task.detached(priority: .userInitiated) { try DocDisk.replace(DocDisk.encode(book), at: file) }.value
        } catch { try? FileManager.default.removeItem(at: dir); throw DocStoreError.failed }
        // Пока писали, Kaban могли запереть: документ всё равно собран человеком и остаётся в списке.
        var card = DocCard(id: id, title: freeTitle(title), kind: .sheet)
        card.linked = book.isLinked
        try shelve(card, from: dir)
        return id
    }
}

extension DocBook {
    var isLinked: Bool { sheets.contains { !$0.profiles.isEmpty } }
}

/// «В таблицу» в меню строки профилей и в «Ещё» полосы выделенных.
struct DocFromProfilesMenu: View {
    let ids: [UUID]
    var body: some View {
        let tables = DocFromProfiles.tables()
        Menu("В таблицу") {
            Button("Новая таблица") { Task { await DocFromProfiles.create(ids) } }
            if !tables.isEmpty {
                Divider()
                ForEach(tables) { t in Button("Добавить в «\(t.title)»") { Task { await DocFromProfiles.add(ids, to: t.id) } } }
            }
        }
    }
}
