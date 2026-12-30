// Раскладка окон профилей по экрану сеткой.
import AppKit

/// Раскладка окон по экрану — чистый расчёт прямоугольников, без окон.
///
/// Пока окна помещаются, не становясь меньше наименьшего рабочего размера, они встают сеткой без наложения.
/// Когда окон больше, чем клеток, следующие ложатся вторым и третьим слоем на те же клетки со сдвигом вправо и вниз:
/// заголовок и левый край каждого нижнего окна остаются видны (по плашке профиля окно легко найти).
enum WindowGrid {
    /// Меньше этого окно браузера не делаем (тот же наименьший размер, что у окна: `BrowserWindowController`).
    static let minCell = NSSize(width: 520, height: 360)
    /// Сдвиг следующего слоя.
    static let step: CGFloat = 26
    /// Зазор между окнами (по 2 точки с каждой стороны клетки).
    static let gap: CGFloat = 2

    struct Shape: Equatable, Sendable {
        var cols: Int
        var rows: Int
        var cells: Int { cols * rows }
    }

    /// Сколько клеток наименьшего размера помещается на экране.
    static func capacity(in area: NSRect, minCell: NSSize = minCell) -> Shape {
        Shape(cols: max(1, Int(area.width / minCell.width)), rows: max(1, Int(area.height / minCell.height)))
    }

    /// Сетка для `count` окон: почти квадратная, но не мельче наименьшей клетки.
    static func shape(count: Int, in area: NSRect, minCell: NSSize = minCell) -> Shape {
        let cap = capacity(in: area, minCell: minCell)
        let shown = max(1, min(count, cap.cells))
        var cols = min(Int(Double(shown).squareRoot().rounded(.up)), cap.cols)
        var rows = (shown + cols - 1) / cols
        while rows > cap.rows, cols < cap.cols {
            cols += 1
            rows = (shown + cols - 1) / cols
        }
        return Shape(cols: cols, rows: rows)
    }

    /// Сколько слоёв помещается в клетку, пока окно слоя не станет меньше наименьшего.
    static func layers(cell: NSSize, minCell: NSSize = minCell, step: CGFloat = step) -> Int {
        max(1, Int(min(cell.width - minCell.width, cell.height - minCell.height) / step) + 1)
    }

    /// Прямоугольники для `count` окон в области `area` (координаты экрана: ось Y вверх). Первое окно — слева сверху,
    /// дальше по строкам. Окна сверх числа клеток — следующим слоем со сдвигом; когда и слои кончились — по кругу.
    static func frames(count: Int, in area: NSRect, minCell: NSSize = minCell, gap: CGFloat = gap, step: CGFloat = step) -> [NSRect] {
        guard count > 0, area.width > 0, area.height > 0 else { return [] }
        let s = shape(count: count, in: area, minCell: minCell)
        let w = area.width / CGFloat(s.cols), h = area.height / CGFloat(s.rows)
        let depth = layers(cell: NSSize(width: w, height: h), minCell: minCell, step: step)
        return (0..<count).map { i in
            let cell = i % s.cells
            let shift = CGFloat((i / s.cells) % depth) * step
            let c = cell % s.cols, r = cell / s.cols
            // Слой сдвигается вправо и вниз: левый нижний угол клетки остаётся на месте, окно становится меньше.
            return NSRect(x: area.minX + CGFloat(c) * w + shift, y: area.maxY - CGFloat(r + 1) * h, width: w - shift, height: h - shift)
                .insetBy(dx: gap, dy: gap)
        }
    }
}

/// Рабочие наборы: «Открыть все и разложить» для выделенных профилей, группы или тега и «Закрыть все окна профилей».
///
/// Открывает не больше, чем осталось до предела WebKit (`StoreBudget`: 150 разных профилей за запуск) — уже знакомые
/// профили запас не тратят. Больше `askAbove` новых окон — сначала вопрос. Окна открываются по одному, а не одним
/// рывком: пульт не замирает, прокси проверяются воротами как при обычном открытии.
@MainActor
enum WorkSet {
    /// Больше стольких новых окон за раз — сначала вопрос.
    nonisolated static let askAbove = 20
    /// Пауза между окнами: экран успевает рисоваться.
    static var pace: Duration = .milliseconds(20)

    /// Что будет сделано с набором профилей.
    struct Plan: Equatable, Sendable {
        /// Откроются новым окном.
        var open: [UUID] = []
        /// Уже открыты: их окна просто встанут в сетку.
        var present: [UUID] = []
        /// Не откроются: запас профилей с запуска исчерпан.
        var overBudget: [UUID] = []
        /// Порядок окон в сетке (открытые и те, что откроются).
        var arranged: [UUID] = []

