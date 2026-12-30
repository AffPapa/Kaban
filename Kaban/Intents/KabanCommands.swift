import AppKit

/// Что делают команды «Команд», Spotlight и Siri. Своих путей у них нет: окна открывает `WindowManager`/`WorkSet`
/// (ворота прокси и замок — их), профили создаёт `ProfileBatchCreator`, прогрев идёт через `RobotQueue`, прокси проверяет
/// раздел «Прокси». Команда строже щелчка там, где её могут повторить в цикле: за предел хранилищ она не выходит.
/// Удаляющих команд нет.
@MainActor
enum KabanCommands {
    /// Ответ команды: число для следующего шага и слова для человека.
    struct Answer: Equatable {
        var count = 0
        var text: String
    }

    // MARK: Открыть профиль

    /// Адрес из команды: только сайты. «example.com» без начала считается https.
    static func webAddress(_ url: URL) throws -> URL {
        var u = url
        if u.scheme == nil, let full = URL(string: "https://" + u.absoluteString) { u = full }
        guard ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host()?.isEmpty == false else { throw KabanIntentError.badAddress }
        return u
    }

    static func openProfile(_ id: UUID, url: URL?) throws -> Answer {
        try IntentGate.check(showsWindows: true)
        let app = BrowserApp.shared
        let address = try url.map(webAddress)
        guard let p = app.usableProfile(id) else { throw KabanIntentError.noProfile }
        guard p.state == .active else { throw KabanIntentError.archived }
        guard app.windows.topWindow(of: id) != nil || app.registry.canOpen(p.storeUUID) else { throw KabanIntentError.budget }
        app.windows.open(urls: address.map { [$0] } ?? [], in: .persistent(id))
        // Окно открыто, но за воротами страниц не будет — сказать об этом, а не «готово».
        switch ProxyGate.shared.windowBlock(id) {
        case .down: return Answer(count: 1, text: String(localized: "Окно открыто, но прокси не отвечает: страницы не загрузятся."))
        case .noProxy: return Answer(count: 1, text: String(localized: "Окно открыто, но у профиля нет прокси: страницы не загрузятся."))
        case .offline: return Answer(count: 1, text: String(localized: "Окно открыто, но нет интернета: прокси не проверен."))
        case .checking, .slow: return Answer(count: 1, text: String(localized: "Окно открыто, прокси проверяется."))
        case nil: return Answer(count: 1, text: String(localized: "Профиль открыт."))
        }
    }

    // MARK: Открыть группу

    /// Сколько новых окон откроет группа — если столько, что надо спросить; иначе nil.
    static func groupQuestion(_ id: UUID) throws -> Int? {
        try IntentGate.check(showsWindows: true)
        let n = try groupPlan(id).open.count
        return n > WorkSet.askAbove ? n : nil
    }

    private static func groupPlan(_ id: UUID) throws -> WorkSet.Plan {
        guard ProfileListCache.shared.groups.contains(where: { $0.id == id }) else { throw KabanIntentError.noGroup }
        let plan = WorkSet.plan(WorkSet.profiles(inGroup: id))
        if plan.isEmpty { throw plan.overBudget.isEmpty ? KabanIntentError.emptyGroup : .budget }
        return plan
    }

    /// `confirmed` — человек ответил «да» на `groupQuestion`; `upTo` — на сколько новых окон он согласился. Пока вопрос
    /// ждал ответа, группа могла вырасти: сверх названного числа окна не открываются (лишние профили — в конце группы).
    static func openGroup(_ id: UUID, confirmed: Bool, upTo: Int? = nil) throws -> Answer {
        try IntentGate.check(showsWindows: true)
        let asked = try groupPlan(id)
        var ids = WorkSet.profiles(inGroup: id)
        if confirmed, let upTo, asked.open.count > upTo {
            let extra = Set(asked.open.dropFirst(max(upTo, 0)))
            ids.removeAll(where: extra.contains)
        }
        guard let plan = WorkSet.openAndTile(ids, confirmed: confirmed) else { throw KabanIntentError.emptyGroup }
        var text = String(localized: "Окон группы: \(plan.arranged.count).")
        if !plan.overBudget.isEmpty { text += " " + WorkSet.skippedText(plan.overBudget.count) }
        return Answer(count: plan.arranged.count, text: text)
    }

