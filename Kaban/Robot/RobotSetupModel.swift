import SwiftUI

/// Выбор для ручного запуска прогрева: какие профили, какой список сайтов и с каким темпом.
/// Чистая логика без вида: её же читает лист «Прогреть N» и расписание; очередь и сам проход — в `CookieRobot.swift`.
@MainActor
final class RobotSetupModel: ObservableObject {
    @Published var selected = Set<UUID>() { didSet { if selected != oldValue { autoPickPreset() } } }
    @Published var presetID: UUID? = RobotPreset.builtins.first?.id
    /// Набор сайтов ставится сам по стране прокси отмеченных профилей, пока человек не выбрал его сам.
    @Published var presetAuto = true
    /// «Темп» вместо трёх чисел; точные числа — под «Дополнительно» (тогда `manualTiming`).
    @Published var tempo: RobotTempo = .normal
    @Published var manualTiming: RobotTiming?
    @Published var custom = RobotPreset(name: String(localized: "Свой список"), urls: [])
    @Published var customText = ""
    @Published var focusRun: UUID?
    /// Какие профили показать в списке: все, одна группа или один тег.
    @Published var scope: RobotScope = .all
    /// Поиск над списком профилей.
    @Published var query = ""

    /// Профили, которые сейчас видны в списке (группа или тег, затем поиск).
    /// За одну отрисовку раздела список спрашивают несколько раз, а во время прогрева раздел рисуется на каждый шаг прохода —
    /// пока профили, поиск и группа прежние, отдаём готовый.
    var visibleProfiles: [Profile] {
        let store = BrowserApp.shared.profiles
        let key = VisibleKey(version: store.version, count: store.profiles.count, query: query, scope: scope)
        if let kept = visibleKept, kept.key == key { return kept.list }
        let list = Self.visible(store.active, query: query, scope: scope, groups: groups, tagMap: tagMap)
        visibleKept = (key, list)
        visibleBuilds += 1
        return list
    }

    private struct VisibleKey: Equatable { var version: Int, count: Int, query: String, scope: RobotScope }
    private var visibleKept: (key: VisibleKey, list: [Profile])?
    /// Сколько раз список считался заново (для проверок скорости).
    private(set) var visibleBuilds = 0

    /// Для кого запустится робот: отмеченные и видимые. Отмеченные, но скрытые группой, тегом или поиском,
    /// не запускаются — как и «Снять», кнопка работает с тем, что на экране.
    var runnable: [UUID] {
        selected.isEmpty ? [] : visibleProfiles.filter { selected.contains($0.id) }.map(\.id)
    }

    /// Профили пришли из пульта: отметить их и снять фильтр списка, если он прячет хоть один — иначе робот их не запустит.
    func preselect(_ ids: [UUID]) {
        selected = Set(ids)
        refreshOrganizer()
        let shown = Set(visibleProfiles.map(\.id))
        let active = Set(BrowserApp.shared.profiles.active.map(\.id))
        if !ids.filter(active.contains).allSatisfy(shown.contains) { query = ""; scope = .all }
    }

    /// Сколько отмеченных профилей скрыто фильтром (о них пишем под списком).
    var hiddenSelectedCount: Int {
        guard !selected.isEmpty else { return 0 }
        let store = BrowserApp.shared.profiles
        return selected.reduce(0) { $0 + (store.isActive($1) ? 1 : 0) } - runnable.count
    }

    /// Группы и теги — те же списки, что у таблицы профилей (`ProfileListCache`): свежие при каждом чтении, без своей копии
    /// и без запросов к базе.
    var groups: [ProfileGroup] { ProfileListCache.shared.groups }
    var tags: [ProfileTag] { ProfileListCache.shared.tags }
    var tagMap: [UUID: [String]] { let lists = ProfileListCache.shared; return lists.tags.isEmpty ? [:] : lists.tagMap }

    /// По какому списку профилей раздел нарисован в последний раз и сколько раз рисовался список (для проверок скорости).
    private var drawnVersion = -1
    private(set) var listDraws = 0

    /// Зовёт список профилей при каждой своей отрисовке.
    func noteListDrawn() {
        drawnVersion = BrowserApp.shared.profiles.version
        listDraws += 1
    }

    /// Раздел показали или профили изменились. Перерисовка — только если раздел нарисован по старому списку:
    /// при показе он только что нарисован по свежему, и вторая отрисовка всего раздела (на 5000 профилей — десятки
    /// миллисекунд) не нужна.
    func refreshOrganizer() {
        // Группу или тег удалили — показываем всех, а не пустой список.
        switch scope {
        case .group(let g) where !groups.contains(where: { $0.id == g }): scope = .all
        case .tag(let t) where !tags.contains(where: { $0.name == t }): scope = .all
        default: break
        }
        let version = BrowserApp.shared.profiles.version
        guard drawnVersion != version else { return }
        drawnVersion = version
        objectWillChange.send()
    }

