import AppKit
import SwiftUI

/// Список шаблонов поверх пульта — один лист, без листов внутри (правка и переименование — на месте).
/// На пульте уже открыт другой лист (создание профиля) или пульта нет (тесты) — отдельным окном:
/// второй `beginSheet` встал бы в очередь и вылез только после закрытия первого.
@MainActor
enum ProfileTemplateSheets {
    /// Последний открытый лист (для тестов и снимков).
    private(set) static weak var lastWindow: NSWindow?

    static func present<V: View>(@ViewBuilder _ content: (_ close: @escaping () -> Void) -> V) {
        let hc = NSHostingController(rootView: AnyView(EmptyView()))
        let sheet = NSWindow(contentViewController: hc)
        let host = ControlCenter.window
        let close: () -> Void = { [weak host, weak sheet] in
            guard let sheet else { return }
            if let host, host.attachedSheet === sheet { host.endSheet(sheet) } else { sheet.close() }
        }
        hc.rootView = AnyView(content(close))
        lastWindow = sheet
        if let host, host.isVisible, host.attachedSheet == nil { host.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
    }

    /// «Шаблоны профилей…»: список, изменить, переименовать, удалить, по умолчанию.
    static func showManager() {
        ProfilesWindow.show()
        present { close in TemplatesManagerView(done: close) }
    }
}

/// Выбор шаблона в листах создания: «Без шаблона» и сохранённые шаблоны. Кнопка рядом открывает список шаблонов
/// всплывающим окном у кнопки — не вторым листом поверх листа создания.
struct TemplatePickerRow: View {
    @Binding var selection: UUID?
    /// Список шаблонов закрыли: выбранный шаблон могли поправить — номер прежний, а настройки уже другие.
    var onManaged: () -> Void = {}
    @State private var managing = false
    var body: some View {
        let list = BrowserApp.shared.templates.templates
        if !list.isEmpty {
            HStack {
                Picker("Шаблон", selection: $selection) {
                    Text("Без шаблона").tag(UUID?.none)
                    ForEach(list) { t in Text(t.isDefault ? String(localized: "\(t.name) (по умолчанию)") : t.name).tag(Optional(t.id)) }
                }
                Button { managing = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.hitBorderless(leading: 4))
                    .help("Шаблоны профилей: изменить, переименовать, удалить, выбрать по умолчанию")
                    .accessibilityLabel("Шаблоны профилей")
                    .popover(isPresented: $managing, arrowEdge: .trailing) {
                        TemplatesManagerView(compact: true) { managing = false }
                    }
            }
            .onChange(of: managing) { _, open in
                // Выбранный шаблон удалили в списке — выбор сбрасывается на «Без шаблона».
                if !open, let id = selection, BrowserApp.shared.templates.template(id) == nil { selection = nil }
                if !open { onManaged() }
            }
        }
    }
}

/// «Шаблон «…» сохранён · Переименовать» — после «Сохранить как шаблон» (шаблон уже записан, вопроса нет).
struct TemplateNotice: Identifiable, Equatable {
    let id = UUID()
    let templateID: UUID
    var name: String
}

/// Полоска в карточке профиля: шаблон сохранён, можно сразу переименовать на месте.
struct TemplateNoticeBar: View {
    @ObservedObject var model: ProfilesModel
    let notice: TemplateNotice
    @State private var renaming = false
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            if renaming {
                TextField("Название шаблона", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { renaming = false }
                Button("Готово", action: commit)
            } else {
                Text("«\(notice.name)» сохранён").lineLimit(2)
                Spacer(minLength: 4)
                Button("Переименовать") { name = notice.name; renaming = true; DispatchQueue.main.async { focused = true } }
                    .buttonStyle(.hitLink)
                Button { model.templateNotice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless)
                    .accessibilityLabel("Закрыть")
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.green.opacity(0.08))
        .accessibilityElement(children: .contain)
        .task(id: notice.id) {
            // Как тост: само уходит, если не начали переименовывать.
            try? await Task.sleep(for: .seconds(8))
            if !renaming, model.templateNotice?.id == notice.id { model.templateNotice = nil }
        }
    }

    private func commit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { BrowserApp.shared.templates.rename(notice.templateID, n) }
        renaming = false
        model.templateNotice = nil
    }
}

