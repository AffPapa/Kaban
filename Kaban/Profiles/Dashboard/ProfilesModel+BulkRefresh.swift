import Foundation

/// Перерисовка таблицы профилей во время большой пачки.
///
/// «Создать несколько» и вставка списка идут порциями по 50, и каждая порция рассылает «профили изменились»
/// (с тегами — дважды). Рисовать на каждую всю растущую таблицу — цена растёт как квадрат числа профилей.
/// Поэтому тот, кто ведёт пачку, берёт её в скобки `beginBulk()` / `endBulk()`: внутри скобок таблица перерисовывается
/// сразу на первую порцию, а дальше — не чаще раза в `BulkRefresh.every` и не чаще, чем раз в три длительности самой
/// перерисовки (на главном потоке остаётся время для создания). В конце пачки — одна итоговая перерисовка.
///
/// Без скобок так же придерживается только «буря» рассылок «пароли изменились»: список аккаунтов пишет пароль на
/// каждую строку, и больше `stormFrom` таких рассылок за секунду человек руками сделать не может.
/// Одиночные правки вне скобок рисуются сразу.
struct BulkRefresh {
    /// Сколько пачек идёт сейчас (скобки могут вкладываться: список аккаунтов → прокси → профили).
    var depth = 0
    /// Рассылка пришла, а таблица с тех пор не рисовалась.
    var pending = false
    /// Перерисовка запрошена и ещё не закончилась.
    var rendering = false
    /// Раньше этого времени (от запуска системы) следующая перерисовка не начинается.
    var notBefore: TimeInterval = 0
    var timer: Timer?
    /// Сколько перерисовок сделано с передышкой и сколько рассылок отложено (для тестов).
    var redraws = 0, held = 0
    /// Сколько раз раздел «Профили» заново строил таблицу (для тестов: буква в поиске и закрытый пульт её не строят).
    var tableBuilds = 0

    /// Буря рассылок «пароли изменились»: счёт за текущую секунду и до какого времени буря считается идущей.
    var stormCount = 0
    var stormWindow: TimeInterval = 0
    var stormUntil: TimeInterval = 0

    /// Наименьшая пауза между перерисовками внутри пачки, секунды.
    static let every: TimeInterval = 0.4
    /// Пауза не короче стольких длительностей последней перерисовки.
    static let restFactor: Double = 3
    /// Больше стольких рассылок «пароли изменились» за секунду — буря.
    static let stormFrom = 20
    /// Буря считается законченной через столько секунд после последней рассылки.
    static let stormTail: TimeInterval = 1

    /// Рассылка «пароли изменились»: идёт ли буря.
    mutating func passwordStorm(_ now: TimeInterval) -> Bool {
        if now < stormUntil { stormUntil = now + Self.stormTail; return true }
        if now - stormWindow > 1 { stormWindow = now; stormCount = 0 }
        stormCount += 1
        guard stormCount > Self.stormFrom else { return false }
        stormUntil = now + Self.stormTail
        return true
    }
}

@MainActor
extension ProfilesModel {
    /// Начало большой пачки: дальше перерисовки таблицы идут с передышкой. Парный вызов — `endBulk()`.
    func beginBulk() { bulk.depth += 1 }

    /// Конец пачки: отложенная перерисовка делается сразу — на экране итог.
    func endBulk() {
        guard bulk.depth > 0 else { return }
        bulk.depth -= 1
        guard bulk.depth == 0 else { return }
        bulk.timer?.invalidate()
        bulk.timer = nil
        bulk.rendering = false
        bulk.notBefore = 0
        if bulk.pending {
            bulk.pending = false
            if Self.pultHidden() { markStale() } else { redrawNow() }
        }
        // Окно пульта и таблица «Прокси» придерживались вместе с таблицей — их итог в том же витке.
        ControlCenter.model.bulkFollower.ended()
        ProxiesWindow.model.bulkFollower.ended()
    }

    /// Придерживать ли перерисовку по этой рассылке: идёт пачка в скобках или буря рассылок о паролях.
    func bulkHolds(_ n: Notification.Name) -> Bool {
        if bulk.depth > 0 { return true }
        return n == .kabanPasswordsChanged && bulk.passwordStorm(ProcessInfo.processInfo.systemUptime)
    }

    /// Можно ли перерисовать прямо сейчас (внутри пачки). Нельзя — рассылка запоминается, перерисовка будет позже одна.
    func bulkMayRedrawNow() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if !bulk.rendering, now >= bulk.notBefore {
            bulk.pending = false
            bulk.redraws += 1
            bulk.rendering = true
            // Ведомые (окно пульта, таблица «Прокси») показывают накопленное этой же перерисовкой.
            ControlCenter.model.bulkFollower.withTable()
            ProxiesWindow.model.bulkFollower.withTable()
            // Таймер с нулевой задержкой срабатывает на следующем витке главного цикла — уже после того, как окно
            // перерисовалось. От этого момента и отсчитывается передышка.
            let started = now
            let done = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.bulkRedrawFinished(started: started) }
            }
            RunLoop.main.add(done, forMode: .common)
            return true
        }
        bulk.pending = true
        bulk.held += 1
        if !bulk.rendering { scheduleBulkRedraw() }
        return false
    }

    /// Таблица только что построена из нынешних строк: всё, что пришло до этого, уже на экране.
    /// (Рассылки одного витка главного цикла — например, «профили» и следом «теги» — рисуются одной перерисовкой.)
    func tableRendered() { bulk.pending = false; bulk.tableBuilds += 1 }

    private func bulkRedrawFinished(started: TimeInterval) {
        guard bulk.rendering else { return }
        let now = ProcessInfo.processInfo.systemUptime
        bulk.rendering = false
        bulk.notBefore = now + max(BulkRefresh.every, BulkRefresh.restFactor * (now - started))
        if bulk.pending { scheduleBulkRedraw() }
    }

    /// Отложенная перерисовка: одна, когда кончится передышка.
    private func scheduleBulkRedraw() {
        guard bulk.timer == nil else { return }
        let delay = max(0.01, bulk.notBefore - ProcessInfo.processInfo.systemUptime)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.bulk.timer = nil
                guard self.bulk.pending else { return }
                if Self.pultHidden() { self.bulk.pending = false; self.markStale(); return }
                if self.bulkMayRedrawNow() { self.redrawNow() }
            }
        }
        bulk.timer = t
        RunLoop.main.add(t, forMode: .common)
    }
}