    /// Профили в списке робота: выбранная группа или тег, затем поиск по имени, статусу, группе и тегам.
    static func visible(_ all: [Profile], query: String, scope: RobotScope,
                        groups: [ProfileGroup], tagMap: [UUID: [String]]) -> [Profile] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if scope == .all, q.isEmpty { return all }   // обычный случай: без перебора тысяч профилей
        let names = Dictionary(groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return all.filter { p in
            switch scope {
            case .all: break
            case .group(let g): if p.groupID != g { return false }
            case .tag(let t): if !(tagMap[p.id] ?? []).contains(t) { return false }
            }
            guard !q.isEmpty else { return true }
            let hay = ([p.name, p.status, p.groupID.flatMap { names[$0] } ?? ""] + (tagMap[p.id] ?? [])).joined(separator: " ").lowercased()
            return hay.contains(q)
        }
    }

    /// Примерная длительность прогона: страницы × (среднее время на странице + загрузка), не больше `parallel` профилей сразу.
    static func estimate(profiles: Int, preset: RobotPreset, parallel: Int = RobotQueue.shared.maxParallel) -> TimeInterval {
        guard profiles > 0, !preset.urls.isEmpty else { return 0 }
        let pages = Double(preset.urls.count * (1 + max(0, preset.depth)))
        let perPage = Double(max(0, preset.minDwell) + max(preset.minDwell, preset.maxDwell)) / 2 + 3
        let rounds = (Double(profiles) / Double(max(1, parallel))).rounded(.up)
        return rounds * pages * perPage
    }

    /// «Примерно 2 ч 40 мин (3 профиля одновременно)».
    static func estimateText(profiles: Int, preset: RobotPreset, parallel: Int = RobotQueue.shared.maxParallel) -> String? {
        let t = estimate(profiles: profiles, preset: preset, parallel: parallel)
        guard t > 0 else { return nil }
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.allowedUnits = t >= 3600 ? [.hour, .minute] : [.minute]
        f.zeroFormattingBehavior = .dropAll
        let span = f.string(from: max(60, (t / 60).rounded() * 60)) ?? ""
        let n = min(profiles, max(1, parallel))
        return String(localized: "Примерно \(span) (одновременно профилей: \(n))")
    }

    /// Профили без прокси среди выбранных.
    static func directProfiles(_ ids: [UUID]) -> [UUID] {
        ids.filter { BrowserApp.shared.profiles.profile($0)?.proxyID == nil }
    }

    /// Выбранный набор сайтов как есть (без темпа).
    func basePreset(from all: [RobotPreset]) -> RobotPreset? {
        if presetID == nil {
            var p = custom
            p.urls = customText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .map { $0.contains("://") ? $0 : "https://" + $0 }
            return p.urls.isEmpty ? nil : p
        }
        return all.first { $0.id == presetID }
    }

    /// Набор сайтов с темпом (или точными числами из «Дополнительно») — то, с чем запустится робот.
    func preset(from all: [RobotPreset]) -> RobotPreset? {
        guard var p = basePreset(from: all) else { return nil }
        let t = timing(for: p)
        p.depth = t.depth; p.minDwell = t.minDwell; p.maxDwell = t.maxDwell
        return p
    }

    /// Что кладётся в сохранённый список: сайты и числа БЕЗ темпа. Темп остаётся выбранным и при запуске ляжет на
    /// сохранённый список один раз; сохрани мы числа уже с темпом — «Бережно» умножилось бы дважды.
    /// Точные числа из «Дополнительно» темпом не являются и сохраняются как есть.
    func presetToSave(from all: [RobotPreset]) -> RobotPreset? { manualTiming == nil ? basePreset(from: all) : preset(from: all) }

    func timing(for base: RobotPreset) -> RobotTiming { manualTiming ?? tempo.timing(for: RobotTiming(base)) }

    /// Набор сайтов по стране прокси отмеченных профилей (только встроенные «мир» / «Россия и СНГ» и только пока не выбран вручную).
    func autoPickPreset() {
        guard presetAuto, !selected.isEmpty else { return }
        let builtinIDs = RobotPreset.builtins.prefix(2).map(\.id)
        guard presetID.map(builtinIDs.contains) ?? false else { return }
        let ids = BrowserApp.shared.profiles.active.map(\.id).filter(selected.contains)
        presetID = RobotRegion.suggestedPreset(for: ids).id
    }
}

/// Что показать в списке профилей робота.
enum RobotScope: Hashable {
    case all
    case group(UUID)
    case tag(String)
}
