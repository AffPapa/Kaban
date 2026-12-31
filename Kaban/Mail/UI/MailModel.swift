// Почта, экран (ML5): модель раздела — виды, фильтры, страницы списка, выделение, отметки, клавиши.
// Сети здесь нет: всё, что требует сервера, просится у двигателя (`MailEngine`); письма читаются из хранилища ML3 обычными
// (не служебными) функциями — запертый Kaban отдаёт пустое.
import AppKit
import Combine
import SwiftUI

/// Профиль для списков раздела: номер и имя, как его сейчас можно показывать.
struct MailProfileName: Identifiable, Hashable {
    let id: UUID
    let name: String
}

/// Всё внешнее, чем пользуется экран. В тестах подставляется целиком: своё хранилище, подменный двигатель, свой «буфер обмена».
@MainActor
struct MailDeps {
    var storage: MailStorage
    var engine: @MainActor () -> any MailEngine
    var profiles: @MainActor () -> [MailProfileName]
    /// Прокси профиля; nil — у профиля его нет (или профиля нет).
    var proxy: @MainActor (UUID) -> ProxyEndpoint?
    /// Сведения о профиле ящика и его прокси прямо сейчас — те же, по которым идёт соединение ящика (`MailProxy.resolve`).
    /// По ним экран узнаёт путь картинок и значок пути: своего правила у экрана нет.
    var resolve: @MainActor (MailBox) -> MailProxy.Resolved = { MailProxy.resolve($0) }
    var copy: @MainActor (String) -> Void
    /// Открыть адрес вкладкой в окне профиля.
    var openInProfile: @MainActor (URL, UUID) -> Void
    /// Ящик без профиля: спросить, в каком профиле открыть.
    var askProfile: @MainActor (URL) -> Void
    var isLocked: @MainActor () -> Bool
    var defaults: UserDefaults
    var now: @MainActor () -> Date = { Date() }
    /// «Отпереть» в пустом состоянии запертого Kaban: показывает запрос подтверждения.
    var unlock: @MainActor () -> Void = { KabanLock.shared.requestUnlock() }

    static var live: MailDeps {
        MailDeps(storage: .shared, engine: { MailEngineHub.shared },
                 profiles: {
                     BrowserApp.shared.profiles.active.map {
                         MailProfileName(id: $0.id, name: ProfileNameMask.isOn ? ProfileNameMask.name(.persistent($0.id)) : $0.name)
                     }
                 },
                 proxy: { id in BrowserApp.shared.workingProfile(id).flatMap { BrowserApp.shared.proxies.endpoint($0.proxyID) } },
                 copy: { text in
                     let board = TabClipboard.board   // проверки подставляют свой буфер
                     board.clearContents()
                     board.setString(text, forType: .string)
                 },
                 openInProfile: { url, id in LinkInProfile.open(url, profile: id, rememberSite: false) },
                 askProfile: { url in
                     let (scope, origin, anchor) = QuickOpen.frontContext()
                     LinkInProfile.start(url: url, scope: scope, origin: origin, anchor: anchor)
                 },
                 isLocked: { KabanLock.shared.isLocked }, defaults: .standard)
    }
}

/// Что выбрано в колонке ящиков.
enum MailSource: Hashable {
    case view(MailView)
    /// «Сломанные»: список ящиков, а не писем.
    case broken
    case box(UUID)

    /// Имя, под которым запоминаются настройки вида.
    var settingsKey: String {
        switch self {
        case .view(let v): v.rawValue
        case .broken: "broken"
        case .box(let id): "box:" + id.uuidString
        }
    }
}

/// Чьи письма показаны (выбор у заголовка раздела): все ящики, ящики одного профиля, ящики без профиля, один ящик.
/// Вкладки-виды («Все письма», «Непрочитанные», «Важное», «Коды») работают внутри этого выбора.
enum MailScope: Hashable {
    case all
    case profile(UUID)
    case noProfile
    case box(UUID)
}

/// Быстрый фильтр списка.
enum MailQuick: String, CaseIterable, Identifiable {
    case unread, code, link, important, spam
    var id: String { rawValue }
}

/// Каким путём ящик ходит в сеть — значок в списке ящиков и правило показа картинок.
enum MailBoxPath: Equatable {
    case proxy, direct
    /// Стоит: прокси нет и согласия «напрямую» нет.
    case stopped
}

