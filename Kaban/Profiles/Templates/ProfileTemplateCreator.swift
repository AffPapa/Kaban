import AppKit

/// Создание профилей по шаблону: один профиль, пачка, «Дублировать».
@MainActor
enum ProfileTemplateCreator {
    /// Что поменять поверх шаблона (то, что человек выбрал в листе создания).
    struct Overrides {
        /// Прокси выбран вручную — правило шаблона не применяется.
        var proxyID: UUID?
        /// `.some(nil)` — «Без группы», nil — как в шаблоне.
        var groupID: UUID??
        /// Теги поверх тегов шаблона (добавляются).
        var extraTags: [String] = []
        /// Не пусто — вместо статуса шаблона.
        var status: String?
        /// Разрешения автоматических действий (копия профиля берёт их у оригинала); nil — всё разрешено.
        var automation: ProfileAutomation?
        /// Не nil — вместо тегов шаблона.
        var tags: [String]?
    }

    /// Свободные рабочие прокси по правилу для `count` профилей (каждому свой; не хватило — nil, и такой профиль создаётся закрытым для сети).
    static func proxies(for policy: TemplateProxyPolicy, count: Int) -> [UUID?] {
        TemplateProxyPolicy.pick(policy, count: count, proxies: BrowserApp.shared.proxies.proxies,
                                 usage: ProxyUsage.counts())
    }

    /// Сколько прокси сейчас подходит под правило (для подсказки в листах).
    static func available(_ policy: TemplateProxyPolicy) -> Int {
        guard policy != .none else { return 0 }
        let usage = ProxyUsage.counts()
        return BrowserApp.shared.proxies.proxies.filter { policy.accepts($0, usage: usage[$0.id] ?? 0) }.count
    }

    /// Создать профили по шаблону пачкой: одна транзакция, одно уведомление. `proxyIDs[i]` — прокси i-го профиля
    /// (nil — «Без прокси» выбрал человек; если прокси нужен, но не нашёлся, в `closed[i]` стоит true); если `proxyIDs` пуст, прокси подбираются по правилу шаблона.
    /// `fit: false` — непроверенные прокси здесь не проверять: большая пачка проверяет их порциями (`ProfileBulkCreate.fitProxies`).
    @discardableResult
    static func create(names: [String], settings: TemplateSettings, proxyIDs: [UUID?] = [], closed: [Bool] = [],
                       overrides: Overrides = Overrides(), fit: Bool = true) -> [UUID] {
        guard !names.isEmpty else { return [] }
        let app = BrowserApp.shared
        var s = settings
        if let g = overrides.groupID { s.groupID = g }
        if let st = overrides.status { s.status = st }
        // Группу шаблона могли удалить — профиль без группы, а не ошибка записи.
        if let g = s.groupID, !app.profiles.groups().contains(where: { $0.id == g }) { s.groupID = nil }
        let pids: [UUID?], picksItself = overrides.proxyID == nil && proxyIDs.count != names.count
        if let one = overrides.proxyID {
            pids = Array(repeating: one, count: names.count)
        } else if proxyIDs.count == names.count {
            pids = proxyIDs
        } else {
            pids = proxies(for: s.proxy, count: names.count)
        }
        var order = (app.profiles.profiles.map(\.sortOrder).max() ?? 0)
        let list: [Profile] = zip(names, pids).enumerated().map { i, item in
            order += 1
            let (name, pid) = item, px = app.proxies.proxy(pid)
            let needsProxy = pid != nil || (picksItself && s.proxy != .none) || (closed.indices.contains(i) && closed[i])
            var p = ProfileTemplateLogic.makeProfile(name: name, settings: s, proxy: px, closed: px == nil && needsProxy, sortOrder: order)
            // Запрет прогрева из оригинала — до первой записи: иначе копия успевала встать в очередь прогрева.
            if let a = overrides.automation { p.automation = a }
            return p
        }
        guard app.profiles.saveMany(list) else { return [] }   // база не приняла — профилей нет, и дополнять нечего
        if s.saveTraffic { TrafficSaver.shared.enableForNew(list.map(\.id)) }   // до прогрева: он смотрит на этот выключатель
        ProfileSites.shared.setForNew(list.map(\.id), s.sites)
        AutoWarm.shared.profilesCreated(list.map(\.id))
        let tags = ProfileBulkCreate.clean((overrides.tags ?? s.tags) + overrides.extraTags)
        if !tags.isEmpty { app.profiles.addTagsMany(list.map(\.id), tags) }
        guard fit else { return list.map(\.id) }
        // Непроверенные прокси проверяем и подстраиваем отпечатки — в фоне, по одному разу на прокси.
        let byProxy = Dictionary(grouping: list.compactMap { p in p.proxyID.map { ($0, p.id) } }, by: \.0)
        for (pid, pairs) in byProxy where app.proxies.proxy(pid)?.lastStatus != "ok" {
            let ids = pairs.map(\.1)
            Task { await ProfileProxyFit.checkThenFit(ids, proxyID: pid) }
        }
        return list.map(\.id)
    }

