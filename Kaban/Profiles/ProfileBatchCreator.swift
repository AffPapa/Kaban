import AppKit
import SwiftUI

/// «Создать несколько…»: пачка профилей с приставкой имени, группой, тегами, статусом и прокси по кругу.
@MainActor
enum ProfileBatchCreator {
    struct Item: Equatable {
        var name: String
        var proxyID: UUID?
        /// Прокси нужен, но не нашёлся (шаблон просит свободный, а их не хватило): профиль создаётся закрытым для сети.
        var closed = false
    }

    /// Имена и прокси для пачки. `freeFirst` — каждый следующий профиль берёт наименее занятый прокси
    /// (сначала свободные, потом по кругу поровну); иначе — просто по кругу в порядке списка.
    static func plan(count: Int, prefix: String, taken: Set<String>, proxies: [UUID] = [], usage: [UUID: Int] = [:], freeFirst: Bool = false) -> [Item] {
        let base = prefix.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Профиль") : prefix.trimmingCharacters(in: .whitespaces)
        var names = taken
        var even = EvenPicker(proxies.map { usage[$0] ?? 0 })
        var out: [Item] = []
        out.reserveCapacity(max(0, count))
        // Номер продолжается с последнего занятого, а не ищется каждый раз с единицы: на тысячах профилей это секунды.
        var n = 1
        for i in 0..<max(0, count) {
            while names.contains("\(base) \(n)") { n += 1 }
            let name = "\(base) \(n)"
            names.insert(name)
            n += 1
            var px: UUID?
            if !proxies.isEmpty {
                px = proxies[freeFirst ? even.next() : i % proxies.count]
            }
            out.append(Item(name: name, proxyID: px))
        }
        return out
    }

    /// Сколько профилей показывать в предпросмотре листа: число вне «1…предел» плана не строит. В поле «Сколько» можно
    /// вставить любое число, и план на миллиарды имён занял бы всю память ещё до того, как кнопка «Создать» погаснет.
    static func previewCount(_ typed: Int) -> Int { (1...ProfileBulkCreate.limit).contains(typed) ? typed : 0 }

    /// Кому достанется следующий: наименее занятый, при равенстве — раньше в списке. Без перебора всего списка на каждый
    /// профиль: на тысячах прокси и профилей это секунды.
    struct EvenPicker {
        private let waiting: [(load: Int, index: Int)]
        private var head = 0, active: [Int] = [], cursor = 0, level = 0

        init(_ loads: [Int]) {
            waiting = loads.enumerated().map { (load: $1, index: $0) }.sorted { ($0.load, $0.index) < ($1.load, $1.index) }
        }

        /// Место в списке (список не пуст).
        mutating func next() -> Int {
            if cursor == active.count {
                level = active.isEmpty ? waiting[head].load : level + 1
                let had = active.count
                while head < waiting.count, waiting[head].load <= level { active.append(waiting[head].index); head += 1 }
                if active.count != had { active.sort() }
                cursor = 0
            }
            defer { cursor += 1 }
            return active[cursor]
        }
    }

    /// Строки вставленного списка прокси (пустые и «#…» пропускаются). Одна строка — один профиль.
    static func pastedLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    struct Warning: Equatable {
        let text: String
        /// Важное (оранжевым): общие, занятые или неотвечающие прокси. Остальное — пояснение.
        let serious: Bool
    }