/// Панель внутри раздела (не окно).
enum MailPanelKind: Hashable {
    case add, bulk, settings
    /// «Исправить»: новый пароль, профиль, согласие — у существующего ящика.
    case fix(UUID)
}

struct MailSection: Identifiable {
    var id: String
    var title: String?
    var rows: [MailHeader]
}

struct MailBoxGroup: Identifiable {
    var id: String
    var title: String
    var boxes: [MailBox]
}

enum MailKeyAction: Equatable { case down, up, search, copy, openLink, toggleUnread, open, back }

/// Клавиши списка. Берутся по месту клавиши, а не по букве: на русской раскладке работают так же.
enum MailKeys {
    /// `editing` — курсор стоит в поле ввода: тогда клавиши принадлежат полю. С ⌘, ⌃, ⌥ — это сочетания меню, не наши.
    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, editing: Bool) -> MailKeyAction? {
        guard !editing, modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        return switch keyCode {
        case 125, 38: .down          // ↓, J
        case 126, 40: .up            // ↑, K
        case 44: .search             // /
        case 8: .copy                // C
        case 31: .openLink           // O
        case 32: .toggleUnread       // U
        case 36, 49: .open           // Ввод, пробел
        case 53: .back               // Esc
        default: nil
        }
    }
}

@MainActor
final class MailModel: ObservableObject {
    static let shared = MailModel(.live)
    /// Больше страниц в памяти не держим: дальше — уточнить поиск или фильтр.
    static let maxPages = 25

    let deps: MailDeps
    var storage: MailStorage { deps.storage }
    var engine: any MailEngine { deps.engine() }

    @Published private(set) var boxes: [MailBox] = []
    @Published private(set) var unread: [UUID: Int] = [:]
    @Published private(set) var locked = false
    @Published private(set) var loadedOnce = false
    @Published var source = MailSource.view(.all) { didSet { if source != oldValue { sourceChanged() } } }
    /// Чьи письма показаны. Поиск и фильтры при смене остаются: «нашёл — сузил до ящика».
    @Published var scope = MailScope.all { didSet { if scope != oldValue { scopeChanged() } } }
    @Published private(set) var settings = MailViewSettings()
    @Published var quick: Set<MailQuick> = [] { didSet { if quick != oldValue { pages = 1; schedule() } } }
    @Published var search = "" {
        didSet {
            guard search != oldValue else { return }
            if searchText != search { typing?.cancel(); searchText = search }
            pages = 1
            schedule()
        }
    }
    /// То, что набрано в поле поиска. В запрос уходит после паузы `searchPause` (или сразу — по Вводу и при очистке):
    /// список не перечитывается на каждую букву.
    @Published var searchText = "" { didSet { if searchText != oldValue { typed() } } }
    static let searchPause: UInt64 = 250_000_000
    private var typing: Task<Void, Never>?
    /// Только письма с вложениями. Хранилище такого условия не знает: отбор идёт здесь, по прочитанным страницам.
    @Published var onlyAttachments = false { didSet { if onlyAttachments != oldValue { pages = 1; schedule() } } }
    @Published var boxSearch = ""
    @Published private(set) var rows: [MailHeader] = []
    /// Растёт при каждой смене списка или отметок в нём: таблица по нему узнаёт, что строки надо обновить.
    private(set) var rowsVersion = 0
    /// Сколько раз список перечитывался из хранилища (для проверок паузы поиска).
    private(set) var loads = 0
    @Published private(set) var sections: [MailSection] = []
    @Published private(set) var hasMore = false
    @Published var selection: Set<MailMessageKey> = []
    @Published var cursor: MailMessageKey?
    @Published var opened: MailMessageKey? {
        didSet { if opened != localMessage { localMessage = nil; localBody = nil } }
    }
    /// Переход из ⌘K: это письмо держится в списке, даже если оно за пределами первой страницы.
    private(set) var localMessage: MailMessageKey?
    /// Переход из ⌘K: тело этого письма читается только из местной копии (сеть не трогаем), даже если включён показ
    /// картинок. Явное нажатие на письмо в списке снимает отметку — письмо грузится обычным путём.
    private(set) var localBody: MailMessageKey?
    /// Две формы одного вида могут открыться подряд, ответ первой не должен закрыть вторую.
    private(set) var panelRevision = 0
    @Published var panel: MailPanelKind? {
        didSet { if oldValue != panel { panelRevision += 1 } }
    }
    @Published private(set) var copied: MailMessageKey?
    /// Ящики с ошибкой входа, которые попросили проверить раньше чем через минуту: у них строка «подождите минуту».
    @Published private(set) var checkTooSoon: Set<UUID> = []
    private var loginChecks: [UUID: Date] = [:]
    /// Растёт, когда надо поставить курсор в поиск (клавиша «/»).
    @Published private(set) var searchFocus = 0
    /// Растёт, когда список просит клавиши себе (нажали на строку).
    @Published private(set) var listFocus = 0
    /// Широкая раскладка: письмо рядом со списком (ставит экран). В узкой стрелки письмо не открывают.
    var isWide = true

