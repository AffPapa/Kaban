import AppKit
import Foundation

/// Замена нерабочих прокси у профилей и «свободный рабочий прокси»: каждому профилю — свой свободный рабочий прокси.
/// Свободный — ни у одного профиля не стоит; рабочий — последняя проверка прошла. Сначала прокси той же страны.
enum ProxyReplacement {
    struct Pair: Equatable { let profile: UUID; let proxy: UUID }

    struct Plan: Equatable {
        var pairs: [Pair] = []
        /// Профили, которым свободного рабочего прокси не хватило.
        var short: [UUID] = []
        /// Профили, которым достался прокси другой страны: страна прежнего прокси известна, свободного той же страны
        /// не нашлось. Сайт увидит смену страны — человеку об этом говорят до замены.
        var otherCountry: [UUID] = []
        /// Профили, которым достался прокси с другой пометкой «Проект» (отложенный под другое дело или клиента).
        var otherProject: [UUID] = []
        /// Сколько из выбранных профилей вообще нуждались в замене.
        var needed: Int { pairs.count + short.count }
    }

    /// Какой свободный прокси взять взамен `current` и чем он отличается.
    struct Pick: Equatable {
        let index: Int
        /// Страна другая (страна прежнего прокси известна и не совпала).
        let otherCountry: Bool
        /// Пометка «Проект» другая.
        let otherProject: Bool
    }

    /// Выбор из свободных рабочих (`pool` — уже по порядку: быстрые раньше). Сначала та же страна и тот же проект,
    /// потом та же страна, потом тот же проект, и только потом любой. Прежнего прокси нет или его страна неизвестна —
    /// страну сравнивать не с чем; «тот же проект» у профиля без прокси — прокси без пометки «Проект».
    static func pick(from pool: [ProxyRecord], insteadOf current: ProxyRecord?) -> Pick? {
        guard !pool.isEmpty else { return nil }
        let country = current?.lastCountryCode ?? "", project = current?.project ?? ""
        let sameCountry = { (r: ProxyRecord) in !country.isEmpty && r.lastCountryCode == country }
        let sameProject = { (r: ProxyRecord) in r.project == project }
        let i = pool.firstIndex { sameCountry($0) && sameProject($0) }
            ?? pool.firstIndex(where: sameCountry)
            ?? pool.firstIndex(where: sameProject)
            ?? pool.startIndex
        return Pick(index: i, otherCountry: !country.isEmpty && !sameCountry(pool[i]), otherProject: !sameProject(pool[i]))
    }

    /// `onlyDead` — менять только у профилей с нерабочим прокси; иначе дать свободный рабочий каждому выбранному.
    static func plan(profiles: [Profile], proxies: [ProxyRecord], usage: [UUID: Int], onlyDead: Bool) -> Plan {
        let byID = Dictionary(proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Свободные рабочие, быстрые раньше медленных; порядок списка — при равенстве.
        var pool = proxies.enumerated()
            .filter { $0.element.lastStatus == "ok" && (usage[$0.element.id] ?? 0) == 0 }
            .sorted { ($0.element.lastLatencyMs ?? Int.max, $0.offset) < ($1.element.lastLatencyMs ?? Int.max, $1.offset) }
            .map(\.element)
        var plan = Plan()
        var need: [(profile: Profile, current: ProxyRecord?)] = []
        for p in profiles {
            let current = p.proxyID.flatMap { byID[$0] }
            if onlyDead {
                guard current?.lastStatus == "fail" else { continue }
            } else if let current, current.lastStatus != "fail", (usage[current.id] ?? 0) <= 1 {
                continue   // уже свой прокси: рабочий или ещё не проверенный (свежее назначение не отбираем)
            }
            need.append((p, current))
        }
        // Сначала прокси своей страны получают те, кому они есть (свой «Проект» — раньше), и только потом остальные
        // берут что осталось: иначе первый по списку забрал бы прокси чужой страны у того, кому он родной, —
        // и страна сменилась бы у обоих.
        var chosen: [Int: (proxy: ProxyRecord, pick: Pick)] = [:]
        for exact in [true, false] {
            for (i, n) in need.enumerated() where chosen[i] == nil && !(n.current?.lastCountryCode ?? "").isEmpty {
                guard let pick = pick(from: pool, insteadOf: n.current), !pick.otherCountry, !(exact && pick.otherProject) else { continue }
                chosen[i] = (pool.remove(at: pick.index), pick)
            }
        }
        for (i, n) in need.enumerated() {
            guard let got = chosen[i] ?? pick(from: pool, insteadOf: n.current).map({ (pool.remove(at: $0.index), $0) }) else {
                plan.short.append(n.profile.id)
                continue
            }
            plan.pairs.append(Pair(profile: n.profile.id, proxy: got.proxy.id))
            if got.pick.otherCountry { plan.otherCountry.append(n.profile.id) }
            if got.pick.otherProject { plan.otherProject.append(n.profile.id) }
        }
        return plan
    }
}

@MainActor
extension ProfilesModel {
    /// Есть ли среди профилей такие, у которых прокси не отвечает.
    func hasDeadProxy(_ ids: [UUID]) -> Bool {
        let app = BrowserApp.shared
        return ids.contains { id in app.proxies.proxy(app.profiles.profile(id)?.proxyID)?.lastStatus == "fail" }
    }

