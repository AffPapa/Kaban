import SwiftUI

/// Раздел «Расписание» в окне робота: список, включить/выключить, «Запустить сейчас», последний запуск и итог.
struct RobotScheduleSection: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue
    @ObservedObject var scheduler = RobotScheduler.shared
    @State private var editing: RobotSchedule?

    var body: some View {
        Section {
            Text("Работает, пока Kaban открыт. Если в назначенное время Mac спал или Kaban был закрыт, пропущенный запуск выполнится один раз — после пробуждения или запуска Kaban.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(scheduler.schedules) { s in row(s) }
            Button {
                editing = newSchedule()
            } label: { Label("Новое расписание…", systemImage: "calendar.badge.plus") }
        } header: {
            Text("Расписание")
        }
        .sheet(item: $editing) { s in
            RobotScheduleEditor(schedule: s, presets: queue.presets(), custom: model.preset(from: []), groups: model.groups, tags: model.tags,
                                selected: model.runnable) { saved in
                if let saved { scheduler.upsert(saved) }
                editing = nil
                if saved?.enabled == true { MacStart.offerOnce(in: ControlCenter.window) }
            }
        }
    }

    private func row(_ s: RobotSchedule) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(get: { s.enabled }, set: { scheduler.setEnabled(s.id, $0); if $0 { MacStart.offerOnce(in: ControlCenter.window) } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .accessibilityLabel(Text("Включить расписание «\(s.name)»"))
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name).fontWeight(.medium).lineLimit(1)
                let target = s.target.title(groups: model.groups, tags: model.tags)
                Text(verbatim: "\(RobotSchedulePlanner.whenText(s.when)) · \(target.text) · \(s.route.name)")
                    .font(.caption).foregroundStyle(target.lost ? Color.orange : Color.secondary).lineLimit(2)
                if s.enabled, !target.lost, let n = scheduler.nextRun(s) {
                    Text("Следующий: \(n.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
                if let last = s.lastRunAt {
                    Text(verbatim: String(localized: "Последний: \(last.formatted(date: .abbreviated, time: .shortened))") + (s.lastResult.isEmpty ? "" : " — \(s.lastResult)"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                let again = scheduler.retryCount(s.id)
                if again > 0 {
                    Button(String(localized: "Повторить неудачные") + " (\(again))") { scheduler.retryFailed(s.id) }
                        .buttonStyle(.hitLink).font(.caption)
                        .help("Запустить те же сайты для профилей, у которых прогрев в прошлый раз не вышел")
                }
                if s.allowDirect { Text("Включая профили без прокси").font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 4)
            Button { scheduler.runNow(s.id) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.hitBorderless(trailing: 4)).help("Запустить сейчас").disabled(scheduler.isRunning(s.id))
                .accessibilityLabel(Text("Запустить сейчас"))
            Menu {
                Button("Запустить сейчас") { scheduler.runNow(s.id) }.disabled(scheduler.isRunning(s.id))
                Button("Изменить…") { editing = s }
                Divider()
                Button("Удалить", role: .destructive) { scheduler.remove(s.id) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().help("Ещё").accessibilityLabel("Ещё")
        }
    }

    /// Новое расписание — из того, что сейчас выбрано в окне робота (набор сайтов, группа/тег или отмеченные профили).
    private func newSchedule() -> RobotSchedule {
        let presets = queue.presets()
        let route = model.preset(from: presets) ?? presets.first ?? RobotPreset.builtins[0]
        let selected = model.runnable   // отмеченные и видимые — как у кнопки «Запустить»
        let target: RobotScheduleTarget
        switch model.scope {
        case .group(let g): target = .group(g)
        case .tag(let t): target = .tag(t)
        case .all: target = selected.isEmpty ? .all : .profiles(selected)
        }
        return RobotSchedule(name: "", route: RobotScheduleRoute(route), target: target,
                             when: .daily(hour: 10, minute: 0), armedAt: Date())
    }
}

/// Лист «Расписание прогрева»: на виду четыре поля — что, кого, когда, включено.
/// Название (подставляется само) и «профили без прокси» — под «Дополнительно».
struct RobotScheduleEditor: View {
    enum TargetKind: Hashable { case all, group, tag, selected }
    enum WhenKind: Hashable { case daily, everyHours, weekdays }

    let groups: [ProfileGroup]
    let tags: [ProfileTag]
    let done: (RobotSchedule?) -> Void
    private let routes: [RobotScheduleRoute]
    /// Название задано человеком (иначе — «набор · когда», само).
    private let customName: Bool
    @State private var s: RobotSchedule
    @State private var pick: Pick
    @State private var showAdvanced: Bool

    /// Выбранное в полях листа.
    struct Pick {
        var route: String
        var target = TargetKind.all, groupID: UUID?, tag: String, selected: [UUID]
        var often = WhenKind.daily, hours = 6, days: Set<Int> = [2, 3, 4, 5, 6], time = Date()

        init(_ schedule: RobotSchedule, groups: [ProfileGroup], tags: [ProfileTag], selected: [UUID]) {
            route = schedule.route.name
            (groupID, tag, self.selected) = (groups.first?.id, tags.first?.name ?? "", selected)
            switch schedule.target {
            case .all: break
            // Группы или тега больше нет — выбор пуст, и «Сохранить» ждёт, пока выберут другую.
            case .group(let g): target = .group; groupID = groups.contains { $0.id == g } ? g : nil
            case .tag(let t): target = .tag; tag = tags.contains { $0.name == t } ? t : ""
            case .profiles(let list): target = .selected; if !list.isEmpty { self.selected = list }
            }
            var clock = (10, 0)
            switch schedule.when {
            case .daily(let h, let m): clock = (h, m)
            case .everyHours(let n): often = .everyHours; hours = n
            case .weekdays(let d, let h, let m): often = .weekdays; days = Set(d); clock = (h, m)
            }
            time = Calendar.current.date(bySettingHour: clock.0, minute: clock.1, second: 0, of: Date()) ?? Date()
        }
    }

    init(schedule: RobotSchedule, presets: [RobotPreset], custom: RobotPreset?, groups: [ProfileGroup], tags: [ProfileTag],
         selected: [UUID], done: @escaping (RobotSchedule?) -> Void) {
        self.groups = groups
        self.tags = tags
        self.done = done
        customName = !schedule.name.isEmpty && schedule.name != RobotSchedulePlanner.autoName(route: schedule.route.name, when: schedule.when)
        var routes = presets.map(RobotScheduleRoute.init)
        for r in [custom.map(RobotScheduleRoute.init), schedule.route].compactMap({ $0 }) where !routes.contains(where: { $0.name == r.name }) { routes.append(r) }
        // Набор тот же, а темп у расписания свой (выбран в окне робота) — он и остаётся.
        if let i = routes.firstIndex(where: { $0.name == schedule.route.name }) { routes[i].takeTempo(of: schedule.route) }
        self.routes = routes
        _s = State(initialValue: schedule)
        _pick = State(initialValue: Pick(schedule, groups: groups, tags: tags, selected: selected))
        _showAdvanced = State(initialValue: customName || schedule.allowDirect)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Расписание прогрева").font(.title3.bold()).padding(.horizontal, 20).padding(.top, 16)
            Form {
                Picker("Что", selection: $pick.route) {
                    ForEach(routes, id: \.name) { r in Text(verbatim: "\(r.name) (\(r.urls.count))").tag(r.name) }
                }
                Picker("Кого", selection: $pick.target) {
                    Text("Все профили").tag(TargetKind.all)
                    if !groups.isEmpty || pick.target == .group { Text("Группу").tag(TargetKind.group) }
                    if !tags.isEmpty || pick.target == .tag { Text("Профили с тегом").tag(TargetKind.tag) }
                    Text("Отмеченные: \(pick.selected.count)").tag(TargetKind.selected)
                }
                if pick.target == .group {
                    Picker("Группа", selection: $pick.groupID) {
                        if pick.groupID == nil { Text("Выберите группу").tag(UUID?.none) }
                        ForEach(groups) { g in Text(g.name).tag(Optional(g.id)) }
                    }
                }
                if pick.target == .tag {
                    Picker("Тег", selection: $pick.tag) {
                        if pick.tag.isEmpty { Text("Выберите тег").tag("") }
                        ForEach(tags) { t in Text(t.name).tag(t.name) }
                    }
                }
                LabeledContent("Когда") {
                    HStack {
                        Picker("Повтор", selection: $pick.often) {
                            Text("Каждый день").tag(WhenKind.daily)
                            Text("Каждые N часов").tag(WhenKind.everyHours)
                            Text("По дням недели").tag(WhenKind.weekdays)
                        }
                        .labelsHidden().fixedSize()
                        if pick.often == .everyHours {
                            Stepper("\(pick.hours) ч", value: $pick.hours, in: 1...72).fixedSize()
                        } else {
                            DatePicker("Время", selection: $pick.time, displayedComponents: .hourAndMinute).labelsHidden()
                        }
                    }
                }
                if pick.often == .weekdays { weekdayButtons }
                Toggle("Включено", isOn: $s.enabled)
                DisclosureRow("Дополнительно", isExpanded: $showAdvanced) {
                    TextField("Название", text: $s.name, prompt: Text(autoName))
                    Toggle("Запускать и профили без прокси", isOn: $s.allowDirect)
                    // Две подписи — одной строкой раздела, без разделителя между ними.
                    VStack(alignment: .leading, spacing: 4) {
                        if s.allowDirect {
                            Text("Профили без прокси пойдут с IP этого Mac: сайты увидят его настоящий адрес.").font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("Профили без прокси пропускаются.").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Расписание работает, пока Kaban открыт.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            SheetButtons("Сохранить", ready: valid, cancel: { done(nil) }) { done(result()) }.padding(16)
        }
        .frame(width: 460)
    }

    private var weekdayButtons: some View {
        let cal = Calendar.current
        let order = (0..<7).map { (cal.firstWeekday - 1 + $0) % 7 + 1 }
        return HStack(spacing: 4) {
            ForEach(order, id: \.self) { d in
                let on = pick.days.contains(d)
                Button {
                    if on { pick.days.remove(d) } else { pick.days.insert(d) }
                } label: {
                    Text(cal.shortWeekdaySymbols[d - 1])
                        .frame(width: 34).padding(.vertical, 4)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor : Color.secondary.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(cal.weekdaySymbols[d - 1]))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private var valid: Bool {
        guard routes.contains(where: { $0.name == pick.route }) else { return false }
        switch pick.target {
        case .group: if pick.groupID == nil { return false }
        case .tag: if pick.tag.isEmpty { return false }
        case .selected: if pick.selected.isEmpty { return false }
        case .all: break
        }
        return pick.often != .weekdays || !pick.days.isEmpty
    }

    /// Название по умолчанию: «набор · когда».
    private var autoName: String { RobotSchedulePlanner.autoName(route: pick.route, when: currentWhen) }

    private var currentWhen: RobotScheduleWhen {
        let c = Calendar.current.dateComponents([.hour, .minute], from: pick.time)
        let h = c.hour ?? 10, m = c.minute ?? 0
        switch pick.often {
        case .daily: return .daily(hour: h, minute: m)
        case .everyHours: return .everyHours(pick.hours)
        case .weekdays: return .weekdays(days: pick.days.sorted(), hour: h, minute: m)
        }
    }

    private func result() -> RobotSchedule {
        var out = s
        let typed = s.name.trimmingCharacters(in: .whitespaces)
        // Название, которое человек не менял, следует за набором и временем.
        let untouched = !customName && (typed.isEmpty || typed == RobotSchedulePlanner.autoName(route: s.route.name, when: s.when))
        out.name = untouched || typed.isEmpty ? autoName : typed
        if let r = routes.first(where: { $0.name == pick.route }) { out.route = r }
        switch pick.target {
        case .all: out.target = .all
        case .group: out.target = pick.groupID.map { .group($0) } ?? .all
        case .tag: out.target = .tag(pick.tag)
        case .selected: out.target = .profiles(pick.selected)
        }
        out.when = currentWhen
        return out
    }
}
