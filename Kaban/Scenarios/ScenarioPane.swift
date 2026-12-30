// Раздел «Сценарии» пульта: список, шаги, правка, профили и ход повтора.
import AppKit
import SwiftUI

/// Что выбрано в разделе «Сценарии».
@MainActor
final class ScenarioPaneModel: ObservableObject {
    static let shared = ScenarioPaneModel()
    @Published var selected: UUID?
    @Published var problem: String?
    /// Правая колонка «Где повторить» открыта кнопкой «Повторить…» (итоги повтора видны всегда).
    @Published var showsRun = false
    /// Лист поверх раздела: сценка, выбор окна для записи или готовый пример.
    @Published var sheet: Sheet?
    /// Только что записанный или созданный сценарий: предлагаем проверить его на одном профиле.
    @Published private(set) var fresh: Fresh?
    /// Шаг, к которому привёл щелчок по ошибке.
    @Published var focusStep: UUID?
    /// Отметки профилей и отбор по группе — та же логика, что в «Прогреве», со своими отметками.
    let profiles = RobotSetupModel()

    enum Sheet: Identifiable, Hashable {
        case lesson, place, example(ScenarioExample)
        var id: Self { self }
    }

    struct Fresh: Equatable {
        let scenario: UUID
        let title: String
        /// Профиль, в котором записали: на нём и проверяем. nil — сценарий из примера.
        var profileID: UUID?
        var isWarning = false
    }

    var scenario: Scenario? { ScenarioStore.shared.scenario(selected) ?? ScenarioStore.shared.all.first }

    // MARK: Запись

    /// Запись закончена — показать её шаги.
    func recorded(_ s: Scenario?) {
        guard let s else { return }
        let o = ScenarioRecorder.shared.last.flatMap { $0.scenario == s.id ? $0 : nil }
        let title = o?.isFull == true
            ? String(localized: "Записано шагов: \(s.steps.count) — это предел, конец записи не вошёл. Уберите лишние шаги или разделите работу на два сценария.")
            : String(localized: "Записано шагов: \(s.steps.count). Проверьте на одном профиле, прежде чем повторять в остальных.")
        open(s, Fresh(scenario: s.id, title: title, profileID: o?.profileID, isWarning: o?.isFull == true))
    }

    /// Сценарий из готового примера.
    func created(_ s: Scenario) {
        ScenarioStore.shared.save(s)
        open(s, Fresh(scenario: s.id, title: String(localized: "Сценарий готов. Нажмите «Запустить…» и проверьте его на одном профиле.")))
    }

    private func open(_ s: Scenario, _ f: Fresh) {
        selected = s.id
        fresh = f
        problem = nil
        focusStep = nil
        showsRun = false
        ScenarioRunner.shared.clear()   // итоги прошлого сценария заслоняли бы новый
        ControlCenter.show(.scenarios())
    }

    /// «Готово» на плашке записи.
    func finishRecording() {
        let w = ScenarioRecorder.shared.window?.window
        if let s = ScenarioRecorder.shared.finish() { recorded(s); return }
        if ScenarioRecorder.shared.saveFailed { return }   // база отказала: об этом уже сказано, запись не закрыта
        Toast.show("Ничего не записано, сценарий не сохранён: Kaban не увидел на сайте ни одного действия", in: w ?? ControlCenter.window)
    }

    /// «Записать сценарий» — из меню, быстрого поиска и пульта. Тупиков нет: понятно, в каком окне писать, — пишем,
    /// непонятно — спрашиваем, окна нет — откроем сами.
    /// `asking` — кнопка раздела: профиль всегда выбирают на листе, нужный уже отмечен.
    func record(in wc: BrowserWindowController? = nil, asking: Bool = false) {
        guard KabanLock.shared.gate("scenario-record", later: { self.record(in: wc, asking: asking) }) else { return }
        if ScenarioRecorder.shared.isRecording { finishRecording(); return }
        if ScenarioRunner.shared.isRunning {
            Toast.show("Сейчас идёт повтор сценария", in: ControlCenter.isVisible ? ControlCenter.window : BrowserApp.shared.windows.frontmost?.window, isError: true)
            return
        }
        if !asking, let target = wc ?? ScenarioStart.obvious { begin(target) } else { choosePlace() }
    }

