// Лист «Новый профиль» и поле прокси с кнопкой «Вставить».
import AppKit
import SwiftUI

/// Поле «Прокси» с кнопкой «Вставить»: буфер читается только по нажатию. Список из нескольких строк
/// в поле не кладётся — о нём сообщается через `onList` (предложим «Создать несколько»).
struct ProxyLineField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}
    var onList: (String) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 6) {
            TextField("Прокси", text: $text, prompt: Text("вставьте строку прокси"))
                .labelsHidden()
                .focused(focus)
                .onSubmit(onSubmit)
                .accessibilityLabel(Text("Прокси"))
            Button("Вставить") { paste() }
                .help("Вставить строку прокси из буфера обмена")
        }
    }

    /// Что делать со вставленным текстом: одна строка — в поле, несколько строк прокси — предложить пачку.
    enum Paste: Equatable { case nothing, line(String), list(String) }

    static func paste(_ raw: String?) -> Paste {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return .nothing }
        if ProfileCreator.proxyLineCount(s) >= 2 { return .list(s) }
        return .line(ProfileBatchCreator.pastedLines(s).first ?? s)
    }

    private func paste() {
        switch Self.paste(ProfileCreator.readClipboard()) {
        case .nothing: break
        case .line(let l): text = l
        case .list(let l): onList(l)
        }
    }

    /// Строка под полем: что распознано или что не так.
    struct Status: View {
        let text: String
        var body: some View {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                let parsed = ProxyParser.parse(t)
                Label(parsed.map { "\($0.proto.title) \($0.host):\($0.port)" } ?? String(localized: "Строка не похожа на прокси — пример: 1.2.3.4:8000:логин:пароль"),
                      systemImage: parsed == nil ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.caption).foregroundStyle(parsed == nil ? Color.orange : Color.secondary)
            }
        }
    }
}

/// ⌥ зажата — главная кнопка листа меняет «Создать и открыть» на «Создать» (как пункты меню на Mac).
struct OptionKeyWatcher: ViewModifier {
    @Binding var down: Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
                    down = e.modifierFlags.contains(.option)
                    return e
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

/// Лист «Новый профиль»: сначала название, цвет и группа, ниже — необязательный раздел «Прокси» (поле с кнопкой
/// «Вставить»; сохранённые прокси — строкой «или из списка», только когда они есть). Курсор — в «Прокси», если прокси
/// в базе уже есть. Две кнопки — «Отмена» и «Создать и открыть» (с ⌥ — «Создать» без открытия). «Дополнительно…» — полная форма.
struct ProfileCreateSheet: View {
    @ObservedObject var model: ProfilesModel
    /// Пустое поле — имя само: «Профиль N» или по группе («Клиент 3»); какое выйдет — видно серым в самом поле.
    @State private var name = ""
    @State private var proxyLine = ""
    @State private var proxyID: UUID?
    @State private var groupID: UUID?
    /// Цвет, выбранный в листе; nil — человек его не трогал: цвет по шаблону или очередной по кругу (`shownColor`).
    @State private var color: ProfileColor?
    @State private var advanced = false
    @State private var busy = false
    @State private var problem: String?
    @State private var list: String?
    @State private var optionDown = false
    @State private var full = Profile(name: "")
    /// Шаблон (Kaban/Profiles/Templates): по умолчанию — шаблон по умолчанию, если он есть.
    @State private var templateID: UUID? = BrowserApp.shared.templates.defaultTemplate?.id
    @FocusState private var proxyFocused: Bool
    @FocusState private var nameFocused: Bool

    /// Предложение «Создать профили: N…» после правки поля прокси: несколько строк — новый список; одна строка —
    /// прежний список устарел, предложения нет; поле очистили — предложение прежнее (список вставляли кнопкой).
    static func listOffer(afterLine line: String, current: String?) -> String? {
        if ProfileCreator.proxyLineCount(line) >= 2 { return line }
        return line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? current : nil
    }

