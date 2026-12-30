import AppKit
import SwiftUI

/// «Раздать прокси профилям»: выбрать профили и прокси галочками, раздать по кругу или каждому свой свободный.
/// Назначение идёт через `ProfilesWindow.model.setProxy` — там же отпечаток подстраивается под прокси.
@MainActor
enum ProxyAssignSheet {
    static func show(profileIDs: [UUID]) { show(profileIDs: profileIDs, proxyIDs: []) }

    static func show(profileIDs: [UUID], proxyIDs: [UUID]) {
        if !ControlCenter.isVisible { ControlCenter.show() }
        guard let host = ControlCenter.window, host.attachedSheet == nil else { return }
        let model = ProxyAssignModel(profiles: profileIDs, proxies: proxyIDs)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.title = String(localized: "Раздать прокси профилям")
        w.contentMinSize = NSSize(width: 680, height: 460)
        w.contentViewController = NSHostingController(rootView: ProxyAssignView(model: model) { [weak host, weak w] in
            if let w { host?.endSheet(w) }
        })
        host.beginSheet(w)
    }

    struct Pair: Equatable { let profile: UUID; let proxy: UUID }

    /// Назначить по плану — одной пачкой, с одним «Вернуть». Возвращает, сколько профилей получили новый прокси.
    /// Профиль, открытый прямо сейчас, пропускается (его могли открыть, пока лист был на экране), и «Вернуть» его тоже
    /// не тронет — если только человек сам не разрешил `includeOpen`.
    /// Пропущенный профиль остаётся при своём прокси, а план обещал, что он с него уйдёт: такой прокси никому
    /// из плана не достаётся — иначе два профиля сели бы на один адрес, чего предпросмотр не показывал.
    @discardableResult
    static func apply(_ plan: [Pair], includeOpen: Bool = false) -> Int {
        let open = includeOpen ? [] : ProxyDeal.openNow()
        let store = BrowserApp.shared.profiles
        // Если Б не получит прокси открытого В, Б сохранит свой, а значит и А его не получит.
        var kept = Set<UUID>()
        var pending = plan.filter { open.contains($0.profile) }
        if !pending.isEmpty {
            let recipients = Dictionary(grouping: plan, by: { $0.proxy })
            while let pair = pending.popLast() {
                guard let old = store.profile(pair.profile)?.proxyID, old != pair.proxy,
                      kept.insert(old).inserted else { continue }
                pending.append(contentsOf: recipients[old] ?? [])
            }
        }
        let pairs = plan.filter { !open.contains($0.profile) && !kept.contains($0.proxy) }
        return ProfilesWindow.model.setProxies(pairs.map { ($0.profile, $0.proxy) }, undoSkipsOpen: !includeOpen).count
    }
}

@MainActor
final class ProxyAssignModel: ObservableObject {
    @Published var profiles: Set<UUID>
    @Published var proxies: Set<UUID>
    /// Как раздавать; по умолчанию каждому свой: один прокси у двух профилей связывает аккаунты.
    @Published var rule = ProxyDeal.Rule()
    /// Менять прокси и открытым профилям: только если человек сам поставил галочку.
    @Published var includeOpen = false
    @Published var keepExisting = false
    @Published var profileQuery = ""
    @Published var proxyQuery = ""
    /// С чем лист открыли — первыми в обоих столбцах: среди тысячи строк сразу видно, кому что достанется.
    /// Порядок самой раздачи от этого не меняется, и от щелчков по галочкам строки не прыгают.
    private let firstProfiles: Set<UUID>
    private let firstProxies: Set<UUID>

    init(profiles: [UUID], proxies: [UUID]) {
        let app = BrowserApp.shared
        let active = Set(app.profiles.active.map(\.id))
        self.profiles = Set(profiles).intersection(active)
        firstProfiles = Set(profiles)
        firstProxies = Set(proxies)
        if !proxies.isEmpty {
            self.proxies = Set(proxies)
        } else {
            let ok = app.proxies.proxies.filter { $0.lastStatus == "ok" }.map(\.id)
            self.proxies = Set(ok)
        }
        rule.keepCountry = true   // смена страны вредит аккаунту: снять галочку человек может сам
    }