    private(set) var pages = 1
    private var generation = 0
    private var pending: Task<Void, Never>?
    private var loadingMore = false
    private var watches: [AnyCancellable] = []

    init(_ deps: MailDeps) {
        self.deps = deps
        let center = NotificationCenter.default
        for name in [Notification.Name.kabanMailChanged, .kabanLockChanged] {
            center.publisher(for: name).receive(on: RunLoop.main).sink { [weak self] _ in self?.schedule() }.store(in: &watches)
        }
        deps.storage.boxes.$revision.dropFirst().sink { [weak self] _ in self?.schedule() }.store(in: &watches)
    }

    // MARK: Чтение

    /// Перечитать позже (в ответ на событие). `settle` ждёт, пока всё такое дочитается.
    func schedule() {
        let before = pending
        pending = Task { [weak self] in
            await before?.value
            await self?.load()
        }
    }

    func settle() async {
        while let task = pending {
            await task.value
            if pending == task { pending = nil }
        }
    }

    func query() -> MailQuery {
        var q = MailQuery()
        switch source {
        case .view(let v): q.view = v
        case .box, .broken: break
        }
        q.boxes = scopeBoxes
        q.unreadOnly = quick.contains(.unread)
        q.withCode = quick.contains(.code)
        q.withLink = quick.contains(.link)
        q.importantOnly = quick.contains(.important)
        q.folder = quick.contains(.spam) ? .spam : nil
        q.search = search.trimmingCharacters(in: .whitespaces)
        q.sort = settings.sort
        q.pinned = storage.boxes.pinned
        q.boxOrder = boxes.sorted { $0.address.localizedCaseInsensitiveCompare($1.address) == .orderedAscending }.map(\.id)
        q.now = deps.now()
        return q
    }

    /// Перечитать ящики, счётчики и те страницы списка, что уже были показаны. Чтения идут строго по очереди:
    /// к возврату отсюда на экране то, что лежало в хранилище на момент вызова.
    func reload() async {
        schedule()
        await settle()
    }

    private func load() async {
        generation += 1
        loads += 1
        locked = deps.isLocked()
        boxes = locked ? [] : storage.boxes.boxes
        if case .box(let id) = source, !locked, !boxes.contains(where: { $0.id == id }) { source = .view(.all) }
        if !locked, scope != .all {   // ящик удалён, у профиля не осталось ящиков — снова все ящики
            let known = Set(boxes.map(\.id))
            if scopeBoxes?.isDisjoint(with: known) ?? false { scope = .all }
        }
        settings = storage.boxes.viewSettings(source.settingsKey)
        guard !locked, source != .broken else {
            apply([], more: false)
            unread = locked ? [:] : ((try? await storage.index.unreadCounts()) ?? [:])
            loadedOnce = true
            return
        }
        let q = query()
        let asked = Asked(source: source, scope: scope, quick: quick, search: search, sort: settings.sort, only: onlyAttachments)
        var all: [MailHeader] = []
        var more = false
        var number = 0
        while number < Self.maxPages {
            guard let page = try? await storage.index.page(q, number: number) else { break }
            all += asked.only ? page.rows.filter(\.hasAttachments) : page.rows
            more = page.hasMore
            number += 1
            // «С вложениями»: читаем дальше, пока не наберётся страница подходящих писем.
            if !more || (number >= max(pages, 1) && (!asked.only || all.count >= MailQuery.pageSize)) { break }
        }
        // Результат ⌘K может быть за пределами первой страницы. Показать именно его, пока он открыт.
        if let key = localMessage, asked.scope == .box(key.box), asked.search.isEmpty, asked.quick.isEmpty,
           !asked.only, asked.source == .view(.all), !all.contains(where: { $0.key == key }),
           let header = try? await storage.index.header(key), key == localMessage {
            all.insert(header, at: 0)
        }
        let counts = (try? await storage.index.unreadCounts()) ?? [:]
        // Пока читали, сменили вид или фильтр: следующее чтение уже в очереди.
        guard asked == Asked(source: source, scope: scope, quick: quick, search: search, sort: settings.sort, only: onlyAttachments) else { return }
        pages = max(pages, number)
        apply(all, more: more)
        unread = counts
        loadedOnce = true
    }

