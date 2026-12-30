import AppKit
import SwiftUI

/// Место в пульте: раздел, выделение, отбор и строка списка. Снимается перед уходом из раздела (`PultHistory`).
@MainActor
struct PultPlace: Equatable {
    /// Куда возвращаться. Сменился только отбор или выделение — это то же место, шага «Назад» нет.
    struct Address: Equatable {
        var item: ControlSidebarItem
        var reminders = false
        /// Чьи данные показаны: «Куки», «Пароли», «Закладки и история».
        var data: UUID?
        var libraryPage = 0
    }

    /// Строка, которая стояла в списке первой, и на сколько точек она была прокручена.
    struct Scroll: Equatable {
        var row: UUID?
        var index = 0
        var offset: CGFloat = 0
    }

    var address: Address
    var selection = Set<UUID>()
    var filter = ProfileQuickFilter()
    var query = ""
    var card = false
    var opened: HomeBlock?
    var scroll: Scroll?
    /// Отбор поставлен не человеком (блок «Главной», «Все закреплённые»): в памяти раздела числится другой.
    /// «Назад» возвращает его так же временно, иначе он записался бы за разделом насовсем.
    var temporary = false
    var homeIdle = false

    static func now() -> PultPlace {
        let c = ControlCenter.model, m = ProfilesWindow.model
        var place = PultPlace(address: Address(item: c.sidebarSelection, reminders: c.remindersShown))
        switch c.pane {
        case .cookies: place.address.data = CookiesWindow.model.ref.profileID
        case .passwords: place.address.data = c.passwords.profileID
        case .library:
            place.address.data = c.libraryRef.profileID
            place.address.libraryPage = c.libraryPage
        default: break
        }
        guard c.showsProfilesTable else { return place }
        place.selection = m.selection
        place.filter = m.quickFilter
        place.homeIdle = HomeIdle.shownByHome && HomeIdle.matches(m.quickFilter)
        place.temporary = place.homeIdle || m.remembersView && m.activeList == nil && !ProfileAttention.active
            && ProfileViewMemory.load(m.section).filter != m.quickFilter
        place.query = m.query
        place.card = m.inspectorShown
        place.opened = HomeCursor.shared.opened
        place.scroll = ControlCenter.window.flatMap(HomeTable.grid)?.grid?.scrollPlace
        return place
    }

    /// Можно ли сюда вернуться: группа, тег, этап, список и профиль, чьи данные были открыты, ещё есть.
    var exists: Bool {
        let cache = ProfileListCache.shared, store = BrowserApp.shared.profiles
        if let id = address.data, BrowserApp.shared.usableProfile(id) == nil { return false }
        switch address.item {
        case .profiles(.group(let g)): return cache.groups.contains { $0.id == g }
        case .profiles(.tag(let t)): return cache.tags.contains { $0.name == t }
        case .profiles(.stage(let s)): return store.stageBook.stage(id: s) != nil
        case .list(let id): return ProfileSavedLists.list(id) != nil
        default: return true
        }
    }

    mutating func renameTag(_ old: String, to new: String) {
        if address.item == .profiles(.tag(old)) { address.item = .profiles(.tag(new)) }
        filter.renameTag(old, to: new)
    }

    func restore() {
        let c = ControlCenter.model, m = ProfilesWindow.model
        c.sidebarSelection = address.item
        switch address.item {
        case .pane(.cookies): if let id = address.data { CookiesWindow.model.ref = .persistent(id) }
        case .pane(.passwords): c.passwords.profileID = address.data
        case .pane(.library):
            if let id = address.data { c.libraryRef = .persistent(id) }
            c.libraryPage = address.libraryPage
        default: break
        }
        if c.remindersShown != address.reminders { c.remindersShown = address.reminders }
        guard c.showsProfilesTable else { return }
        m.query = query
        // У своего списка условия — его собственные: с тех пор их могли поменять.
        if case .list = address.item {} else if m.quickFilter != filter {
            let was = m.recallingView
            if temporary { m.recallingView = true }
            m.quickFilter = filter
            m.recallingView = was
        }
        if homeIdle { HomeIdle.shownByHome = true }
        let store = BrowserApp.shared.profiles
        let left = selection.filter { id in store.profile(id).map { $0.state != .pendingDeletion } ?? false }
        if m.selection != left { m.selection = left }
        if m.inspectorShown != card { m.inspectorShown = card }
        HomeCursor.shared.opened = opened
        m.scrollTo = scroll
    }
}