    /// Из сценки: сначала уходит её лист, потом начинается запись — иначе закрытие погасило бы и выбор профиля.
    func recordAfterLesson() {
        sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.record() }
    }

    func choosePlace() {
        ControlCenter.show(.scenarios())
        sheet = .place
    }

    func begin(_ wc: BrowserWindowController) {
        guard ScenarioRecorder.shared.start(in: wc) else { return }
        if !ScenarioRunner.hidesWindows { KabanLock.shared.front(wc.window, key: true) }
    }

    /// Окно профиля ещё не открыто: открыть и сразу записывать.
    func record(profile id: UUID) {
        guard KabanLock.shared.isOpen, !ScenarioRecorder.shared.isRecording, !ScenarioRunner.shared.isRunning, ScenarioStart.refusal(id) == nil else { return }
        begin(BrowserApp.shared.windows.openWindow(profile: .persistent(id), urls: [], show: !ScenarioRunner.hidesWindows, clean: true))
    }

    // MARK: Повтор

    func run(_ s: Scenario, _ ids: [UUID], keepsOpen: Bool) {
        problem = s.problem
        guard problem == nil, RobotWindow.confirmDirect(ids) else { return }
        problem = ScenarioRunner.shared.start(s, profiles: ids, keepsOpen: keepsOpen)
        if problem == nil { fresh = nil; focusStep = nil }
    }

    /// Профили пришли из «Профилей» или быстрого поиска: они уже отмечены, колонка открыта.
    func preselect(_ ids: [UUID]) {
        profiles.preselect(ids)
        showsRun = true
    }

    /// Проверка на одном профиле прошла — выбрать остальные.
    func others() {
        backToShown()
        ScenarioRunner.shared.clear()
        profiles.selected = []
        showsRun = true
    }

    /// «Отметить тех, у кого не вышло»: профили отмечаются для того сценария, чьи это итоги.
    func again() {
        let r = ScenarioRunner.shared
        backToShown()
        profiles.preselect(r.runs.filter { $0.state != .done }.map(\.profileID))
        r.clear()
        showsRun = true
    }

    /// Итоги справа могут быть от другого сценария, чем выбран в списке: кнопки итогов возвращают выбор к нему,
    /// иначе «Запустить» пошло бы другим сценарием по чужим неудачам.
    private func backToShown() {
        if let id = ScenarioRunner.shared.scenario?.id, ScenarioStore.shared.scenario(id) != nil, selected != id { selected = id; problem = nil }
    }

    func dismissFresh() { fresh = nil }

    /// Итоги сохранённого прохода — в правой колонке, как сразу после него (и после перезапуска Kaban).
    func showPass(_ pass: ScenarioPass) {
        guard !ScenarioRunner.shared.isRunning else { ControlCenter.show(.scenarios()); return }
        if ScenarioStore.shared.scenario(pass.scenarioID) != nil { selected = pass.scenarioID }
        focusStep = nil
        ScenarioRunner.shared.show(pass)
        ControlCenter.show(.scenarios())
    }

    /// Щелчок по профилю, у которого не вышло: показать шаг, на котором он встал.
    func showStep(of run: ScenarioRun) {
        guard let s = ScenarioRunner.shared.scenario, ScenarioStore.shared.scenario(s.id) != nil, s.steps.indices.contains(run.step - 1) else { return }
        selected = s.id
        focusStep = s.steps[run.step - 1].id
    }
}

