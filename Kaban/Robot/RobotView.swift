import AppKit
import SwiftUI

/// Раздел «Прогрев» пульта. Собран из отдельных частей, у каждой своя граница:
/// — `RobotProfilesColumn` — для кого: список профилей с галочками, группа или тег;
/// — `RobotRouteSection` — маршрут: какие сайты (готовый или свой список) и темп;
/// — `RobotLaunchSection` — ручной запуск: кнопка «Запустить», оценка времени, вопрос «напрямую»;
/// — `RobotScheduleSection` (`RobotScheduleView.swift`) — расписание;
/// — `RobotRunsPanel` (`RobotRunViews.swift`) — журнал: очередь запусков.
struct RobotView: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue

    var body: some View {
        VStack(spacing: 0) {
            RobotIntroLine(queue: queue)   // что такое прогрев — пока им не пользовались; иначе строки нет
            // Пустая очередь — одна строка: место нужнее списку профилей и кнопке «Запустить».
            let hasRuns = !queue.runs.isEmpty
            if hasRuns {
                VSplitView {
                    columns
                    RobotRunsPanel(model: model, queue: queue)
                        .frame(minHeight: hasRuns ? 150 : nil, idealHeight: hasRuns ? 220 : nil, maxHeight: hasRuns ? .infinity : nil)
                }
            } else {
                // Очередь пуста — двигать границу нечем: строка очереди стоит под колонками без системного разделителя
                // (он стоил входу в раздел заметного времени, замер H7).
                columns
                Divider()
                RobotRunsPanel(model: model, queue: queue)
            }
        }
        .paneTop(.robot, Self.top(model))
        .onAppear { model.refreshOrganizer() }
        .onReceive(NotificationCenter.default.publisher(for: .kabanProfilesChanged)) { _ in model.refreshOrganizer() }
    }

    private var columns: some View {
        HStack(spacing: 0) {
            RobotProfilesColumn(model: model, queue: queue).frame(minWidth: 240, idealWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            setup.frame(minWidth: 320, idealWidth: 380, maxWidth: 460, maxHeight: .infinity)
        }
        .frame(minHeight: 280, idealHeight: 380, maxHeight: .infinity)
    }

    /// Что «Прогрев» кладёт в строку окна: только поиск профиля. Создавать здесь нечего.
    static func top(_ model: RobotSetupModel) -> PaneTop {
        PaneTop(search: .init(Binding(get: { model.query }, set: { model.query = $0 }), prompt: String(localized: "Найти профиль")))
    }

    private var setup: some View {
        let presets = queue.presets()
        return Form {
            RobotRouteSection(model: model, queue: queue, presets: presets)
            RobotLaunchSection(model: model, queue: queue, presets: presets)
            RobotScheduleSection(model: model, queue: queue)
        }.formStyle(.grouped)
    }

    /// Сочетание кнопки «Запустить»: ⌘Ввод, а не просто Ввод.
    static let runShortcut = KeyboardShortcut(.return, modifiers: .command)

    /// Вопрос про запуск без прокси. Главная кнопка (Ввод) — «Отмена»: случайное нажатие не пустит профили с настоящего IP.
    static func directAlert(direct: Int, total: Int) -> NSAlert {
        let a = NSAlert(total == direct
            ? String(localized: "Профили пойдут с вашего IP: \(direct). Продолжить?")
            : String(localized: "С вашего IP пойдут профили: \(direct) из \(total). Продолжить?"),
            String(localized: "У них нет прокси: сайты увидят настоящий адрес этого Mac. Назначьте прокси, если профили должны выглядеть как разные люди."),
            buttons: [String(localized: "Запустить"), String(localized: "Отмена")])
        a.buttons[0].keyEquivalent = ""
        a.buttons[1].keyEquivalent = "\r"
        return a
    }
}

// MARK: - Что такое прогрев (пока им не пользовались)

/// Одна строка над формой раздела: что делает прогрев и нужен ли он. Видна, пока не было ни одного запуска
/// и её не закрыли крестиком; после первого запуска больше не появляется.
struct RobotIntroLine: View {
    @ObservedObject var queue: RobotQueue
    @AppStorage(RobotIntroLine.key) private var done = false

    static let key = "robot.intro.done"
    static var text: String {
        String(localized: "Прогрев: Kaban сам походит профилем по обычным сайтам, чтобы у нового профиля появились куки и история. Для работы со своими аккаунтами он не обязателен.")
    }

    /// Показывать ли: «показываться ли» решается при отрисовке (строка бывает пустой — см. `NoticeTick`).
    static func shouldShow(done: Bool, runs: Int) -> Bool { !done && runs == 0 }

