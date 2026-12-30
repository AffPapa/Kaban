import Foundation

/// Сценка «Попробовать на примере»: человек «записывает» три действия в нарисованном магазине и смотрит, как их повторяют
/// три профиля. Только состояние: страниц, профилей и записей в базе сценка не касается.
@MainActor
final class ScenarioLesson: ObservableObject {
    enum Phase: Int, CaseIterable {
        case field, find, favorite   // запись: каждое нажатие — шаг справа
        case ready, offer            // «Готово», затем «Запустить в профилях: 3»
        case replay, human           // повтор; второй профиль ждёт человека
        case finished
        var isRecording: Bool { rawValue <= Phase.ready.rawValue }
        var isReplay: Bool { rawValue >= Phase.replay.rawValue }
    }

    @Published private(set) var phase = Phase.field
    @Published private(set) var typed = ""
    @Published private(set) var isTyping = false
    /// Настоящие шаги — подписи и значки те же, что в разделе. Живут, пока открыта сценка.
    @Published private(set) var steps: [ScenarioStep] = []
    @Published private(set) var runs: [ScenarioRun] = []
    private(set) var current = 0
    private var signedIn = false

    static var query: String { String(localized: "кроссовки") }
    static var fieldName: String { String(localized: "Поиск товаров") }
    static var findName: String { String(localized: "Найти") }
    static var favoriteName: String { String(localized: "В избранное") }
    static let icons = ["🦊", "🐼", "🐸"]

    /// Сколько ждать между буквами и между шагами повтора, секунды.
    var letterPause = 0.08, stepPause = 0.7
    /// «Уменьшение движения»: текст появляется сразу.
    var typesAtOnce = false
    private var work: Task<Void, Never>?

    /// Единственное действие, которого сценка сейчас ждёт от человека.
    func press() {
        switch phase {
        case .field:
            guard !isTyping else { return }
            isTyping = true
            if typesAtOnce { typed = Self.query }
            go()
        case .find: record(.click, "button", Self.findName, next: .favorite)
        case .favorite: record(.click, "button", Self.favoriteName, next: .ready)
        case .ready: phase = .offer
        case .offer:
            runs = (1...3).map { ScenarioRun(profileID: UUID(), name: String(localized: "Профиль \($0)")) }
            current = 0
            begin(0)
            phase = .replay
            go()
        case .human:
            signedIn = true
            runs[current].state = .running
            phase = .replay
            go()
        case .replay, .finished: break
        }
    }

    func restart() {
        stop()
        phase = .field; typed = ""; isTyping = false; steps = []; runs = []; current = 0; signedIn = false
    }

    func stop() { work?.cancel(); work = nil }

    private func go() {
        stop()
        let pause = isTyping ? letterPause : stepPause
        work = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled, self?.tick() == true else { return }
            }
        }
    }

    /// Одно движение сценки: буква или шаг повтора. false — дальше нужен человек.
    func tick() -> Bool {
        if isTyping {
            if typed.count < Self.query.count { typed = String(Self.query.prefix(typed.count + 1)) }
            guard typed.count == Self.query.count else { return true }
            isTyping = false
            record(.input, "textbox", Self.fieldName, next: .find)
            return false
        }
        guard phase == .replay else { return false }
        if runs[current].step == steps.count {
            runs[current].state = .done
            guard current + 1 < runs.count else { phase = .finished; return false }
            current += 1
            begin(current)
            return true
        }
        runs[current].step += 1
        // Во втором профиле магазин просит войти: пароля в записи нет, поэтому Kaban ждёт человека.
        guard current == 1, runs[current].step == steps.count, !signedIn else { return true }
        runs[current].state = .human
        phase = .human
        return false
    }

    private func begin(_ i: Int) { runs[i].state = .running; runs[i].step = 1 }

    private func record(_ kind: ScenarioStep.Kind, _ role: String, _ label: String, next: Phase) {
        steps.append(ScenarioStep(kind, target: ScenarioTarget(label: label, role: role), text: kind == .input ? typed : ""))
        phase = next
    }

    /// Что делать сейчас — одной строкой.
    var hint: String {
        switch phase {
        case .field: isTyping ? String(localized: "Kaban записывает, что вы делаете…") : String(localized: "Щёлкните поле поиска — представьте, что это сайт в окне профиля")
        case .find: String(localized: "Справа появился первый шаг. Теперь нажмите «Найти»")
        case .favorite: String(localized: "Добавьте товар в избранное")
        case .ready: String(localized: "Все действия записаны. Нажмите «Готово»")
        case .offer: String(localized: "Сценарий готов. Теперь Kaban сделает то же самое в других профилях")
        case .replay: String(localized: "Профили идут по одному, каждый со своими куки и прокси")
        case .human: String(localized: "В этом профиле магазин просит войти. Пароль не записан: его вводите вы сами, потом нажмите «Дальше»")
        case .finished: String(localized: "Готово: \(runs.count) из \(runs.count). Так же Kaban повторит ваши действия на настоящем сайте")
        }
    }

    /// Кнопка внизу; nil — нажимать нужно в самой сценке или ждать.
    var button: String? {
        switch phase {
        case .ready: String(localized: "Готово")
        case .offer: String(localized: "Запустить в профилях: \(3)")
        case .human: String(localized: "Дальше")
        default: nil
        }
    }
}
