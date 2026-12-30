import AppKit

/// Строки прокси, вставленные на профили: ⌘V в таблице профилей и строка прокси в ⌘K.
/// До ответа «Назначить» ничего не меняется: ни прокси в списке, ни у профилей.
@MainActor
enum ProxyPasteAssign {
    struct Plan: Equatable {
        /// Кому какая из строк достанется (номер в `proxies`).
        var pairs: [(profile: UUID, line: Int)] = []
        var proxies: [ProxyParser.Parsed] = []
        /// Имена других профилей и чатов, у которых эти прокси уже стоят.
        var others: [String] = []

        static func == (a: Self, b: Self) -> Bool {
            a.proxies == b.proxies && a.others == b.others && a.pairs.map(\.profile) == b.pairs.map(\.profile) && a.pairs.map(\.line) == b.pairs.map(\.line)
        }
        /// Один прокси достанется сразу нескольким профилям.
        var shared: Bool { Set(pairs.map(\.line)).count < pairs.count }
    }

    /// Тип прокси для строк, где он не указан, — тот же, что в листе «Добавить прокси».
    /// nil — «Определить сам» (так по умолчанию): тип найдёт проверка.
    static var defaultProtocol: ProxyProtocol? { ProxyAutoType.choice }

    /// Один прокси — всем выделенным (с предупреждением). Несколько — каждому свой по порядку: кому не хватило, остаётся
    /// как был, по кругу чужие прокси не раздаём.
    static func plan(_ text: String, profiles: [UUID]) -> Plan? {
        let app = BrowserApp.shared
        let targets = profiles.filter { app.profiles.profile($0)?.state == .active }
        let lines = ProxyMatcher().fresh(ProxyParser.parseList(text, defaultProtocol: defaultProtocol).ok)
        guard !targets.isEmpty, !lines.isEmpty else { return nil }
        var plan = Plan()
        plan.pairs = lines.count == 1 ? targets.map { ($0, 0) } : zip(targets, lines.indices).map { ($0, $1) }
        plan.proxies = Array(lines.prefix(lines.count == 1 ? 1 : plan.pairs.count))
        let saved = ProxyMatcher(app.proxies)
        // «Свои» — только те, кому строка досталась: выделенный профиль, которому строки не хватило, остаётся при
        // своём прокси, и если это один из вставленных — о нём надо предупредить, как о любом чужом.
        let mine = Set(plan.pairs.map(\.profile))
        let users = ProxyUsage.profilesByProxy()
        for i in plan.proxies.indices {
            guard let id = saved.find(plan.proxies[i])?.id else { continue }
            plan.others += (users[id] ?? []).filter { !mine.contains($0.id) }.map(\.name)
            plan.others += WorkChatStore.shared.chats.filter { $0.path == .proxy(id) }.map(\.title)
        }
        return plan
    }

    static func title(_ plan: Plan) -> String {
        if plan.pairs.count == 1, let name = BrowserApp.shared.profiles.profile(plan.pairs[0].profile)?.name {
            return String(localized: "Назначить прокси профилю «\(name)»?")
        }
        return String(localized: "Назначить прокси (\(plan.proxies.count)) на \(CountWords.profiles(plan.pairs.count))?")
    }

    /// Кому что достанется. Логинов и паролей в вопросе нет — только адреса.
    static func details(_ plan: Plan, selected: Int) -> String {
        let app = BrowserApp.shared
        var out = plan.pairs.prefix(8).map { pair in
            let p = plan.proxies[pair.line]
            return "\(app.profiles.profile(pair.profile)?.name ?? "") → \(p.host):\(String(p.port))"
        }
        if plan.pairs.count > 8 { out.append(String(localized: "и ещё \(plan.pairs.count - 8)")) }
        out.append("")
        if plan.shared { out.append(String(localized: "Один прокси достанется нескольким профилям — общий адрес может связать аккаунты.")) }
        if !plan.others.isEmpty {
            out.append(String(localized: "Прокси уже стоит в профилях: \(ProxyUsage.summary(plan.others)) — общий адрес может связать аккаунты"))
        }
        if selected > plan.pairs.count { out.append(String(localized: "Прокси не хватит, останутся как были: \(selected - plan.pairs.count).")) }
        if !ProxyDeal.openNow().isDisjoint(with: plan.pairs.map(\.profile)) { out.append(String(localized: "Открытые профили перезагрузятся.")) }
        out.append(String(localized: "Новые прокси появятся в списке и проверятся сами."))
        return out.joined(separator: "\n")
    }