    func proxyReplacementPlan(_ ids: [UUID], onlyDead: Bool) -> ProxyReplacement.Plan {
        let app = BrowserApp.shared
        let usage = ProxyUsage.counts()
        return ProxyReplacement.plan(profiles: ids.compactMap { app.profiles.profile($0) }, proxies: app.proxies.proxies,
                                     usage: usage, onlyDead: onlyDead)
    }

    /// Применить план одной пачкой (`setProxies`): одна запись в базу, отпечатки подстраиваются,
    /// открытые профили перезапускаются по одному разу.
    @discardableResult
    func applyProxyPlan(_ plan: ProxyReplacement.Plan) -> Int {
        setProxies(plan.pairs.map { ($0.profile, $0.proxy) }).count
    }

    /// «Заменить нерабочие прокси…»: показать, что поменяется, и заменить.
    func replaceDeadProxies(_ ids: [UUID]) {
        confirmProxyPlan(proxyReplacementPlan(ids, onlyDead: true), selected: ids.count, onlyDead: true)
    }

    /// Рабочие профили, у которых прокси не отвечает.
    static var withDeadProxy: [UUID] {
        let app = BrowserApp.shared
        return app.profiles.active.filter { app.proxies.proxy($0.proxyID)?.lastStatus == "fail" }.map(\.id)
    }

    /// Команда ⌘K: те же профили и тот же вопрос, что у «Заменить прокси, которые не отвечают…» в «Требует внимания».
    static func replaceAllDead() {
        let ids = withDeadProxy
        guard !ids.isEmpty else { return Toast.show("Прокси всех профилей отвечают или ещё не проверены", in: ControlCenter.window) }
        confirmDead(ids)
    }

    /// Вопрос о замене у списка; подменяется в тестах.
    static var confirmDead: @MainActor ([UUID]) -> Void = { ProfilesWindow.model.replaceDeadProxies($0) }

    /// «Заменить на свободный» у одного профиля: выбор прокси тот же, что у пачки. Без вопроса — только закрытому профилю и
    /// только той же страны и того же проекта; открытый перезагрузится, поэтому сначала вопрос.
    func replaceDeadProxy(_ id: UUID) {
        let plan = proxyReplacementPlan([id], onlyDead: true)
        if !plan.pairs.isEmpty, plan.otherCountry.isEmpty, plan.otherProject.isEmpty, !ProxyDeal.openNow().contains(id) {
            applyProxyPlan(plan)
        } else {
            Self.confirmReplace(self, plan)
        }
    }

    /// Вопрос о замене; подменяется в тестах.
    static var confirmReplace: @MainActor (ProfilesModel, ProxyReplacement.Plan) -> Void = { $0.confirmProxyPlan($1, selected: 1, onlyDead: true) }

    /// «Свободный рабочий»: каждому выбранному профилю без своего рабочего прокси — свободный рабочий.
    func assignFreeWorking(_ ids: [UUID]) {
        let plan = proxyReplacementPlan(ids, onlyDead: false)
        // Один профиль — без вопроса, но только если прокси той же страны и того же проекта: смену страны показываем заранее.
        if ids.count == 1, plan.short.isEmpty, !plan.pairs.isEmpty, plan.otherCountry.isEmpty, plan.otherProject.isEmpty {
            applyProxyPlan(plan)
            return
        }
        confirmProxyPlan(plan, selected: ids.count, onlyDead: false)
    }

