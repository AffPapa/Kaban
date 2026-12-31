import AppKit
import Foundation

/// Профили, оставшиеся без прокси после его удаления: вопрос перед удалением («Раздать свободные прокси»,
/// «Выбрать позже», «Отмена»), раздача свободных рабочих по одному на профиль, слова строки-напоминания в пульте
/// и её кнопки «Раздать свободные» и «Показать».
///
/// Правило безопасности здесь не меняется: профиль, у которого прокси удалили, остаётся «только через прокси»
/// (`Profile.netMode == .proxy` без `proxyID`) и напрямую в сеть не идёт (`ProxyStore.delete`, `ProxyGate`).
/// Этот же признак отличает «прокси удалён» от «без прокси по выбору» (`netMode == .direct`) — схема базы та же.
@MainActor
enum ProxyOrphans {
    enum Choice: Equatable { case deal, later, cancel }

    /// Что сказать человеку до удаления.
    struct Question: Equatable {
        /// Сколько прокси удаляется.
        var proxies: Int
        /// Сколько рабочих (не архивных) профилей останется без прокси.
        var profiles: Int
        /// Сколько из них получат свободный рабочий прокси, если выбрать раздачу.
        var free: Int
        /// Открытые сейчас профили и рабочие чаты на этих прокси: их страницы перестанут открываться сразу.
        var openNames: [String] = []

        var title: String {
            proxies == 1 ? String(localized: "Удалить прокси? Без прокси останутся профили: \(profiles)")
                         : String(localized: "Удалить прокси: \(proxies)? Без прокси останутся профили: \(profiles)")
        }

        var details: String {
            var lines = [String(localized: "Напрямую эти профили не пойдут: их страницы не откроются, пока у профиля нет прокси.")]
            if !openNames.isEmpty { lines.append(String(localized: "Сейчас открыты: \(openNames.joined(separator: ", ")). Их работа прервётся сразу.")) }
            if free == 0 {
                lines.append(String(localized: "Свободных рабочих прокси сейчас нет — раздать нечего. Прокси профилям можно выбрать позже: пульт напомнит."))
            } else if free < profiles {
                lines.append(String(localized: "Свободных рабочих прокси хватит не всем: получат \(free) из \(profiles). Остальным прокси можно выбрать позже: пульт напомнит."))
            } else {
                lines.append(String(localized: "Свободных рабочих прокси хватит всем: каждому профилю — свой."))
            }
            return lines.joined(separator: "\n\n")
        }
    }