    var allProfiles: [Profile] { BrowserApp.shared.profiles.active }
    var allProxies: [ProxyRecord] { BrowserApp.shared.proxies.proxies }

    var visibleProfiles: [Profile] {
        let q = profileQuery.lowercased()
        let list = q.isEmpty ? allProfiles : allProfiles.filter { "\($0.name) \($0.status)".lowercased().contains(q) }
        return firstProfiles.isEmpty ? list : list.filter { firstProfiles.contains($0.id) } + list.filter { !firstProfiles.contains($0.id) }
    }

    var visibleProxies: [ProxyRecord] {
        let q = proxyQuery.trimmingCharacters(in: .whitespaces).lowercased()
        // Логин в поиске не участвует: его в строках не видно.
        let list = q.isEmpty ? allProxies : allProxies.filter { "\($0.display) \($0.host):\($0.port) \($0.countryName) \($0.project)".lowercased().contains(q) }
        return firstProxies.isEmpty ? list : list.filter { firstProxies.contains($0.id) } + list.filter { !firstProxies.contains($0.id) }
    }

    /// Профили, которым будем назначать: отмеченные в порядке списка, без тех, у кого прокси уже есть (если так выбрано),
    /// и без открытых (если их менять не разрешили).
    var targetProfiles: [UUID] { targets().map(\.id) }

    private func targets() -> [Profile] {
        let open = includeOpen ? [] : ProxyDeal.openNow()
        return allProfiles.filter { profiles.contains($0.id) && (!keepExisting || $0.proxyID == nil) && !open.contains($0.id) }
    }

    /// Отмеченные профили, которые сейчас открыты.
    var openMarked: Int {
        ProxyDeal.openNow().filter { id in profiles.contains(id) && (!keepExisting || BrowserApp.shared.profiles.profile(id)?.proxyID == nil) }.count
    }

    /// Отметить профили, у которых прокси не отвечает: им и нужна замена на рабочие.
    func selectFailing() {
        let app = BrowserApp.shared
        profiles = Set(visibleProfiles.filter { app.proxies.proxy($0.proxyID)?.lastStatus == "fail" }.map(\.id))
    }

    var orderedProxies: [UUID] { allProxies.map(\.id).filter { proxies.contains($0) } }

    var plan: [ProxyAssignSheet.Pair] { plan(rule) }

    private func plan(_ rule: ProxyDeal.Rule) -> [ProxyAssignSheet.Pair] {
        let list = targets()
        let ids = Set(list.map(\.id))
        var used: [UUID: Int] = [:]
        for p in BrowserApp.shared.profiles.profiles where p.state != .pendingDeletion && !ids.contains(p.id) {
            if let x = p.proxyID { used[x, default: 0] += 1 }
        }
        for x in WorkChatStore.shared.chats.compactMap(\.path.proxyID) { used[x, default: 0] += 1 }   // как в `ProxyUsage.counts`
        for (x, n) in ProxyUsage.privateHolds() { used[x, default: 0] += n }
        return ProxyDeal.plan(targets: list.map { ($0.id, $0.proxyID) }, proxies: orderedProxies, rule: rule, used: used, country: countries)
    }

    /// Страны прокси, известные по проверке.
    private var countries: [UUID: String] {
        Dictionary(allProxies.lazy.filter { !$0.lastCountryCode.isEmpty }.map { ($0.id, $0.lastCountryCode) }, uniquingKeysWith: { a, _ in a })
    }

    /// Есть ли среди отмеченных профили с известной страной: без них галочка «Оставить страну профиля» ничего не значит.
    var hasCountries: Bool {
        let known = countries
        return targets().contains { $0.proxyID.map { known[$0] != nil } ?? false }
    }