    /// Вопрос перед назначением. Подменяется в тестах.
    static var ask: @MainActor (_ title: String, _ details: String) -> Bool = { title, details in
        let a = NSAlert()
        a.messageText = title
        a.informativeText = details
        a.addButton(withTitle: String(localized: "Назначить"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Спросить и назначить. true — назначено.
    @discardableResult
    static func run(_ text: String, profiles: [UUID], planned: Plan? = nil) -> Bool {
        guard let plan = planned ?? plan(text, profiles: profiles) else { return false }
        guard ask(title(plan), details(plan, selected: profiles.count)) else { return false }
        BrowserApp.shared.proxies.addBatch(plan.proxies)   // повторы сохранённых не добавляются
        let saved = ProxyMatcher(BrowserApp.shared.proxies)
        let ids = plan.proxies.map { saved.find($0)?.id }
        let pairs = plan.pairs.compactMap { pair in ids[pair.line].map { (profile: pair.profile, proxy: Optional($0)) } }
        guard !pairs.isEmpty else {
            Toast.show("Прокси не сохранились — у профилей ничего не изменилось", in: Toast.controlCenterWindow, isError: true)
            return false
        }
        if plan.proxies.count == 1, let proxy = pairs.first?.proxy {
            ProfilesWindow.model.setProxy(pairs.map(\.profile), proxy)   // здесь же — «общий адрес… · Взять свободный»
        } else {
            ProfilesWindow.model.setProxies(pairs)
        }
        // Часть прокси не сохранилась: их профили остались как были — молчать об этом нельзя.
        let missed = plan.pairs.count - pairs.count
        if missed > 0 {
            Toast.show(verbatim: String(localized: "Не сохранились прокси для профилей: \(missed) — они остались как были. Вставьте эти строки ещё раз"),
                       in: Toast.controlCenterWindow, isError: true)
        }
        return true
    }

    // MARK: ⌘V

    /// Откуда берётся вставка. Тесты подменяют — общий буфер обмена они не трогают.
    static var clipboard: @MainActor () -> String = { NSPasteboard.general.string(forType: .string) ?? "" }

    /// ⌘V в таблице профилей. В буфере не прокси — говорим, что сюда вставляется.
    static func paste(on profiles: [UUID]) {
        let text = clipboard()
        guard let ready = plan(text, profiles: profiles) else {
            Toast.show("Сюда вставляются прокси: скопируйте строки вида 1.2.3.4:8000:логин:пароль", in: ControlCenter.window, isError: true)
            return
        }
        run(text, profiles: profiles, planned: ready)   // план уже посчитан — второй раз список не разбирается
    }

    // MARK: ⌘K

    static func recognize(_ query: String) -> (proxy: ProxyParser.Parsed, sure: Bool)? {
        ProxyParser.recognize(query, defaultProtocol: defaultProtocol)
    }

    static func add(_ query: String) {
        guard let p = recognize(query)?.proxy else { return }
        let store = BrowserApp.shared.proxies
        let known = store.existing(p)
        guard let id = known?.id ?? store.added(p)?.id else {
            Toast.show("Прокси не сохранился — проверьте свободное место на диске и повторите", in: ControlCenter.window, isError: true)
            return
        }
        ProxiesWindow.reveal(id, action: "show")
        Toast.show(verbatim: known == nil ? String(localized: "Прокси добавлен") : String(localized: "Такой прокси уже есть"), in: ControlCenter.window)
    }
}