    private struct Asked: Equatable {
        let source: MailSource, scope: MailScope, quick: Set<MailQuick>, search: String, sort: MailSort, only: Bool
    }

    /// Следующая страница — когда список докручен до конца.
    func loadMore() async {
        guard hasMore, !loadingMore, pages < Self.maxPages, !locked else { return }
        loadingMore = true
        defer { loadingMore = false }
        let mine = generation, only = onlyAttachments, q = query()
        var next = pages, added: [MailHeader] = [], more = true
        repeat {
            guard let page = try? await storage.index.page(q, number: next), mine == generation else { return }
            next += 1
            added += only ? page.rows.filter(\.hasAttachments) : page.rows
            more = page.hasMore
        } while only && added.isEmpty && more && next < Self.maxPages
        pages = next
        // Письмо из ⌘K уже могло стоять в начале, хотя только сейчас дошли до его страницы.
        let existing = Set(rows.map(\.key))
        apply(rows + added.filter { !existing.contains($0.key) }, more: more)
    }

    /// Страниц больше, чем держим в памяти: список обрезан.
    var isCut: Bool { hasMore && pages >= Self.maxPages }

    private func apply(_ list: [MailHeader], more: Bool) {
        var list = list
        // Отбор «Непрочитанные»: открытое письмо стало прочитанным и выпало из отбора. Держим его строку,
        // пока человек с письма не ушёл, — иначе письмо закрывается само посреди чтения.
        if quick.contains(.unread), let o = opened, !list.contains(where: { $0.key == o }), let at = rows.firstIndex(where: { $0.key == o }) {
            var kept = rows[at]
            kept.isRead = true
            list.insert(kept, at: min(at, list.count))
        }
        rowsVersion += 1
        rows = list
        hasMore = more
        sections = Self.sections(list, grouping: settings.grouping, boxes: boxes)
        let known = Set(list.map(\.key))
        selection.formIntersection(known)
        if let c = cursor, !known.contains(c) { cursor = nil }
        if let o = opened, !known.contains(o) { opened = nil }
    }

