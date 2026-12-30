// Правка имени в строке, подсказки новичку, меню «+» и итог создания пачки.
import AppKit
import SwiftUI

// MARK: - Название на месте (после «+»)

/// Какой профиль сейчас переименовывают прямо в строке таблицы.
@MainActor
final class ProfileRename: ObservableObject {
    static let shared = ProfileRename()
    /// Правка названия закончилась (Ввод, ⌘↩, Esc, уход из поля) — подсказка новичку показана ещё раз.
    @Published var id: UUID? { didSet { if oldValue != nil, id == nil { NewProfileHint.noteShown() } } }

    /// Записать новое название (пустое — оставить как было) и выйти из правки.
    func commit(_ id: UUID, _ name: String) {
        if self.id == id { self.id = nil }
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = BrowserApp.shared.profiles
        guard !t.isEmpty, store.profile(id)?.name != t else { return }
        store.update(id) { $0.name = t }
    }

    /// Чем открывать профиль по ⌘↩. Подменяется в тестах (там окна не нужны).
    static var open: @MainActor (UUID) -> Void = { ProfilesWindow.model.open([$0]) }

    /// ⌘↩ в названии только что созданного профиля: записать название и сразу открыть профиль («создать и открыть»).
    func commitAndOpen(_ id: UUID, _ name: String) {
        commit(id, name)
        guard BrowserApp.shared.profiles.profile(id)?.state == .active else { return }
        Self.open(id)
    }
}

/// Название только что созданного профиля правится сразу в строке (Ввод — сохранить, Esc — оставить).
struct ProfileNameEditField: View {
    let id: UUID
    let name: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Название", text: $text)
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .focused($focused)
            .onAppear {
                text = name
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { ProfileRename.shared.commit(id, text) }
            .onExitCommand { ProfileRename.shared.id = nil }
            .background {
                // ⌘↩ — название записать и профиль сразу открыть.
                Button("Создать и открыть") { ProfileRename.shared.commitAndOpen(id, text) }
                    .keyboardShortcut(ProfileCreateKeys.createAndOpen)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            }
            .help("Ввод — сохранить название, ⌘↩ — сохранить и открыть профиль, Esc — оставить как было")
            .onChange(of: focused) { was, now in if was && !now { ProfileRename.shared.commit(id, text) } }
            .accessibilityLabel(Text("Название профиля"))
    }
}

// MARK: - Подсказка после «+» (первые разы)

/// Строка над таблицей, пока название только что созданного «+» профиля правится в строке: что нажать дальше.
/// Показывается первые `limit` раз, крестик убирает её насовсем. Поведение «+» не меняет.
enum NewProfileHint {
    static let key = "profiles.newProfileHint.shown"
    static let limit = 3

    static func shouldShow(renaming: Bool, shown: Int) -> Bool { renaming && shown < limit }

    static func noteShown() {
        let d = UserDefaults.standard
        let n = d.integer(forKey: key)
        if n < limit { d.set(n + 1, forKey: key) }
    }

    static var text: String { String(localized: "Назовите профиль и нажмите Ввод. ⌘↩ — назвать и сразу открыть.") }
}

struct NewProfileHintLine: View {
    @ObservedObject private var rename = ProfileRename.shared
    @AppStorage(NewProfileHint.key) private var shown = 0

    var body: some View {
        // «Показываться ли» решается прямо при отрисовке (строка бывает пустой — см. `NoticeTick`).
        if NewProfileHint.shouldShow(renaming: rename.id != nil, shown: shown) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(NewProfileHint.text).font(.callout)
                    Spacer(minLength: 8)
                    Button { shown = NewProfileHint.limit } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless).help("Больше не показывать")
                        .accessibilityLabel("Больше не показывать")
                }
                .barStrip()
                Divider()
            }
        }
    }
}

// MARK: - Пустое состояние «Профилей» (первый запуск)

/// Первый экран: название, необязательный прокси и одна кнопка «Создать и открыть» — с прокси и без него
/// открывается окно нового профиля. Виден, пока есть только «Личный» и ни одного прокси.
struct ProfilesWelcome: View {
    @ObservedObject var model: ProfilesModel
    @State private var name = ""
    @State private var line = ""
    @State private var busy = false
    @State private var problem: String?
    @FocusState private var nameFocused: Bool
    @FocusState private var proxyFocused: Bool

    /// Первый экран занят созданием или показывает его ошибку: прокси из строки уже сохранён (список прокси не пуст),
    /// но экран остаётся — иначе ответ «прокси не отвечает» и кнопка повтора пропали бы вместе с ним.
    static var held = false

