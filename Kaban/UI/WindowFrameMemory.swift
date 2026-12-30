import AppKit

/// Память размера и места окна — своя на каждый профиль: профиль открывается там и таким, каким его окно оставили.
///
/// Хранится в общих настройках программы (таблица `settings`, ключ `window.frame.<номер профиля>`) — своей таблицы
/// и новой версии базы не нужно. Запоминается при закрытии окна и при сохранении сеанса; возвращается первому окну
/// профиля (второе окно того же профиля встаёт рядом лесенкой).
/// Не запоминаются: частные окна, окно на весь экран и окно, которое программа сама поставила в клетку сетки
/// («Открыть все и разложить», «Разложить окна сеткой», синхронизатор) и человек после этого не двигал.
/// Под тестами выключена: тест включает её сам.
@MainActor
enum WindowFrameMemory {
    static let keyPrefix = "window.frame."

    static var isOn = NSClassFromString("XCTestCase") == nil
    /// Рабочие области экранов (без строки меню и Dock), главный — первым. Подменяется в тестах.
    static var screens: @MainActor () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }
    /// Меньше окно браузера не бывает (`BrowserWindowController`).
    static let minSize = NSSize(width: 520, height: 360)

    static func key(_ id: UUID) -> String { keyPrefix + id.uuidString }

    // MARK: Запись

    /// Рамка, записанная за профилем, как есть (без подгонки под экраны).
    static func stored(_ id: UUID) -> NSRect? {
        guard let text = BrowserApp.shared.database.setting(key(id)), !text.isEmpty else { return nil }
        let r = NSRectFromString(text)
        return r.width >= 1 && r.height >= 1 ? r : nil
    }

    static func store(_ frame: NSRect, for id: UUID) {
        guard frame.width >= minSize.width, frame.height >= minSize.height else { return }
        BrowserApp.shared.database.setSetting(key(id), NSStringFromRect(frame.integral))
    }

    static func forget(_ id: UUID) { BrowserApp.shared.database.setSetting(key(id), nil) }

    /// Запомнить рамку окна за его профилем. false — запоминать нечего (частное окно, весь экран, клетка сетки).
    @discardableResult
    static func remember(_ wc: BrowserWindowController) -> Bool {
        guard isOn, case .persistent(let id) = wc.ref, let w = wc.window else { return false }
        guard !w.styleMask.contains(.fullScreen) else { return false }
        guard BrowserApp.shared.profiles.profile(id) != nil else { return false }
        if let cell = placed[ObjectIdentifier(w)], near(cell, w.frame) { return false }
        store(w.frame, for: id)
        pruneIfNeeded()
        return true
    }

    // MARK: Клетки сетки

    /// Рамки, которые окнам поставила сама программа (клетка сетки). Пока окно стоит ровно в ней — это не выбор человека.
    private static var placed: [ObjectIdentifier: NSRect] = [:]

    /// Программа поставила окно в клетку сетки.
    static func markPlaced(_ window: NSWindow?) {
        guard let window else { return }
        placed[ObjectIdentifier(window)] = window.frame
    }

    static func windowClosed(_ window: NSWindow?) {
        guard let window else { return }
        placed[ObjectIdentifier(window)] = nil
    }

    private static func near(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    // MARK: Возврат

    /// Рамка для нового первого окна профиля: записанная, подогнанная под нынешние экраны. nil — памяти нет.
    static func frame(for id: UUID) -> NSRect? {
        guard isOn, let saved = stored(id) else { return nil }
        return fitted(saved, screens: screens(), minSize: minSize)
    }

    /// Рамка окна из снимка (сеанс, припаркованный профиль) на нынешних экранах: целиком на экране — как была;
    /// экрана больше нет — по центру главного. Размер не растёт: окно возвращается таким, каким его закрыли.
    static func onScreen(_ frame: NSRect) -> NSRect {
        fitted(frame, screens: screens(), minSize: NSSize(width: 1, height: 1)) ?? frame
    }

    /// Подогнать записанную рамку под экраны, которые есть сейчас.
    /// - Окно целиком на экране — как было.
    /// - Вылезает за край (экран стал меньше, сменили разрешение) — ужимается до экрана и сдвигается внутрь.
    /// - Экрана, где стояло окно, больше нет (отключили второй монитор) — тот же размер по центру главного экрана.
    /// nil — экранов нет или рамка негодная.
    static func fitted(_ frame: NSRect, screens: [NSRect], minSize: NSSize) -> NSRect? {
        guard frame.width >= 1, frame.height >= 1, let main = screens.first(where: { $0.width >= 1 && $0.height >= 1 }) else { return nil }
        func area(_ r: NSRect) -> CGFloat { r.isNull || r.isEmpty ? 0 : r.width * r.height }
        // Экран, на котором окна больше всего.
        let home = screens.max { area($0.intersection(frame)) < area($1.intersection(frame)) }.flatMap { area($0.intersection(frame)) > 0 ? $0 : nil }
        let screen = home ?? main
        var r = frame
        r.size.width = min(max(r.width, minSize.width), screen.width)
        r.size.height = min(max(r.height, minSize.height), screen.height)
        if home == nil {
            r.origin.x = screen.midX - r.width / 2
            r.origin.y = screen.midY - r.height / 2
        } else {
            r.origin.x = min(max(r.minX, screen.minX), screen.maxX - r.width)
            r.origin.y = min(max(r.minY, screen.minY), screen.maxY - r.height)
        }
        return r.integral
    }

    // MARK: Уборка

    private static var prunedAt: (store: ObjectIdentifier, count: Int)?

    /// Профиль удалили — его запись больше не нужна. Перебор настроек идёт, только когда профилей стало меньше
    /// (и один раз после запуска).
    static func pruneIfNeeded() {
        let store = BrowserApp.shared.profiles
        let now = (store: ObjectIdentifier(store), count: store.profiles.count)
        if let p = prunedAt, p.store == now.store, now.count >= p.count { prunedAt = now; return }
        prunedAt = now
        prune()
    }

    /// Убрать записи профилей, которых больше нет. Возвращает число убранных.
    @discardableResult
    static func prune() -> Int {
        let app = BrowserApp.shared
        let alive = Set(app.profiles.profiles.map { $0.id.uuidString })
        var n = 0
        for k in app.database.settingKeys(prefix: keyPrefix) where !alive.contains(String(k.dropFirst(keyPrefix.count))) {
            app.database.setSetting(k, nil)
            n += 1
        }
        return n
    }
}
