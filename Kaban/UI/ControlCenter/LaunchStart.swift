import SwiftUI

/// С чего открывается пульт при запуске программы: любая строка бокового меню или последний раздел.
enum LaunchStart: Hashable {
    case last
    case item(ControlSidebarItem)

    static var home: LaunchStart { .item(.pane(.today)) }
    static let key = "launch.pane"

    // MARK: Запись. `home` и `last` — как в прежней сборке.

    var code: String {
        switch self {
        case .last: "last"
        case .item(.pane(.today)): "home"
        case .item(.pane(.profiles)), .item(.profiles(.all)): "all"
        case .item(.pane(let p)): "pane:\(p.rawValue)"
        case .item(.attention): "attention"
        case .item(.list(let id)): "list:\(id.uuidString)"
        case .item(.profiles(.running)): "running"
        case .item(.profiles(.archived)): "archive"
        case .item(.profiles(.group(let id))): "group:\(id.uuidString)"
        case .item(.profiles(.stage(let id))): "stage:\(id.uuidString)"
        case .item(.profiles(.tag(let name))): "tag:\(name)"
        }
    }

    init?(code: String) {
        let parts = code.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        let item: ControlSidebarItem? = switch parts.first {
        case "home": .pane(.today)
        case "all": .profiles(.all)
        case "running": .profiles(.running)
        case "archive": .profiles(.archived)
        case "attention": .attention
        case "pane": ControlPane(rawValue: value).map { $0 == .profiles ? .profiles(.all) : .pane($0) }
        case "group": UUID(uuidString: value).map { .profiles(.group($0)) }
        case "stage": UUID(uuidString: value).map { .profiles(.stage($0)) }
        case "list": UUID(uuidString: value).map { .list($0) }
        case "tag": value.isEmpty ? nil : .profiles(.tag(value))
        default: nil
        }
        if code == "last" { self = .last } else if let item { self = .item(item) } else { return nil }
    }

    /// Группу, список, этап или тег удалили, запись испорчена — «Главная». Сама запись остаётся: удаление можно вернуть.
    @MainActor static var current: LaunchStart {
        get {
            guard let s = BrowserApp.shared.database.setting(key).flatMap(LaunchStart.init(code:)), s.title != nil else { return .home }
            return s
        }
        set {
            BrowserApp.shared.database.setSetting(key, newValue == .home ? nil : newValue.code)
            ControlCenter.model.tick += 1   // галочка в меню строки
            SettingsLive.shared.changed()
        }
    }

    /// Тег переименован — выбор для запуска идёт за ним. true — выбор был на этом теге.
    @MainActor @discardableResult static func tagRenamed(_ old: String, to new: String) -> Bool {
        guard BrowserApp.shared.database.setting(key) == LaunchStart.item(.profiles(.tag(old))).code else { return false }
        current = .item(.profiles(.tag(new)))
        return true
    }

    /// Название; `nil` — такого больше нет.
    @MainActor var title: String? {
        switch self {
        case .last: String(localized: "Последний раздел")
        case .item(.pane(let p)): p.title
        case .item(.attention): SidebarLayout.Item.attention.title
        case .item(.list(let id)): ProfileSavedLists.list(id)?.name
        case .item(.profiles(let s)):
            switch s {
            case .all: SidebarLayout.Item.all.title
            case .running: SidebarLayout.Item.running.title
            case .archived: SidebarLayout.Item.archive.title
            case .group(let id): ProfileListCache.shared.groups.first { $0.id == id }?.name
            case .stage(let id): BrowserApp.shared.profiles.stageBook.stage(id: id)?.title
            case .tag(let name): ProfileListCache.shared.tags.contains { $0.name == name } ? name : nil
            }
        }
    }

    // MARK: Запуск

    @MainActor static var pane: ControlPane {
        switch current {
        case .last: return ControlCenterModel.savedPane
        case .item(.pane(let p)): return p
        case .item: return .profiles   // какой именно список — `applyOnce`
        }
    }

    @MainActor private static var applied = false

    /// Первый показ пульта за запуск: поставить таблицу на выбранную группу, список или «Требует внимания». Раньше нельзя —
    /// пульт в этот миг ещё создаётся. Попросили другое место (`asked`) — выбор для запуска не вмешивается.
    @MainActor static func applyOnce(asked: Bool) {
        guard !applied else { return }
        applied = true
        if !asked { apply() }
    }

    @MainActor static func apply() {
        guard case .item(let i) = current else { return }
        if case .pane = i { return }   // раздел уже выбран в `pane`
        PultHistory.shared.quietly { ControlCenter.model.sidebarSelection = i }
    }
}

/// «Открывать при запуске» в меню строки: у выбранной — галочка, снять её — снова «Главная».
struct LaunchStartToggle: View {
    let item: ControlSidebarItem

    var body: some View {
        Toggle("Открывать при запуске", isOn: Binding(get: { LaunchStart.current == .item(item) }, set: { LaunchStart.current = $0 ? .item(item) : .home }))
    }
}

/// Строка настроек «При запуске». Готовый вид: ставится в любую форму настроек.
struct LaunchStartRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        let groups = ProfileListCache.shared.groups, lists = ProfileSavedLists.all
        let first: [LaunchStart] = [.home, .item(.profiles(.all)), .last]
        let panes = SidebarLayout.menuOrder.filter { $0 != .today && $0 != .profiles && $0 != .settings }.map { LaunchStart.item(.pane($0)) }
        let now = LaunchStart.current
        let known = first + panes + groups.map { .item(.profiles(.group($0.id))) } + lists.map { .item(.list($0.id)) }
        Picker("При запуске открывать", selection: live.binding({ LaunchStart.current }, { LaunchStart.current = $0 })) {
            options(first)
            // Этап, тег, «Открытые» выбирают правой кнопкой в меню пульта; здесь видно только выбранное.
            if !known.contains(now) { options([now]) }
            Section("Разделы") { options(panes) }
            if !groups.isEmpty { Section("Группы") { options(groups.map { .item(.profiles(.group($0.id))) }) } }
            if !lists.isEmpty { Section("Списки") { options(lists.map { .item(.list($0.id)) }) } }
        }
        .help("Какой раздел пульта показать, когда Kaban запускается")
    }

    private func options(_ all: [LaunchStart]) -> some View {
        ForEach(all, id: \.self) { Text(verbatim: $0.title ?? "").tag($0) }
    }
}
