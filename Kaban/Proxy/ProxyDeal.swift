import Foundation

/// Раздача прокси пачкой: кому какой прокси достанется. Чистый расчёт — лист показывает его до нажатия «Назначить».
enum ProxyDeal {
    enum Mode: String, CaseIterable, Identifiable {
        /// 1-й прокси — 1-му профилю, 2-й — 2-му…
        case inTurn
        /// Первым N профилям — один прокси, следующим N — другой…
        case several
        /// Как по очереди, но прокси перемешаны.
        case random

        var id: String { rawValue }
        var title: String {
            switch self {
            case .inTurn: String(localized: "По порядку")
            case .several: String(localized: "Один на несколько профилей")
            case .random: String(localized: "Случайно")
            }
        }
    }

    struct Rule: Equatable {
        var mode = Mode.inTurn
        /// Сколько профилей на один прокси (режим «Один на несколько профилей»), вместе с теми, у кого он уже стоит.
        var perProxy = 2
        /// Раздавать только прокси, которых нет ни у одного другого профиля.
        var freeOnly = true
        /// Число перемешивания: предпросмотр и сама раздача дают один и тот же порядок.
        var seed: UInt64 = 1
        /// Профилю с прокси известной страны — только прокси той же страны.
        var keepCountry = false
    }

    /// `used` — у скольких профилей вне раздачи стоит каждый прокси. Не хватило прокси — остальные профили без изменений;
    /// по кругу раздача идёт только в режимах «по очереди» и «случайно» без «только свободные».
    static func plan(profiles: [UUID], proxies: [UUID], rule: Rule, used: [UUID: Int]) -> [ProxyAssignSheet.Pair] {
        var pool = rule.freeOnly ? proxies.filter { used[$0, default: 0] == 0 } : proxies
        if rule.mode == .random {
            var g = Mixer(state: rule.seed)
            pool.shuffle(using: &g)
        }
        if rule.mode == .several {
            pool = pool.flatMap { Array(repeating: $0, count: max(0, max(1, rule.perProxy) - used[$0, default: 0])) }
        }
        guard !pool.isEmpty else { return [] }
        if rule.freeOnly || rule.mode == .several { return zip(profiles, pool).map { .init(profile: $0, proxy: $1) } }
        return profiles.enumerated().map { .init(profile: $1, proxy: pool[$0 % pool.count]) }
    }

    /// Сколько раз считалась полная раздача (для тестов: расчёт «кому не хватило» не должен повторять её по кругу).
    nonisolated(unsafe) static var fullPlans = 0

    /// То же, но честно к профилям, которым прокси не хватило: у них остаётся прежний прокси, и он уже не свободен —
    /// отдать его ещё кому-то значило бы связать два профиля одним адресом.
    ///
    /// Прокси раздаются с начала списка, поэтому без нового остаётся только хвост списка профилей, и с каждым кругом
    /// он растёт. Круги считаются числами: сколько мест даёт пул и сколько их отнимает каждый новый профиль хвоста.
    /// Сама раздача строится один раз, в конце (раньше — на каждом круге: 5000 профилей давали 25 млн проверок пула).
    static func plan(targets: [(profile: UUID, proxy: UUID?)], proxies: [UUID], rule: Rule, used outside: [UUID: Int]) -> [ProxyAssignSheet.Pair] {
        let n = targets.count
        let limited = rule.freeOnly || rule.mode == .several   // иначе раздача идёт по кругу и хватает всем
        var used = outside, kept = 0
        if limited {
            let times = Dictionary(proxies.map { ($0, 1) }, uniquingKeysWith: +)
            // Сколько профилей примет прокси, у которого уже `u` профилей вне раздачи, — как в `plan(profiles:)`.
            func seats(_ u: Int) -> Int {
                if rule.freeOnly, u > 0 { return 0 }
                return rule.mode == .several ? max(0, max(1, rule.perProxy) - u) : 1
            }
            var room = times.reduce(0) { $0 + seats(outside[$1.key, default: 0]) * $1.value }
            while n - min(n, room) > kept {
                let short = n - min(n, room)
                for t in targets[(n - short)..<(n - kept)] {
                    guard let p = t.proxy else { continue }
                    let u = used[p, default: 0]
                    used[p] = u + 1
                    if let k = times[p] { room += (seats(u + 1) - seats(u)) * k }
                }
                kept = short
            }
        }
        fullPlans &+= 1
        return plan(profiles: targets.map(\.profile), proxies: proxies, rule: rule, used: used)
    }

    /// «Оставить страну профиля»: каждой стране — своя раздача своими прокси; профили без страны (прокси нет или его
    /// страна неизвестна) получают из того, что осталось. `country` — страны прокси по их номерам.
    static func plan(targets: [(profile: UUID, proxy: UUID?)], proxies: [UUID], rule: Rule, used outside: [UUID: Int],
                     country: [UUID: String]) -> [ProxyAssignSheet.Pair] {
        guard rule.keepCountry else { return plan(targets: targets, proxies: proxies, rule: rule, used: outside) }
        let groups = Dictionary(grouping: targets) { t in t.proxy.flatMap { country[$0] } ?? "" }
        var used = outside, given: [UUID: UUID] = [:]
        for code in groups.keys.sorted(by: >) {   // пустая страна — последней
            let pool = code.isEmpty ? proxies : proxies.filter { country[$0] == code }
            let list = groups[code] ?? []
            let pairs = plan(targets: list, proxies: pool, rule: rule, used: used)
            pairs.forEach { given[$0.profile] = $0.proxy; used[$0.proxy, default: 0] += 1 }
            // Кому не досталось, остаётся при своём прокси — он тоже занят.
            for t in list where given[t.profile] == nil { if let p = t.proxy { used[p, default: 0] += 1 } }
        }
        return targets.compactMap { t in given[t.profile].map { .init(profile: t.profile, proxy: $0) } }
    }

    /// Профиль сейчас в сети: открыто окно, работает мессенджер или идёт прогрев. Сменить ему прокси — перезапустить всё это
    /// на ходу, и сайт увидит смену адреса посреди сеанса.
    @MainActor
    static func openNow() -> Set<UUID> {
        let app = BrowserApp.shared
        var out = Set(app.windows.controllers.compactMap(\.ref.profileID))
        for p in app.profiles.active where MessengersWindow.isOpen(profileID: p.id) || RobotQueue.shared.isBusy(p.id) { out.insert(p.id) }
        return out
    }

    /// Повторяемое перемешивание (SplitMix64).
    private struct Mixer: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