    var body: some View {
        if Self.shouldShow(done: done, runs: queue.runs.count) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "wand.and.stars").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(Self.text).font(.callout).summaryLineText()
                    Spacer(minLength: 8)
                    Button { done = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless).help("Больше не показывать")
                        .accessibilityLabel("Больше не показывать")
                }
                .barStrip()
                Divider()
            }
        } else if !done, !queue.runs.isEmpty {
            // Прогрев запустили — объяснение больше не нужно. Запись откладывается: менять состояние при отрисовке нельзя.
            let _ = DispatchQueue.main.async { UserDefaults.standard.set(true, forKey: Self.key) }
        }
    }
}

// MARK: - Для кого: список профилей

/// Левая колонка раздела: профили с галочками, выбор группы или тега, «Выбрать все / Снять».
struct RobotProfilesColumn: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue

    /// «Все профили / Группа ▸ / Тег ▸» над списком: так прогон по группе — два щелчка, а не 50 галочек.
    private var scopePicker: some View {
        Picker("Показать", selection: $model.scope) {
            Text("Все профили").tag(RobotScope.all)
            if !model.groups.isEmpty {
                Section("Группы") {
                    ForEach(model.groups) { g in Text(verbatim: "📁 \(g.name)").tag(RobotScope.group(g.id)) }
                }
            }
            if !model.tags.isEmpty {
                Section("Теги") {
                    ForEach(model.tags) { t in Text(verbatim: "# \(t.name)").tag(RobotScope.tag(t.name)) }
                }
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Показать профили одной группы или с одним тегом")
        .accessibilityLabel(Text("Показать профили"))
    }

    var body: some View {
        let app = BrowserApp.shared
        let _ = model.noteListDrawn()
        let list = model.visibleProfiles
        // «Профилей нет» — только когда список пуст: тысячи профилей ради одного числа не перебираем.
        let noProfiles = list.isEmpty && !app.profiles.profiles.contains { $0.state == .active }
        let personal = app.defaultProfile.id
        let selectedCount = model.runnable.count
        let hidden = model.hiddenSelectedCount
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Профили").font(.headline)
                Spacer()
                Text("Выбрано: \(selectedCount)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            // Поиск профиля — в панели окна справа (как в «Профилях»), здесь только выбор группы или тега.
            HStack(spacing: 8) {
                if !model.groups.isEmpty || !model.tags.isEmpty { scopePicker }
                Button(model.scope == .all || list.isEmpty ? String(localized: "Выбрать все") : String(localized: "Выбрать показанные: \(list.count)")) {
                    model.selected.formUnion(list.map(\.id))
                }.disabled(list.isEmpty)
                Button("Снять") { model.selected.subtract(list.map(\.id)) }.disabled(selectedCount == 0)
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.bottom, 6)
            if hidden > 0 {
                Text("Ещё отмечено, но скрыто фильтром: \(hidden) — их не прогреем.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider()
            if noProfiles {
                EmptyPane("Профилей нет", "person.2", "Для прогрева нужен хотя бы один профиль.") {
                    Button("Новый профиль с прокси…") { ProfileCreator.show() }
                }
            } else if list.isEmpty {
                EmptyPane("Здесь профилей нет", "person.2", query: model.query) { Button("Показать все профили") { model.scope = .all } }
            } else {
                // Ленивый столбец, а не `List`: тот при показе перебирает все строки (на 5000 профилей список один стоил
                // 150 мс работы против 72), а здесь строятся только видимые.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(list) { p in
                            VStack(spacing: 0) {
                                Toggle(isOn: Binding(get: { model.selected.contains(p.id) },
                                                     set: { on in if on { model.selected.insert(p.id) } else { model.selected.remove(p.id) } })) {
                                    HStack(spacing: 6) {
                                        ProfileIconTile(icon: p.icon, color: p.color)
                                        Text(verbatim: p.name).lineLimit(1)
                                        if queue.isBusy(p.id) {
                                            Image(systemName: "figure.walk").foregroundStyle(.secondary).help("Уже в очереди прогрева")
                                        }
                                        Spacer(minLength: 4)
                                        RobotProxyBadge(proxy: app.proxies.proxy(p.proxyID), direct: p.id == personal)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .padding(.horizontal, 12).padding(.vertical, 4)
                                Divider().padding(.leading, 36).padding(.trailing, 12)
                            }
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
    }
}

// MARK: - Маршрут: какие сайты и темп

/// «Маршрут»: готовый или свой список сайтов, сохранение и удаление списка, темп и точные числа под «Дополнительно».
struct RobotRouteSection: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue
    let presets: [RobotPreset]

    var body: some View {
        Section {
            Picker("Какие сайты", selection: Binding(get: { model.presetID }, set: { model.presetID = $0; model.presetAuto = false })) {
                ForEach(presets) { p in Text(p.name).tag(Optional(p.id)) }
                Text("Свой список").tag(UUID?.none)
            }
            if model.presetID == nil {
                TextEditor(text: $model.customText).font(.system(.callout, design: .monospaced)).frame(minHeight: 70)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                Button("Сохранить список сайтов…") {
                    // Название — во всплывающем поле у кнопки, а не окном-вопросом на всю программу.
                    InlinePrompt.show(title: String(localized: "Название списка"), placeholder: String(localized: "Название")) { [model, queue] n in
                        guard var p = model.presetToSave(from: presets) else { return }
                        p.id = UUID(); p.name = n; queue.savePreset(p); model.presetID = p.id
                    }
                }
            } else if let p = presets.first(where: { $0.id == model.presetID }) {
                if model.presetAuto, p.builtin { Text("Подобран по стране прокси отмеченных профилей.").font(.caption).foregroundStyle(.secondary) }
                if !p.builtin { Button("Удалить список", role: .destructive) { queue.deletePreset(p.id); model.presetID = RobotPreset.builtins.first?.id } }
            }
            // Подпись и переключатель — одним блоком на всю ширину: в узкой колонке форма ставила переключатель
            // отдельной строкой со сдвигом вправо.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { Text("Темп"); Spacer(minLength: 8); tempoPicker }
                VStack(alignment: .leading, spacing: 6) { Text("Темп"); tempoPicker }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let base = model.basePreset(from: presets) { timingDetails(base) }
        } header: {
            HStack {
                Text("Прогрев")
                Spacer()
                // Строка сверху закрывается навсегда, а объяснение остаётся здесь.
                HowItWorksButton(steps: RobotLaunchSection.howTo, note: String(localized: "Для работы со своими аккаунтами прогрев не обязателен."))
                    .font(.callout)
            }
        }
    }

    /// Точные числа темпа — под «Дополнительно». Правка чисел заменяет темп своими значениями.
    /// Сам переключатель темпа, без подписи: подпись ставит строка — слева в одну линию или над ним.
    private var tempoPicker: some View {
        Picker("Темп", selection: Binding(get: { model.tempo }, set: { model.tempo = $0; model.manualTiming = nil })) {
            ForEach(RobotTempo.allCases) { t in Text(t.title).tag(t) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help(model.tempo.help)
    }

    private func timingDetails(_ base: RobotPreset) -> some View {
        let t = model.timing(for: base)
        func edit(_ f: (inout RobotTiming) -> Void) { var x = t; f(&x); model.manualTiming = RobotTiming(depth: x.depth, minDwell: x.minDwell, maxDwell: x.maxDwell) }
        return DisclosureRow("Дополнительно") {
            Stepper("Кликов по ссылкам: \(t.depth)", value: Binding(get: { t.depth }, set: { v in edit { $0.depth = v } }), in: 0...2)
            Stepper("На каждом сайте от \(t.minDwell) с", value: Binding(get: { t.minDwell }, set: { v in edit { $0.minDwell = v; $0.maxDwell = max($0.maxDwell, v) } }), in: 0...120)
            Stepper("до \(t.maxDwell) с", value: Binding(get: { t.maxDwell }, set: { v in edit { $0.maxDwell = v } }), in: t.minDwell...300)
            if model.manualTiming != nil {
                Button("Как в темпе «\(model.tempo.title)»") { model.manualTiming = nil }.buttonStyle(.hitLink)
            }
            Text("Сайтов: \(base.urls.count). Одновременно работают не больше \(RobotQueue.shared.maxParallel) профилей; окна согласия на куки закрываются кнопкой «Только необходимые».")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Ручной запуск

/// Кнопка «Запустить» (⌘↩), оценка времени и вопрос про профили без прокси.
struct RobotLaunchSection: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue
    let presets: [RobotPreset]
    static var howTo: [HowStep] {
        [HowStep(symbol: "checkmark.square", title: String(localized: "Отметьте профили"), text: String(localized: "Обычно новые: у них ещё нет куки и истории")),
         HowStep(symbol: "list.bullet", title: String(localized: "Выберите сайты"), text: String(localized: "Готовый список или свой")),
         HowStep(symbol: "play", title: String(localized: "Запустите"), text: String(localized: "Kaban сам походит по этим сайтам, чтобы у профиля появились куки и история. Вашей работе это не мешает"))]
    }

    var body: some View {
        let ids = model.runnable, preset = model.preset(from: presets)
        Section {
            // Без «основного действия»: Ввод в поле поиска или в списке сайтов не должен запускать робота
            // (профили без прокси пошли бы с настоящего IP). Запуск — кнопкой или ⌘Ввод.
            Button {
                if let preset, RobotWindow.confirmDirect(ids) { queue.enqueue(profiles: ids, preset: preset) }
            } label: {
                Label(ids.isEmpty ? String(localized: "Запустить") : String(localized: "Запустить для \(ids.count)"), systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(RobotView.runShortcut)
            .help("Запустить прогрев (⌘↩)")
            .disabled(ids.isEmpty || preset == nil)
            if ids.isEmpty { Text("Отметьте профили слева.").font(.callout) }
            if let preset, let t = RobotSetupModel.estimateText(profiles: ids.count, preset: preset) {
                Text(t).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Text("Сайты открываются в невидимом окне профиля — с его прокси и устройством.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