        var isEmpty: Bool { arranged.isEmpty }
    }

    /// План без окон и без базы. `usable` — профиль можно открыть (обычный, не в архиве и не удаляется);
    /// `isOpen` — у него уже есть окно; `isCounted` — его хранилище уже в счёте запаса; `budgetLeft` — сколько
    /// незнакомых профилей ещё можно открыть.
    nonisolated static func plan(_ ids: [UUID], usable: (UUID) -> Bool, isOpen: (UUID) -> Bool, isCounted: (UUID) -> Bool,
                                 budgetLeft: Int) -> Plan {
        var plan = Plan()
        var left = budgetLeft
        var seen = Set<UUID>()
        for id in ids where seen.insert(id).inserted && usable(id) {
            if isOpen(id) {
                plan.present.append(id)
            } else if isCounted(id) {
                plan.open.append(id)
            } else if left > 0 {
                left -= 1
                plan.open.append(id)
            } else {
                plan.overBudget.append(id)
                continue
            }
            plan.arranged.append(id)
        }
        return plan
    }

    /// План для настоящих профилей программы.
    static func plan(_ ids: [UUID]) -> Plan {
        let app = BrowserApp.shared
        return plan(ids, usable: { app.profiles.profile($0)?.state == .active },
                    isOpen: { app.windows.topWindow(of: $0) != nil },
                    isCounted: { id in app.profiles.profile(id).map { app.registry.isCounted($0.storeUUID) } ?? false },
                    budgetLeft: app.registry.budgetLeft)
    }

    /// Вопрос «Открыть окон: N?» (`skipped` — сколько профилей не откроется из-за запаса). Подменяется в тестах.
    static var confirm: @MainActor (_ windows: Int, _ skipped: Int) -> Bool = { n, skipped in
        var text = String(localized: "Каждый профиль откроется в своём окне, окна разложатся по экрану. Это займёт память и время.")
        if skipped > 0 { text += "\n\n" + skippedText(skipped) }
        return NSAlert.ask(String(localized: "Открыть окон: \(n)?"), text, yes: String(localized: "Открыть"))
    }

    static func skippedText(_ n: Int) -> String {
        String(localized: "Не откроются: \(n) — с запуска открыто слишком много профилей. Перезапустите Kaban, и счёт начнётся с нуля.")
    }