    /// Один профиль по шаблону.
    @discardableResult
    static func create(name: String, template: ProfileTemplate, overrides: Overrides = Overrides()) -> Profile? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let ids = create(names: [trimmed.isEmpty ? ProfileCreator.defaultName() : trimmed], settings: template.settings, overrides: overrides)
        return ids.first.flatMap { BrowserApp.shared.profiles.profile($0) }
    }

    /// «Дублировать»: те же настройки (как шаблон), своё хранилище; без куки, входов и паролей.
    /// Прокси — не тот же самый (общий адрес связал бы профили), а свободный рабочий по правилу «как у этого профиля»
    /// (та же страна). Свободного нет — копия закрыта для сети, пока ей не дадут прокси.
    @discardableResult
    static func duplicate(_ id: UUID) -> Profile? {
        let app = BrowserApp.shared
        guard let src = app.profiles.profile(id) else { return nil }
        var s = ProfileTemplateLogic.capture(src, tags: app.profiles.tags(of: id).map(\.name), proxy: app.proxies.proxy(src.proxyID))
        s.saveTraffic = TrafficSaver.shared.isOn(id)
        s.sites = ProfileSites.shared.urls(id)
        let base = src.name + String(localized: " (копия)")
        let taken = Set(app.profiles.profiles.map(\.name))
        let name = taken.contains(base) ? ProfileCreator.freeName(prefix: base, taken: taken, start: 2) : base
        guard let made = create(names: [name], settings: s, overrides: Overrides(automation: src.automation)).first else { return nil }
        return app.profiles.profile(made)
    }

    /// Шаблон с профиля (ещё не сохранён): имя — «Шаблон: <профиль>».
    static func draftTemplate(from id: UUID) -> ProfileTemplate? {
        let app = BrowserApp.shared
        guard let p = app.profiles.profile(id) else { return nil }
        var s = ProfileTemplateLogic.capture(p, tags: app.profiles.tags(of: id).map(\.name), proxy: app.proxies.proxy(p.proxyID))
        s.saveTraffic = TrafficSaver.shared.isOn(id)
        s.sites = ProfileSites.shared.urls(id)
        return ProfileTemplate(name: app.templates.freeName(String(localized: "Шаблон: \(p.name)")), settings: s)
    }
}

@MainActor
extension ProfileStore {
    /// Добавить теги многим профилям: одна транзакция, одно уведомление (пачка по шаблону).
    func addTagsMany(_ ids: [UUID], _ names: [String]) {
        guard !ids.isEmpty, !names.isEmpty else { return }
        let tagIDs = names.map { tag(named: $0).id }
        _ = try? dbHandle.transaction {
            for pid in ids {
                for t in tagIDs { try dbHandle.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) VALUES(?,?)", [pid, t]) }
            }
        }
        notifyChange()
    }
}

/// Действия пульта с шаблонами (карточка профиля и меню строки таблицы).
@MainActor
extension ProfilesModel {
    /// Заметка и теги из карточки пишутся с задержкой: копия и шаблон, снятые раньше, взяли бы прежний текст.
    /// Перед снимком записываем набранное в карточке этого профиля (то, что не требует перезапуска вкладок).
    func saveTypedCard(_ id: UUID) {
        if let d = draft, d.id == id, d.isDirty { d.autosave() }
    }

    /// «Дублировать» (⌘D, меню строки и карточки, «Команды»). Копия без прокси напрямую не пойдёт — об этом сразу сказано.
    func duplicate(_ id: UUID) {
        saveTypedCard(id)
        guard let p = ProfileTemplateCreator.duplicate(id) else { return }
        if BrowserApp.shared.profiles.profile(id)?.state == .archived { reveal([p.id]) }   // копия — обычный профиль, в архиве её не видно
        selection = [p.id]
        if p.proxyOnly, p.proxyID == nil {
            Toast.show("Свободного прокси нет: копия не откроет сайты, пока вы не дадите ей прокси", in: ControlCenter.window)
        }
    }

    /// «Сохранить как шаблон»: сразу, без листа — имя «Шаблон: <профиль>»; в карточке «Сохранено · Переименовать».
    @discardableResult
    func saveAsTemplate(_ id: UUID) -> ProfileTemplate? {
        saveTypedCard(id)
        guard let t = ProfileTemplateCreator.draftTemplate(from: id) else { return nil }
        let saved = BrowserApp.shared.templates.save(t)
        templateNotice = TemplateNotice(templateID: saved.id, name: saved.name)
        // Карточки не видно (правый щелчок по строке при скрытой карточке) — короткое уведомление поверх пульта.
        if !inspectorShown || inspected?.id != id { Toast.show("«\(saved.name)» сохранён", in: ControlCenter.window) }
        return saved
    }
}