/// Раздел «Сценарии»: слева список, дальше шаги; по кнопке «Повторить…» справа — для кого повторить и чем кончилось.
struct ScenarioPane: View {
    @ObservedObject var store: ScenarioStore
    @ObservedObject var model: ScenarioPaneModel
    @ObservedObject var recorder: ScenarioRecorder
    @ObservedObject var runner: ScenarioRunner
    @ObservedObject private var history = ScenarioHistory.shared
    @State private var tick = 0   // открыли или закрыли окно — меняется надпись кнопки записи

    /// Уже этого список сценариев уступает место шагам, пока открыта колонка повтора.
    static let narrow: CGFloat = 840

    var body: some View {
        let _ = tick
        GeometryReader { g in
            if store.all.isEmpty { ScenarioIntro(model: model, recorder: recorder, height: g.size.height) } else { columns(g.size.width) }
        }
        .sheet(item: $model.sheet) { s in
            switch s {
            case .lesson: ScenarioLessonSheet { model.recordAfterLesson() }
            case .place: ScenarioPlaceSheet(model: model)
            case .example(let e): ScenarioExampleSheet(example: e, model: model)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanWindowsChanged)) { _ in tick += 1 }
    }

    private func columns(_ width: CGFloat) -> some View {
        let showsRun = model.showsRun || !runner.runs.isEmpty
        return HStack(spacing: 0) {
            if !showsRun || width >= Self.narrow {
                list.frame(width: 210)
                Divider()
            }
            if let s = model.scenario {
                ScenarioEditor(scenario: s, store: store, model: model, showsRun: showsRun, lastPass: runner.runs.isEmpty ? history.last(s.id) : nil)
                    .id(s.id).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showsRun {
                Divider()
                ScenarioRunColumn(model: model, profiles: model.profiles, runner: runner).frame(width: 290)
            }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.scenario?.id }, set: { model.selected = $0 })) {
                ForEach(store.all) { s in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: s.name).lineLimit(1).help(s.name)
                            if let p = history.last(s.id) {
                                Text(verbatim: Self.lastLine(p)).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(p.summary)
                            }
                        }
                    } icon: { Image(systemName: ControlPane.scenarios.systemImage) }
                        .tag(s.id)
                        .contextMenu {
                            Button("Дублировать") {
                                var c = s
                                c.id = UUID(); c.name = store.freeName()
                                store.save(c); model.selected = c.id
                            }
                            Button("Удалить сценарий…") { delete(s) }
                        }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ScenarioRecordButton(model: model, recorder: recorder, wide: true)
                Menu {
                    ForEach(ScenarioExample.allCases) { e in
                        Button { model.sheet = .example(e) } label: { Label(e.title, systemImage: e.symbol) }
                    }
                } label: { Label("Готовые примеры", systemImage: "square.stack.3d.down.right") }
                    .menuStyle(.borderlessButton).fixedSize()
                Button { model.sheet = .lesson } label: { Label("Как это работает", systemImage: "questionmark.circle") }
                    .buttonStyle(.hitBorderless(glow: false)).foregroundStyle(.primary)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// «вчера, 37 из 40» — под названием сценария в списке.
    static func lastLine(_ p: ScenarioPass) -> String { String(localized: "\(p.when), \(p.count(.done)) из \(p.lines.count)") }

    private func delete(_ s: Scenario) {
        if NSAlert.ask(String(localized: "Удалить сценарий «\(s.name)»?"), "", yes: String(localized: "Удалить")) { store.delete(s.id) }
    }
}

/// Кнопка записи одна: «Записать сценарий…» (профиль выбирают на листе, последнее окно уже отмечено) или «Закончить запись».
struct ScenarioRecordButton: View {
    let model: ScenarioPaneModel
    @ObservedObject var recorder: ScenarioRecorder
    var wide = false

    static func title(isRecording: Bool) -> String {
        isRecording ? String(localized: "Закончить запись") : String(localized: "Записать сценарий…")
    }