    static func sections(_ rows: [MailHeader], grouping: MailGrouping, boxes: [MailBox]) -> [MailSection] {
        guard grouping != .none else { return [MailSection(id: "all", title: nil, rows: rows)] }
        var order: [String] = []
        var byKey: [String: MailSection] = [:]
        let calendar = Calendar.current
        let names = Dictionary(boxes.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
        for row in rows {
            let key: String, title: String
            if grouping == .day {
                let day = calendar.startOfDay(for: row.date)
                key = String(Int(day.timeIntervalSince1970))
                title = MailWords.day(day)
            } else {
                key = row.box.uuidString
                title = names[row.box] ?? MailWords.unknownBox
            }
            if byKey[key] == nil { order.append(key); byKey[key] = MailSection(id: key, title: title, rows: []) }
            byKey[key]?.rows.append(row)
        }
        return order.compactMap { byKey[$0] }
    }

    private func sourceChanged() {
        pages = 1
        selection = []
        cursor = nil
        opened = nil
        if !quick.isEmpty { quick = [] }
        if onlyAttachments { onlyAttachments = false }
        if !search.isEmpty { search = "" }
        if !searchText.isEmpty { searchText = "" }
        settings = storage.boxes.viewSettings(source.settingsKey)
        apply([], more: false)
        schedule()
    }

    private func scopeChanged() {
        pages = 1
        selection = []
        cursor = nil
        opened = nil
        if case .view = source {} else { source = .view(.all) }   // из ящика (прежний выбор) и из «Сломанных» — к письмам
        apply([], more: false)
        schedule()
    }

    /// Ящики текущего выбора; nil — все. Прежний выбор «один ящик» (`source = .box`) главнее.
    var scopeBoxes: Set<UUID>? {
        if case .box(let id) = source { return [id] }
        switch scope {
        case .all: return nil
        case .box(let id): return [id]
        case .profile(let p): return Set(boxes.filter { $0.profileID == p }.map(\.id))
        case .noProfile:
            let known = Set(deps.profiles().map(\.id))
            return Set(boxes.filter { $0.profileID.map { !known.contains($0) } ?? true }.map(\.id))
        }
    }

    /// Выбор, как его показывает кнопка у заголовка.
    var shownScope: MailScope { if case .box(let id) = source { .box(id) } else { scope } }
    /// Вкладка, как её показывает строка вкладок.
    var shownView: MailView? { if case .view(let v) = source { v } else if case .box = source { .all } else { nil } }

    /// Выбрать ящики у заголовка: вкладка остаётся прежней.
    func choose(_ next: MailScope) {
        panel = nil
        if case .view = source {} else { source = .view(.all) }
        scope = next
    }

    /// Выбрать вкладку: выбор ящиков остаётся прежним.
    func choose(_ view: MailView) {
        panel = nil
        if case .box(let id) = source { scope = .box(id) }
        source = .view(view)
    }

    /// Ящики текущего выбора, с которыми что-то не так (для строки-предупреждения над списком).
    var scopeBroken: [MailBox] {
        guard let ids = scopeBoxes else { return [] }
        return boxes.filter { ids.contains($0.id) && $0.status.state.isBroken }
    }

    // MARK: Поиск с паузой

    private func typed() {
        typing?.cancel()
        let text = searchText
        guard text != search else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { search = text; return }   // очистка — сразу
        typing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.searchPause)
            guard !Task.isCancelled, let self, self.searchText == text else { return }
            self.search = text
        }
    }

    /// Ввод в поле поиска: искать сразу, не дожидаясь паузы.
    func commitSearch() {
        typing?.cancel()
        search = searchText
    }

    /// Сбросить всё, что сужает список: поиск, быстрые фильтры, «с вложениями».
    func clearFilters() {
        if !quick.isEmpty { quick = [] }
        if onlyAttachments { onlyAttachments = false }
        if !searchText.isEmpty { searchText = "" }
        if !search.isEmpty { search = "" }
    }

    var isFiltered: Bool { !quick.isEmpty || onlyAttachments || !search.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Настройки вида

    /// Меню «Вид»: правка запоминается на этот вид отдельно.
    func changeSettings(_ change: (inout MailViewSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let resort = next.sort != settings.sort
        settings = next
        try? storage.boxes.setViewSettings(next, for: source.settingsKey)
        if resort { pages = 1; schedule() } else { sections = Self.sections(rows, grouping: next.grouping, boxes: boxes) }
    }

    // MARK: Ящики

    var broken: [MailBox] { boxes.filter { $0.status.state.isBroken } }
    var unreadTotal: Int { unread.values.reduce(0, +) }
    /// Непрочитанные в текущем выборе ящиков.
    var unreadShown: Int { scopeBoxes.map { ids in ids.reduce(0) { $0 + (unread[$1] ?? 0) } } ?? unreadTotal }
    func box(_ id: UUID) -> MailBox? { boxes.first { $0.id == id } }

    func profileName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return deps.profiles().first { $0.id == id }?.name
    }

    /// Ящики группами по профилям; ящики без профиля (и те, чей профиль удалён) — в конце, группой «Без профиля».
    var boxGroups: [MailBoxGroup] {
        let needle = boxSearch.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = boxes.filter { needle.isEmpty || $0.address.lowercased().contains(needle) }
            .sorted { $0.address.localizedCaseInsensitiveCompare($1.address) == .orderedAscending }
        let profiles = deps.profiles()
        // Один проход по ящикам, а не «каждый профиль × все ящики»: на 5000 профилей колонка считалась на каждую перерисовку.
        let byProfile = Dictionary(grouping: shown.filter { $0.profileID != nil }, by: { $0.profileID ?? UUID() })
        var out: [MailBoxGroup] = []
        for p in profiles {
            if let mine = byProfile[p.id] { out.append(MailBoxGroup(id: p.id.uuidString, title: p.name, boxes: mine)) }
        }
        let known = Set(profiles.map(\.id))
        let rest = shown.filter { $0.profileID.map { !known.contains($0) } ?? true }
        if !rest.isEmpty { out.append(MailBoxGroup(id: "none", title: MailWords.noProfile, boxes: rest)) }
        return out
    }

    func route(_ box: MailBox) -> MailBoxPath {
        switch MailProxy.route(for: box, facts: deps.resolve(box).facts) {
        case .viaProxy, .refused(.proxyUnreachable): .proxy   // прокси есть, но не отвечает — ящик всё равно «через прокси»
        case .direct: .direct
        case .refused: .stopped
        }
    }

    /// Причина словами: подсказка двигателя, а если он молчит — короткое название причины.
    func reasonWords(_ box: MailBox) -> String {
        if checkTooSoon.contains(box.id) { return MailWords.checkTooSoon }
        guard let error = box.status.reason else { return MailWords.state(box.status.state) }
        let hint = engine.hint(for: error, box: box)
        return hint.isEmpty ? MailWords.reason(error.reason) : hint
    }

    /// «Проверить сейчас». Ящик с ошибкой входа проверяется не чаще раза в минуту (`MailRules.loginRecheckPause`):
    /// каждое нажатие — это вход на сервер, а частые неудачные входы блокируют ящик. Раньше срока — строка «подождите минуту».
    func check(_ ids: [UUID]) {
        guard !ids.isEmpty else { return engine.syncNow([]) }
        let now = deps.now()
        var go: [UUID] = [], soon: Set<UUID> = []
        for id in ids {
            if let reason = box(id)?.status.reason?.reason, MailScheduler.waitsForHuman(reason) {
                if let last = loginChecks[id], now >= last, now.timeIntervalSince(last) < MailRules.loginRecheckPause {
                    soon.insert(id)
                    continue
                }
                loginChecks[id] = now
            }
            go.append(id)
        }
        checkTooSoon = soon
        if !go.isEmpty { engine.syncNow(go) }   // пустой список двигатель понял бы как «все ящики»
        guard !soon.isEmpty else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.checkTooSoon == soon { self?.checkTooSoon = [] }
        }
    }
    func waitForCode(_ id: UUID) { engine.waitForCode(id) }

    func pinBox(_ id: UUID, _ pinned: Bool) {
        try? storage.boxes.setPinned(pinned, for: id)
    }

    func remove(_ id: UUID) async {
        try? await storage.boxes.remove([id])
        await reload()
    }

    // MARK: Письма: выделение, отметки, код, ссылка

    func header(_ key: MailMessageKey?) -> MailHeader? { key.flatMap { k in rows.first { $0.key == k } } }

    /// Нажатие на строку: обычное выбирает и открывает; с ⌘ — добавляет к выбранным; с ⇧ — отрезок от курсора.
    func click(_ key: MailMessageKey, command: Bool = false, shift: Bool = false) {
        if command {
            if selection.contains(key) { selection.remove(key) } else { selection.insert(key) }
            cursor = key
        } else if shift, let from = cursor, let a = rows.firstIndex(where: { $0.key == from }), let b = rows.firstIndex(where: { $0.key == key }) {
            selection = Set(rows[min(a, b)...max(a, b)].map(\.key))
        } else {
            selection = [key]
            cursor = key
            if localBody == key { localBody = nil }   // человек сам нажал на письмо: скачать тело, как у любого другого
            open(key)
        }
    }

    /// Открыть сохранённое письмо. Обновление списка не должно запускать скачивание тела.
    func showLocal(_ header: MailHeader) {
        guard !deps.isLocked(), storage.boxes.box(header.box) != nil else { return }
        choose(MailView.all)
        choose(.box(header.box))
        clearFilters()
        opened = nil
        localMessage = header.key
        localBody = header.key
        apply([header], more: false)
        selection = [header.key]
        cursor = header.key
        open(header.key)
        schedule()
    }

    /// Открыть письмо: третья колонка (в виде «Коды» её нет) и местная отметка «прочитано».
    func open(_ key: MailMessageKey) {
        guard source != .view(.codes) else { return }
        opened = key
        if header(key)?.isRead == false { Task { await setRead(true, [key]) } }
    }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let at = cursor.flatMap { c in rows.firstIndex { $0.key == c } }
        let next = min(max((at ?? (delta > 0 ? -1 : rows.count)) + delta, 0), rows.count - 1)
        let key = rows[next].key
        cursor = key
        selection = [key]
        if isWide { open(key) }
    }

    /// «↑ 1/5 ↓» над письмом: соседнее письмо открывается и в узком окне.
    func step(_ delta: Int) {
        guard let at = openedIndex else { return move(delta) }
        let next = at + delta
        guard rows.indices.contains(next) else { return }
        let key = rows[next].key
        cursor = key
        selection = [key]
        open(key)
    }

    var openedIndex: Int? { opened.flatMap { o in rows.firstIndex { $0.key == o } } }

    func focusList() { listFocus += 1 }

    /// Берёт ли список эту клавишу сейчас; иначе она уходит дальше обычным путём.
    func takes(_ action: MailKeyAction) -> Bool {
        guard panel == nil, !locked, source != .broken else { return false }
        return switch action {
        case .back: opened != nil && !isWide
        case .open: cursor != nil
        default: true
        }
    }

    func perform(_ action: MailKeyAction) {
        switch action {
        case .down: move(1)
        case .up: move(-1)
        case .search: searchFocus += 1
        case .copy: if let h = header(cursor) { copyCode(h) }
        case .openLink: if let h = header(cursor), let link = h.found.link { openLink(link, box: h.box) }
        case .toggleUnread:
            let keys = selection.isEmpty ? [cursor].compactMap { $0 } : Array(selection)
            let anyRead = keys.contains { header($0)?.isRead == true }
            Task { await setRead(!anyRead, keys) }
        case .open: if let c = cursor { open(c) }
        case .back: opened = nil
        }
    }

    /// Местная отметка «прочитано»: сервер о ней не узнаёт.
    func setRead(_ read: Bool, _ keys: [MailMessageKey]) async {
        guard !keys.isEmpty, (try? await storage.index.setRead(read, keys)) != nil else { return }
        patch(keys) { $0.isRead = read }
        unread = (try? await storage.index.unreadCounts()) ?? unread
    }

    func setImportant(_ important: Bool, _ keys: [MailMessageKey]) async {
        guard !keys.isEmpty, (try? await storage.index.setImportant(important, keys)) != nil else { return }
        patch(keys) { $0.isImportant = important }
    }

    private func patch(_ keys: [MailMessageKey], _ change: (inout MailHeader) -> Void) {
        let set = Set(keys)
        var list = rows
        for i in list.indices where set.contains(list[i].key) { change(&list[i]) }
        rowsVersion += 1
        rows = list
        sections = Self.sections(list, grouping: settings.grouping, boxes: boxes)
    }

    func isSenderPinned(_ h: MailHeader) -> Bool { box(h.box)?.pinnedSenders.contains(h.from.key) ?? false }

    /// «Всегда важное» для отправителя этого письма (в его ящике).
    func pinSender(_ h: MailHeader, _ pinned: Bool) {
        try? storage.boxes.setSender(h.from.key, pinned: pinned, in: h.box)
    }

    /// Код — в буфер обмена, у строки на полторы секунды подпись «Скопировано».
    func copyCode(_ h: MailHeader) {
        guard let code = h.found.code, !code.isEmpty else { return }
        copy(code, mark: h.key)
    }

    func copy(_ text: String, mark key: MailMessageKey) {
        deps.copy(text)
        copied = key
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self?.copied == key { self?.copied = nil }
        }
    }

    /// Ссылка из письма: только в окне профиля ящика; без привязки — вопрос «в каком профиле». Системный браузер не участвует.
    func openLink(_ url: URL, box id: UUID) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !locked else { return }
        if let profile = box(id)?.profileID, profileName(profile) != nil { deps.openInProfile(url, profile) } else { deps.askProfile(url) }
    }
}

/// Счётчик непрочитанного для строки «Почта» в левом меню. Модель раздела не трогает: считает сам, по событию двигателя.
@MainActor
final class MailUnread: ObservableObject {
    static let shared = MailUnread(storage: .shared)
    @Published private(set) var count = 0
    private let storage: MailStorage
    private var watch: AnyCancellable?

    init(storage: MailStorage) {
        self.storage = storage
        // Число нужно сразу, а не после первого события двигателя: иначе после запуска в меню «0».
        Task { [weak self] in await self?.refresh() }
        watch = NotificationCenter.default.publisher(for: .kabanMailChanged).merge(with: NotificationCenter.default.publisher(for: .kabanLockChanged))
            .receive(on: RunLoop.main).sink { [weak self] _ in Task { await self?.refresh() } }
    }

    func refresh() async {
        let fresh = ((try? await storage.index.unreadCounts()) ?? [:]).values.reduce(0, +)
        if fresh != count { count = fresh }
    }
}