    /// Показывать вместо пустого раздела: профиль один («Личный») или ни одного, прокси нет, фильтров нет.
    static func shouldShow(_ model: ProfilesModel) -> Bool {
        let app = BrowserApp.shared
        guard model.section == .all, model.query.isEmpty, !model.quickFilter.isActive else { return false }
        return (held || app.proxies.proxies.isEmpty) && app.profiles.activeCount <= 1
    }

    private var parsed: ProxyParser.Parsed? { ProxyParser.parse(line.trimmingCharacters(in: .whitespacesAndNewlines)) }
    private var empty: Bool { line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Подпись главной кнопки: и с прокси, и без него — «Создать и открыть» (окно откроется в обоих случаях);
    /// прокси не ответил — «Создать без открытия».
    static func mainTitle(hasLine: Bool, failed: Bool) -> String {
        hasLine && failed ? String(localized: "Создать без открытия") : String(localized: "Создать и открыть")
    }

    /// Пояснение под полем прокси, пока оно пустое: прокси можно пропустить.
    static var proxyOptionalNote: String {
        String(localized: "Прокси необязателен: без него профиль выходит в интернет как обычный браузер. Добавить можно позже.")
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Создайте первый профиль").font(.title2.weight(.semibold))
                Text("Профиль — отдельный браузер: свои входы на сайты, куки и история. Под каждого клиента или аккаунт — свой профиль.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Название", text: $name, prompt: Text("Название — например: Клиент А"))
                    .labelsHidden()
                    .focused($nameFocused)
                    .onSubmit(submit)
                    .disabled(busy)
                    .accessibilityLabel(Text("Название профиля"))
                ProxyLineField(text: $line, focus: $proxyFocused, onSubmit: submit) { list in
                    ProfileBatchCreator.show(groupID: nil, pasted: list)
                }
                .disabled(busy)
                .onChange(of: line) { _, _ in problem = nil }
                if empty {
                    Text(Self.proxyOptionalNote).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProxyLineField.Status(text: line)
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 380)
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small); Text("Проверяем прокси…").font(.caption).foregroundStyle(.secondary) }
                Button(Self.mainTitle(hasLine: !empty, failed: problem != nil)) { submit() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || (!empty && parsed == nil))
            }
            HStack(spacing: 16) {
                Button("Создать несколько из списка…") { ProfileBatchCreator.show(groupID: nil) }
                Button("Как это работает") { AppActions.shared.showHelp(nil) }
            }
            .buttonStyle(.hitLink)
            .font(.callout)
            Text("«Личный» в таблице — ваш обычный браузер, без маскировки.")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: 520)
        // Под карточкой — фон окна: полосы строк таблицы не мешают читать.
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear { DispatchQueue.main.async { nameFocused = true } }
        .onDisappear { Self.held = false }
    }

    private func submit() {
        guard !busy, empty || parsed != nil else { return }
        busy = true
        Self.held = true
        Task {
            let r = await Self.create(name: name, line: line, force: problem != nil)
            busy = false
            Self.held = Self.holds(after: r)
            switch r {
            case .created(let id): model.focus(id)
            case .proxyFailed(let e): problem = ProfileCreator.proxyProblem(e)
            case .cancelled: break
            case .notSaved: problem = ProfileCreator.notSavedProblem
            }
        }
    }

    /// Остаётся ли первый экран после ответа: да, пока на нём ошибка, которую можно исправить.
    static func holds(after outcome: ProfileCreator.Outcome) -> Bool {
        switch outcome {
        case .proxyFailed, .notSaved: true
        case .created, .cancelled: false
        }
    }

    /// Создать профиль с первого экрана и открыть его окно: с прокси (после проверки) и без прокси одинаково.
    /// Пустое название — имя само («Профиль 1»). `open` выключают только проверки.
    static func create(name: String, line: String, force: Bool, open: Bool = true) async -> ProfileCreator.Outcome {
        await ProfileCreator.createChecked(name: name, line: line, savedProxyID: nil, groupID: nil,
                                           template: BrowserApp.shared.templates.defaultTemplate, sectionTags: [],
                                           force: force, open: open)
    }
}

// MARK: - Меню у «+»

