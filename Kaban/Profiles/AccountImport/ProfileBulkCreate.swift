import Foundation

/// Создание сотен и тысяч профилей так, чтобы программа не замирала: порциями по `portion` профилей (одна запись
/// в базу и одно обновление таблицы на порцию) с короткой передышкой между ними. Тем же способом, что список прокси
/// (`ProxyBulkAdd`). Этим пользуются «Создать несколько» (потолка «не больше 100» больше нет) и список аккаунтов.
///
/// Создать — не значит открыть: хранилище WebKit у профиля заводится при первом открытии, поэтому предел
/// «150 открытых за запуск» (`StoreBudget`) создания не касается.
@MainActor
enum ProfileBulkCreate {
    /// Сколько профилей создаётся за один шаг.
    static let portion = 50
    /// Больше за один раз не создаём: дальше — следующей пачкой.
    static let limit = 5000
    /// Сколько прокси отдаётся на проверку одной порцией (внутри — не больше 5 проверок сразу).
    static var checkPortion: Int { ProxyBulkAdd.checkPortion }
    /// Передышка между порциями: окно успевает принять нажатия и перерисоваться.
    static let pause: UInt64 = 5_000_000

    /// Что известно о профиле до создания.
    struct Seed: Equatable {
        var name: String
        var proxyID: UUID?
        /// Прокси у профиля должен был быть, но не сохранился: профиль создаётся «только через прокси» без прокси —
        /// в сеть он не выйдет, пока человек не назначит прокси или сам не выберет «Без прокси».
        var proxyOnly = false
        var note = ""
    }

    /// Создать профили порциями. `progress(создано, всего)` — после каждой порции. Устройство каждого профиля сразу
    /// подстраивается под уже проверенный прокси; непроверенные проверяет `fitProxies`.
    /// Ответ — номера созданных профилей по порядку `seeds`; короче списка — значит, база не приняла порцию.
    @discardableResult
    static func create(_ seeds: [Seed], groupID: UUID?, tags: [String], status: String,
                       pause: UInt64 = ProfileBulkCreate.pause,
                       progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> [UUID] {
        guard !seeds.isEmpty else { return [] }
        let app = BrowserApp.shared
        // Пока идёт пачка, таблица профилей перерисовывается с передышкой, а не на каждую порцию (`BulkRefresh`).
        ProfilesWindow.model.beginBulk()
        defer { ProfilesWindow.model.endBulk() }
        let cleanTags = clean(tags)
        var ids: [UUID] = []
        ids.reserveCapacity(seeds.count)
        var order = (app.profiles.profiles.map(\.sortOrder).max() ?? 0)
        let started = Date()
        let steps = ProxyBulkAdd.portions(seeds, by: portion)
        for (k, step) in steps.enumerated() {
            if Task.isCancelled { break }   // «Остановить» во время передышки: следующая порция не пишется
            let list: [Profile] = step.enumerated().map { i, seed in
                var p = Profile(name: seed.name)
                order += 1
                p.sortOrder = order
                p.createdAt = started.addingTimeInterval(Double(ids.count + i) / 1000)   // порядок как в списке
                p.groupID = groupID
                p.proxyID = seed.proxyID
                if seed.proxyOnly { p.netMode = .proxy }
                p.status = status
                p.note = seed.note
                let px = app.proxies.proxy(seed.proxyID)
                p.giveDevice(proxy: px)
                return p
            }
            app.profiles.saveMany(list)
            // Порция пишется одной транзакцией: не записалась — дальше не идём, созданное до неё остаётся
            // (номера в ответе идут по порядку `seeds`, без пропусков).
            let saved = list.map(\.id)
            guard saved.allSatisfy({ app.profiles.profile($0) != nil }) else { break }
            if !cleanTags.isEmpty { app.profiles.addTagsMany(saved, cleanTags) }
            ids += saved
            progress(ids.count, seeds.count)
            if Task.isCancelled { break }   // «Остановить»: созданное остаётся
            if k + 1 < steps.count { try? await Task.sleep(nanoseconds: pause) }
        }
        return ids
    }

    /// Проверить ещё не проверенные прокси новых профилей и подстроить под них устройство. Прокси проверяются порциями:
    /// тысяча профилей не запускает тысячу проверок разом.
    static func fitProxies(_ profileIDs: [UUID]) async {
        let app = BrowserApp.shared
        var byProxy: [UUID: [UUID]] = [:]
        var orderOfProxies: [UUID] = []
        for id in profileIDs {
            guard let pid = app.profiles.profile(id)?.proxyID, app.proxies.proxy(pid)?.lastStatus != "ok" else { continue }
            if byProxy[pid] == nil { orderOfProxies.append(pid) }
            byProxy[pid, default: []].append(id)
        }
        for step in ProxyBulkAdd.portions(orderOfProxies, by: checkPortion) where !step.isEmpty {
            await app.proxies.checkAll(step)
            for pid in step { for id in byProxy[pid] ?? [] { ProfileProxyFit.fit(id, proxyID: pid) } }
        }
    }

    static func clean(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
