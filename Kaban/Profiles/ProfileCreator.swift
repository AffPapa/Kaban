import AppKit
import SwiftUI

/// Создание профиля: «+» и ⌘N — сразу, без окна (`quick`); лист «Новый профиль с прокси…» — для тех,
/// кто хочет всё задать заранее; пустое состояние раздела «Профили» на первом запуске — поле прокси и одна кнопка.
@MainActor
enum ProfileCreator {
    /// Открыть пульт на профилях и показать лист «Новый профиль с прокси…».
    static func show() {
        ProfilesWindow.show()
        ProfilesWindow.model.creating = true
    }

    /// «+» и ⌘N: сразу создать профиль в пульте, строка выделена, название сразу правится на месте.
    @discardableResult
    static func quick() -> Profile? {
        if !ControlCenter.model.showsProfilesTable { ControlCenter.show(.profiles()) }
        return ProfilesWindow.model.quickCreate()
    }

    /// Свободное имя «Приставка N» (N — первое незанятое, начиная с `start`).
    static func freeName(prefix: String, taken: Set<String>, start: Int = 1) -> String {
        var n = max(1, start)
        while taken.contains("\(prefix) \(n)") { n += 1 }
        return "\(prefix) \(n)"
    }

    /// Что создание профиля узнаёт об имеющихся: занятые имена, цвета, порядок и последний созданный — одним
    /// проходом по списку, без сортировки и временных списков (на тысячах профилей «+» делал шесть проходов и сортировку).
    struct Census {
        private(set) var names = Set<String>()
        /// Обычные профили, кроме «Личного».
        private(set) var mine = 0
        /// Сколько профилей в группе, для которой считали.
        private(set) var members = 0
        private(set) var maxOrder: Int?
        /// Последний созданный обычный профиль: «+» делает новый «как он».
        private(set) var lastActive: Profile?
        /// Цвета имеющихся профилей и цвет последнего созданного.
        private(set) var colors = Set<ProfileColor>()
        private(set) var lastColor: ProfileColor?

        /// `names: false` — имя уже задано, занятые имена не собираем.
        @MainActor init(group: UUID? = nil, names wanted: Bool = true) {
            let app = BrowserApp.shared
            let personal = app.database.personalProfileID
            var newest: (Date, Int)?
            for p in app.profiles.profiles {
                if wanted { names.insert(p.name) }
                maxOrder = max(maxOrder ?? p.sortOrder, p.sortOrder)
                let made = (p.createdAt, p.sortOrder)
                if p.state == .active {
                    if p.id != personal { mine += 1 }
                    if lastActive.map({ ($0.createdAt, $0.sortOrder) < made }) ?? true { lastActive = p }
                }
                guard p.state != .pendingDeletion else { continue }
                if group != nil, p.groupID == group { members += 1 }
                colors.insert(p.color)
                if newest.map({ $0 <= made }) ?? true { newest = made; lastColor = p.color }
            }
        }
    }

    /// Имя по умолчанию для нового профиля. «Личный» в счёт не идёт: первый свой профиль — «Профиль 1», а не «Профиль 2».
    static func defaultName(_ census: Census = Census()) -> String {
        freeName(prefix: String(localized: "Профиль"), taken: census.names, start: census.mine + 1)
    }

    /// Порядок цветов для новых профилей. Серого нет: серый значит «без цвета» (так выглядит «Личный» в окне).
    nonisolated static let colorCycle: [ProfileColor] = [.blue, .green, .orange, .purple, .pink, .teal, .red, .yellow, .brown]

    /// Цвет нового профиля: первый по кругу, которого ещё нет ни у одного профиля; все заняты — следующий после цвета
    /// последнего созданного. `used` — цвета имеющихся профилей в порядке создания.
    nonisolated static func nextColor(used: [ProfileColor]) -> ProfileColor { nextColor(taken: Set(used), last: used.last) }

    /// То же по готовому: какие цвета заняты и какой у последнего созданного.
    nonisolated static func nextColor(taken: Set<ProfileColor>, last: ProfileColor?) -> ProfileColor {
        if let free = colorCycle.first(where: { !taken.contains($0) }) { return free }
        guard let last, let i = colorCycle.firstIndex(of: last) else { return colorCycle[0] }
        return colorCycle[(i + 1) % colorCycle.count]
    }

