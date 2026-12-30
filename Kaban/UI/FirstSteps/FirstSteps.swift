import SwiftUI

/// «Первые шаги»: три строки на «Главной» и над таблицей профилей после самого первого запуска. Прокси — по желанию. Галочки ставятся сами — по тому, что
/// человек действительно сделал; крестик убирает строки насовсем. Включаются только вместе с листом приветствия
/// (`FirstRun.show`) и только если профилей ещё нет: у того, кто обновился со старой версии, их не бывает.
@MainActor
enum FirstSteps {
    enum Step: String, CaseIterable, Codable {
        case profile, proxy, open

        /// Без прокси профиль работает: «сделано всё» его не ждёт.
        var isOptional: Bool { self == .proxy }

        var title: String {
            switch self {
            case .profile: String(localized: "Создайте профиль")
            case .proxy: String(localized: "Дайте профилю прокси")
            case .open: String(localized: "Откройте профиль")
            }
        }

        var detail: String {
            switch self {
            case .profile: String(localized: "Один аккаунт — один профиль: свои куки, вкладки и пароли.")
            case .proxy: String(localized: "По желанию: сайты увидят адрес прокси, а не ваш. Без прокси профиль тоже работает.")
            case .open: String(localized: "Откроется отдельное окно. Войдите на сайт — вход сохранится в этом профиле.")
            }
        }
    }

    struct State: Codable, Equatable {
        var done: [String] = []
        var closed = false

        func isDone(_ s: Step) -> Bool { done.contains(s.rawValue) }
        var allDone: Bool { Step.allCases.allSatisfy { $0.isOptional || isDone($0) } }
    }

    static let key = "firstSteps"
    /// Под автотестами первый запуск случается в каждом прогоне: строки не должны появляться в чужих проверках.
    static var startsWithFirstRun = NSClassFromString("XCTestCase") == nil

    /// nil — «Первых шагов» нет: обновление со старой версии, повреждённая запись.
    static var state: State? { BrowserApp.shared.database.json(key) }

    private static func write(_ s: State) { BrowserApp.shared.database.setJSON(key, s) }

    /// Самый первый запуск: включить строки, если своих профилей ещё нет.
    static func begin() {
        guard startsWithFirstRun, state == nil, ownProfiles.isEmpty else { return }
        write(State())
    }

    /// Программа запустилась снова: всё сделанное больше не показывается.
    static func launched() {
        guard var s = state, !s.closed, s.allDone else { return }
        s.closed = true
        write(s)
    }

    static func close() {
        var s = state ?? State()
        s.closed = true
        write(s)
        ProfilesWindow.model.tick += 1
    }

    /// Подмена в тестах: в общей базе прогона лежат профили чужих проверок.
    static var fixedProfiles: [Profile]?

    /// Профили человека: без «Личного» (он есть у всех) и без удалённых.
    static var ownProfiles: [Profile] {
        if let fixedProfiles { return fixedProfiles }
        let app = BrowserApp.shared
        let personal = app.database.personalProfileID
        return app.profiles.profiles.filter { $0.state != .pendingDeletion && $0.id != personal }
    }

    /// Что показать сейчас; nil — ничего. Новые сделанные шаги записываются сразу: галочка не снимется, даже если
    /// профиль потом удалят. Зовётся при отрисовке, пока профилей мало, — проход по восьми профилям.
    static func current(profiles count: Int) -> State? {
        guard PultScale.isQuiet(count), var s = state, PultScale.showsFirstSteps(count, on: !s.closed) else { return nil }
        let own = ownProfiles
        var now = Set(s.done)
        if !own.isEmpty { now.insert(Step.profile.rawValue) }
        if own.contains(where: { $0.proxyID != nil }) { now.insert(Step.proxy.rawValue) }
        if own.contains(where: { $0.lastOpenedAt != nil }) { now.insert(Step.open.rawValue) }
        if now.count != s.done.count {
            s.done = now.sorted()
            write(s)
        }
        return s
    }

    /// Щелчок по несделанному шагу делает его или приводит туда, где это делается.
    /// С «Главной» без таблицы профиль и прокси ведут в «Профили»: там правят название и карточку.
    static func run(_ step: Step, model: ProfilesModel) {
        // Открывать и править можно только профили не из архива: решаем по ним, а не по всем своим.
        let all = ownProfiles
        let own = all.filter { $0.state == .active }
        if !ControlCenter.model.showsProfilesTable, step != .open || own.isEmpty { ControlCenter.show(.profiles()) }
        switch step {
        case .profile: model.quickCreate()
        case .proxy: if let p = own.first { model.focus(p.id) } else { ControlCenter.show(.proxies) }
        case .open:
            if let p = own.first { model.open([p.id]) }
            // Свой профиль есть, но он в архиве: показываем архив — вернуть его или создать новый человек решит сам.
            // Молча заводить ещё один профиль по кнопке «Откройте профиль» нельзя.
            else if !all.isEmpty { model.section = .archived }
            else { model.quickCreate() }
        }
    }
}

struct FirstStepsLine: View {
    @ObservedObject var model: ProfilesModel
    let profiles: Int
    /// На «Главной» — карточкой, как её блоки; над таблицей — полосой во всю ширину.
    var card = false

    var body: some View {
        let _ = model.tick
        // «Показываться ли» решается прямо при отрисовке (строка бывает пустой — см. `NoticeTick`).
        if let state = FirstSteps.current(profiles: profiles) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(state.allDone ? String(localized: "Первые шаги сделаны") : String(localized: "Первые шаги")).font(.headline)
                        Spacer(minLength: 8)
                        Button { FirstSteps.close() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.hitBorderless).help("Больше не показывать")
                            .accessibilityLabel("Больше не показывать")
                    }
                    ForEach(FirstSteps.Step.allCases, id: \.self) { step in
                        row(step, done: state.isDone(step))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(card ? AnyShapeStyle(Color.primary.opacity(0.045)) : AnyShapeStyle(.bar), in: RoundedRectangle(cornerRadius: card ? 10 : 0, style: .continuous))
                if !card { Divider() }
            }
        }
    }

    private func row(_ step: FirstSteps.Step, done: Bool) -> some View {
        Button { FirstSteps.run(step, model: model) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                Text(step.title).foregroundStyle(done ? .secondary : .primary)
                Text(step.detail).foregroundStyle(.secondary).font(.callout)
                    .summaryLineText()
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.hitPlain)
        .disabled(done)
        .accessibilityValue(done ? Text("сделано") : Text("не сделано"))
    }
}
