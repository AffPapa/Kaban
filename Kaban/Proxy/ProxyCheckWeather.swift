// Помехи проверке прокси, в которых сам прокси не виноват: сон Mac и смена сети. Спрашивает `ProxyStore.runCheck`.
import Foundation
import Network

/// Mac уснул или сменил сеть (другой Wi-Fi, кабель, VPN) посреди проверки — запрос срывается, хотя прокси рабочий.
/// Такая неудача «не отвечает» не записывает: проверка повторяется один раз, когда помеха улеглась.
@MainActor
enum ProxyCheckWeather {
    /// Сколько раз сменилась сеть с первой проверки. Лишняя смена не вредит: она значит что-то, только если
    /// проверка за это время ещё и не удалась.
    private(set) static var networkShifts = 0
    private static var monitor: NWPathMonitor?
    private static var seenFirstPath = false
    /// Пауза перед повтором после смены сети: новой сети нужно мгновение. В тестах — ноль.
    static var networkPause: TimeInterval = 2

    /// Погода в начале проверки.
    struct Mark {
        var slept: Int
        var shifts: Int
        /// Проверка началась, когда Mac только проснулся: сеть могла ещё не вернуться.
        var held: Bool
    }

    static func mark() -> Mark {
        watchNetwork()
        return Mark(slept: MacSleep.shared.count, shifts: networkShifts, held: MacSleep.shared.holds)
    }

    /// Проверке могли помешать сон или смена сети.
    static func disturbed(since m: Mark) -> Bool {
        m.held || MacSleep.shared.holds || m.slept != MacSleep.shared.count || m.shifts != networkShifts
    }

    /// Дождаться, пока помеха уляжется: Mac проснулся и выждал своё (`MacSleep.wakeDelay`), сеть сменилась — короткая пауза.
    static func settle(since m: Mark) async {
        let limit = Date().addingTimeInterval(MacSleep.wakeDelay + 10)
        var waited = false
        while MacSleep.shared.holds, Date() < limit {
            waited = true
            try? await Task.sleep(for: .milliseconds(250))
        }
        if !waited, m.shifts != networkShifts, networkPause > 0 { try? await Task.sleep(for: .seconds(networkPause)) }
    }

    /// Сеть сменилась. Зовёт слежение за сетью; в тестах — напрямую.
    static func networkShifted() { networkShifts += 1 }

    private static func watchNetwork() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { _ in
            Task { @MainActor in
                // Первое сообщение — просто «какая сеть сейчас».
                if seenFirstPath { networkShifted() } else { seenFirstPath = true }
            }
        }
        m.start(queue: .global(qos: .utility))
        monitor = m
    }
}