    var body: some View {
        Button { model.record(asking: true) } label: {
            Label(Self.title(isRecording: recorder.isRecording), systemImage: recorder.isRecording ? "stop.circle" : "record.circle")
                .lineLimit(1).frame(maxWidth: wide ? .infinity : nil)
        }
    }
}

/// Своя сценка на каждое открытие листа.
struct ScenarioLessonSheet: View {
    @StateObject private var lesson = ScenarioLesson()
    let record: () -> Void
    var body: some View { ScenarioLessonView(lesson: lesson, record: record) }
}

/// Сценариев ещё нет: что это, как попробовать и с чего начать.
struct ScenarioIntro: View {
    @ObservedObject var model: ScenarioPaneModel
    @ObservedObject var recorder: ScenarioRecorder
    let height: CGFloat

    static var steps: [HowStep] {
        [HowStep(symbol: "record.circle", title: String(localized: "Покажите"), text: String(localized: "Сделайте действие один раз в окне профиля")),
         HowStep(symbol: "list.bullet", title: String(localized: "Проверьте"), text: String(localized: "Kaban записал шаги, лишнее уберите")),
         HowStep(symbol: "play", title: String(localized: "Запустите"), text: String(localized: "Отметьте профили, Kaban пройдёт их по одному"))]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text("Покажите один раз — Kaban повторит в других профилях").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                    Text("Сценарий — это записанные действия на сайте: открыть, нажать, ввести текст.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HowStepsRow(steps: Self.steps)
                Label("Пароли, коды и данные карт не записываются", systemImage: "lock").foregroundStyle(.secondary)
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        Button { model.sheet = .lesson } label: { Label("Попробовать на примере", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                        ScenarioRecordButton(model: model, recorder: recorder)
                    }
                    .controlSize(.large)
                    Text("Пример занимает полминуты, ничего не открывает и не сохраняет").font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Или начните с готового").font(.headline)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                        ForEach(ScenarioExample.allCases) { e in
                            Button { model.sheet = .example(e) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: e.symbol).foregroundStyle(Color.accentColor).frame(width: 20).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: e.title).fontWeight(.medium)
                                        Text(verbatim: e.detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).wrapped()
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.hitPlain)
                        }
                    }
                }
            }
            .frame(maxWidth: 720)
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: height)
        }
    }
}

/// Удаление шага: сразу, но с «Вернуть» — записанный шаг руками заново не наберёшь.
@MainActor
enum ScenarioSteps {
    static func remove(_ step: UUID, from id: UUID, in store: ScenarioStore) {
        guard var s = store.scenario(id), let i = s.steps.firstIndex(where: { $0.id == step }) else { return }
        let gone = s.steps.remove(at: i)
        store.save(s)
        UndoCenter.offer(String(localized: "Шаг удалён"), actionName: String(localized: "удаление шага")) {
            guard var now = store.scenario(id), !now.steps.contains(where: { $0.id == step }) else { return }
            now.steps.insert(gone, at: min(i, now.steps.count))
            store.save(now)
        }
    }
}

/// Шаги сценария: удалить, переставить (перетащить или стрелками из меню), поправить, вставить паузу и ожидание.
struct ScenarioEditor: View {
    let scenario: Scenario
    let store: ScenarioStore
    @ObservedObject var model: ScenarioPaneModel
    let showsRun: Bool
    /// Прошлый проход этого сценария, пока итоги не показаны: строка-кнопка под названием.
    var lastPass: ScenarioPass?
    @State private var name = ""

