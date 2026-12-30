// Подтверждение владельца (Touch ID, пароль Mac) и сколько времени Mac без дела.
import AppKit
import LocalAuthentication

/// Чем кончилось подтверждение владельца Mac.
enum LockAuthResult: Equatable, Sendable {
    /// Подтверждено (Touch ID или пароль Mac).
    case confirmed
    /// Человек закрыл запрос (или его закрыла система: сон, блокировка экрана).
    case cancelled
    /// Не подтверждено: чужой палец, неверный пароль, иная ошибка.
    case refused
}

/// Может ли этот Mac вообще подтвердить владельца.
enum LockAvailability: Equatable, Sendable {
    case ready
    /// У Mac нет пароля входа — подтверждать нечем (и сам Mac ничем не закрыт).
    case noPassword
}

/// Подтверждение владельца Mac для замка. Настоящее — `SystemLockAuthenticator` (Touch ID с запасным путём «пароль Mac»,
/// системное окно `LocalAuthentication`). Под проверками настоящий запрос не показывается никогда: там стоит
/// `SilentLockAuthenticator`, а тесты подставляют свою заглушку (`KabanLock.shared.authenticator`).
@MainActor
protocol LockAuthenticator: AnyObject {
    var availability: LockAvailability { get }
    func confirm(reason: String, done: @escaping @MainActor (LockAuthResult) -> Void)
    /// Убрать запрос, если он на экране (Mac засыпает и т. п.).
    func cancel()
}

/// Настоящее подтверждение: системное окно Touch ID / пароля Mac.
@MainActor
final class SystemLockAuthenticator: LockAuthenticator {
    private var context: LAContext?
    /// Номер последнего показанного запроса: ответ более раннего запроса запомненный новый не стирает.
    private var generation = 0

    var availability: LockAvailability {
        var error: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { return .ready }
        if let error, error.domain == LAError.errorDomain, error.code == LAError.Code.passcodeNotSet.rawValue { return .noPassword }
        return .ready   // иная причина — пусть её покажет сам запрос (итог будет «не подтверждено»)
    }

    func confirm(reason: String, done: @escaping @MainActor (LockAuthResult) -> Void) {
        let ctx = LAContext()
        context = ctx
        generation += 1
        let mine = generation
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] ok, error in
            let result = Self.result(ok: ok, code: (error as NSError?)?.code)
            Task { @MainActor [weak self] in
                // Стираем только свой запрос: если с тех пор показан новый, он остаётся запомненным — `cancel()` должен
                // суметь убрать его с экрана.
                if let self, Self.shouldForget(current: self.generation, finished: mine) { self.context = nil }
                done(result)
            }
        }
    }

    func cancel() {
        context?.invalidate()
        context = nil
    }

    /// Забывать ли запомненный запрос, когда ответил запрос `finished`: только если это он сам (чистая функция).
    nonisolated static func shouldForget(current: Int, finished: Int) -> Bool { current == finished }

    /// Итог запроса по ответу системы (чистая функция).
    nonisolated static func result(ok: Bool, code: Int?) -> LockAuthResult {
        if ok { return .confirmed }
        switch code {
        case LAError.Code.userCancel.rawValue, LAError.Code.systemCancel.rawValue, LAError.Code.appCancel.rawValue: return .cancelled
        default: return .refused
        }
    }
}

/// Под проверками: запроса нет, итог — «закрыли». Замок, запертый в тесте без своей заглушки, сам не откроется.
@MainActor
final class SilentLockAuthenticator: LockAuthenticator {
    var availability: LockAvailability { .ready }
    func confirm(reason: String, done: @escaping @MainActor (LockAuthResult) -> Void) { done(.cancelled) }
    func cancel() {}
}

/// Сколько секунд человек не трогал клавиатуру и мышь (во всей системе, не только в Kaban).
@MainActor
protocol IdleClock: AnyObject {
    func idleSeconds() -> TimeInterval
}

@MainActor
final class SystemIdleClock: IdleClock {
    func idleSeconds() -> TimeInterval {
        // «Любое событие ввода» (kCGAnyInputEventType): клавиатура, мышь, трекпад. Прав и разрешений не требует.
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}

/// Под проверками: человек «всегда за компьютером» — бездействие само замок не запирает.
@MainActor
final class NeverIdleClock: IdleClock {
    func idleSeconds() -> TimeInterval { 0 }
}
