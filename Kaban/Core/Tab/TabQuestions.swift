import Foundation

/// Вопрос сайта, который ждёт ответа в своей вкладке.
@MainActor
final class PendingTabQuestion {
    let id = UUID()
    let question: TabQuestion
    fileprivate let resume: (TabAnswer) -> Void
    init(question: TabQuestion, resume: @escaping (TabAnswer) -> Void) { self.question = question; self.resume = resume }
}

// MARK: - Вопросы сайта внутри вкладки
// Описание вопроса и ответа (`TabQuestion`, `TabAnswer`) лежит рядом с его видом в `UI/Overlays.swift`.

extension BrowserTab {
    /// Вопрос, который вкладка покажет первым (nil — вопросов нет).
    var pendingQuestion: PendingTabQuestion? { questions.first }
    /// Сколько вопросов ждёт ответа (отметка на вкладке).
    var pendingQuestionCount: Int { questions.count }

    /// Задать вопрос в своей вкладке и дождаться ответа. Вкладка без окна (робот, синхронизатор без окна)
    /// спросить некого — ответ «Отмена»: молча ничего не разрешаем.
    func ask(_ q: TabQuestion) async -> TabAnswer {
        // Закрытая вкладка вопросов не принимает: её прежние вопросы уже сняты (`close`), а новый остался бы без
        // ответа навсегда — отложенная задача могла спросить уже после закрытия.
        guard !isClosed, owner?.tabWindow(self) != nil else { return TabAnswer(button: q.cancelIndex ?? 0, cancelled: true) }
        return await withCheckedContinuation { cont in
            questions.append(PendingTabQuestion(question: q) { cont.resume(returning: $0) })
            owner?.tabQuestionsChanged(self)
        }
    }

    /// Ответ на первый вопрос очереди.
    func answerQuestion(_ a: TabAnswer) {
        guard !questions.isEmpty else { return }
        let p = questions.removeFirst()
        p.resume(a)
        owner?.tabQuestionsChanged(self)
    }

    /// Снять все вопросы без ответа человека (вкладка закрыта или ушла на другую страницу): ответ — «Отмена».
    func cancelQuestions() {
        guard !questions.isEmpty else { return }
        let all = questions
        questions = []
        for p in all { p.resume(TabAnswer(button: p.question.cancelIndex ?? 0, cancelled: true)) }
        owner?.tabQuestionsChanged(self)
    }
}