    private func edit(_ change: (inout Scenario) -> Void) {
        var s = store.scenario(scenario.id) ?? scenario
        change(&s)
        store.save(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let f = model.fresh, f.scenario == scenario.id, f.profileID != nil || !showsRun {   // «Нажмите «Повторить…»» — пока кнопка видна
                freshLine(f) }
            VStack(alignment: .leading, spacing: 8) {   // в одну строку на узком окне от названия оставалось шесть букв
                TextField("Название", text: $name).textFieldStyle(.roundedBorder).onSubmit(rename)
                    .onChange(of: name) { rename() }
                HStack {
                  Menu {
                    Button("Пауза") { insert(ScenarioStep(.pause)) }
                    Button("Подождать, пока появится…") { insert(ScenarioStep(.wait)) }
                    Button("Остановиться и ждать человека") { insert(ScenarioStep(.human)) }
                    Button("Открыть адрес…") { insert(ScenarioStep(.open, text: "https://")) }
                  } label: { Label("Добавить шаг", systemImage: "plus") }
                    .fixedSize()
                  Spacer()
                  if !showsRun {
                    Button { model.showsRun = true } label: { Label("Запустить…", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).help("Выбрать профили и запустить в них сценарий")
                  }
                }
                if let p = lastPass {
                    Button { model.showPass(p) } label: { Text("Прошлый запуск \(p.when): \(p.summary)").lineLimit(1) }
                        .buttonStyle(.hitLink).help("Показать итог по каждому профилю")
                }
            }
            .padding(12)
            ScrollViewReader { reader in
              List {
                ForEach(Array(scenario.steps.enumerated()), id: \.element.id) { n, step in
                    ScenarioStepRow(number: n + 1, step: step, change: { new in edit { s in if let i = s.steps.firstIndex(where: { $0.id == step.id }) { s.steps[i] = new } } },
                                    delete: { ScenarioSteps.remove(step.id, from: scenario.id, in: store) })
                        .listRowBackground(model.focusStep == step.id ? Color.orange.opacity(0.22) : nil)
                        .contextMenu {
                            Button("Выше") { move(n, n - 1) }.disabled(n == 0)
                            Button("Ниже") { move(n, n + 2) }.disabled(n == scenario.steps.count - 1)
                            Button("Удалить шаг") { ScenarioSteps.remove(step.id, from: scenario.id, in: store) }
                        }
                }
                .onMove { from, to in edit { $0.steps.move(fromOffsets: from, toOffset: to) } }
              }
              .listStyle(.inset)
              .onChange(of: model.focusStep, initial: true) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
            }
            Text("В тексте можно писать {привет|здравствуйте}, {имя} и {номер}. Пароли не записываются, остальной текст хранится открыто.")
                .font(.callout).foregroundStyle(.secondary).padding(12)
        }
        .onAppear { name = scenario.name }
    }

    /// Сразу после записи: сколько вышло и проверка в том же профиле одной кнопкой.
    private func freshLine(_ f: ScenarioPaneModel.Fresh) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: f.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(f.isWarning ? Color.orange : Color.green).accessibilityHidden(true)
                Text(verbatim: f.title).wrapped()
                Spacer(minLength: 4)
                IconButton("Закрыть", "xmark") { model.dismissFresh() }
            }
            if let p = f.profileID.flatMap({ BrowserApp.shared.usableProfile($0) }) {
                Button("Проверить на «\(p.name)»") { model.run(scenario, [p.id], keepsOpen: true) }.lineLimit(1)
            }
            // Причина отказа — тут же, у кнопки: правая колонка, где она написана, после записи закрыта.
            if !showsRun, let why = model.problem {
                Label { Text(verbatim: why).wrapped() } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }.font(.callout)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((f.isWarning ? Color.orange : Color.green).opacity(0.12))
    }

    private func rename() {
        let t = name.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { edit { $0.name = t } }
    }

    private func insert(_ s: ScenarioStep) { edit { $0.steps.append(s) } }
    private func move(_ from: Int, _ to: Int) { edit { $0.steps.move(fromOffsets: IndexSet(integer: from), toOffset: to) } }
}

private struct ScenarioStepRow: View {
    let number: Int
    let step: ScenarioStep
    let change: (ScenarioStep) -> Void
    let delete: () -> Void