/// Короткое описание шаблона одной строкой: «Прокси: 🇩🇪 Германия · Отпечаток: Защита · Группа: Фарм».
@MainActor
enum TemplateSummary {
    static func line(_ s: TemplateSettings) -> String {
        var parts = [String(localized: "Прокси: \(s.proxy.shortTitle)")]
        let mode = s.fingerprint?.mode ?? .protect
        parts.append(String(localized: "Маскировка: \(mode.title)"))
        if let g = s.groupID, let name = ProfileListCache.shared.groupsByID[g]?.name { parts.append(String(localized: "Группа: \(name)")) }
        if !s.tags.isEmpty { parts.append(String(localized: "Теги: \(s.tags.joined(separator: ", "))")) }
        if !s.status.isEmpty { parts.append(ProfileStatusPreset.display(s.status)) }
        return parts.joined(separator: " · ")
    }

    /// Подсказка о прокси по правилу: сколько сейчас подходит.
    static func proxyHint(_ policy: TemplateProxyPolicy, need: Int) -> (text: String, warn: Bool)? {
        guard policy != .none else { return nil }
        let n = ProfileTemplateCreator.available(policy)
        if n == 0 { return (String(localized: "Подходящих свободных рабочих прокси нет — профили создадутся без прокси."), true) }
        if n < need { return (String(localized: "Подходящих свободных прокси: \(n) из \(need) — остальные профили создадутся без прокси."), true) }
        return (String(localized: "Подходящих свободных прокси: \(n). Каждому профилю — свой."), false)
    }
}