    // MARK: Создать профили

    /// Больше одной командой не создаётся: пачки крупнее — в пульте, где виден ход.
    nonisolated static let createLimit = 500

    /// Шаблон не выбран — шаблон по умолчанию, как в листе «Создать несколько»; группа не выбрана — группа шаблона.
    /// Шаблону нужен прокси, а свободных не хватает — не создаётся ничего: профиль без прокси вышел бы с адреса Mac.
    static func createProfiles(count: Int, prefix: String?, templateID: UUID?, groupID: UUID?) async throws -> [UUID] {
        try IntentGate.check()
        guard (1...createLimit).contains(count) else { throw KabanIntentError.badCount(createLimit) }
        let app = BrowserApp.shared
        let template = app.templates.template(templateID)
        if templateID != nil, template == nil { throw KabanIntentError.noTemplate }
        if let groupID, !ProfileListCache.shared.groups.contains(where: { $0.id == groupID }) { throw KabanIntentError.noGroup }
        let used = template ?? app.templates.defaultTemplate
        var items = ProfileBatchCreator.plan(count: count, prefix: prefix ?? "", taken: Set(app.profiles.profiles.map(\.name)),
                                             proxies: [], usage: [:], freeFirst: false)
        if let policy = used?.settings.proxy, policy != .none {
            let picked = ProfileTemplateCreator.proxies(for: policy, count: count).compactMap { $0 }
            guard picked.count == count else { throw KabanIntentError.notEnoughProxies(have: picked.count, need: count) }
            for i in items.indices { items[i].proxyID = picked[i] }
        }
        let s = used?.settings
        let ids = await ProfileBatchCreator.createInPortions(items, groupID: groupID ?? s?.groupID, tags: s?.tags ?? [],
                                                             status: s?.status ?? "", template: used)
        let made = ids.filter { app.profiles.profile($0) != nil }
        guard made.count == count else { throw KabanIntentError.notCreated(done: made.count, need: count) }
        return made
    }

    static func createdText(_ n: Int) -> String { String(localized: "Создано профилей: \(n).") }

    // MARK: Прогрев

    /// Поставить профили на прогрев. Подменяется в тестах.
    static var warmer: @MainActor (UUID, RobotPreset) -> Void = { id, preset in
        RobotQueue.shared.enqueue(profiles: [id], preset: preset)
    }

    /// Прогрев только через прокси: профиль без прокси команда пропускает (с адреса Mac его греют лишь после вопроса в
    /// пульте). Отвечает ли прокси, проверяет сам прогрев перед первым сайтом и без ответа никуда не идёт.
    static func startWarmUp(profiles: [UUID], groupID: UUID?) throws -> Answer {
        try IntentGate.check()
        let app = BrowserApp.shared
        var ids = profiles
        if let groupID {
            guard ProfileListCache.shared.groups.contains(where: { $0.id == groupID }) else { throw KabanIntentError.noGroup }
            ids += WorkSet.profiles(inGroup: groupID)
        } else if profiles.isEmpty {
            throw KabanIntentError.chooseProfiles
        }
        var seen = Set<UUID>()
        ids = ids.filter { seen.insert($0).inserted }
        let fit = ids.filter { id in
            guard let p = app.profiles.profile(id), p.state == .active, app.proxies.proxy(p.proxyID) != nil else { return false }
            return !RobotQueue.shared.isBusy(id)
        }
        let plan = WorkSet.plan(fit)
        guard !plan.isEmpty else { throw plan.overBudget.isEmpty ? KabanIntentError.nothingToWarm : .budget }
        for id in plan.arranged {
            guard let px = app.proxies.proxy(app.profiles.profile(id)?.proxyID) else { continue }
            warmer(id, AutoWarm.route(country: px.lastCountryCode))
        }
        var text = String(localized: "Прогрев запущен, профилей: \(plan.arranged.count).")
        let skipped = ids.count - plan.arranged.count
        if skipped > 0 { text += " " + String(localized: "Пропущено: \(skipped).") }
        return Answer(count: plan.arranged.count, text: text)
    }

