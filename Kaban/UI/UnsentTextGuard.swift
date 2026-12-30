import AppKit
import WebKit

/// Вопрос о неотправленном тексте при закрытии одного окна (красная кнопка, ⇧⌘W) и при выходе (⌘Q).
/// При выходе тот же вопрос говорит о загрузках и о незаконченном прогреве.
/// Что считать набранным текстом, решает `BrowserTab.unsentTextScript`; ■ и «Закрыть все» спрашивает `ProfileCloseGuard`.
///
/// При выходе главная очередь может стоять (`terminate` позвали из неё же), поэтому здесь ответы страниц и таймер,
/// а не `Task`: иначе выход повис бы навсегда.
@MainActor
enum UnsentTextGuard {
    /// Закрыть окно с набранным текстом? Подменяется в тестах.
    static var confirmClose: @MainActor () -> Bool = {
        ask(String(localized: "Закрыть окно?"), String(localized: "На странице набран текст, который не отправлен. Он может пропасть."), String(localized: "Закрыть"))
    }
    /// Выйти с набранным текстом? `names` — чьи окна; `downloads` — сколько файлов качается; `warming` — сколько
    /// профилей не догрето. Подменяется в тестах.
    static var confirmQuit: @MainActor (_ names: [String], _ downloads: Int, _ warming: Int) -> Bool = { names, downloads, warming in
        ask(String(localized: "Завершить Kaban?"), quitText(names, downloads: downloads, warming: warming), String(localized: "Завершить"))
    }
    /// Выйти, когда текста нет, но прогрев не закончен (и, может быть, качаются файлы)? Подменяется в тестах.
    static var confirmQuitWarming: @MainActor (_ downloads: Int, _ warming: Int) -> Bool = { downloads, warming in
        ask(String(localized: "Завершить Kaban?"), busyText(downloads: downloads, warming: warming), String(localized: "Завершить"))
    }

    static func quitText(_ names: [String], downloads: Int, warming: Int = 0) -> String {
        // Запертый Kaban имён профилей не показывает и здесь.
        let text = names.isEmpty ? String(localized: "На странице набран текст, который не отправлен. Он может пропасть.")
            : String(localized: "Набран и не отправлен текст: \(ProfileCloseGuard.list(names)). Он может пропасть.")
        let busy = busyText(downloads: downloads, warming: warming)
        return busy.isEmpty ? text : text + "\n" + busy
    }

    /// Что ещё оборвёт выход: загрузки и прогрев. Пусто — ничего.
    static func busyText(downloads: Int, warming: Int) -> String {
        var lines: [String] = []
        if downloads > 0 { lines.append(String(localized: "Файлы ещё скачиваются: \(downloads)")) }
        if warming > 0 { lines.append(String(localized: "Прогрев не закончен: осталось профилей \(warming). Он прервётся; после запуска Kaban его можно продолжить.")) }
        return lines.joined(separator: "\n")
    }

    private static func ask(_ title: String, _ text: String, _ button: String) -> Bool {
        KabanLock.shared.ask(NSAlert(title, text, buttons: [button, String(localized: "Отмена")])) == .alertFirstButtonReturn
    }

    /// Обновить страницу с набранным текстом ради новой настройки сайта? Подменяется в тестах.
    static var confirmReload: @MainActor () -> Bool = {
        ask(String(localized: "Обновить страницу?"),
            String(localized: "На странице набран текст, который не отправлен. Он может пропасть. Настройка сохранена и подействует, когда страница обновится."),
            String(localized: "Обновить"))
    }

    /// Перезагрузка из-за смены настройки сайта (защита, блокировщик, картинки). На странице набран текст — сначала
    /// вопрос; отказ — страница остаётся как есть, настройка подействует при следующей загрузке.
    @discardableResult
    static func reload(_ tab: BrowserTab) -> Task<Void, Never> {
        // Спрашивать некого (страницы нет или текст в ней не держится) — перезагрузка сразу, как раньше.
        guard tab.canHoldText, tab.webViewIfLoaded != nil else {
            tab.reload()
            return Task {}
        }
        let (url, pending) = (tab.url, tab.pendingURL)
        return Task { @MainActor [weak tab] in
            guard let tab, !tab.isClosed else { return }
            if await tab.hasUnsentText(), !confirmReload() { return }
            // Пока страница отвечала, вкладку увели на другой адрес: он и так загрузится с новой настройкой, а перезагрузка его бы оборвала.
            guard !tab.isClosed, tab.url == url, tab.pendingURL == pending else { return }
            tab.reload()
        }
    }