/// Лист «Сохранить как шаблон» / «Изменить шаблон».
struct TemplateEditorView: View {
    @State var template: ProfileTemplate
    let isNew: Bool
    /// С какого профиля снят шаблон (для подписи).
    var sourceName: String?
    let done: (ProfileTemplate?) -> Void
    @State private var tagsText = ""
    @State private var sitesText = ""
    @State private var loaded = false
    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "Сохранить как шаблон" : "Изменить шаблон").font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            if let sourceName {
                Text("Настройки профиля «\(sourceName)» для новых профилей.").font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.top, 2)
            }
            Form {
                Section {
                    TextField("Название шаблона", text: $template.name)
                    Toggle("Шаблон по умолчанию для новых профилей", isOn: $template.isDefault)
                }
                Section("Что получат новые профили") {
                    LabeledContent("Значок и цвет") { ProfileBadgePicker(icon: $template.settings.icon, color: $template.settings.color) }
                    groupPicker($template.settings.groupID)
                    TextField("Теги", text: $tagsText, prompt: Text("через запятую"))
                    Picker("Этап", selection: $template.settings.status) {
                        Text("Без этапа").tag("")
                        ForEach(ProfileStages.all.map(\.title), id: \.self) { Text($0).tag($0) }
                        if !template.settings.status.isEmpty, !ProfileStages.all.contains(where: { $0.title == template.settings.status }) {
                            Text(template.settings.status).tag(template.settings.status)
                        }
                    }
                    TextField("Заметка", text: $template.settings.note, prompt: Text("необязательно"), axis: .vertical).lineLimit(2...4)
                    ProfileSitesField(text: $sitesText)
                }
                Section {
                    Picker(ProxyWords.single, selection: $template.settings.proxy) {
                        ForEach(policyChoices, id: \.self) { Text($0.title).tag($0) }
                    }
                    if let hint = TemplateSummary.proxyHint(template.settings.proxy, need: 1) {
                        Label(hint.text, systemImage: hint.warn ? "exclamationmark.triangle" : "checkmark.circle")
                            .font(.caption).foregroundStyle(hint.warn ? Color.orange : Color.secondary)
                    }
                } header: {
                    Text(ProxyWords.single)
                } footer: {
                    Text("Конкретный прокси в шаблон не входит: один прокси нельзя давать двум профилям. Каждый новый профиль получит свой свободный прокси.").font(.caption)
                }
                Section("Устройство") {
                    Picker("Режим", selection: fpMode) { ForEach(fpModes, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented)
                    Text("Маскировка у каждого нового профиля своя. Часовой пояс и место возьмём из его прокси.").font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    DisclosureRow("Дополнительно", isExpanded: $more) { advanced }
                }
                Section {
                    Label("Не входят: куки и входы на сайты, пароли, конкретный прокси.", systemImage: "lock.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Отмена") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Сохранить шаблон" : "Сохранить") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(template.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 540, height: 660)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            tagsText = template.settings.tags.joined(separator: ", ")
            sitesText = ProfileSites.text(template.settings.sites)
        }
    }

    /// Редкое — свёрнуто, как в карточке профиля.
    @ViewBuilder private var advanced: some View {
        TextField("Стартовая страница", text: $template.settings.startURL, prompt: Text("пусто — стартовая Kaban"))
        Toggle(TrafficSaverWords.toggle, isOn: $template.settings.saveTraffic).help(TrafficSaverWords.hint)
        Group {
                    if fpMode.wrappedValue != .real {
                        Toggle("Каждому профилю — своя модель Mac", isOn: $template.settings.newDevice)
                        if !template.settings.newDevice {
                            Picker("Модель Mac", selection: fpModel) {
                                ForEach(MacModel.table) { m in Text("\(m.title) · \(m.width)×\(m.height)").tag(m.id) }
                                if MacModel.find(fpModel.wrappedValue) == nil { Text("Свой экран").tag(fpModel.wrappedValue) }
                            }
                        }
                        TextField("Язык для скриптов", text: fpString(\.language), prompt: Text("как в macOS"))
                        Toggle("Маскировать рисунки", isOn: fpBool(\.noiseCanvas))
                        Toggle("Маскировать звук", isOn: fpBool(\.noiseAudio))
                        Toggle("Маскировать 3D-графику", isOn: fpBool(\.noiseWebGL))
                    }
        }
        Group {
            Text("Защита от утечек").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            Toggle("Звонки из браузера — не выдавать настоящий адрес", isOn: $template.settings.leak.blockWebRTC)
            Toggle("Убирать подсказки DNS", isOn: $template.settings.leak.stripDNSPrefetch)
            Toggle("Отключить WebTransport", isOn: $template.settings.leak.blockWebTransport)
            Toggle("Не входить на сайты по ключу доступа (Touch ID)", isOn: $template.settings.leak.blockWebAuthn)
        }
    }

    /// Как в карточке: «Защита» и «Настоящий»; «Свой» — только если шаблон снят с профиля в этом режиме.
    private var fpModes: [FingerprintMode] { fp.mode == .custom ? [.protect, .real, .custom] : [.protect, .real] }

    private func save() {
        var t = template
        t.settings.tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        t.settings.sites = ProfileSites.parse(sitesText).urls
        done(BrowserApp.shared.templates.save(t))
    }

    /// «Без прокси», «Свободный рабочий» и страны сохранённых прокси (и страна шаблона, даже если таких прокси сейчас нет).
    private var policyChoices: [TemplateProxyPolicy] {
        var codes = BrowserApp.shared.proxies.proxies.map { $0.lastCountryCode.uppercased() }.filter { $0.count == 2 }
        if case .country(let c) = template.settings.proxy { codes.append(c) }
        let unique = Array(Set(codes)).sorted { TemplateProxyPolicy.countryName($0) < TemplateProxyPolicy.countryName($1) }
        return [.none, .freeWorking] + unique.map { .country($0) }
    }

    private var fp: FingerprintConfig { template.settings.fingerprint ?? ProfileTemplateLogic.shownDevice }

    private func setFP(_ change: (inout FingerprintConfig) -> Void) {
        var c = fp
        change(&c)
        c.seed = 0
        template.settings.fingerprint = c
    }

    private var fpMode: Binding<FingerprintMode> { Binding(get: { fp.mode }, set: { v in setFP { $0.mode = v } }) }
    private var fpModel: Binding<String> {
        Binding(get: { fp.modelID }, set: { id in if let m = MacModel.find(id) { setFP { $0.apply(model: m) } } })
    }
    private func fpBool(_ kp: WritableKeyPath<FingerprintConfig, Bool>) -> Binding<Bool> {
        Binding(get: { fp[keyPath: kp] }, set: { v in setFP { $0[keyPath: kp] = v } })
    }
    private func fpString(_ kp: WritableKeyPath<FingerprintConfig, String>) -> Binding<String> {
        Binding(get: { fp[keyPath: kp] }, set: { v in setFP { $0[keyPath: kp] = v.trimmingCharacters(in: .whitespaces) } })
    }
}