    // MARK: Прокси

    /// Сколько команда ждёт конца проверки. Система обрывает команду, которая молчит около полуминуты.
    static var checkWait: TimeInterval = 20

    /// Проверить все прокси. В ответе — только числа. Не успели — проверка продолжается в Kaban, и это сказано словами.
    static func checkProxies() async throws -> Answer {
        try IntentGate.check()
        let store = BrowserApp.shared.proxies, model = ProxiesWindow.model
        let ids = store.proxies.map(\.id)
        guard !ids.isEmpty else { throw KabanIntentError.noProxies }
        let before = Dictionary(store.proxies.map { ($0.id, $0.lastCheckedAt) }, uniquingKeysWith: { a, _ in a })
        model.check(ids)
        let deadline = Date().addingTimeInterval(checkWait)
        func busy() -> Bool { ids.contains { model.checking.contains($0) || model.queued.contains($0) } }
        // Команду отменили — ждать нечего: сон бросает ошибку отмены, и ответа не будет (проверка в Kaban идёт дальше).
        while busy(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        // Считаются только итоги этой проверки: без интернета прежнее «работает» остаётся в записи, но ничего не значит.
        let done = ids.compactMap { store.proxy($0) }.filter { $0.lastCheckedAt != before[$0.id] ?? nil }
        let alive = done.filter { $0.lastStatus == "ok" }.count
        if busy() {
            return Answer(count: alive, text: String(localized: "Проверка ещё идёт: проверено \(done.count) из \(ids.count), работают: \(alive). Итог будет в Kaban, в разделе прокси."))
        }
        guard !done.isEmpty else { throw KabanIntentError.offline }
        var text = String(localized: "Работают прокси: \(alive) из \(done.count).")
        if done.count < ids.count { text += " " + String(localized: "Не проверены: \(ids.count - done.count).") }
        return Answer(count: alive, text: text)
    }

    // MARK: Сценарии

    /// Запустить сценарий в профилях и (или) во всей группе. Отвечает сразу после старта: долгую команду система
    /// обрывает, итог отдаёт `scenarioResult`. Профиль без прокси команда не запускает (с адреса Mac сценарий идёт
    /// только после вопроса в пульте) — он остаётся в итогах строкой «не запущен».
    static func runScenario(_ id: UUID, profiles: [UUID], groupID: UUID?) throws -> Answer {
        try IntentGate.check(showsWindows: true)
        let app = BrowserApp.shared, runner = ScenarioRunner.shared
        guard let s = ScenarioStore.shared.scenario(id) else { throw KabanIntentError.noScenario }
        var ids = profiles
        if let groupID {
            guard ProfileListCache.shared.groups.contains(where: { $0.id == groupID }) else { throw KabanIntentError.noGroup }
            ids += WorkSet.profiles(inGroup: groupID)
        } else if profiles.isEmpty {
            throw KabanIntentError.chooseScenarioProfiles
        }
        let direct = Set(ids.filter { id in app.profiles.profile(id).map { $0.state == .active && $0.proxyID == nil } ?? false })
        let why = String(localized: "без прокси — команда так не запускает")
        // `needsProxy` — обещание команды держится до конца прохода: профиль, который перевели на «без прокси», пока шли
        // предыдущие, не запустится.
        if let refusal = runner.start(s, profiles: ids.filter { !direct.contains($0) }, left: ids.filter(direct.contains).map { ($0, why) }, needsProxy: true) {
            throw KabanIntentError.scenarioRefused(refusal)
        }
        var text = String(localized: "Сценарий запущен, профилей: \(runner.total).")
        let left = runner.runs.count - runner.total
        if left > 0 { text += " " + String(localized: "Не запущены: \(left).") }
        return Answer(count: runner.total, text: text + " " + String(localized: "Итог — в разделе «Сценарии» и в команде «Итог сценария»."))
    }

    /// Итог последнего прохода сценария (без сценария — последнего из всех): слова без имён профилей и те, у кого
    /// не вышло, — для следующей команды. Читает сохранённое, поэтому работает и после перезапуска Kaban.
    static func scenarioResult(_ id: UUID?) throws -> (answer: Answer, unfinished: [UUID]) {
        try IntentGate.check()
        let runner = ScenarioRunner.shared
        if runner.isRunning, let s = runner.scenario, id == nil || id == s.id {
            return (Answer(text: String(localized: "Сценарий «\(s.name)» ещё идёт: профиль \(runner.position) из \(runner.total).")), [])
        }
        guard let p = ScenarioHistory.shared.last(id) else { throw KabanIntentError.noPass }
        return (Answer(count: p.count(.done), text: String(localized: "Сценарий «\(p.scenarioName)», \(p.when): \(p.summary).")), p.unfinished)
    }

    // MARK: Найти профили

    /// Обычные профили по группе, тегу и этапу (все указанные условия разом) — в порядке списка.
    static func findProfiles(groupID: UUID?, tag: String?, stage: String?) throws -> [UUID] {
        try IntentGate.check()
        func clean(_ s: String?) -> String? { s.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 } }
        let tag = clean(tag), stage = clean(stage)
        guard groupID != nil || tag != nil || stage != nil else { throw KabanIntentError.chooseFilter }
        if let groupID, !ProfileListCache.shared.groups.contains(where: { $0.id == groupID }) { throw KabanIntentError.noGroup }
        let tags = ProfileListCache.shared.tagMap
        return BrowserApp.shared.profiles.profiles.filter { p in
            guard p.state == .active, groupID == nil || p.groupID == groupID else { return false }
            if let tag, tags[p.id]?.contains(where: { $0.compare(tag, options: .caseInsensitive) == .orderedSame }) != true { return false }
            if let stage, p.status.isEmpty || !ProfileStages.same(p.status, stage) { return false }
            return true
        }.map(\.id)
    }