    /// Группа после смены шаблона: у шаблона своя; «Без шаблона» — группа прежнего шаблона, которую человек не менял,
    /// уходит (остаётся группа раздела `base`), выбранная руками остаётся.
    static func group(after new: ProfileTemplate?, before old: ProfileTemplate?, current: UUID?, base: UUID?) -> UUID? {
        if let new { return new.settings.groupID }
        return current == old?.settings.groupID ? base : current
    }

    /// Куда поставить курсор при открытии листа: в «Название», пока в базе нет ни одного прокси.
    static func focusName(savedProxies: Int) -> Bool { savedProxies == 0 }

    var body: some View {
        if advanced {
            ProfileEditor(profile: full, tags: advancedTags) { created in finish(created) }
        } else {
            short
        }
    }

    private var tagsForSection: String { if case .tag(let t) = model.section { return t }; return "" }
    private var template: ProfileTemplate? { BrowserApp.shared.templates.template(templateID) }
    private var advancedTags: String { ((template?.settings.tags ?? []) + (tagsForSection.isEmpty ? [] : [tagsForSection])).joined(separator: ", ") }
    private var lineParsed: ProxyParser.Parsed? { ProxyParser.parse(proxyLine.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var canCreate: Bool { !busy && (proxyLine.trimmingCharacters(in: .whitespaces).isEmpty || lineParsed != nil) }

    /// Название листа и заголовок раздела прокси: профиль не выглядит требующим прокси.
    static var title: String { String(localized: "Новый профиль") }
    static var proxySection: String { String(localized: "Прокси — необязательно") }

    /// Цвет, который получит профиль, если кружки не трогать: по шаблону, без шаблона — очередной по кругу.
    static func usualColor(_ template: ProfileTemplate?) -> ProfileColor { template?.settings.color ?? ProfileCreator.nextColor() }
    private var shownColor: ProfileColor { color ?? Self.usualColor(template) }

    /// Подпись главной кнопки.
    static func mainTitle(option: Bool, failed: Bool) -> String {
        if option { return String(localized: "Создать") }
        // Прокси не ответил: профиль создать можно (прокси оживёт или его поправят), открыть — нет.
        return failed ? String(localized: "Создать без открытия") : String(localized: "Создать и открыть")
    }

    private var short: some View {
        let app = BrowserApp.shared
        return VStack(alignment: .leading, spacing: 0) {
            Text(Self.title).sheetTitle().padding([.horizontal, .top], 20)
            Text("Отдельный браузер: свои входы на сайты, куки и история.").font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.top, 2)
            Form {
                TemplatePickerRow(selection: $templateID)
                    .onChange(of: templateID) { old, _ in
                        groupID = Self.group(after: template, before: BrowserApp.shared.templates.template(old), current: groupID, base: model.currentGroup)
                    }
                TextField("Название", text: $name, prompt: Text(verbatim: ProfileCreator.autoName(groupID: groupID)))
                    .focused($nameFocused)
                    .help("Оставьте пустым — имя появится само: «Профиль N» или по группе")
                LabeledContent("Цвет") {
                    ProfileColorDots(color: Binding(get: { shownColor }, set: { color = $0 }))
                }
                if !ProfileListCache.shared.groups.isEmpty {
                    groupPicker($groupID)
                }
                Section {
                    LabeledContent("Прокси") {
                        ProxyLineField(text: $proxyLine, focus: $proxyFocused, onSubmit: submit) { list = $0 }
                    }
                    .onChange(of: proxyLine) { _, v in
                        if !v.isEmpty { proxyID = nil }
                        problem = nil
                        list = Self.listOffer(afterLine: v, current: list)
                    }
                    ProxyLineField.Status(text: proxyLine)
                    if let list { listOffer(list) }
                    if !app.proxies.proxies.isEmpty {
                        let used = ProxyUsage.profilesByProxy()
                        Picker("или из списка", selection: $proxyID) {
                            Text(template.map { $0.settings.proxy == .none ? String(localized: "Не выбран") : String(localized: "По шаблону: \($0.settings.proxy.shortTitle)") }
                                 ?? String(localized: "Не выбран")).tag(UUID?.none)
                            ForEach(app.proxies.proxies) { px in
                                let n = used[px.id]?.count ?? 0
                                Text("\(px.flag) \(px.display)\(n == 0 ? String(localized: " · свободен") : String(localized: " · в профилях: \(n)"))").tag(Optional(px.id))
                            }
                        }
                        .onChange(of: proxyID) { _, v in if v != nil { proxyLine = ""; list = nil }; problem = nil }
                        // Выбранный прокси уже стоит у другого профиля — предупреждение и «Взять свободный».
                        ProxyShareLine(profileID: nil, selection: $proxyID)
                    }
                } header: {
                    Text(Self.proxySection)
                } footer: {
                    VStack(alignment: .leading, spacing: 3) {
                        if let t = template, proxyID == nil, proxyLine.isEmpty, let hint = TemplateSummary.proxyHint(t.settings.proxy, need: 1) {
                            Label(hint.text, systemImage: hint.warn ? "exclamationmark.triangle" : "checkmark.circle")
                                .foregroundStyle(hint.warn ? Color.orange : Color.secondary)
                        }
                        // Прокси можно пропустить — об этом сказано, пока поле пустое и из списка ничего не выбрано.
                        Text(proxyLine.isEmpty && proxyID == nil
                             ? String(localized: "Необязательно. Без прокси сайты видят ваш обычный адрес; добавить прокси можно позже в карточке профиля.")
                             : String(localized: "Часовой пояс и место подберутся под прокси сами."))
                    }
                    .font(.caption)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
            }
            .formStyle(.grouped)
            .disabled(busy)
            HStack {
                Button("Дополнительно…") { openAdvanced() }
                    .buttonStyle(.hitLink)
                    .disabled(busy)   // идёт проверка прокси: уйти в полную форму нельзя — прежнее создание закрыло бы её
                    .help("Полная форма: значок, цвет, защита, устройство")
                Spacer()
                if busy { ProgressView().controlSize(.small); Text("Проверяем прокси…").font(.caption).foregroundStyle(.secondary) }
                Button("Отмена") { finish(nil) }.keyboardShortcut(.cancelAction)
                // ⌥↩ — создать без открытия окна.
                Button("Создать") { Task { await create(open: false) } }
                    .keyboardShortcut(.return, modifiers: .option)
                    .disabled(!canCreate)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                // ⌘↩ — «создать и открыть» из любого поля листа.
                Button("Создать и открыть") { Task { await create(open: true) } }
                    .keyboardShortcut(ProfileCreateKeys.createAndOpen)
                    .disabled(!canCreate)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                Button(Self.mainTitle(option: optionDown, failed: problem != nil)) {
                    let open = !NSEvent.modifierFlags.contains(.option)
                    Task { await create(open: open) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
                .help("Создать и открыть — ⌘↩ из любого поля. С ⌥ — создать, не открывая окно (⌥↩)")
            }
            .padding(16)
        }
        .frame(width: 520)
        .modifier(OptionKeyWatcher(down: $optionDown))
        .onDisappear { ProfileCreateTicket.void() }
        .onAppear {
            groupID = model.currentGroup ?? template?.settings.groupID
            // Прокси в базе нет — человек, скорее всего, создаёт профиль без прокси: курсор в «Название».
            // Прокси есть — как раньше: вставил строку прокси и нажал Ввод.
            let toName = Self.focusName(savedProxies: BrowserApp.shared.proxies.proxies.count)
            DispatchQueue.main.async { if toName { nameFocused = true } else { proxyFocused = true } }
        }
    }

    private func listOffer(_ text: String) -> some View {
        let n = ProfileCreator.proxyLineCount(text)
        return HStack {
            Label("В списке прокси: \(n)", systemImage: "list.bullet").font(.callout)
            Spacer()
            Button("Создать профили: \(n)…") {
                let group = groupID, chosen = templateID
                finish(nil)
                DispatchQueue.main.async { ProfileBatchCreator.show(groupID: group, pasted: text, template: .some(chosen)) }
            }
        }
    }

    private func submit() { if canCreate { Task { await create(open: true) } } }

    private func openAdvanced() {
        let n = ProfileCreator.resolvedName(name, groupID: groupID)
        var p = Profile(name: n)
        if let t = template {
            let pick = ProfileTemplateCreator.proxies(for: t.settings.proxy, count: 1).first ?? nil
            p = ProfileTemplateLogic.makeProfile(name: n, settings: t.settings, proxy: BrowserApp.shared.proxies.proxy(pick),
                                                 closed: pick == nil && t.settings.proxy != .none, sortOrder: 0)
        }
        p.groupID = groupID
        if let color { p.color = color }
        p.proxyID = ProfileCreator.proxy(fromLine: proxyLine)?.id ?? proxyID ?? p.proxyID
        if p.proxyID == nil, !proxyLine.trimmingCharacters(in: .whitespaces).isEmpty { p.netMode = .proxy }   // строка не разобралась
        // Без шаблона отпечаток ещё пуст, а пустой редактор отпечатка считает «Настоящим» — профиль ушёл бы без защиты.
        if p.fingerprintJSON.isEmpty {
            let px = BrowserApp.shared.proxies.proxy(p.proxyID)
            p.giveDevice(proxy: px)
        }
        if let t = template { ProfileSites.shared.setDraft(p.id, t.settings.sites) }
        if template?.settings.saveTraffic == true { ProfileEditor.trafficForNew.insert(p.id) }
        full = p
        advanced = true
    }

    private func create(open: Bool) async {
        guard canCreate else { return }
        busy = true
        let ticket = ProfileCreateTicket.take()
        let outcome = await ProfileCreator.createChecked(
            name: name, line: proxyLine, savedProxyID: proxyID, groupID: groupID, template: template,
            sectionTags: tagsForSection.isEmpty ? [] : [tagsForSection], force: problem != nil, open: open,
            stillWanted: { model.creating && ProfileCreateTicket.valid(ticket) })   // пока проверяли, нажали «Отмена» — ничего не создаём
        guard ProfileCreateTicket.valid(ticket) else { return }   // этот лист уже закрыли: чужой лист не трогаем
        busy = false
        switch outcome {
        case .created(let id):
            // Цвет выбрали в листе — он главнее цвета по шаблону и «очередного по кругу».
            if let color, BrowserApp.shared.profiles.profile(id)?.color != color { BrowserApp.shared.profiles.update(id) { $0.color = color } }
            finish(id)
        case .proxyFailed(let e): problem = ProfileCreator.proxyProblem(e)   // второй щелчок — «Создать без открытия»
        case .cancelled: break
        case .notSaved: problem = ProfileCreator.notSavedProblem
        }
    }

    private func finish(_ id: UUID?) {
        ProfileCreateTicket.void()
        model.creating = false
        guard let id else { return }
        if model.section == .running || model.section == .archived { model.section = .all }
        model.focus(id)
    }
}

/// Номер идущего создания из листа «Новый профиль». Флаг «лист открыт» у пульта общий: лист закрыли и тут же открыли
/// новый — прежняя проверка прокси увидела бы «открыт» и создала профиль, закрыв чужой лист. Номер гасится при
/// закрытии листа, и прежнее создание узнаёт, что оно уже не нужно.
@MainActor
enum ProfileCreateTicket {
    private static var current = 0
    static func take() -> Int { current += 1; return current }
    static func void() { current += 1 }
    static func valid(_ ticket: Int) -> Bool { ticket == current }
}

/// Кружки цвета профиля — те же, что в полной форме, одной строкой.
struct ProfileColorDots: View {
    @Binding var color: ProfileColor

    var body: some View {
        HStack(spacing: 7) {
            ForEach(ProfileColor.allCases, id: \.self) { c in
                Button { color = c } label: {
                    Circle().fill(Color(nsColor: ProfileColorPalette.color(c)))
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(c == color ? 0.85 : 0), lineWidth: 2).padding(-3))
                }
                .buttonStyle(.hitPlain)
                .accessibilityLabel(Text(c.title))
                .accessibilityAddTraits(c == color ? .isSelected : [])
                .help(c.title)
            }
        }
        .padding(.vertical, 3)
    }
}