/// Стрелка у «+»: создание с прокси, пачкой и из файла.
struct NewProfileMenuItems: View {
    /// Без наблюдения: пункты от состояния модели не зависят, группа берётся в миг нажатия.
    let model: ProfilesModel
    var body: some View {
        Button("Новый профиль с прокси…") { model.creating = true }
        Button("Создать несколько…") { ProfileBatchCreator.show(groupID: model.currentGroup) }
        Button("Вставить список аккаунтов…") { AccountListSheet.show(groupID: model.currentGroup) }
        Button("Добавить из файла…") { ProfileImportChooser.choose() }
    }
}

// MARK: - Итог пачки над таблицей

/// «Создано 20 · прокси проверяются…» → «Создано 20 · рабочих 18, не отвечают 2 · Заменить».
@MainActor
final class ProfileBatchReport: ObservableObject {
    static let shared = ProfileBatchReport()

    struct State: Equatable {
        var created: Int
        var checking: Bool
        var ok = 0
        var dead = 0
        var noProxy = 0
        /// Прокси обязателен, но не назначен: такой профиль в сеть не выйдет.
        var waiting = 0
        /// Прокси назначен, а ответа проверки нет.
        var unknown = 0
        /// Профили, у которых прокси не ответил (для «Заменить»).
        var deadProfiles: [UUID] = []
    }

    @Published private(set) var state: State?
    private var run = 0

    /// Показать строку и проверить прокси новых профилей (уже идущие проверки не повторяются).
    func start(_ ids: [UUID]) {
        Task { await check(ids) }
    }

    func check(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        run += 1
        let me = run
        let app = BrowserApp.shared
        let pids = Array(Set(ids.compactMap { app.profiles.profile($0)?.proxyID }))
        let pending = pids.filter { app.proxies.proxy($0)?.lastStatus != "ok" }
        state = State(created: ids.count, checking: !pending.isEmpty)
        if !pending.isEmpty { await app.proxies.checkAll(pending) }
        guard me == run else { return }   // уже показывают более новую пачку
        var s = Self.summary(ids)
        s.checking = false
        state = s
        announce(Self.text(s))
        if s.dead + s.waiting == 0 {
            try? await Task.sleep(for: .seconds(8))
            if me == run, state == s { state = nil }
        }
    }

    /// Посчитать по профилям: у скольких прокси работает, не отвечает, нет прокси.
    static func summary(_ ids: [UUID]) -> State {
        let app = BrowserApp.shared
        var s = State(created: ids.count, checking: false)
        for id in ids {
            guard let p = app.profiles.profile(id) else { continue }
            switch app.proxies.proxy(p.proxyID)?.lastStatus {
            case nil: if p.proxyOnly { s.waiting += 1 } else { s.noProxy += 1 }
            case "ok": s.ok += 1
            case "fail": s.dead += 1; s.deadProfiles.append(id)
            default: s.unknown += 1
            }
        }
        return s
    }

    static func text(_ s: State) -> String {
        let made = String(localized: "Создано \(s.created)")
        if s.checking { return made + " · " + String(localized: "прокси проверяются…") }
        if s.ok + s.dead + s.waiting + s.unknown == 0 { return made }
        // «Все прокси работают» — только когда это подтверждено у каждого профиля, которому прокси нужен.
        if s.dead + s.waiting + s.unknown == 0 { return made + " · " + String(localized: "все прокси работают") }
        var parts = [s.dead > 0 ? String(localized: "рабочих \(s.ok), не отвечают \(s.dead)") : String(localized: "рабочих \(s.ok)")]
        if s.waiting > 0 { parts.append(String(localized: "ждут прокси: \(s.waiting)")) }
        if s.unknown > 0 { parts.append(String(localized: "не проверены: \(s.unknown)")) }
        return made + " · " + parts.joined(separator: ", ")
    }

    func dismiss() { run += 1; state = nil }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// Строка итога пачки над таблицей профилей.
struct ProfileBatchBanner: View {
    @ObservedObject var model: ProfilesModel
    @ObservedObject private var report = ProfileBatchReport.shared

    var body: some View {
        if let s = report.state {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if s.checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: s.dead + s.waiting > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(s.dead + s.waiting > 0 ? Color.orange : Color.green)
                            .accessibilityHidden(true)
                    }
                    Text(ProfileBatchReport.text(s)).monospacedDigit()
                    Spacer(minLength: 8)
                    if !s.checking, s.dead > 0 {
                        Button("Заменить") { model.replaceDeadProxies(s.deadProfiles) }
                            .help("Поставить этим профилям свободные рабочие прокси")
                    }
                    Button { report.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless).help("Скрыть")
                        .accessibilityLabel("Скрыть")
                }
                .barStrip()
                .accessibilityElement(children: .contain)
                Divider()
            }
        }
    }
}
