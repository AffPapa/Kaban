import WebKit

/// Вопрос странице с пределом ожидания. Страница, которая зависла (бесконечный цикл в её скрипте), на вопрос не отвечает
/// никогда — без предела автомат стоял бы на ней вечно и занимал место в очереди.
@MainActor
enum PageCall {
    struct Answer: @unchecked Sendable {
        var value: Any?
        /// Страница не ответила за отведённое время.
        var hung = false
    }

    /// Сколько секунд ждать ответа. Проверки сокращают.
    static var limit: Double = 15

    /// Случайная пауза, которую обрывает «Стоп» (`alive` стало false; замечаем за четверть секунды). Возвращает, продолжать ли.
    static func nap(_ range: ClosedRange<Double>, while alive: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(Double.random(in: range))
        while alive(), end.timeIntervalSinceNow > 0 {
            try? await Task.sleep(nanoseconds: UInt64(min(0.25, max(0.001, end.timeIntervalSinceNow)) * 1e9))
        }
        return alive()
    }

    private final class Once {
        var c: CheckedContinuation<Answer, Never>?
        func answer(_ a: Answer) { c?.resume(returning: a); c = nil }
    }

    /// `asking` — у страницы открыт вопрос человеку (alert): скрипт ждёт ответа человека, это не зависание.
    static func ask(_ wv: WKWebView, _ js: String, _ args: [String: Any] = [:], world: WKContentWorld = .defaultClient,
                    asking: @escaping @MainActor () -> Bool = { false }) async -> Answer {
        let once = Once()
        return await withCheckedContinuation { c in
            once.c = c
            wv.callAsyncJavaScript(js, arguments: args, in: nil, in: world) { r in once.answer(Answer(value: try? r.get())) }
            Task { @MainActor in
                var left = limit
                while left > 0, once.c != nil {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if !asking() { left -= 0.25 }
                }
                once.answer(Answer(hung: true))
            }
        }
    }
}