    static func foundText(_ n: Int) -> String { String(localized: "Найдено профилей: \(n).") }

    // MARK: Автоматика

    /// Остановить сценарии, прогрев и синхронизатор. В ответе — что остановлено, без имён профилей; число — сколько
    /// автоматов работало.
    static func stopAutomation() throws -> Answer {
        try IntentGate.check()
        let r = AutomationStop.all()
        return Answer(count: (r.scenario ? 1 : 0) + r.warmRuns + (r.sync ? 1 : 0) + (r.autoWarmPaused ? 1 : 0) + r.reloads, text: r.text)
    }

    // MARK: Окна

    static func closeAllWindows() async throws -> Answer {
        try IntentGate.check()
        let found = await ProfileCloseGuard.openWithTextOrSilent()
        try Task.checkCancellation()   // команду отменили, пока страницы отвечали: окна остаются
        try IntentGate.check()   // пока спрашивали страницы, Kaban могли запереть
        // Страница не ответила в срок — набрано ли в ней что-то, неизвестно: команда спросить не может и такое окно не закрывает.
        let n = WorkSet.closeAllProfileWindows(except: found.typed.union(found.silent))
        var text = n == 0 && found.silent.isEmpty ? String(localized: "Открытых окон профилей нет.") : String(localized: "Закрыто окон: \(n)")
        if !found.typed.isEmpty {
            text = String(localized: "Закрыто окон: \(n). Остались профили с набранным и не отправленным текстом: \(found.typed.count).")
        }
        if !found.silent.isEmpty {
            text += (text.hasSuffix(".") ? " " : ". ") + String(localized: "Не закрыты профили, страницы которых не успели ответить: \(found.silent.count).")
        }
        return Answer(count: n, text: text)
    }

    /// Единственная команда, которая работает и у запертого Kaban: она только прячет.
    static func hide() { KabanLock.shared.hideAll() }
}