/// Список шаблонов: изменить, переименовать, удалить, «по умолчанию». Правка шаблона открывается на месте списка,
/// переименование — прямо в строке: никаких листов внутри листа.
struct TemplatesManagerView: View {
    /// Всплывающее окно у выбора шаблона (меньше места).
    var compact = false
    let done: () -> Void
    @State private var list: [ProfileTemplate] = BrowserApp.shared.templates.templates
    @State private var selection: UUID?
    @State private var editing: ProfileTemplate?
    @State private var renaming: ProfileTemplate?
    @State private var newName = ""

    var body: some View {
        let store = BrowserApp.shared.templates
        Group {
            if let t = editing {
                TemplateEditorView(template: t, isNew: store.template(t.id) == nil) { _ in editing = nil; refresh() }
            } else {
                listBody
            }
        }
    }

    private var listBody: some View {
        let store = BrowserApp.shared.templates
        return VStack(alignment: .leading, spacing: 0) {
            Text("Шаблоны профилей").font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            Text("Готовые наборы настроек для новых профилей: «Сохранить как шаблон» в меню «…» карточки профиля.")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 2)
            Group {
                if list.isEmpty {
                    ContentUnavailableView {
                        Label("Шаблонов нет", systemImage: "doc.on.doc")
                    } description: {
                        Text("Выберите профиль → меню «…» в карточке или правый щелчок по строке → «Сохранить как шаблон».")
                    } actions: {
                        Button("Новый шаблон") { editing = ProfileTemplate(name: store.freeName("")) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selection) {
                        ForEach(list) { t in
                            row(t).tag(t.id)
                                .contextMenu { menu(t) }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .padding(.top, 10)
            HStack {
                Button { editing = ProfileTemplate(name: store.freeName("")) } label: { Label("Новый шаблон", systemImage: "plus") }
                if let t = list.first(where: { $0.id == selection }) {
                    Button("Изменить…") { editing = t }
                    Button("Переименовать") { newName = t.name; renaming = t }
                    Button(t.isDefault ? "Убрать «по умолчанию»" : "По умолчанию") { store.setDefault(t.isDefault ? nil : t.id); refresh() }
                    Button("Удалить", role: .destructive) { delete(t) }
                }
                Spacer()
                Button("Готово") { done() }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .padding(16)
        }
        .frame(width: compact ? 500 : 600, height: compact ? 380 : 440)
    }

    /// Удалить сразу, без вопроса: «Шаблон удалён · Вернуть» и ⌘Z (профили по шаблону не меняются).
    private func delete(_ t: ProfileTemplate) {
        ProfileTemplateStore.deleteWithUndo(t.id) { refresh() }
        selection = nil
        refresh()   // удалённая строка уходит из списка сразу, а не после закрытия окна
    }

    /// Переименование в строке: Ввод — сохранить, Esc — отменить.
    private func commitRename() {
        if let t = renaming { BrowserApp.shared.templates.rename(t.id, newName) }
        renaming = nil
        refresh()
    }

    private func refresh() { list = BrowserApp.shared.templates.templates }

    private func row(_ t: ProfileTemplate) -> some View {
        HStack(spacing: 10) {
            Text(t.settings.icon.isEmpty ? "🐗" : t.settings.icon).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if renaming?.id == t.id {
                        TextField("Название шаблона", text: $newName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(commitRename)
                            .onExitCommand { renaming = nil }
                    } else {
                        Text(t.name).fontWeight(.medium)
                    }
                    if t.isDefault {
                        Text("по умолчанию").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    }
                }
                Text(TemplateSummary.line(t.settings)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func menu(_ t: ProfileTemplate) -> some View {
        let store = BrowserApp.shared.templates
        Button("Изменить…") { editing = t }
        Button("Переименовать") { newName = t.name; renaming = t }
        Button(t.isDefault ? "Убрать «по умолчанию»" : "По умолчанию") { store.setDefault(t.isDefault ? nil : t.id); refresh() }
        Divider()
        Button("Удалить", role: .destructive) { delete(t) }
    }
}