    private func confirmProxyPlan(_ plan: ProxyReplacement.Plan, selected: Int, onlyDead: Bool) {
        let app = BrowserApp.shared
        let a = NSAlert()
        guard plan.needed > 0 else {
            a.messageText = ProxyReplacement.emptyMessage(selected: selected, onlyDead: onlyDead)
            a.runModal()
            return
        }
        guard !plan.pairs.isEmpty else {
            a.messageText = String(localized: "Нет свободных рабочих прокси")
            a.informativeText = String(localized: "Добавьте прокси в разделе «Прокси» или проверьте их — подходят только те, что отвечают и не стоят у других профилей.")
            a.addButton(withTitle: String(localized: "Открыть «Прокси»"))
            a.addButton(withTitle: String(localized: "Отмена"))
            if a.runModal() == .alertFirstButtonReturn { ProxiesWindow.show() }
            return
        }
        a.messageText = ProxyReplacement.title(plan: plan, onlyDead: onlyDead)
        var lines = plan.pairs.prefix(8).map { pair in
            let name = app.profiles.profile(pair.profile)?.name ?? ""
            let px = app.proxies.proxy(pair.proxy).map { "\($0.flag) \($0.display)" } ?? ""
            return "\(name) → \(px)"
        }
        if plan.pairs.count > 8 { lines.append(String(localized: "и ещё \(plan.pairs.count - 8)")) }
        let notes = ProxyReplacement.notes(plan: plan, selected: selected, onlyDead: onlyDead)
        if !notes.isEmpty { lines.append(""); lines += notes }
        lines.append("")
        lines.append(String(localized: "Открытые профили перезагрузятся."))
        a.informativeText = lines.joined(separator: "\n")
        a.addButton(withTitle: String(localized: "Заменить"))
        a.addButton(withTitle: String(localized: "Отмена"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        applyProxyPlan(plan)
    }
}

/// Тексты вопроса о замене: числа — ровно то, что поменяется (проверяется тестами).
extension ProxyReplacement {
    /// Менять нечего: у одного профиля — понятный ответ про него, у нескольких — про всех.
    static func emptyMessage(selected: Int, onlyDead: Bool) -> String {
        if onlyDead {
            // «Отвечает» сказать нельзя: прокси мог быть ещё не проверен или не назначен.
            return selected == 1 ? String(localized: "У профиля нет прокси, который не отвечает, — заменять нечего")
                                 : String(localized: "У выбранных профилей нет прокси, которые не отвечают")
        }
        return selected == 1 ? String(localized: "У профиля уже свой рабочий прокси — он остаётся")
                             : String(localized: "У выбранных профилей уже есть свои рабочие прокси")
    }

    /// Заголовок: сколько профилей реально получат прокси; если хватило не всем — «N из M».
    static func title(plan: Plan, onlyDead: Bool) -> String {
        let n = plan.pairs.count, m = plan.needed
        if onlyDead {
            return n < m ? String(localized: "Заменить прокси, которые не отвечают: \(n) из \(m)?") : String(localized: "Заменить прокси, которые не отвечают: \(n)?")
        }
        return n < m ? String(localized: "Дать свободные рабочие прокси: \(n) из \(m)?") : String(localized: "Дать свободные рабочие прокси: \(n)?")
    }

    /// Пояснения под списком: кому прокси не хватило и кого не трогаем.
    static func notes(plan: Plan, selected: Int, onlyDead: Bool) -> [String] {
        var out: [String] = []
        if !plan.short.isEmpty {
            out.append(String(localized: "Не хватило свободных рабочих прокси: \(plan.short.count). Им прокси не поменяем."))
        }
        if !plan.otherCountry.isEmpty {
            out.append(String(localized: "Свободных рабочих прокси той же страны не хватило: прокси другой страны получат профили: \(plan.otherCountry.count). Сайт увидит смену страны."))
        }
        if !plan.otherProject.isEmpty {
            out.append(String(localized: "Прокси с другой пометкой «Проект» получат профили: \(plan.otherProject.count)."))
        }
        let untouched = selected - plan.needed
        if untouched > 0 {
            out.append(onlyDead ? String(localized: "У остальных выбранных прокси не числится неответившим — их не трогаем: \(untouched).")
                                : String(localized: "У профилей со своим рабочим прокси ничего не меняем: \(untouched)."))
        }
        return out
    }
}
