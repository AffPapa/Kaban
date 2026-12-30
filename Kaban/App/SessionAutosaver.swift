import AppKit

/// Открытые окна и вкладки сохраняются не только при выходе: после падения, принудительного завершения
/// или перезагрузки Mac возвращается почти последний набор вкладок.
///
/// Как устроено (без нагрузки):
/// - раз в `interval` секунд считается короткий отпечаток сеанса (окна, адреса вкладок, выбранная, рамка);
///   база пишется, только если отпечаток изменился;
/// - при уходе программы в фон сохраняется сразу, если что-то изменилось;
/// - пустой сеанс (нет окон профилей) не пишется: последнее закрытое окно сохраняет себя само,
///   и его вкладки должны вернуться при запуске.
@MainActor
final class SessionAutosaver {
    static let shared = SessionAutosaver()

    /// Отпечаток сеанса; пустая строка — сохранять нечего. В тестах подменяется.
    var signature: () -> String = { SessionAutosaver.currentSignature() }
    /// Запись сеанса в базу. В тестах подменяется. По ходу работы пишутся только изменившиеся окна; уход в фон пишет всё.
    var save: () -> Bool = { BrowserApp.shared.saveSession(changedOnly: !SessionAutosaver.writesAll) }
    /// Сейчас идёт полное сохранение (уход в фон): окна, которые не менялись, тоже переписываются.
    private(set) static var writesAll = false
    /// Пропускать сохранение (идёт выход — там сохранение своё; окна ещё возвращаются порциями — сеанс в базе пока прежний).
    var isSuspended: () -> Bool = { BrowserApp.shared.isTerminating || BrowserApp.shared.windows.isRestoring }

    /// Сколько операций сейчас держат сохранение на паузе (пересоздание вкладок профиля — `reapplyProfile`).
    private(set) var pauses = 0
    var isPaused: Bool { pauses > 0 }
    /// Приостановить сохранение: вкладки профиля закрыты и откроются только на следующем витке —
    /// сеанс без них записывать нельзя. Каждой паузе — свой `resume()`.
    func pause() { pauses += 1 }
    func resume() { pauses = max(0, pauses - 1) }

    private(set) var lastSaved: String?
    private(set) var saveCount = 0
    /// Запись сорвалась: пауза до следующей попытки, с. Растёт вдвое (10, 20, 40, не больше минуты) — стойкий сбой базы
    /// не должен каждые пять секунд снимать все вкладки заново. Удалась — снова 0: проверка идёт в обычном шаге.
    private(set) var retryPause: TimeInterval = 0
    private var retryAt: Date?
    static let longestRetryPause: TimeInterval = 60
    /// Часы. В тестах подменяются.
    var now: () -> Date = { Date() }
    private var timer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var windowsObserver: NSObjectProtocol?
    private var interval: TimeInterval = 5
    /// Есть ли что сохранять. В тестах подменяется.
    var hasWindows: () -> Bool = { !BrowserApp.shared.windows.controllers.isEmpty }
    /// Идёт ли проверка по времени: пока окон браузера нет, таймер не живёт и Mac не будит.
    var isTicking: Bool { timer != nil }

    /// `changed` — окна уже не те, что в базе (Kaban открыли ссылкой, и она добавилась к прошлым вкладкам):
    /// первая же проверка сеанс запишет, не дожидаясь, пока человек что-то поменяет.
    func start(interval: TimeInterval = 5, changed: Bool = false) {
        stop()
        lastSaved = changed ? nil : signature()   // сеанс при запуске уже лежит в базе — не переписывать его сразу
        self.interval = interval
        refreshTimer()
        windowsObserver = NotificationCenter.watch(.kabanWindowsChanged) { [weak self] in self?.refreshTimer() }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.saveIfChanged(all: true) }
        }
    }

    /// Таймер нужен, только пока открыто хоть одно окно браузера.
    private func refreshTimer() {
        guard hasWindows() else { timer?.invalidate(); timer = nil; return }
        guard timer == nil else { return }
        timer = .common(interval, slack: interval / 2) { [weak self] in _ = self?.saveIfChanged() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let windowsObserver { NotificationCenter.default.removeObserver(windowsObserver) }
        windowsObserver = nil
    }

    /// Сохранить, если сеанс изменился с прошлого сохранения. true — записали. `all` — переписать и окна, что не менялись.
    @discardableResult
    func saveIfChanged(all: Bool = false) -> Bool {
        guard pauses == 0, !isSuspended() else { return false }
        Self.writesAll = all
        defer { Self.writesAll = false }
        let sig = signature()
        guard !sig.isEmpty, sig != lastSaved else { return false }
        if let retryAt, now() < retryAt { return false }   // недавно не записалось — ждём своей паузы
        guard save() else {
            retryPause = min(Self.longestRetryPause, retryPause == 0 ? interval * 2 : retryPause * 2)
            retryAt = now().addingTimeInterval(retryPause - interval / 2)   // таймер идёт с допуском в полшага
            return false
        }
        retryPause = 0
        retryAt = nil
        lastSaved = sig
        saveCount += 1
        return true
    }

    /// Короткий отпечаток: профиль окна, рамка, выбранная вкладка и адреса вкладок (без снимков состояния страниц).
    static func currentSignature() -> String {
        var parts: [String] = []
        for wc in BrowserApp.shared.windows.controllers {
            guard case .persistent = wc.ref else { continue }
            parts.append(windowSignature(wc))
        }
        return parts.joined(separator: "\n--\n")
    }

    /// Отпечаток одного окна: по нему сохранение понимает, что окно не менялось и переписывать его не нужно.
    static func windowSignature(_ wc: BrowserWindowController) -> String {
        guard case .persistent(let pid) = wc.ref else { return "" }
        var line = pid.uuidString + "|" + String(wc.selectedIndex) + wc.split.signature
        if let f = wc.window?.frame { line += "|" + NSStringFromRect(f) }
        for t in wc.tabs {
            line += "\n" + (t.url?.absoluteString ?? "") + (t.pinned ? "|p" : "") + (t.groupID.map { "|" + $0.uuidString } ?? "") + (t.customName.map { "|" + $0 } ?? "")
        }
        return line
    }
}