    private func text(_ path: WritableKeyPath<ScenarioStep, String>) -> Binding<String> {
        Binding(get: { step[keyPath: path] }, set: { v in var s = step; s[keyPath: path] = v; change(s) })
    }

    private func flag(_ path: WritableKeyPath<ScenarioStep, Bool>) -> Binding<Bool> {
        Binding(get: { step[keyPath: path] }, set: { v in var s = step; s[keyPath: path] = v; change(s) })
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(number)").foregroundStyle(.secondary).monospacedDigit().frame(width: 24, alignment: .trailing)
            Image(systemName: step.symbol).foregroundStyle(step.kind == .human ? Color.orange : Color.secondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: step.title).lineLimit(2)
                if !step.optionsNote.isEmpty { Text(verbatim: step.optionsNote).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                switch step.kind {
                case .open: TextField("Адрес сайта", text: text(\.text))
                case .input: TextField("Текст", text: text(\.text), axis: .vertical).lineLimit(1...4)
                case .wait: TextField("Какой текст должен появиться", text: text(\.text))
                case .pause:
                    Stepper(value: Binding(get: { step.seconds }, set: { v in var s = step; s.seconds = v; change(s) }), in: 1...600) { Text("Секунд: \(step.seconds)") }
                default: EmptyView()
                }
            }
            .textFieldStyle(.roundedBorder)
            Spacer(minLength: 4)
            if step.allowsPatience {
                Menu {
                    if step.allowsSkip { Toggle("Если нет — пропустить", isOn: flag(\.canSkip)) }
                    Toggle("Ждать дольше", isOn: flag(\.patient))
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Настройка шага: пропустить, если элемента нет, и ждать дольше на медленном сайте")
                    .accessibilityLabel("Настройка шага")
            }
            IconButton("Удалить шаг", "trash", action: delete)
        }
        .padding(.vertical, 3)
    }
}