/// «Назад» и «Вперёд» в пульте (⌘[ и ⌘], кнопки слева в панели инструментов). Шаг пишет `step`: им обёрнуты все
/// переходы — боковое меню, команды, ссылки между разделами. Живёт, пока работает программа.
@MainActor
final class PultHistory: ObservableObject {
    static let shared = PultHistory()
    static let limit = 50

    @Published private(set) var back: [PultPlace] = []
    @Published private(set) var forward: [PultPlace] = []
    private var depth = 0

    /// Переход: место до него попадает в «Назад», если после оно другое. Вложенные переходы — часть внешнего.
    /// `jump` — человека перевели к другому профилю: шаг и тогда, когда раздел остался прежним.
    func step(jump: Bool = false, _ change: () -> Void) {
        guard depth == 0 else { change(); return }
        let was = PultPlace.now()
        quietly(change)
        note(was, jump: jump)
    }

    /// Поменять место без следа в истории.
    func quietly(_ change: () -> Void) {
        depth += 1
        change()
        depth -= 1
    }

    private func note(_ was: PultPlace, jump: Bool) {
        let now = PultPlace.now()
        guard was.address != now.address || (jump && (was.selection != now.selection || was.filter != now.filter || was.query != now.query)) else { return }
        back.append(was)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        if !forward.isEmpty { forward = [] }
    }

    var canGoBack: Bool { back.contains(where: \.exists) }
    var canGoForward: Bool { forward.contains(where: \.exists) }

    @discardableResult func goBack() -> Bool { travel(from: \.back, to: \.forward) }
    @discardableResult func goForward() -> Bool { travel(from: \.forward, to: \.back) }

    private func travel(from: ReferenceWritableKeyPath<PultHistory, [PultPlace]>, to: ReferenceWritableKeyPath<PultHistory, [PultPlace]>) -> Bool {
        guard depth == 0 else { return false }
        let here = PultPlace.now()
        var stack = self[keyPath: from]
        // Места, которых больше нет, выбрасываются по дороге; то же самое место второй раз не показывается.
        while let place = stack.popLast() {
            guard place.exists, place.address != here.address || place.selection != here.selection || place.filter != here.filter
                    || place.query != here.query else { continue }
            self[keyPath: from] = stack
            quietly { place.restore() }
            self[keyPath: to].append(here)
            return true
        }
        self[keyPath: from] = stack
        return false
    }

    /// Кнопка «Главная» на странице «Все напоминания»: пришли с «Главной» — это обычное «Назад».
    func leaveReminders() {
        if let last = back.last, last.address.item == .pane(.today), !last.address.reminders { goBack() } else { step { ControlCenter.model.remindersShown = false } }
    }

    func forget() { back = []; forward = [] }

    /// Тег переименован: «Назад» возвращает в раздел и отбор с новым названием, а не в пустую таблицу.
    func renameTag(_ old: String, to new: String) {
        for stack in [\PultHistory.back, \.forward] as [ReferenceWritableKeyPath<PultHistory, [PultPlace]>] {
            for i in self[keyPath: stack].indices { self[keyPath: stack][i].renameTag(old, to: new) }
        }
    }
}

/// Кнопки «Назад» и «Вперёд» панели инструментов. Отдельный вид: смена истории не перерисовывает пульт.
struct PultHistoryButtons: View {
    @ObservedObject private var history = PultHistory.shared

    var body: some View {
        ControlGroup {
            Button { history.goBack() } label: { Label("Назад", systemImage: "chevron.backward") }
                .disabled(!history.canGoBack)
                .help("Вернуться туда, где вы были в пульте (⌘[)")
            Button { history.goForward() } label: { Label("Вперёд", systemImage: "chevron.forward") }
                .disabled(!history.canGoForward)
                .help("Вперёд (⌘])")
        }
        .controlGroupStyle(.navigation)
    }
}
