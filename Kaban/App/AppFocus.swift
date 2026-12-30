// Кто сейчас спереди: вывести Kaban вперёд, вид программы при запуске; в тестах вперёд не выходит никогда.
import AppKit

/// Вывести приложение вперёд. В автотестах ничего не делает: тестовое приложение не должно
/// перехватывать клавиатуру у человека за компьютером (22.12.2026 чужое ⌘Q завершило прогон).
@MainActor
enum AppFocus {
    /// Идут автотесты. Только в отладочной сборке: в сборке для людей — всегда `false`, чтобы Kaban, запущенный с такой
    /// переменной окружения, не вёл себя иначе.
    #if DEBUG
    static let isTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #else
    static let isTestRun = false
    #endif

    /// Тихий режим проверок (`TestQuiet`): окна не видны человеку, программа не становится активной.
    /// Бывает только в отладочной сборке — под автотестами и в проверочном запуске; в сборке для людей всегда `false`.
    nonisolated static var isQuiet: Bool {
        #if DEBUG
        return TestQuiet.isOn
        #else
        return false
        #endif
    }

    /// Первая строка запуска программы, до создания `NSApplication`: в тихом режиме прячет все будущие окна.
    static func prepareLaunch() {
        #if DEBUG
        TestQuiet.install()
        #endif
    }

    /// Вид программы для системы: обычный (значок в Dock, меню); в тихом режиме — фоновый, активной её не сделать.
    static var launchPolicy: NSApplication.ActivationPolicy { isQuiet ? .prohibited : .regular }

    static func activate() {
        guard !isTestRun, !isQuiet else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Звук отказа («так нельзя»). В тихом режиме проверок молчит: прогон тестов не должен пищать человеку под руку.
    nonisolated static func beep() {
        guard !isQuiet else { return }
        NSSound.beep()
    }
}