    /// Вопрос перед удалением; подменяется в тестах. В тестах окно не показывается: ответ «Выбрать позже», а если
    /// среди профилей есть открытые — отвечает прежний вопрос `ProxiesModel.confirmOpenProfilesLoseProxy`.
    static var ask: @MainActor (Question) -> Choice = { q in
        guard NSClassFromString("XCTestCase") == nil else {
            if q.openNames.isEmpty { return .later }
            return ProxiesModel.confirmOpenProfilesLoseProxy(q.proxies, q.openNames) ? .later : .cancel
        }
        let a = NSAlert()
        a.alertStyle = q.openNames.isEmpty ? .warning : .critical
        a.messageText = q.title
        a.informativeText = q.details
        // Порядок кнопок — как в `choice(_:canDeal:)`.
        if q.free > 0 { a.addButton(withTitle: String(localized: "Раздать свободные прокси")) }
        a.addButton(withTitle: String(localized: "Выбрать позже"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return choice(a.runModal(), canDeal: q.free > 0)
    }

    /// Какая кнопка нажата: без свободных прокси кнопки «Раздать» нет, и первая кнопка — «Выбрать позже».
    static func choice(_ response: NSApplication.ModalResponse, canDeal: Bool) -> Choice {
        let order: [Choice] = canDeal ? [.deal, .later, .cancel] : [.later, .cancel]
        let i = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return order.indices.contains(i) ? order[i] : .cancel
    }

    /// Кому что достанется, если прокси `gone` удалить: считается ДО удаления, пока известна страна прежнего прокси
    /// (сначала раздаются прокси той же страны и того же проекта — `ProxyReplacement.plan`). Удаляемые прокси в раздачу
    /// не попадают; один прокси — одному профилю; не хватило — профиль в `short`.
    static func plan(for profiles: [UUID], losing gone: Set<UUID>) -> ProxyReplacement.Plan {
        let app = BrowserApp.shared
        let proxies = app.proxies.proxies.map { r -> ProxyRecord in
            guard gone.contains(r.id) else { return r }
            var dead = r
            dead.lastStatus = "fail"   // только для расчёта: «этот прокси профилю больше не служит», запись не меняется
            return dead
        }
        return ProxyReplacement.plan(profiles: profiles.compactMap { app.profiles.profile($0) }, proxies: proxies,
                                     usage: ProxyUsage.counts(), onlyDead: true)
    }

    /// Раздать по плану после удаления. Прокси, который за время вопроса пропал или стал занят, пропускается.
    /// Возвращает, сколько профилей получили прокси. Отмена — ⌘Z («Прокси изменён у профилей: N · Вернуть»).
    @discardableResult
    static func deal(_ plan: ProxyReplacement.Plan) -> Int {
        let app = BrowserApp.shared
        let usage = ProxyUsage.counts()
        var taken = Set<UUID>()
        let pairs = plan.pairs.filter { pair in
            guard let p = app.profiles.profile(pair.profile), p.state == .active, p.proxyID == nil, p.proxyOnly,
                  app.proxies.proxy(pair.proxy) != nil, usage[pair.proxy, default: 0] == 0 else { return false }
            return taken.insert(pair.proxy).inserted
        }
        guard !pairs.isEmpty else { return 0 }
        return ProfilesWindow.model.setProxies(pairs.map { ($0.profile, Optional($0.proxy)) }).count
    }

    /// Итог раздачи одной строкой.
    static func dealtText(given: Int, left: Int) -> String {
        left > 0 ? String(localized: "Роздано свободных прокси: \(given). Без прокси осталось профилей: \(left) — пульт напомнит.")
                 : String(localized: "Роздано свободных прокси: \(given). Профилей без прокси не осталось.")
    }

    // MARK: Строка-напоминание в пульте

    /// Рабочие профили, которым нельзя напрямую, а прокси у них нет (удалён или не назначен).
    static var waiting: [UUID] {
        let app = BrowserApp.shared
        return app.profiles.profiles.filter { $0.state == .active && $0.proxyOnly && app.proxies.proxy($0.proxyID) == nil }.map(\.id)
    }

    static func reminder(_ count: Int) -> String {
        String(localized: "Профили без прокси: \(count) — напрямую не ходят")
    }

    /// Вопрос «хватило не всем»; подменяется в тестах. Показывает, кому что достанется и скольким не хватило.
    static var confirmPartial: @MainActor ([UUID]) -> Void = { ProfilesWindow.model.assignFreeWorking($0) }

    /// «Раздать свободные»: каждому профилю без прокси — свой свободный рабочий. Хватает всем и прокси без чужой
    /// пометки «Проект» — сразу, без вопроса (⌘Z вернёт). Иначе — вопрос с числами: сколько получат и скольким не хватило.
    static func dealFree(_ ids: [UUID]) {
        let model = ProfilesWindow.model
        let plan = model.proxyReplacementPlan(ids, onlyDead: false)
        guard !plan.pairs.isEmpty, plan.short.isEmpty, plan.otherProject.isEmpty, plan.otherCountry.isEmpty else { return confirmPartial(ids) }
        model.applyProxyPlan(plan)
    }

    /// «Показать»: в таблице «Все профили» остаются только профили без прокси (фильтр «Нет прокси — ждут назначения»).
    /// Есть ещё и окна, не открытые при запуске, — они под этот фильтр не подходят: тогда таблица показывается без
    /// поиска и фильтра, эти профили выделены, и таблица прокручена к первому из них.
    static func show(noProxy: [UUID], held: [UUID]) {
        let model = ProfilesWindow.model
        let onlyLost = !noProxy.isEmpty && held.isEmpty
        HomeTable.giveWay()
        model.leaveList()
        model.section = .all
        model.query = ""
        model.quickFilter = onlyLost ? ProfileQuickFilter(proxy: .lost) : ProfileQuickFilter()
        ControlCenter.model.pane = .profiles
        guard !onlyLost else { return }
        let wanted = Set(held + noProxy)
        model.selection = wanted
        if let first = model.rows.first(where: { wanted.contains($0.id) }) { model.scrollTo = PultPlace.Scroll(row: first.id) }
    }
}