    /// Цвет для профиля, который создают по одному (лист, первый экран, «+»): окна и строки разных профилей
    /// отличаются с первого взгляда. Пачка и шаблоны цвет не меняют — там он задан заранее.
    static func nextColor(_ census: Census = Census(names: false)) -> ProfileColor {
        nextColor(taken: census.colors, last: census.lastColor)
    }

    /// Имя, когда поле названия оставили пустым: в группе — по группе («Клиент 3»: следующий свободный номер после
    /// числа профилей в ней), без группы — «Профиль N».
    /// `census` — готовый проход по профилям, посчитанный для этой же группы.
    static func autoName(groupID: UUID?, _ census: Census? = nil) -> String {
        let census = census ?? Census(group: groupID)
        guard let g = groupID, let group = ProfileListCache.shared.groupsByID[g] else { return defaultName(census) }
        let prefix = group.name.trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty else { return defaultName(census) }
        return freeName(prefix: prefix, taken: census.names, start: census.members + 1)
    }

    /// Название из поля: набранное остаётся как есть, пустое — имя само (`autoName`).
    static func resolvedName(_ typed: String, groupID: UUID?) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? autoName(groupID: groupID) : t
    }

    /// Создать профиль: название, прокси (сохранённый или строка, которую разберём и сохраним), группа, теги, статус.
    /// Отпечаток сразу подстраивается под уже проверенный прокси; непроверенный — см. `ProfileProxyFit.checkThenFit`.
    /// `ownColor` — дать профилю свой цвет по кругу (`nextColor`); так создают по одному, пачка остаётся синей.
    /// `closed` — прокси профилю нужен: если его нет, напрямую профиль не ходит.
    @discardableResult
    static func create(name: String, proxyID: UUID?, groupID: UUID?, tags: [String] = [], status: String = "", closed: Bool = false, ownColor: Bool = false,
                       census: Census? = nil) -> Profile {
        attempt(name: name, proxyID: proxyID, groupID: groupID, tags: tags, status: status, closed: closed, ownColor: ownColor, census: census).profile
    }

    /// То же, но nil, если база не приняла запись: профиля нет, и говорить «создан», открывать окно и считать его нельзя.
    static func createSaved(name: String, proxyID: UUID?, groupID: UUID?, tags: [String] = [], status: String = "", closed: Bool = false, ownColor: Bool = false,
                            census: Census? = nil) -> Profile? {
        let r = attempt(name: name, proxyID: proxyID, groupID: groupID, tags: tags, status: status, closed: closed, ownColor: ownColor, census: census)
        return r.saved ? r.profile : nil
    }

    private static func attempt(name: String, proxyID: UUID?, groupID: UUID?, tags: [String], status: String, closed: Bool, ownColor: Bool,
                                census: Census?) -> (profile: Profile, saved: Bool) {
        let app = BrowserApp.shared
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let census = census ?? Census(names: trimmed.isEmpty)
        var p = Profile(name: trimmed.isEmpty ? defaultName(census) : trimmed)
        if ownColor { p.color = nextColor(census) }
        p.groupID = groupID
        p.proxyID = proxyID
        if closed { p.netMode = .proxy }
        p.status = status
        p.sortOrder = (census.maxOrder ?? 0) + 1
        let px = app.proxies.proxy(proxyID)
        p.giveDevice(proxy: px)
        // База не приняла — профиля нет: теги и прогрев несуществующему профилю не назначаются.
        guard app.profiles.save(p) else { return (p, false) }
        let cleanTags = tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !cleanTags.isEmpty { app.profiles.setTags(p.id, cleanTags) }
        AutoWarm.shared.profilesCreated([p.id])
        return (app.profiles.profile(p.id) ?? p, true)
    }

    /// Профиль «как обычно», без вопросов: по шаблону по умолчанию, а без шаблона — как последний созданный
    /// (свободный рабочий прокси той же страны, если у того прокси был; не нашлось — профиль ждёт прокси и напрямую не ходит).
    /// Отпечаток — всегда защитный: «Настоящий» с «Личного» не переносится.
    /// nil — база не приняла запись: профиля нет. Шаблон по умолчанию не записался — другим путём («как последний»)
    /// профиль не создаётся: он вышел бы без настроек шаблона, в том числе без обязательного прокси.
    static func quickProfileSaved(groupID: UUID?, sectionTags: [String]) -> Profile? {
        let app = BrowserApp.shared
        // В группе — имя по группе («Клиент 3»), иначе «Профиль N». Группа раздела важнее группы шаблона.
        let group = groupID ?? app.templates.defaultTemplate?.settings.groupID
        let census = Census(group: group)
        let name = autoName(groupID: group, census)
        if let t = app.templates.defaultTemplate {
            return ProfileTemplateCreator.create(name: name, template: t, overrides: .init(groupID: groupID.map { .some($0) }, extraTags: sectionTags))
        }
        let last = census.lastActive
        let lastProxy = last.flatMap { app.proxies.proxy($0.proxyID) }
        let policy = last?.proxyOnly == true && lastProxy == nil ? .freeWorking : TemplateProxyPolicy.like(lastProxy)
        let pick = policy == .none ? nil : (ProfileTemplateCreator.proxies(for: policy, count: 1).first ?? nil)
        guard let p = createSaved(name: name, proxyID: pick, groupID: groupID, tags: sectionTags, closed: policy != .none, ownColor: true, census: census) else {
            app.profiles.massWriteFailed(1)
            return nil
        }
        // Прокси взят без вопроса — запись в журнал «сделано само»: в карточке строка «Прокси подобран сам: … · Вернуть».
        if let pick, p.proxyID == pick { ProxyGate.shared.notePicked(profileID: p.id, proxyID: pick) }
        return p
    }

    /// То же для проверок и замеров, где база заведомо пишет (иначе вернётся профиль, которого в базе нет).
    /// Пульт зовёт `quickProfileSaved`.
    static func quickProfile(groupID: UUID?, sectionTags: [String]) -> Profile {
        quickProfileSaved(groupID: groupID, sectionTags: sectionTags) ?? Profile(name: "")
    }

    /// Строка прокси из поля «вставьте строку прокси»: точно такой же (с тем же паролем) уже есть — берём его, иначе сохраняем новый.
    static func proxy(fromLine line: String) -> ProxyRecord? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let parsed = ProxyParser.parse(t) else { return nil }
        let app = BrowserApp.shared
        if let same = app.proxies.existing(parsed) { return same }   // пароль другой — это другой прокси, не переписываем чужой
        return ProxyQuickAdd.add(line: t)
    }

    /// Сколько строк текста похожи на прокси (вставили список — предложим пачку).
    static func proxyLineCount(_ text: String) -> Int {
        ProfileBatchCreator.pastedLines(text).filter { ProxyParser.parse($0) != nil }.count
    }

    /// Текст из буфера обмена — только по нажатию «Вставить»: macOS 26 спрашивает разрешение на чтение без нажатия.
    /// Подменяется в тестах.
    static var readClipboard: @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) }

    /// Итог создания с проверкой прокси.
    enum Outcome: Equatable {
        case created(UUID)
        /// Прокси не ответил — профиль не создан; повторный вызов с `force` создаст всё равно.
        case proxyFailed(String)
        /// Пока проверяли прокси, создание отменили.
        case cancelled
        /// База не приняла запись — профиля нет.
        case notSaved
    }

    /// Создать профиль из листа или пустого состояния: строка прокси (или сохранённый), непроверенный прокси сначала
    /// проверяется — тогда отпечаток сразу совпадёт с его поясом и местом. `stillWanted` — не отменили ли за время проверки.
    static func createChecked(name: String, line: String, savedProxyID: UUID?, groupID: UUID?, template: ProfileTemplate?,
                              sectionTags: [String], force: Bool, open: Bool,
                              stillWanted: @MainActor () -> Bool = { true }) async -> Outcome {
        let app = BrowserApp.shared
        let name = resolvedName(name, groupID: groupID)   // поле пустое — имя само
        let pid = proxy(fromLine: line)?.id ?? savedProxyID
        // Строку прокси вставили, а прокси из неё не вышло: молча создать профиль «напрямую» нельзя.
        let lost = pid == nil && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if lost, !force { return .proxyFailed(String(localized: "прокси не распознан")) }
        // Проверяем всегда, если свежей успешной проверки нет: «рабочий» по проверке недельной давности не годится.
        if let pid, let px = app.proxies.proxy(pid), !ProxyGate.shared.isFresh(px), !force {
            let r = await app.proxies.check(pid)
            guard stillWanted() else { return .cancelled }
            if r?.lastStatus == "fail" { return .proxyFailed(r?.lastError ?? "") }
        }
        // Шаблон выбран, а профиль по нему не записался — на этом всё: обычный профиль взамен вышел бы без настроек
        // шаблона (в том числе без обязательного прокси, то есть с прямым выходом в сеть).
        let made: Profile?
        if !lost, let t = template {
            made = ProfileTemplateCreator.create(name: name, template: t, overrides: .init(proxyID: pid, groupID: .some(groupID), extraTags: sectionTags))
        } else {
            made = createSaved(name: name, proxyID: pid, groupID: groupID, tags: sectionTags, closed: lost, ownColor: true)
        }
        guard let p = made else { return .notSaved }
        // Профиль с неответившим прокси создаётся, но окно не открывается: страницы всё равно не загрузятся,
        // а напрямую профиль не ходит. Откроется, когда прокси ответит или его заменят.
        let dead = pid.flatMap { app.proxies.proxy($0)?.lastStatus } == "fail"
        if open, !dead { app.windows.openWindow(profile: .persistent(p.id), urls: []) }
        return .created(p.id)
    }

    /// Что сказать, когда база не приняла новый профиль.
    static var notSavedProblem: String { String(localized: "Профиль не создан: база не приняла запись. Попробуйте ещё раз.") }

    /// Текст ошибки прокси с подсказкой, что проверить.
    static func proxyProblem(_ error: String) -> String {
        let e = error.trimmingCharacters(in: .whitespaces)
        return e.isEmpty
            ? String(localized: "Прокси не отвечает. Проверьте логин, пароль и тип (HTTP или SOCKS5).")
            : String(localized: "Прокси не отвечает: \(e). Проверьте логин, пароль и тип (HTTP или SOCKS5).")
    }

    /// Для «Добавить из файла…» (`ProfileImportChooser`): каждая непустая строка — прокси (а не таблица с заголовком).
    static func isProxyList(_ text: String) -> Bool {
        let lines = ProfileBatchCreator.pastedLines(text)
        return !lines.isEmpty && lines.allSatisfy { ProxyParser.parse($0) != nil }
    }
}