    /// Каких стран не хватило: «Германия — 3, США — 1». Пусто — хватило всем или страна не важна.
    func missingCountries(_ plan: [ProxyAssignSheet.Pair]) -> String {
        guard rule.keepCountry else { return "" }
        let served = Set(plan.map(\.profile))
        let short = targets().filter { !served.contains($0.id) }
        let names = short.compactMap { BrowserApp.shared.proxies.proxy($0.proxyID)?.countryName }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return "" }
        // Профили без известной страны — отдельным словом, иначе числа в строке не сходятся.
        let other = short.count - names.count
        let known = Dictionary(grouping: names) { $0 }.map { ($0.key, $0.value.count) }
            .sorted { ($1.1, $0.0) < ($0.1, $1.0) }.map { "\($0.0) — \($0.1)" }
        return (known + (other > 0 ? [String(localized: "любая страна — \(other)")] : [])).joined(separator: ", ")
    }

    /// Почему не достанется никому. Помеха та, без которой раздача пошла бы: та же раздача пробуется без каждого условия.
    var obstacle: String {
        func works(_ change: (inout ProxyDeal.Rule) -> Void) -> Bool {
            var r = rule
            change(&r)
            return !plan(r).isEmpty
        }
        let missing = missingCountries([])
        let busy = rule.freeOnly && works { $0.freeOnly = false }
        let country = !missing.isEmpty && works { $0.keepCountry = false }
        if busy, !country { return String(localized: "Отмеченные прокси уже стоят у других профилей. Снимите галочку «Только свободные прокси» или отметьте другие.") }
        if country, !busy { return String(localized: "Подходящих прокси тех же стран нет. Не хватает: \(missing)") }
        // Свободные есть только у чужих стран, а свои заняты, — или мешают оба условия сразу.
        if busy || (!missing.isEmpty && works { $0.freeOnly = false; $0.keepCountry = false }) {
            return String(localized: "Свободных прокси тех же стран нет. Не хватает: \(missing)")
        }
        if rule.mode == .several, works({ $0.perProxy = 100 }) {
            return String(localized: "У отмеченных прокси уже столько профилей, сколько вы разрешили. Увеличьте число или отметьте другие.")
        }
        return String(localized: "Свободных прокси среди отмеченных нет.")
    }

    /// Снять галочки с прокси, которые не отвечают.
    func dropFailing() { proxies.subtract(allProxies.filter { $0.lastStatus == "fail" }.map(\.id)) }
}

struct ProxyAssignView: View {
    @ObservedObject var model: ProxyAssignModel
    let close: () -> Void