    /// Куда раскладывать: рабочая область экрана, на котором пульт (иначе — окна впереди, иначе главного). Подменяется в тестах.
    static var area: @MainActor () -> NSRect = {
        (ControlCenter.window?.screen ?? NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
    }

    /// Идущее открытие набора (окна открываются по одному).
    private(set) static var running: Task<Void, Never>?

    /// «Открыть все и разложить». Возвращает план; nil — открывать нечего или человек отказался.
    /// `confirmed` — про число окон уже спросили (команда системы спрашивает своим окном).
    @discardableResult
    static func openAndTile(_ ids: [UUID], confirmed: Bool = false) -> Plan? {
        guard KabanLock.shared.isOpen else { return nil }   // запертый Kaban окон не открывает
        let plan = plan(ids)
        guard !plan.isEmpty else {
            if plan.overBudget.isEmpty { AppFocus.beep() } else { notifySkipped(plan.overBudget) }
            return nil
        }
        if !confirmed, plan.open.count > askAbove, !confirm(plan.open.count, plan.overBudget.count) { return nil }
        if !plan.overBudget.isEmpty { notifySkipped(plan.overBudget) }
        let frames = WindowGrid.frames(count: plan.arranged.count, in: area())
        running?.cancel()
        running = Task { @MainActor in
            await open(plan, frames: frames)
            if !Task.isCancelled { running = nil }
        }
        return plan
    }

    private static func open(_ plan: Plan, frames: [NSRect]) async {
        let app = BrowserApp.shared
        let model = ProfilesWindow.model
        var first: BrowserWindowController?
        for (i, id) in plan.arranged.enumerated() {
            if i > 0 { try? await Task.sleep(for: pace) }
            if Task.isCancelled { return }
            guard app.profiles.profile(id)?.state == .active, i < frames.count else { continue }   // профиль успели убрать
            let wc: BrowserWindowController
            if let open = app.windows.topWindow(of: id) {
                wc = open
            } else {
                model.launching.insert(id)
                model.launchStarted[id] = Date()
                wc = app.windows.openWindow(profile: .persistent(id), urls: [], frame: frames[i])
            }
            place(wc, frames[i])
            if first == nil { first = wc }
        }
        model.updateLaunching()
        KabanLock.shared.front(first?.window, key: true)   // первое окно набора — впереди и с клавиатурой
        AppFocus.activate()
    }

    private static func place(_ wc: BrowserWindowController, _ frame: NSRect) {
        guard let w = wc.window, !w.styleMask.contains(.fullScreen) else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.setFrame(frame, display: true, animate: false)
        WindowFrameMemory.markPlaced(w)   // клетка сетки — не выбор человека: за профилем не запоминается
        KabanLock.shared.front(w)
    }

    /// «Разложить окна сеткой»: уже открытые окна браузера — по экрану, по порядку номеров профилей (частные — в конце).
    @discardableResult
    static func tileOpenWindows() -> Int {
        guard KabanLock.shared.isOpen else { return 0 }   // запертый Kaban окон не трогает
        let numbers = ProfileListCache.shared.numbers
        let wcs = BrowserApp.shared.windows.controllers
            .filter { $0.window.map { !$0.styleMask.contains(.fullScreen) && !$0.isMiniaturized } ?? false }
            .enumerated()
            .sorted { a, b in
                let na = a.element.ref.profileID.flatMap { numbers[$0] } ?? Int.max, nb = b.element.ref.profileID.flatMap { numbers[$0] } ?? Int.max
                return na != nb ? na < nb : a.offset < b.offset
            }
            .map(\.element)
        guard !wcs.isEmpty else { AppFocus.beep(); return 0 }
        let frames = WindowGrid.frames(count: wcs.count, in: area())
        for (wc, f) in zip(wcs, frames) { place(wc, f) }
        return wcs.count
    }

    /// «Закрыть все окна профилей»: пульт и частные окна остаются. Окна с вкладками можно вернуть («Вернуть», ⌘Z).
    @discardableResult
    static func closeAllProfileWindows(except kept: Set<UUID> = []) -> Int {
        running?.cancel()
        running = nil
        let app = BrowserApp.shared
        app.windows.stopRestore(except: kept)   // возврат сеанса ещё идёт — следующая порция окна бы открыла снова
        let snaps = app.windows.closeAllProfileWindows(except: kept)
        guard !snaps.isEmpty else { return 0 }
        let profiles = Set(snaps.compactMap(\.ref.profileID))
        let stamp = UUID()
        app.windows.park(snaps, stamp: stamp)
        let parked = app.windows.parkedProfiles(stamp: stamp)
        // Снимки держат состояние страниц (в нём может быть набранное в формах) — возврат забывается, как всё скрытое.
        UndoCenter.offer(String(localized: "Закрыто окон: \(snaps.count)"), actionName: String(localized: "закрытие окон профилей"),
                         holdsSecret: true, profiles: profiles) {
            app.windows.undoClose(snaps, stamp: stamp, parked: parked)
        }
        return snaps.count
    }

    /// «Не откроются: N · Показать»: какие именно профили остались закрытыми, человек видит по кнопке.
    static func notifySkipped(_ ids: [UUID]) {
        Toast.show(verbatim: skippedText(ids.count), in: Toast.controlCenterWindow,
                   action: Toast.Action(String(localized: "Показать")) { showSkipped(ids) }, isError: true)
    }

    /// Выделить в таблице пульта профили, которые не открылись (им не хватило запаса).
    static func showSkipped(_ ids: [UUID]) {
        let alive = ids.filter { BrowserApp.shared.profiles.profile($0)?.state == .active }
        guard !alive.isEmpty else { return }
        ControlCenter.show(.profiles())
        ProfilesWindow.model.reveal(alive)
    }

    // MARK: Что открывать

    /// Что откроет команда «Открыть все и разложить» из меню «Окно» и ⌘K: два и больше выделенных в пульте профиля —
    /// они; иначе — все профили списка, который сейчас показан в «Профилях» (группа, тег, поиск, «Требует внимания»).
    /// Архив не открывается.
    static var target: (ids: [UUID], selected: Bool) {
        let m = ProfilesWindow.model
        guard m.section != .archived else { return ([], false) }
        let picked = m.selectedVisible
        return picked.count >= 2 ? (picked, true) : (m.rows.map(\.id), false)
    }

    /// Обычные профили группы — в порядке списка.
    static func profiles(inGroup g: UUID) -> [UUID] {
        BrowserApp.shared.profiles.profiles.filter { $0.state == .active && $0.groupID == g }.map(\.id)
    }

    /// Обычные профили с тегом — в порядке списка.
    static func profiles(tagged tag: String) -> [UUID] {
        let map = ProfileListCache.shared.tagMap
        return BrowserApp.shared.profiles.profiles.filter { $0.state == .active && map[$0.id]?.contains(tag) == true }.map(\.id)
    }
}

// MARK: - Меню «Окно» и ⌘K

/// Пункты меню «Окно» про рабочие наборы. Работают и без открытого окна.
@MainActor
final class WorkSetActions: NSObject, NSMenuItemValidation {
    static let shared = WorkSetActions()