/// Правая колонка: отметить профили, повторить, увидеть итог по каждому.
struct ScenarioRunColumn: View {
    @ObservedObject var model: ScenarioPaneModel
    @ObservedObject var profiles: RobotSetupModel
    @State private var query = ""   // только сужает список: уже отмеченные профили остаются отмеченными
    /// Кто стоит вверху списка. Щелчок по галочке строки не переставляет: следующая не уезжает из-под мыши.
    @State private var top: Set<UUID> = []
    @State private var byHand = false
    @ObservedObject var runner: ScenarioRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if runner.runs.isEmpty { choice } else { results }
        }
        .padding(12)
        .onAppear { profiles.refreshOrganizer(); top = profiles.selected }
        .onChange(of: profiles.selected) { _, now in if byHand { byHand = false } else { top = now } }
        .onChange(of: query) { top = profiles.selected }
        .onChange(of: profiles.scope) { top = profiles.selected }
        .onReceive(NotificationCenter.default.publisher(for: .kabanProfilesChanged)) { _ in profiles.refreshOrganizer() }
    }

    @ViewBuilder private var choice: some View {
        let ids = profiles.runnable
        let marked = ProfilesWindow.model.selection
        HStack {
            Text("Где запустить").font(.headline)
            Spacer()
            IconButton("Закрыть", "xmark") { model.showsRun = false }
        }
        if !profiles.groups.isEmpty {
            Picker("Показать", selection: $profiles.scope) {
                Text("Все профили").tag(RobotScope.all)
                ForEach(profiles.groups) { g in Text(verbatim: g.name).tag(RobotScope.group(g.id)) }
            }
            .labelsHidden()
        }
        let all = profiles.visibleProfiles
        let shown = Self.markedFirst(Self.found(all, query), top)
        if all.count > 8 || !query.isEmpty { TextField("Найти профиль", text: $query).textFieldStyle(.roundedBorder) }
        HStack {
            Button("Выбрать все") { profiles.selected.formUnion(shown.map(\.id)) }
            Button("Снять") { profiles.selected = [] }.disabled(profiles.selected.isEmpty)
            if marked.count > 1 { Button("Отмеченные в «Профилях»: \(marked.count)") { profiles.preselect(Array(marked)) } }
        }
        .controlSize(.small)
        List(shown) { p in
            Toggle(isOn: Binding(get: { profiles.selected.contains(p.id) }, set: { on in
                byHand = true
                if on { profiles.selected.insert(p.id) } else { profiles.selected.remove(p.id) }
            })) { Text(verbatim: "\(p.icon) \(p.name)").lineLimit(1) }
                .toggleStyle(.checkbox)
        }
        .listStyle(.inset)
        if let why = model.problem { Label { Text(verbatim: why) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.callout).fixedSize(horizontal: false, vertical: true) }
        Text("Профили идут по одному, каждый через свой прокси, со случайными паузами").font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if ids.isEmpty { Text("Отметьте профили, в которых запустить").font(.callout) }
        Button { if let s = model.scenario { model.run(s, ids, keepsOpen: ids.count == 1) } } label: {
            Text(ids.count > 1 ? "Запустить в профилях: \(ids.count)" : "Запустить сценарий").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(ids.isEmpty || model.scenario == nil)
    }

    /// Отмеченные — сверху, порядок внутри обеих частей прежний.
    static func markedFirst(_ all: [Profile], _ top: Set<UUID>) -> [Profile] {
        top.isEmpty ? all : all.filter { top.contains($0.id) } + all.filter { !top.contains($0.id) }
    }

    static func found(_ all: [Profile], _ query: String) -> [Profile] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.name.localizedStandardContains(q) }
    }

    @ViewBuilder private var results: some View {
        let done = runner.runs.filter { $0.state == .done }.count
        Text("Готово: \(done) из \(runner.runs.count)").font(.headline)
        if let p = runner.shownPass { Text("Прошлый запуск: \(p.finishedAt.formatted(date: .abbreviated, time: .shortened))").font(.callout).foregroundStyle(.secondary) }
        if runner.lockWait { Text("Kaban заперт. Продолжим, когда отопрёте").foregroundStyle(.secondary) }
        if runner.runs.contains(where: { [.failed, .stopped].contains($0.state) && $0.step > 0 }) {
            Text("Щёлкните профиль, у которого не вышло, — покажем этот шаг").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        List(runner.runs) { r in
            Button { model.showStep(of: r) } label: { HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: r.state.symbol).foregroundStyle(r.state.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.name).lineLimit(1)
                    Text(verbatim: r.title).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            } }
            .buttonStyle(.hitPlain)
        }
        .listStyle(.inset)
        if runner.isRunning {
            if runner.current?.state == .human { Button { runner.resume() } label: { Text("Дальше").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large) }
            Button { runner.stop() } label: { Text("Стоп").frame(maxWidth: .infinity) }
        } else {
            if done == 1, runner.runs.count == 1 {
                Text("Получилось. Теперь отметьте остальные профили").font(.callout).fixedSize(horizontal: false, vertical: true)
                Button { model.others() } label: { Text("Запустить в остальных…").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            }
            if done < runner.runs.count {
              Button { again() } label: { Text("Отметить тех, у кого не вышло").frame(maxWidth: .infinity) }
            }
            Button { runner.clear() } label: { Text("Закрыть итоги").frame(maxWidth: .infinity) }
        }
    }

    private func again() { model.again() }
}

extension ScenarioRun.State {
    var symbol: String {
        switch self {
        case .waiting: "clock"
        case .running: "play.circle"
        case .human: "person.fill"
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .stopped: "stop.circle"
        case .left: "minus.circle"
        }
    }

    var color: Color {
        switch self {
        case .done: .green
        case .failed: .red
        case .human: .orange
        default: .secondary
        }
    }
}