/// Клавиши создания профиля.
enum ProfileCreateKeys {
    /// ⌘↩ — «создать и открыть» из любого поля: лист «Новый профиль», полная форма и название в строке после «+».
    static let createAndOpen = KeyboardShortcut(.return, modifiers: .command)
}

/// Отпечаток подстраивается под прокси (пояс, место) только после успешной проверки прокси.
@MainActor
enum ProfileProxyFit {
    /// Проверить прокси, если он ещё не проверен, и подстроить отпечаток профилей, у которых он стоит.
    static func checkThenFit(_ profileIDs: [UUID], proxyID: UUID?) async {
        let app = BrowserApp.shared
        guard let pid = proxyID, let px = app.proxies.proxy(pid) else { return }
        if px.lastStatus != "ok" { _ = await app.proxies.check(pid) }
        for id in profileIDs { fit(id, proxyID: pid) }
    }

    /// Подстроить один профиль под уже проверенный прокси; открытый профиль перезагрузить, только если отпечаток поменялся.
    static func fit(_ id: UUID, proxyID: UUID) {
        let app = BrowserApp.shared
        guard var p = app.profiles.profile(id), p.proxyID == proxyID, let px = app.proxies.proxy(proxyID), px.lastStatus == "ok" else { return }
        let before = p.fingerprintJSON
        FingerprintGenerator.autoFit(&p, proxy: px)
        guard p.fingerprintJSON != before else { return }
        let fp = p.fingerprintJSON
        app.profiles.update(id) { $0.fingerprintJSON = fp }
        if app.windows.controllers.contains(where: { $0.ref.profileID == id }) { app.reapplyProfile(id) }
    }
}

extension Profile {
    /// Своё защитное устройство нового профиля; пояс и место — под прокси, если он уже проверен.
    @MainActor mutating func giveDevice(proxy: ProxyRecord?) {
        fingerprintJSON = FingerprintGenerator.newDefaultJSON(proxy: proxy)
        FingerprintGenerator.autoFit(&self, proxy: proxy)
    }
}
