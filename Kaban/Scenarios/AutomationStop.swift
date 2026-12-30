// «Остановить всю автоматику»: одна команда для меню «Инструменты», ⌘K и «Команд» macOS. Своей остановки здесь нет —
// зовутся готовые функции сценариев, прогрева, синхронизатора и автообновления вкладок.
import AppKit

@MainActor
enum AutomationStop {
    /// Что остановлено.
    struct Report: Equatable {
        var scenario = false
        /// Проходы прогрева: запущенные руками и расписанием, идущие и ждущие в очереди.
        var warmRuns = 0
        /// Сколько профилей ждало «Прогрева сам» в момент остановки.
        var autoWarmWaiting = 0
        var sync = false
        /// «Прогрев сам» поставлен на паузу. Ставится всегда, когда он включён, а не только если кто-то ждёт прямо сейчас:
        /// иначе новый профиль через минуту прогрелся бы сам.
        var autoWarmPaused = false
        /// У скольких вкладок выключено «Обновлять каждые…».
        var reloads = 0

        var isEmpty: Bool { !scenario && warmRuns == 0 && !autoWarmPaused && !sync && reloads == 0 }

        var text: String {
            guard !isEmpty else { return String(localized: "Автоматика не работала: останавливать нечего.") }
            var parts: [String] = []
            if scenario { parts.append(String(localized: "сценарий")) }
            if warmRuns > 0 { parts.append(String(localized: "прогрев, профилей: \(warmRuns)")) }
            if sync { parts.append(String(localized: "синхронизатор")) }
            if reloads > 0 { parts.append(String(localized: "обновление вкладок: \(reloads)")) }
            var lines: [String] = []
            if !parts.isEmpty { lines.append(String(localized: "Остановлено: \(parts.joined(separator: "; ")).")) }
            if autoWarmPaused {
                lines.append(autoWarmWaiting > 0 ? String(localized: "Прогрев новых профилей приостановлен, ждут: \(autoWarmWaiting).")
                                                 : String(localized: "Прогрев новых профилей приостановлен") + ".")
            }
            if warmRuns > 0 { lines.append(String(localized: "Расписания сработают в свой следующий срок.")) }
            return lines.joined(separator: " ")
        }
    }

    /// «Прогрев сам» включён и не на паузе: новый профиль он прогреет сам, даже если сейчас никто не ждёт.
    private static var autoWarmOn: Bool { AutoWarm.shared.enabled && !AutoWarm.shared.paused }

    private static var autoWarmWaiting: Int {
        guard autoWarmOn else { return 0 }
        let c = AutoWarm.shared.queue.counts()
        return (c[.wait] ?? 0) + (c[.run] ?? 0)
    }

    /// Вкладки с «Обновлять каждые…» (`TabAutoReload`): они ходят в сеть сами, по времени.
    private static var reloadingTabs: [BrowserTab] {
        BrowserApp.shared.windows.controllers.flatMap(\.tabs).filter { $0.reloadMinutes != nil }
    }

    /// Есть ли что останавливать — для пункта меню.
    static var isAnythingRunning: Bool {
        ScenarioRunner.shared.isRunning || SyncSession.shared.isRunning || RobotQueue.shared.runs.contains { $0.state.isActive } || autoWarmOn
            || !reloadingTabs.isEmpty
    }

    /// Остановить всё. Прогрев — раньше сценария: остановленный сценарий освобождает профиль, и его ждущий проход тут же
    /// начал бы проверку прокси. «Прогрев сам» — раньше очереди: иначе он принял бы остановку за сбой и повторил бы проход.
    @discardableResult
    static func all() -> Report {
        var r = Report()
        r.autoWarmWaiting = autoWarmWaiting
        if autoWarmOn { AutoWarm.shared.pause(); r.autoWarmPaused = true }
        r.warmRuns = RobotQueue.shared.runs.filter { $0.state.isActive }.count
        if r.warmRuns > 0 { RobotQueue.shared.stopAll() }
        if ScenarioRunner.shared.isRunning { ScenarioRunner.shared.stop(); r.scenario = true }
        if SyncSession.shared.isRunning { SyncSession.shared.stop(); r.sync = true }
        for tab in reloadingTabs { tab.setAutoReload(nil); r.reloads += 1 }
        return r
    }

    /// Из меню и ⌘K: остановить и сказать, что остановлено. Приостановленный «Прогрев сам» возвращается кнопкой на плашке.
    static func byHand(in window: NSWindow? = nil) {
        let r = all()
        let resume = r.autoWarmPaused ? Toast.Action(String(localized: "Продолжить прогрев новых")) { AutoWarm.shared.resume() } : nil
        Toast.show(verbatim: r.text, in: window ?? (ControlCenter.isVisible ? ControlCenter.window : BrowserApp.shared.windows.frontmost?.window), action: resume)
    }
}