    // MARK: Окно

    private static var asking: Set<ObjectIdentifier> = []

    /// Последнее ли это окно своего профиля: вместе с ним закрываются и страницы профиля в панели сайтов.
    private static func panelPages(closingWith wc: BrowserWindowController) -> [BrowserTab] {
        guard let pid = wc.ref.profileID, !BrowserApp.shared.windows.controllers.contains(where: { $0 !== wc && $0.ref == wc.ref }) else { return [] }
        return ProfileSidePages.shared.liveTabs(of: pid).filter(\.canHoldText)
    }

    /// true — окно пока не закрывать: страницы спрашивают. Терять нечего или человек согласился — позовётся `close`.
    static func holds(_ wc: BrowserWindowController, close: @escaping @MainActor () -> Void) -> Bool {
        let id = ObjectIdentifier(wc)
        if asking.contains(id) { return true }   // второе нажатие, пока ждём ответа
        let panel = panelPages(closingWith: wc)
        let tabs = wc.tabs.filter(\.canHoldText) + panel
        guard !tabs.isEmpty else { return false }
        asking.insert(id)
        check(wc, tabs, panelAsked: !panel.isEmpty, foundBefore: false, close: close)
        return true
    }

    /// Закрывается последняя вкладка окна (⌘W), а с ним — страницы профиля в панели сайтов: о тексте в них спрашиваем
    /// так же, как у красной кнопки. Саму вкладку не спрашиваем: её закрывают нарочно, и она вернётся по ⇧⌘T.
    static func holdsPanel(_ wc: BrowserWindowController, close: @escaping @MainActor () -> Void) -> Bool {
        let id = ObjectIdentifier(wc)
        if asking.contains(id) { return true }
        let panel = panelPages(closingWith: wc)
        guard !panel.isEmpty else { return false }
        asking.insert(id)
        check(wc, panel, panelAsked: true, foundBefore: false, close: close)
        return true
    }

    private static func check(_ wc: BrowserWindowController, _ tabs: [BrowserTab], panelAsked: Bool, foundBefore: Bool, close: @escaping @MainActor () -> Void) {
        let id = ObjectIdentifier(wc)
        typed(in: tabs) { [weak wc] found in
            guard let wc, BrowserApp.shared.windows.controllers.contains(where: { $0 === wc }) else { asking.remove(id); return }
            let any = foundBefore || !found.isEmpty
            // Пока ждали ответа, соседнее окно профиля закрылось: теперь это окно последнее, и с ним уйдут страницы панели.
            if !panelAsked {
                let panel = panelPages(closingWith: wc)
                if !panel.isEmpty { check(wc, panel, panelAsked: true, foundBefore: any, close: close); return }
            }
            asking.remove(id)
            if !any || confirmClose() { close() }
        }
    }

    // MARK: Пачка вкладок

    /// Закрыть несколько вкладок с набранным текстом? `n` — в скольких вкладках текст. Подменяется в тестах.
    static var confirmCloseTabs: @MainActor (_ n: Int) -> Bool = { n in
        ask(String(localized: "Закрыть вкладки?"), String(localized: "Во вкладках набран текст, который не отправлен (вкладок: \(n)). Он может пропасть."), String(localized: "Закрыть"))
    }

    /// Пачка вкладок закрывается одной командой («Закрыть другие», «справа», «дубли»): о набранном тексте — один вопрос.
    /// Спрашивать некого (страницы спят или пустые) — `close` зовётся сразу.
    static func closing(_ tabs: [BrowserTab], close: @escaping @MainActor () -> Void) {
        let live = tabs.filter { $0.canHoldText && $0.webViewIfLoaded != nil }
        guard !live.isEmpty else { close(); return }
        typed(in: live) { found in
            if found.isEmpty || confirmCloseTabs(found.count) { close() }
        }
    }