    var body: some View {
        let app = BrowserApp.shared
        let plan = model.plan
        let targets = model.targetProfiles
        let open = model.openMarked
        let next = Dictionary(plan.map { ($0.profile, $0.proxy) }, uniquingKeysWith: { a, _ in a })
        let users = ProxyUsage.counts()
        let failing = model.orderedProxies.compactMap(app.proxies.proxy).filter { $0.lastStatus == "fail" }.count
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                // Кому не хватит — видно в строке профиля. Пока план пуст, причину говорит строка внизу.
                profilesColumn(next: next, short: plan.isEmpty ? [] : Set(targets).subtracting(next.keys)).frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                proxiesColumn(users: users).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Picker("Как раздать", selection: $model.rule.mode) {
                        ForEach(ProxyDeal.Mode.allCases) { m in Text(verbatim: m.title).tag(m) }
                    }.fixedSize()
                    if model.rule.mode == .several {
                        Stepper("Профилей на прокси: \(model.rule.perProxy)", value: $model.rule.perProxy, in: 2...100).monospacedDigit()
                    }
                    if model.rule.mode == .random {
                        Button("Перемешать ещё раз") { model.rule.seed = .random(in: 1...UInt64.max) }.controlSize(.small)
                    }
                }
                Toggle("Только свободные прокси", isOn: $model.rule.freeOnly)
                    .help("Прокси, которые уже стоят у других профилей, не раздаются. Не хватит — остальные профили останутся как были.")
                if model.hasCountries {
                    Toggle("Оставить страну профиля", isOn: $model.rule.keepCountry)
                        .help("Профиль, работавший через Германию, получит только прокси Германии. Не хватит — останется с прежним прокси.")
                }
                Toggle("Не трогать профили, у которых прокси уже есть", isOn: $model.keepExisting)
                if open > 0 {
                    Toggle("Менять прокси и открытым профилям: \(open)", isOn: $model.includeOpen)
                        .help("Их вкладки перезагрузятся, а сайты увидят смену адреса посреди сеанса. Без галочки открытые профили не меняются.")
                }
                Group {
                    if targets.isEmpty {
                        Text(open > 0 && !model.includeOpen ? "Отмеченные профили открыты. Закройте их или поставьте галочку выше." : "Отметьте профили слева.").foregroundStyle(.secondary)
                    } else if model.orderedProxies.isEmpty {
                        Text("Отметьте прокси справа.").foregroundStyle(.secondary)
                    } else if plan.isEmpty {
                        Text(verbatim: model.obstacle).foregroundStyle(.orange)
                    } else {
                        Text(summary(plan, targets: targets.count)).foregroundStyle(plan.count < targets.count ? .orange : .secondary)
                    }
                    if failing > 0 {
                        HStack(spacing: 8) {
                            Text("Среди отмеченных не отвечают: \(failing). Проверьте их или снимите галочки.").foregroundStyle(.red)
                            Button("Снять неотвечающие") { model.dropFailing() }.controlSize(.small)
                        }
                    }
                }
                .font(.caption)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack {
                Spacer()
                Button("Отмена") { close() }.keyboardShortcut(.cancelAction)
                Button(plan.isEmpty ? String(localized: "Назначить") : String(localized: "Назначить: \(plan.count)")) {
                    // Пока лист был на экране, профиль могли открыть или прокси занять: раздача считается заново, и если
                    // она уже не та, что в предпросмотре, — сначала показываем новую, а не назначаем невиданное.
                    guard model.plan == plan else { model.objectWillChange.send(); return }
                    close()   // сначала лист: плашка «… · Вернуть» появляется на пульте под ним
                    let n = ProxyAssignSheet.apply(plan, includeOpen: model.includeOpen)
                    ProxiesWindow.model.notice = String(localized: "Прокси назначены профилям: \(n)")
                }
                .keyboardShortcut(.defaultAction).disabled(plan.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 680, minHeight: 460)
    }

    private func summary(_ plan: [ProxyAssignSheet.Pair], targets: Int) -> String {
        let proxies = Set(plan.map(\.proxy)).count
        let missing = model.missingCountries(plan)
        if !missing.isEmpty { return String(localized: "Получат прокси: \(plan.count) из \(targets). Не хватает: \(missing)") }
        if plan.count < targets {
            return String(localized: "Получат прокси: \(plan.count) из \(targets) — свободных прокси не хватит на \(targets - plan.count)")
        }
        if model.rule.mode == .several {
            return String(localized: "Профилей: \(plan.count), прокси: \(proxies) — на один прокси не больше \(model.rule.perProxy) профилей")
        }
        return proxies < plan.count
            ? String(localized: "Профилей: \(plan.count), прокси: \(proxies) — будут розданы по очереди, некоторые прокси достанутся нескольким профилям")
            : String(localized: "Профилей: \(plan.count) — каждому свой прокси")
    }