    @objc func openAllAndTile(_ sender: Any?) { WorkSet.openAndTile(WorkSet.target.ids) }
    @objc func tileWindows(_ sender: Any?) { WorkSet.tileOpenWindows() }
    @objc func closeAllProfileWindows(_ sender: Any?) { ProfileCloseGuard.closeAll() }

    static var openAllTitle: String { String(localized: "Открыть все и разложить") }
    static var openSelectedTitle: String { String(localized: "Открыть выделенные и разложить") }
    static var tileTitle: String { String(localized: "Разложить окна сеткой") }
    static var closeAllTitle: String { String(localized: "Закрыть все окна профилей") }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(openAllAndTile(_:)):
            let t = WorkSet.target
            item.title = t.selected ? Self.openSelectedTitle : Self.openAllTitle
            return !t.ids.isEmpty
        case #selector(tileWindows(_:)): return !BrowserApp.shared.windows.controllers.isEmpty
        case #selector(closeAllProfileWindows(_:)): return !BrowserApp.shared.windows.profileWindows.isEmpty
        default: return true
        }
    }

    /// Дописать пункты в меню «Окно» (перед списком окон, после синхронизатора).
    static func addItems(to menu: NSMenu) {
        for (title, action) in [(openAllTitle, #selector(openAllAndTile(_:))), (tileTitle, #selector(tileWindows(_:))),
                                (closeAllTitle, #selector(closeAllProfileWindows(_:)))] {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = shared
            menu.addItem(it)
        }
        menu.addItem(.separator())
    }
}

extension QuickOpenCommand {
    /// Команды ⌘K про рабочие наборы и список «Требует внимания» (часть таблицы `QuickOpenCommand.all`).
    static var workSetCommands: [QuickOpenCommand] {
        let rows: [QuickOpenCommand] = [
            QuickOpenCommand("openAllAndTile", WorkSetActions.openAllTitle, "rectangle.3.group",
                             ["открыть все", "разложить", "сетка", "набор", "группа", "open all", "arrange", "grid", "tile", "workspace"]) { _ in
                WorkSet.openAndTile(WorkSet.target.ids) },
            QuickOpenCommand("tileWindows", WorkSetActions.tileTitle, "rectangle.split.2x2",
                             ["разложить", "сетка", "окна", "по экрану", "arrange", "grid", "tile", "windows"]) { _ in WorkSet.tileOpenWindows() },
            QuickOpenCommand("closeAllProfileWindows", WorkSetActions.closeAllTitle, "xmark.rectangle",
                             ["закрыть все", "окна", "профили", "close all", "windows"]) { _ in ProfileCloseGuard.closeAll() },
            QuickOpenCommand("profilesUsualOrder", ProfilesModel.usualOrderTitle, "arrow.up.arrow.down",
                             ["обычный порядок", "сортировка", "сбросить сортировку", "профили", "sort", "order", "reset"]) { _ in
                ProfilesWindow.model.sortOrder = []; ControlCenter.show(.profiles()) },
            QuickOpenCommand("attention", String(localized: "Требует внимания"), "exclamationmark.triangle",
                             ["требует внимания", "проблемы", "не отвечает", "светофор", "здоровье", "attention", "problems", "health"]) { _ in
                ProfileAttention.shared.show(); ControlCenter.show() },
            QuickOpenCommand("replaceDeadProxies", String(localized: "Заменить неотвечающие прокси…"), "arrow.triangle.2.circlepath",
                             ["заменить прокси", "не отвечает", "мёртвые прокси", "нерабочие", "свободный прокси", "replace proxies", "dead", "not responding"]) { _ in
                ControlCenter.show(); ProfilesModel.replaceAllDead() },
        ]
        return rows
    }
}