    /// Что не так с прокси пачки: общие на несколько профилей, уже занятые, неотвечающие, непроверенные.
    static func warnings(_ items: [Item], proxies: [ProxyRecord], usage: [UUID: Int]) -> [Warning] {
        let per = Dictionary(grouping: items.compactMap(\.proxyID), by: { $0 }).mapValues(\.count)
        guard !per.isEmpty else { return [] }
        let byID = Dictionary(proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Warning] = []
        let shared = per.values.filter { $0 > 1 }.count
        if shared > 0 {
            out.append(Warning(text: String(localized: "Профилей \(items.count), прокси \(per.count): \(shared) прокси достанутся нескольким профилям сразу."), serious: true))
        }
        let busy = per.keys.filter { (usage[$0] ?? 0) > 0 }.count
        if busy > 0 { out.append(Warning(text: String(localized: "Уже стоят у других профилей: \(busy)."), serious: true)) }
        let fail = per.keys.filter { byID[$0]?.lastStatus == "fail" }.count
        if fail > 0 { out.append(Warning(text: String(localized: "Не отвечают: \(fail) — профили с ними не откроют сайты."), serious: true)) }
        let unchecked = per.keys.filter { let st = byID[$0]?.lastStatus; return st != "ok" && st != "fail" }.count
        if unchecked > 0 { out.append(Warning(text: String(localized: "Не проверены: \(unchecked) — проверим сразу после создания, пояс и место возьмём из прокси."), serious: false)) }
        return out
    }

    /// Свободные (ни у кого не стоят) и не нерабочие прокси — что отмечать по умолчанию.
    static func defaultPicks(_ proxies: [ProxyRecord], usage: [UUID: Int]) -> Set<UUID> {
        let usable = proxies.filter { $0.lastStatus != "fail" }
        let free = usable.filter { (usage[$0.id] ?? 0) == 0 }
        return Set((free.isEmpty ? usable : free).map(\.id))
    }

    /// Создать профили по плану. Возвращает их id по порядку. С шаблоном — настройки шаблона, прокси из плана.
    @discardableResult
    static func create(_ items: [Item], groupID: UUID?, tags: [String], status: String, template: ProfileTemplate? = nil) -> [UUID] {
        if let template {
            return ProfileTemplateCreator.create(names: items.map(\.name), settings: template.settings, proxyIDs: items.map(\.proxyID), closed: items.map(\.closed),
                                                 overrides: .init(groupID: .some(groupID), status: status, tags: tags))
        }
        // В счёт идут только записанные профили: база не приняла — такого профиля нет, и считать его созданным нельзя.
        var ids: [UUID] = [], made: [(UUID, Item)] = []
        for it in items {
            guard let p = ProfileCreator.createSaved(name: it.name, proxyID: it.proxyID, groupID: groupID, tags: tags, status: status, closed: it.closed) else { continue }
            ids.append(p.id); made.append((p.id, it))
        }
        if ids.count < items.count { BrowserApp.shared.profiles.massWriteFailed(items.count - ids.count) }
        // Непроверенные прокси проверяем и подстраиваем отпечатки — в фоне, по одному разу на прокси.
        let byProxy = Dictionary(grouping: made.compactMap { id, it in it.proxyID.map { ($0, id) } }, by: \.0)
        for (pid, pairs) in byProxy where BrowserApp.shared.proxies.proxy(pid)?.lastStatus != "ok" {
            let profileIDs = pairs.map(\.1)
            Task { await ProfileProxyFit.checkThenFit(profileIDs, proxyID: pid) }
        }
        return ids
    }

    // MARK: Большая пачка — порциями (потолка «не больше 100» нет)

    /// Пачка больше одной порции создаётся порциями (`ProfileBulkCreate`): окно не подвисает, виден ход.
    static func isBig(_ count: Int) -> Bool { count > ProfileBulkCreate.portion }

