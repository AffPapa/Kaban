import Foundation

/// Живой столбец: в строках, связанных с профилем, значение берётся из профиля. Паролей, куки и кодов здесь нет и не будет.
enum DocLiveColumn: String, Codable, Sendable, CaseIterable {
    case name, stage, group, proxy, opened

    var title: String {
        switch self {
        case .name: String(localized: "Профиль")
        case .stage: String(localized: "Этап")
        case .group: String(localized: "Группа")
        case .proxy: String(localized: "Прокси")
        case .opened: String(localized: "Открывался")
        }
    }
}

extension DocSheet {
    /// Ячейка живая: столбец живой, а строка связана. Остальные ячейки такого столбца (заголовок, итог) — обычные.
    func isLive(_ r: CellRef) -> Bool { live[r.column] != nil && profiles[r.row] != nil }
    var hasLive: Bool { !live.isEmpty && !profiles.isEmpty }
}

/// Что сейчас с профилем связанной строки.
enum DocRowProfile {
    case active(Profile), archived(Profile), gone

    @MainActor init(_ id: UUID) {
        switch BrowserApp.shared.usableProfile(id) {
        case let p? where p.state == .active: self = .active(p)
        case let p?: self = .archived(p)
        case nil: self = .gone
        }
    }
    var profile: Profile? { switch self { case .active(let p), .archived(let p): p; case .gone: nil } }
    /// Подсказка у точки в номере строки.
    var words: String {
        switch self {
        case .active(let p): String(localized: "Открыть профиль «\(p.name)»")
        case .archived(let p): String(localized: "Профиль «\(p.name)» в архиве: значения больше не обновляются")
        case .gone: String(localized: "Профиль удалён: значения больше не обновляются")
        }
    }
}

/// Значения живых столбцов. Профиль только читается.
@MainActor
enum DocLive {
    /// Имена групп и прокси, собранные один раз на проход по таблице.
    @MainActor
    final class Names {
        private let groups = ProfileListCache.shared.groupsByID
        private var proxies: [UUID: String] = [:]
        func group(_ id: UUID?) -> String { id.flatMap { groups[$0]?.name } ?? "" }
        func proxy(_ id: UUID?) -> String {
            guard let id else { return "" }
            if let n = proxies[id] { return n }
            let n = BrowserApp.shared.proxies.proxy(id).map(DocLive.proxyName) ?? ""
            proxies[id] = n
            return n
        }
    }

    static func value(_ c: DocLiveColumn, _ p: Profile, _ names: Names) -> DocValue {
        func text(_ s: String) -> DocValue { s.isEmpty ? .empty : .text(s) }
        return switch c {
        case .name: text(p.name)
        case .stage: text(ProfileStatusPreset.display(p.status))
        case .group: text(names.group(p.groupID))
        case .proxy: text(names.proxy(p.proxyID))
        case .opened: p.lastOpenedAt.map { .number(serial($0)) } ?? .empty
        }
    }

    /// Дата как в Excel, по часам этого Mac, до минуты.
    static func serial(_ d: Date) -> Double {
        let local = d.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: d))
        return (local / 60).rounded(.down) / 1440 + 25569
    }

    /// Только название прокси. Названия нет или в нём самом записан адрес, порт или логин — вместо него общие слова.
    static func proxyName(_ px: ProxyRecord) -> String {
        let label = px.label.trimmingCharacters(in: .whitespacesAndNewlines), low = label.lowercased()
        let parts = Set(low.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let secret = [px.host, px.lastIP, px.username, px.changeIPURL].map { $0.lowercased() }
        let leaks = low.contains("@") || low.contains("://") || (px.port > 999 && parts.contains(String(px.port)))
            // Короткое сверяется целым словом («bob» в «bobcat» — не логин); короткое со знаками внутри («a-b», «x.io»)
            // словом быть не может, поэтому ищется как есть.
            || secret.contains { s in !s.isEmpty && (s.count > 5 || s.contains { !$0.isLetter && !$0.isNumber } ? low.contains(s) : parts.contains(s)) }
            || low.range(of: #"\d{1,3}(\.\d{1,3}){3}|[^\s:]:\d{2,5}(\D|$)"#, options: .regularExpression) != nil
        return label.isEmpty || leaks ? String(localized: "Прокси без названия") : label
    }

    /// Что в живых ячейках листа разошлось с профилями. Архивный и удалённый профиль не трогаем: остаются последние значения.
    static func changes(_ sheet: DocSheet) -> [CellRef: DocCell?] {
        guard sheet.hasLive else { return [:] }
        let names = Names(), app = BrowserApp.shared
        var out: [CellRef: DocCell?] = [:]
        // Связь или живой столбец, которые сдвиг вытолкнул за край листа, ячеек не заводят: с ячейкой за краем
        // книга не записалась бы в .xlsx целиком.
        for (row, id) in sheet.profiles where 0..<DocRefs.maxRows ~= row {
            guard let p = app.workingProfile(id) else { continue }
            for (column, kind) in sheet.live where 0..<DocRefs.maxColumns ~= column {
                let ref = CellRef(row, column), old = sheet.cells[ref] ?? DocCell()
                var new = old
                new.formula = nil
                new.value = value(kind, p, names)
                if kind == .opened, new.style.format == .general { new.style.format = .dateTime }
                if new.value == .empty, old.value == .empty, old.formula == nil { continue }
                if new != old { out[ref] = .some(new) }
            }
        }
        return out
    }

    /// Шаги, которыми живые ячейки догоняют правку `after`: связали строку, добавили столбец, вернули удалённое.
    static func steps(after steps: [DocStep], in book: DocBook) -> [DocStep] {
        guard book.sheets.contains(where: \.hasLive) else { return [] }
        let matters = steps.contains { step in
            switch step {
            case .widths, .frozen, .rename, .removeSheet, .styles: return false
            case .cells(let s, let cells):
                guard book.sheets.indices.contains(s) else { return true }
                return book.sheets[s].hasLive && cells.keys.contains(where: book.sheets[s].isLive)
            case .shift, .permute, .profiles, .live, .insertSheet: return true
            }
        }
        guard matters else { return [] }
        return book.sheets.indices.compactMap { i in
            let new = changes(book.sheets[i])
            return new.isEmpty ? nil : .cells(sheet: i, new)
        }
    }

    /// Та же книга со свежими живыми столбцами — для файла, который сохраняют, не открывая таблицу.
    /// `recalculate: false` — формулы следом пересчитает сам вызвавший (выгрузка считает их в стороне, один раз).
    static func refreshed(_ book: DocBook, recalculate: Bool = true) -> DocBook {
        var book = book
        var any = false
        for i in book.sheets.indices {
            for (ref, cell) in changes(book.sheets[i]) { book.sheets[i].cells[ref] = cell; any = true }
        }
        if any, recalculate { DocFormula.recalculate(&book) }
        return book
    }

    /// Меняется, когда могло измениться хоть одно живое значение: по нему лишний проход по таблице не делается.
    static var stamp: [Int] {
        let p = BrowserApp.shared.profiles
        return [p.version, p.openedMarks, BrowserApp.shared.proxies.version]
    }

    /// Уведомления, после которых живые столбцы проверяются.
    static let news: [Notification.Name] = [.kabanProfilesChanged, .kabanProxiesChanged, .kabanWindowsChanged]
}