    // MARK: Выход

    private(set) static var isAskingQuit = false

    /// Можно ли выходить. Терять нечего — ответ сразу; иначе `.terminateLater`, а решение придёт в `reply`.
    /// Mac выключается или перезагружается — не спрашиваем ничего: выключение не ждёт.
    static func quit(systemGoesDown: Bool = isSystemGoingDown, downloads: Int = BrowserApp.shared.downloads.unfinishedCount,
                     warming: Int = RobotQueue.shared.quitLoses,
                     confirmDownloads: @escaping @MainActor () -> Bool = AppDelegate.confirmsLosingDownloads,
                     reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        if systemGoesDown { return .terminateNow }
        if isAskingQuit { return .terminateCancel }   // повторный ⌘Q, пока вопрос ещё открыт
        // Текста нет: о прогреве и загрузках — один вопрос, а не два подряд; только загрузки — прежний вопрос о них.
        let confirmNoText: @MainActor () -> Bool = { warming > 0 ? confirmQuitWarming(downloads, warming) : confirmDownloads() }
        let tabs = LivePages.all.filter(\.canHoldText)   // и страницы панели, и окна входа
        guard !tabs.isEmpty else { return confirmNoText() ? .terminateNow : .terminateCancel }
        isAskingQuit = true
        typed(in: tabs) { found in
            var names: [String] = []
            if KabanLock.shared.isOpen {
                for t in found { let n = ProfileNameMask.name(t.ref); if !names.contains(n) { names.append(n) } }
            }
            let ok = found.isEmpty ? confirmNoText() : confirmQuit(names, downloads, warming)
            isAskingQuit = false
            reply(ok)
        }
        return .terminateLater
    }

    /// Перезапуск ради замены базы из копии: те же вопросы, что при выходе (документы, набранный текст, прогрев).
    /// О загрузках спрашивают отдельно и раньше (`BackupCenter.mayInterruptDownloads`).
    static func mayRelaunch() async -> Bool {
        guard DocStore.shared.confirmsQuit(systemGoesDown: false) else { return false }
        return await withCheckedContinuation { c in
            let now = quit(systemGoesDown: false, downloads: 0, confirmDownloads: { true }) { c.resume(returning: $0) }
            if now != .terminateLater { c.resume(returning: now == .terminateNow) }
        }
    }

    private static var powerOffAt: Date?

    /// Узнать о выключении Mac заранее (зовётся при запуске).
    static func watchPowerOff() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { powerOffAt = Date() }
        }
    }

    /// Выход просит система (выключение, перезагрузка, конец сеанса), а не человек. Выключение могли отменить —
    /// через минуту отметка не действует.
    static var isSystemGoingDown: Bool {
        if let powerOffAt, Date().timeIntervalSince(powerOffAt) < 60 { return true }
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEQuitApplication) else { return false }
        return isSystemQuit(e)
    }

    static func isSystemQuit(_ e: NSAppleEventDescriptor) -> Bool {
        let why = AEKeyword(kAEQuitReason)
        return e.attributeDescriptor(forKeyword: why) != nil || e.paramDescriptor(forKeyword: why) != nil
    }

    // MARK: Страницы

    /// Спросить страницы; зависшая страница ждать себя не заставит (`ProfileCloseGuard.patience`).
    private static func typed(in tabs: [BrowserTab], then done: @escaping @MainActor ([BrowserTab]) -> Void) {
        var found: [BrowserTab] = [], left = tabs.count, finished = false
        let finish: @MainActor () -> Void = {
            guard !finished else { return }
            finished = true
            done(tabs.filter { t in found.contains { $0 === t } })
        }
        let timer = Timer.common(ProfileCloseGuard.patience, repeats: false, finish)
        for tab in tabs {
            guard tab.webViewIfLoaded != nil else { left -= 1; continue }
            Task { @MainActor in
                if await tab.hasUnsentText() { found.append(tab) }   // та же проверка, что у автообновления: все редакторы и кадры
                left -= 1
                if left == 0 { timer.invalidate(); finish() }
            }
        }
    }
}