    /// Сохранить вставленные прокси (длинный список — порциями, `ProxyBulkAdd`) и вернуть план: профиль на каждую
    /// распознанную строку. Повторы внутри списка и уже сохранённые прокси берутся как есть; нераспознанные строки
    /// возвращаются отдельно — для них профили не создаются.
    static func planPasted(_ text: String, prefix: String, taken: Set<String>,
                           progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> (items: [Item], bad: [String]) {
        let r = await planPastedChecked(text, prefix: prefix, taken: taken, progress: progress)
        return (r.items, r.bad)
    }

    /// То же, и `lost` — сколько распознанных строк осталось без профиля: прокси из строки не сохранился (база или Связка
    /// ключей не приняли запись). Название закреплено за строкой: пропавшая строка не сдвигает номера остальных.
    static func planPastedChecked(_ text: String, prefix: String, taken: Set<String>,
                                  progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> (items: [Item], bad: [String], lost: Int) {
        var parsed: [ProxyParser.Parsed] = []
        var bad: [String] = []
        for line in pastedLines(text) {
            if let p = ProxyParser.parse(line) { parsed.append(p) } else { bad.append(line) }
        }
        let store = BrowserApp.shared.proxies
        await ProxyBulkAdd.add(parsed, to: store, progress: progress)
        let saved = ProxyMatcher(store)
        let names = plan(count: parsed.count, prefix: prefix, taken: taken)
        let items = zip(names, parsed).compactMap { name, p in saved.find(p).map { Item(name: name.name, proxyID: $0.id) } }
        return (items, bad, parsed.count - items.count)
    }

    /// Разбор вставленного списка для формы: один раз на текст и состояние списка прокси, а не на каждое обращение
    /// из отрисовки. Пока идёт создание (`frozen`), ответ прежний: строка хода не заставляет разбирать тысячи строк заново.
    @MainActor final class PastedMemo {
        typealias Info = (ok: Int, bad: Int, dupes: Int, fail: Int)
        private var text: String?
        private var stamp = [0, 0]
        private var value: Info = (0, 0, 0, 0)
        /// Сколько раз список действительно разбирали (для проверок).
        private(set) var computed = 0

        func info(_ pasted: String, frozen: Bool) -> Info {
            let list = BrowserApp.shared.proxies.proxies
            let now = [list.count, list.reduce(0) { $0 + ($1.lastStatus == "fail" ? 1 : 0) }]
            if text == pasted, frozen || stamp == now { return value }
            let lines = ProfileBatchCreator.pastedLines(pasted)
            let parsed = lines.compactMap { ProxyParser.parse($0) }
            let saved = ProxyMatcher(BrowserApp.shared.proxies)
            value = (parsed.count, lines.count - parsed.count, parsed.count - ProxyMatcher().fresh(parsed).count,
                     parsed.filter { saved.find($0)?.lastStatus == "fail" }.count)
            text = pasted; stamp = now; computed += 1
            return value
        }
    }

    /// Группа, теги и этап, подставленные шаблоном в форму «Создать несколько».
    struct Fill: Equatable {
        var groupID: UUID?
        var tags = ""
        var status = ""
        init(groupID: UUID? = nil, tags: String = "", status: String = "") { self.groupID = groupID; self.tags = tags; self.status = status }
        init(_ t: ProfileTemplate) { self.init(groupID: t.settings.groupID, tags: t.settings.tags.joined(separator: ", "), status: t.settings.status) }
    }

    /// Поля формы после смены шаблона. Выбрали другой шаблон — его значения. Шаблон сняли («Без шаблона») или поправили
    /// в списке шаблонов — меняются только поля, которые человек не трогал (в них всё ещё подставленное `auto`):
    /// без шаблона они возвращаются к исходным (`base` — группа, с которой открыли форму), своё остаётся своим.
    static func refill(_ now: Fill, auto: Fill?, new: Fill?, base: UUID?, switched: Bool) -> Fill {
        if switched, let new { return new }
        guard let auto else { return now }
        let target = new ?? Fill(groupID: base)
        var out = now
        if now.groupID == auto.groupID { out.groupID = target.groupID }
        if now.tags == auto.tags { out.tags = target.tags }
        if now.status == auto.status { out.status = target.status }
        return out
    }

    /// Создать профили по плану порциями. `fit` — проверить непроверенные прокси (тоже порциями) и подстроить под них
    /// устройство; идёт в фоне, создание его не ждёт. `progress(создано, всего)` — после каждой порции.
    @discardableResult
    static func createInPortions(_ items: [Item], groupID: UUID?, tags: [String], status: String, template: ProfileTemplate? = nil,
                                 fit: Bool = true, pause: UInt64 = ProfileBulkCreate.pause,
                                 progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> [UUID] {
        var ids: [UUID] = []
        // Пока идёт пачка, таблица профилей перерисовывается с передышкой, а не на каждую порцию (`BulkRefresh`).
        ProfilesWindow.model.beginBulk()
        defer { ProfilesWindow.model.endBulk() }
        if let template {
            let steps = ProxyBulkAdd.portions(items, by: ProfileBulkCreate.portion)
            for (k, step) in steps.enumerated() {
                if Task.isCancelled { break }   // «Остановить» во время передышки: следующая порция не пишется
                ids += ProfileTemplateCreator.create(names: step.map(\.name), settings: template.settings, proxyIDs: step.map(\.proxyID), closed: step.map(\.closed),
                                                     overrides: .init(groupID: .some(groupID), status: status, tags: tags), fit: false)
                progress(ids.count, items.count)
                if ids.count < min(items.count, (k + 1) * ProfileBulkCreate.portion) || Task.isCancelled { break }   // база не приняла порцию или нажали «Остановить»
                if k + 1 < steps.count { try? await Task.sleep(nanoseconds: pause) }
            }
        } else {
            ids = await ProfileBulkCreate.create(items.map { .init(name: $0.name, proxyID: $0.proxyID, proxyOnly: $0.closed) }, groupID: groupID, tags: tags,
                                                 status: status, pause: pause, progress: progress)
            AutoWarm.shared.profilesCreated(ids)
        }
        if fit {
            let made = ids
            Task { await ProfileBulkCreate.fitProxies(made) }
        }
        return ids
    }

    /// Лист поверх пульта. `pasted` — сразу вставленный список прокси (из листа «Новый профиль», файла .txt).
    /// После создания над таблицей — строка «Создано N · прокси проверяются…», затем итог проверки.
    /// `template` — шаблон, выбранный в листе «Новый профиль» (`.some(nil)` — явное «Без шаблона»); nil — шаблон по умолчанию.
    static func show(groupID: UUID?, pasted: String = "", template: UUID?? = nil) {
        ProfilesWindow.show()
        Sheets.show(over: ControlCenter.window) { close in
            ProfileBatchView(groupID: groupID, pasted: pasted, template: template) { ids in
                close()
                guard !ids.isEmpty else { return }
                ProfilesWindow.model.reveal(ids)   // новые профили видны, даже если открыта другая группа или фильтр
                ProfileBatchReport.shared.start(ids)
            }
        }
    }
}

struct ProfileBatchView: View {
    enum ProxySource: Hashable { case none, saved, paste, template }

    let done: ([UUID]) -> Void
    @State private var count = 5
    @State private var prefix = String(localized: "Профиль")
    @State private var groupID: UUID?
    @State private var tags = ""
    @State private var status = ""
    @State private var source: ProxySource = .paste
    @State private var picked = Set<UUID>()
    @State private var pasted = ""
    @State private var proxyFilter = ""
    /// «Дополнительно» (шаблон, начало названия, группа, теги, статус) — свёрнуто.
    @State private var moreShown = false
    /// Большая пачка создаётся порциями: пока идёт — «Создаётся: 150 из 600», кнопки ждут.
    @State private var busy = false
    @State private var progress = ""
    @State private var work: Task<Void, Never>?
    @FocusState private var listFocused: Bool
    /// Шаблон (Kaban/Profiles/Templates): «Без шаблона» или сохранённый; по умолчанию — шаблон по умолчанию.
    @State private var templateID: UUID?
    /// Что в группу, теги и этап подставил шаблон (а не человек) и с какой группой форму открыли.
    @State private var auto: ProfileBatchCreator.Fill?
    @State private var memo = ProfileBatchCreator.PastedMemo()
    private let baseGroup: UUID?
    private let usage: [UUID: Int]

    /// Открывается на «Вставить список» (курсор в поле списка). `pasted` — сразу с этим текстом.
    init(groupID: UUID?, pasted: String = "", template: UUID?? = nil, done: @escaping ([UUID]) -> Void) {
        self.done = done
        baseGroup = groupID
        _groupID = State(initialValue: groupID)
        _pasted = State(initialValue: pasted)
        let app = BrowserApp.shared
        let usage = ProxyUsage.counts()
        self.usage = usage
        _picked = State(initialValue: ProfileBatchCreator.defaultPicks(app.proxies.proxies, usage: usage))
        if let t = template.map({ app.templates.template($0) }) ?? app.templates.defaultTemplate {
            _templateID = State(initialValue: t.id)
            _auto = State(initialValue: .init(t))
            _groupID = State(initialValue: groupID ?? t.settings.groupID)
            _tags = State(initialValue: t.settings.tags.joined(separator: ", "))
            _status = State(initialValue: t.settings.status)
        }
    }

    private var template: ProfileTemplate? { BrowserApp.shared.templates.template(templateID) }

    /// Шаблон выбран — его группа, теги и статус подставляются в поля (их можно поправить), прокси — по правилу шаблона.
    /// `switched` — выбрали другой шаблон; иначе шаблон сняли или поправили в списке шаблонов (`ProfileBatchCreator.refill`).
    private func templateChanged(switched: Bool) {
        let t = template, new = t.map(ProfileBatchCreator.Fill.init)
        let r = ProfileBatchCreator.refill(.init(groupID: groupID, tags: tags, status: status), auto: auto, new: new, base: baseGroup, switched: switched)
        groupID = r.groupID; tags = r.tags; status = r.status
        auto = new
        if source == .template, t.map({ $0.settings.proxy == .none }) ?? true { source = .paste }
    }

    private var takenNames: Set<String> { Set(BrowserApp.shared.profiles.profiles.map(\.name)) }

    private var plan: [ProfileBatchCreator.Item] {
        let app = BrowserApp.shared
        switch source {
        case .paste:
            // Только распознанные строки: для нераспознанных профили не создаются.
            return ProfileBatchCreator.plan(count: min(pastedInfo.ok, ProfileBulkCreate.limit), prefix: prefix, taken: takenNames)
        case .template:
            let names = ProfileBatchCreator.plan(count: ProfileBatchCreator.previewCount(count), prefix: prefix, taken: takenNames)
            let policy = template?.settings.proxy ?? .none
            let pids = ProfileTemplateCreator.proxies(for: policy, count: names.count)
            return zip(names, pids).map { ProfileBatchCreator.Item(name: $0.name, proxyID: $1, closed: $1 == nil && policy != .none) }
        case .saved, .none:
            let list = source == .saved ? app.proxies.proxies.map(\.id).filter { picked.contains($0) } : []
            return ProfileBatchCreator.plan(count: ProfileBatchCreator.previewCount(count), prefix: prefix, taken: takenNames, proxies: list, usage: usage, freeFirst: true)
        }
    }

    /// Вставленные строки: сколько распознано, сколько нет, и какие из них уже сохранены и не отвечают.
    private var pastedInfo: (ok: Int, bad: Int, dupes: Int, fail: Int) {
        memo.info(pasted, frozen: busy)
    }

    private var canCreate: Bool {
        let limit = ProfileBulkCreate.limit
        return switch source {
        case .none, .template: count >= 1 && count <= limit
        case .saved: count >= 1 && count <= limit && !picked.isEmpty
        case .paste: (1...limit).contains(pastedInfo.ok)
        }
    }

    private var createCount: Int { source == .paste ? pastedInfo.ok : count }

    var body: some View {
        let app = BrowserApp.shared
        let items = plan
        VStack(alignment: .leading, spacing: 0) {
            Text("Создать несколько профилей").sheetTitle().padding([.horizontal, .top], 20)
            Form {
                Section {
                    Picker(ProxyWords.single, selection: $source) {
                        Text("Вставить список").tag(ProxySource.paste)
                        if !app.proxies.proxies.isEmpty { Text("Из списка прокси").tag(ProxySource.saved) }
                        if let t = template, t.settings.proxy != .none {
                            Text("По шаблону: \(t.settings.proxy.shortTitle)").tag(ProxySource.template)
                        }
                        Text("Без прокси").tag(ProxySource.none)
                    }
                    if source != .paste {
                        Stepper(value: $count, in: 1...ProfileBulkCreate.limit) {
                            HStack {
                                Text("Сколько")
                                Spacer()
                                TextField("", value: $count, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    switch source {
                    case .none: EmptyView()
                    case .template:
                        if let hint = TemplateSummary.proxyHint(template?.settings.proxy ?? .none, need: count) {
                            Label(hint.text, systemImage: hint.warn ? "exclamationmark.triangle" : "checkmark.circle")
                                .font(.caption).foregroundStyle(hint.warn ? Color.orange : Color.secondary)
                        }
                    case .saved: savedList(app)
                    case .paste: pasteBox
                    }
                } footer: {
                    footer(items)
                }
                Section {
                    DisclosureRow("Дополнительно", isExpanded: $moreShown) {
                        TemplatePickerRow(selection: $templateID) { templateChanged(switched: false) }
                            .onChange(of: templateID) { _, _ in templateChanged(switched: true) }
                        TextField("Начало названия", text: $prefix, prompt: Text("Профиль"))
                        if !ProfileListCache.shared.groups.isEmpty {
                            groupPicker($groupID)
                        }
                        TextField("Теги", text: $tags, prompt: Text("через запятую"))
                        Picker("Этап", selection: $status) {
                            Text("Без этапа").tag("")
                            ForEach(ProfileStages.all.map(\.title), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if let first = items.first {
                        Text("Будут названы: \(first.name)\(items.count > 1 ? " … \(items.last?.name ?? "")" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                } else if source != .paste, count > ProfileBulkCreate.limit {
                    Text("За раз — не больше \(ProfileBulkCreate.limit) профилей. Остальные — следующей пачкой.").font(.caption).foregroundStyle(.orange)
                } else if createCount > StoreBudget.threshold {
                    // Создать — не открыть: предел WebKit касается только открытых за один запуск.
                    Text("Создать можно все сразу. Открыть за один запуск Kaban — не больше \(StoreBudget.threshold) профилей.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                // Идёт пачка — «Остановить»: созданное остаётся, остальное не создаётся.
                if busy { Button("Остановить") { work?.cancel() }.keyboardShortcut(.cancelAction) }
                else { Button("Отмена") { done([]) }.keyboardShortcut(.cancelAction) }
                Button("Создать: \(createCount)") { create(items) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate || busy)
            }
            .padding(16)
        }
        .frame(width: 520, height: moreShown || source == .saved ? 620 : 520)
        .onAppear { if source == .paste { DispatchQueue.main.async { listFocused = true } } }
    }

    private func create(_ items: [ProfileBatchCreator.Item]) {
        let t = tags.split(separator: ",").map(String.init)
        let text = pasted, start = prefix, taken = takenNames, group = groupID, st = status, tpl = template, pasting = source == .paste
        // Больше одной порции: и прокси, и профили — порциями, окно при этом отвечает.
        let big = ProfileBatchCreator.isBig(createCount)
        busy = true
        work = Task { @MainActor in
            var plan = items
            if pasting {
                let r = await ProfileBatchCreator.planPastedChecked(text, prefix: start, taken: taken) { n, all in
                    progress = String(localized: "Прокси добавляются: \(n) из \(all)")
                }
                plan = r.items
                // Прокси строки не сохранился — профиля для неё нет, и об этом сказано; номера остальных прежние.
                if r.lost > 0, !Task.isCancelled { BrowserApp.shared.profiles.massWriteFailed(r.lost) }
            }
            if Task.isCancelled { plan = [] }
            let ids = !big ? ProfileBatchCreator.create(plan, groupID: group, tags: t, status: st, template: tpl)
                : await ProfileBatchCreator.createInPortions(plan, groupID: group, tags: t, status: st, template: tpl) { n, all in
                    progress = String(localized: "Создаётся: \(n) из \(all)")
                }
            busy = false
            done(ids)
        }
    }

    @ViewBuilder private func savedList(_ app: BrowserApp) -> some View {
        HStack(spacing: 8) {
            Text("Отметить:").foregroundStyle(.secondary)
            Button("Свободные рабочие") { picked = Set(app.proxies.proxies.filter { $0.lastStatus == "ok" && (usage[$0.id] ?? 0) == 0 }.map(\.id)) }
            Button("Все рабочие") { picked = Set(app.proxies.proxies.filter { $0.lastStatus == "ok" }.map(\.id)) }
            Button("Снять") { picked = [] }
        }
        .controlSize(.small)
        if app.proxies.proxies.count > 12 {
            TextField("Найти прокси", text: $proxyFilter, prompt: Text("страна, название, адрес"))
        }
        let q = ProfileSearch.fold(proxyFilter).trimmingCharacters(in: .whitespaces)
        ForEach(app.proxies.proxies.filter { q.isEmpty || ProfileSearch.proxyText($0).contains(q) }) { px in
            let n = usage[px.id] ?? 0
            Toggle(isOn: Binding(get: { picked.contains(px.id) }, set: { if $0 { picked.insert(px.id) } else { picked.remove(px.id) } })) {
                HStack {
                    Text("\(px.flag) \(px.display)").lineLimit(1)
                    Spacer()
                    Text("\(ProxyMenuTitle.state(px)) · \(ProxyUsage.text(px.id, n))")
                        .foregroundStyle(px.lastStatus == "fail" ? Color.orange : Color.secondary)
                    if px.lastStatus == "fail" { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(px.lastError) }
                }
            }
            .toggleStyle(.checkbox)
        }
    }

    private var pasteBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Одна строка — один профиль. Пример: 1.2.3.4:8000:логин:пароль — подойдёт любой формат.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Вставить") {
                    if let s = ProfileCreator.readClipboard(), !s.isEmpty { pasted = pasted.isEmpty ? s : pasted + "\n" + s }
                }
                .controlSize(.small)
                .help("Вставить список прокси из буфера обмена")
            }
            TextEditor(text: $pasted)
                .font(.system(.body, design: .monospaced))
                .focused($listFocused)
                .frame(minHeight: 110, maxHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel(Text("Список прокси"))
            let info = pastedInfo
            if info.ok + info.bad > 0 {
                Text("Профилей будет: \(info.ok)").font(.caption).monospacedDigit()
                if info.bad > 0 { Text("Не распознано строк: \(info.bad) — для них профили не создадутся.").font(.caption).foregroundStyle(.orange) }
                if info.dupes > 0 { Text("Повторяются: \(info.dupes) — такие профили получат один прокси на двоих.").font(.caption).foregroundStyle(.orange) }
                if info.fail > 0 { Text("Уже сохранены и не отвечают: \(info.fail).").font(.caption).foregroundStyle(.orange) }
                if info.ok > ProfileBulkCreate.limit {
                    Text("За раз — не больше \(ProfileBulkCreate.limit) профилей. Остальные — следующей пачкой.").font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder private func footer(_ items: [ProfileBatchCreator.Item]) -> some View {
        if source == .saved, !picked.isEmpty {
            let app = BrowserApp.shared
            VStack(alignment: .leading, spacing: 3) {
                ForEach(ProfileBatchCreator.warnings(items, proxies: app.proxies.proxies, usage: usage), id: \.text) { w in
                    Label(w.text, systemImage: w.serious ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(w.serious ? Color.orange : Color.secondary)
                }
                Text("Устройство подберётся под прокси само после проверки.").foregroundStyle(.secondary)
            }
            .font(.caption)
        } else if source == .paste {
            Text("Прокси сохранятся в разделе «Прокси» и сразу проверятся; итог проверки появится над таблицей.").font(.caption)
        }
    }
}