    /// `next` — кому какой прокси достанется: новый прокси виден прямо в строке профиля, до нажатия «Назначить».
    private func profilesColumn(next: [UUID: UUID], short: Set<UUID>) -> some View {
        let list = model.visibleProfiles
        let openNow = ProxyDeal.openNow()
        let app = BrowserApp.shared
        let personal = app.defaultProfile.id   // «Личный» без прокси — норма
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Профили").font(.headline)
                TextField("Найти профиль", text: $model.profileQuery).textFieldStyle(.roundedBorder).controlSize(.small).frame(minWidth: 110, maxWidth: 200)
                Spacer(minLength: 4)
                Text("Выбрано: \(model.profiles.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            HStack(spacing: 8) {
                Button("Все") { model.profiles.formUnion(list.map(\.id)) }
                Button("Без прокси") { model.profiles = Set(list.filter { $0.proxyID == nil }.map(\.id)) }
                    .help("Отметить только профили без прокси")
                Button("Не отвечает") { model.selectFailing() }
                    .help("Отметить профили, у которых прокси не отвечает, — чтобы заменить его на рабочий")
                Button("Снять") { model.profiles.subtract(list.map(\.id)) }
                Spacer(minLength: 0)
            }.controlSize(.small).padding(.horizontal, 12).padding(.bottom, 6)
            Divider()
            List(list) { p in
                Toggle(isOn: Binding(get: { model.profiles.contains(p.id) },
                                     set: { if $0 { model.profiles.insert(p.id) } else { model.profiles.remove(p.id) } })) {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(p.icon) \(p.name)").lineLimit(1)
                        Spacer()
                        if !model.includeOpen, model.profiles.contains(p.id), openNow.contains(p.id) {
                            Text("открыт").font(.caption).foregroundStyle(.orange)
                        }
                        if let x = app.proxies.proxy(p.proxyID) {
                            if x.lastStatus == "fail" {
                                Text("прокси не отвечает").font(.caption).foregroundStyle(.red).lineLimit(1).help(x.lastError)
                            } else {
                                Text(verbatim: "\(x.flag) \(x.display)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } else {
                            Text("без прокси").font(.caption).foregroundStyle(p.id == personal ? Color.secondary : .orange)
                        }
                        if let x = app.proxies.proxy(next[p.id]), x.id != p.proxyID {
                            Text(verbatim: "→ \(x.flag) \(x.display)").font(.caption.weight(.medium)).lineLimit(1)
                                .foregroundStyle(x.lastStatus == "fail" ? Color.red : Color.accentColor)
                                .accessibilityLabel(Text("Получит прокси \(x.display)"))
                        } else if short.contains(p.id) {
                            Text("не хватило").font(.caption.weight(.medium)).foregroundStyle(.orange).fixedSize()
                        }
                    }
                }.toggleStyle(.checkbox)
            }.listStyle(.inset)
        }
    }

    private func proxiesColumn(users: [UUID: Int]) -> some View {
        let all = model.visibleProxies
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Прокси").font(.headline)
                TextField("Найти прокси", text: $model.proxyQuery).textFieldStyle(.roundedBorder).controlSize(.small).frame(minWidth: 110, maxWidth: 200)
                Spacer(minLength: 4)
                Text("Выбрано: \(model.proxies.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            HStack(spacing: 8) {
                Button("Все рабочие") { model.proxies = model.proxies.subtracting(all.map(\.id)).union(all.filter { $0.lastStatus == "ok" }.map(\.id)) }
                    .help("Отметить прокси, которые прошли проверку")
                Button("Все") { model.proxies.formUnion(all.map(\.id)) }
                Button("Снять") { model.proxies.subtract(all.map(\.id)) }
                Spacer()
            }.controlSize(.small).padding(.horizontal, 12).padding(.bottom, 6)
            Divider()
            if all.isEmpty, !model.proxyQuery.isEmpty {
                ContentUnavailableView.search(text: model.proxyQuery)
            } else if all.isEmpty {
                ContentUnavailableView("Прокси нет", systemImage: "network", description: Text("Сначала добавьте прокси в разделе «Прокси»."))
            } else {
                List(all) { x in
                    Toggle(isOn: Binding(get: { model.proxies.contains(x.id) },
                                         set: { if $0 { model.proxies.insert(x.id) } else { model.proxies.remove(x.id) } })) {
                        HStack(spacing: 6) {
                            Circle().fill(x.lastStatus == "ok" ? Color.green : x.lastStatus == "fail" ? .red : .gray.opacity(0.4)).frame(width: 8, height: 8)
                            Text(verbatim: "\(x.flag) \(x.display)").lineLimit(1)
                            Spacer()
                            if x.lastStatus == "fail" { Text("не отвечает").font(.caption).foregroundStyle(.red) }
                            let n = users[x.id] ?? 0
                            Text(verbatim: ProxyUsage.text(x.id, n))
                                .font(.caption).foregroundStyle(n == 0 ? Color.green : Color.secondary)
                        }
                    }.toggleStyle(.checkbox)
                    .help(x.lastStatus == "fail" ? x.lastError : x.checkedText)
                }.listStyle(.inset)
            }
        }
    }
}
