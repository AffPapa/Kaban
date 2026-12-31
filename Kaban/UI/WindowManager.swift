// Все окна браузера: открыть профиль, сохранить и вернуть окна и вкладки прошлого запуска.
import AppKit

struct TabSnapshot {
    var url: URL?
    var title: String
    var state: Data?
    var pinned: Bool
    var groupID: UUID?
    /// Имя, которое вкладке дал человек (`BrowserTab.customName`).
    var name: String? = nil

    /// В строке таблицы `tabs` имя едет в столбце заголовка, перед знаком-разделителем: схема базы не меняется.
    /// Из заголовка страницы разделитель вычищается: иначе сайт заголовком назначил бы вкладке «имя» сам.
    static let nameMark = "\u{1F}"
    var storedTitle: String {
        let page = title.replacingOccurrences(of: Self.nameMark, with: " ")
        return name.map { $0 + Self.nameMark + page } ?? page
    }
    static func split(storedTitle s: String) -> (name: String?, title: String) {
        guard let r = s.range(of: nameMark) else { return (nil, s) }
        return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
    }
}

struct WindowSnapshot {
    var ref: ProfileRef
    var frame: NSRect?
    var tabs: [TabSnapshot]
    var selected: Int
    /// Две страницы рядом (nil — половин нет).
    var split: SplitSnapshot?
}

struct ClosedTab {
    var ref: ProfileRef
    var tab: TabSnapshot
    var index: Int
    /// Метка закрытия окна (`WindowParking`): вкладка закрыта вместе с окном и вернётся вместе с профилем.
    var stamp: UUID?
    /// Когда закрыта: по этому времени очистка истории «за час» и «за сегодня» убирает вкладку из списка.
    /// nil — запись прежней версии, времени нет: такую убирает любая очистка истории профиля.
    var closedAt: Date? = Date()
    /// Опознавательный знак на время жизни программы (на диск не пишется): по нему ⌘K возвращает именно эту вкладку.
    var id = UUID()
    /// Значок страницы на миг закрытия (только в памяти): в ⌘K строка выглядит как вкладка. После перезапуска его нет.
    var icon: NSImage?
}

@MainActor
final class WindowManager {
    private(set) var usage = WindowUsage()
    private(set) var controllers: [BrowserWindowController] = [] {
        didSet {
            usage.update(controllers.map(\.ref))
            NotificationCenter.default.post(name: .kabanWindowsChanged, object: nil)
        }
    }
    /// Недавно закрытые вкладки (⇧⌘T). Список переживает перезапуск: лежит в настройках (`ClosedTabsMemory`).
    private(set) var closedTabs: [ClosedTab] {
        get {
            if let closedStore { return closedStore }
            let saved = ClosedTabsMemory.load()
            closedStore = saved
            return saved
        }
        set { closedStore = newValue; ClosedTabsMemory.save(newValue) }
    }
    private var closedStore: [ClosedTab]?
    /// Закрытые вкладки частных окон — только в памяти и только для ⌘K этого же окна: ни в настройки, ни в ⇧⌘T они не идут.
    /// Уходят вместе с последним окном своей частной сессии.
    private(set) var privateClosedTabs: [ClosedTab] = []
    var lastActiveProfileID: UUID?
    var onChange: (() -> Void)?
    /// Профили, чьи вкладки ждут следующего открытия, и метки их закрытий. Менять только из `WindowParking`.
    var parkStamps: [UUID: UUID] = [:]
    /// Строки окон, записанные каждым закрытием (по его метке): «Вернуть» убирает из базы только их,
    /// а не всё, что ждёт у профиля с прошлых закрытий. Менять только из `WindowParking`.
    var parkRows: [UUID: [String]] = [:]
    /// Окна профиля, которые ещё ждут своей очереди при возврате сеанса (номера строк).
    func queuedRows(of profileID: UUID) -> [String] {
        restoreQueue.filter { $0.uuid("profile_id") == profileID }.compactMap { $0.optString("id") }
    }
    /// Окна прошлого сеанса, которые ещё не открыты (возврат сеанса идёт порциями — `restoreSession`).
    private var restoreQueue: [SQLRow] = []
    /// Профили, чей прокси встанет на проверку, когда возврат окон закончится.
    private var restoreToCheck: [Profile] = []
    /// Окна, открытые за возврат сеанса, и порции после первой.
    private(set) var restoredCount = 0
    private(set) var restoreBatches = 0
    /// Что записано в базе про окно, уже сохранённое автосохранением: по этому окно, которое не менялось, не пишется заново.
    private struct SavedWindow {
        weak var controller: BrowserWindowController?
        var rowID: String
        var order: Int
        var fingerprint: String
    }
    private var savedWindows: [ObjectIdentifier: SavedWindow] = [:]
    /// Сколько окон переписано последним сохранением сеанса и сколько пропущено как не менявшихся (для проверок).
    private(set) var lastSaveRewritten = 0, lastSaveSkipped = 0

    /// Сеанс прошлого запуска ещё возвращается порциями: сохранять сеанс сейчас нельзя — ещё не открытые окна пропали бы из базы.
    var isRestoring: Bool { !restoreQueue.isEmpty }

    /// Окно браузера, которое сейчас впереди (ключевое или главное); без запасного «последнего окна».
    var keyBrowser: BrowserWindowController? {
        (NSApp.keyWindow?.windowController as? BrowserWindowController)
            ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
    }

    var frontmost: BrowserWindowController? {
        (NSApp.keyWindow?.windowController as? BrowserWindowController)
            ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
            ?? controllers.last
    }

    /// Первое окно профиля возвращает его вкладки (`WindowParking`). `clean` — окно для дела программы (сценарий,
    /// запись сценария): прежние вкладки в него не ставятся и ждут, пока профиль откроет человек.
    @discardableResult
    func openWindow(profile: ProfileRef?, urls: [URL], frame: NSRect? = nil, show: Bool = true, clean: Bool = false) -> BrowserWindowController {
        let ref = profile ?? .persistent(lastActiveProfileID.flatMap { BrowserApp.shared.workingProfile($0)?.id } ?? BrowserApp.shared.defaultProfile.id)
        // Первое окно профиля: сначала дописать правку карточки, ждущую автосохранения (выбрали прокси и сразу «Открыть»).
        if case .persistent(let id) = ref, !controllers.contains(where: { $0.ref == ref }) {
            ProfilesWindow.model.flushDraft(beforeOpening: id)
            ProxyGate.shared.beforeFirstWindow(id)   // первое окно профиля — прокси проверяется заново (свежая проверка годится)
            // Окна, отложенные воротами прокси, и вкладки закрытого профиля возвращаются; ссылка встаёт к ним последней.
            if let held = openHeld(id, parked: !clean, adding: urls, show: show).last {
                if let frame { held.window?.setFrame(frame, display: false) }
                return held
            }
        }
        // Первое окно профиля встаёт там и таким, каким окно этого профиля оставили в прошлый раз (`WindowFrameMemory`).
        let own: NSRect? = frame == nil && !controllers.contains(where: { $0.ref == ref }) ? ref.profileID.flatMap(WindowFrameMemory.frame(for:)) : nil
        let wc = BrowserWindowController(ref: ref)
        controllers.append(wc)
        if let frame = frame ?? own { wc.window?.setFrame(frame, display: false) } else { cascade(wc) }
        let opened = ProfileSites.shared.open(in: wc, withPages: !urls.isEmpty)   // закреплённые сайты профиля
        if !urls.isEmpty { urls.forEach { wc.newTab(url: $0, select: true) } } else if !opened { wc.newTab(url: nil, select: true) }
        if show { KabanLock.shared.present(wc) }
        if case .persistent(let id) = ref {
            BrowserApp.shared.profiles.markOpened(id)
        }
        onChange?()
        ProxyGate.shared.windowOpened(wc)
        return wc
    }

    /// Частное окно наследует прокси профиля окна, из которого открыто (иначе — настоящий IP).
    /// Из профиля «только через прокси», у которого прокси нет, не проверен или не отвечает, частное окно не открывается.
    @discardableResult
    func newPrivateWindow(from key: BrowserWindowController? = NSApp.keyWindow?.windowController as? BrowserWindowController) -> BrowserWindowController? {
        let sid = UUID(), app = BrowserApp.shared
        // Ни одного окна не было — профиль по умолчанию, как у ⌘N.
        var from = key?.ref.profileID ?? lastActiveProfileID.flatMap { app.workingProfile($0)?.id } ?? app.defaultProfile.id
        // Из частного окна — туда же, откуда открыто оно само, а не через последний профиль (у него прокси может не быть).
        if case .privateSession(let parent)? = key?.ref {
            if app.inheritPrivateSession(sid, from: parent) { return openWindow(profile: .privateSession(sid), urls: []) }
            if let origin = app.privateOrigins[parent] { from = origin }
        }
        if let block = app.privateWindowBlock(from: from) {
            AppFocus.beep()
            Toast.show(verbatim: ProxyGate.privateRefusal(block), in: key?.window ?? frontmost?.window, isError: true)
            return nil
        }
        app.preparePrivateSession(sid, from: from)   // прокси профиля и отпечаток под него
        return openWindow(profile: .privateSession(sid), urls: [])
    }

    /// Открыть ссылки в окне нужного профиля (самое верхнее окно этого профиля или новое).
    func open(urls: [URL], in ref: ProfileRef) {
        if case .persistent(let id) = ref, BrowserApp.shared.workingProfile(id) == nil {   // удалённый и архивный не открываем
            AppFocus.beep()
            if BrowserApp.shared.usableProfile(id) != nil {
                Toast.show("Профиль в архиве — сначала верните его из архива", in: Toast.controlCenterWindow, isError: true)
            }
            return
        }
        if let wc = controllers.reversed().first(where: { $0.ref == ref }) {
            urls.forEach { wc.newTab(url: $0, select: true) }
            KabanLock.shared.present(wc, key: true)
        } else {
            openWindow(profile: ref, urls: urls)
        }
        AppFocus.activate()
    }

    func windowBecameKey(_ wc: BrowserWindowController) {
        if let id = wc.ref.profileID { lastActiveProfileID = id }
        // Порядок меняется одним присваиванием: о списке, в котором окна на миг нет, слушатели не узнают.
        if controllers.last !== wc, controllers.contains(where: { $0 === wc }) { controllers = controllers.filter { $0 !== wc } + [wc] }
    }

    func windowClosed(_ wc: BrowserWindowController) {
        WindowFrameMemory.remember(wc)   // размер и место окна — за его профилем
        WindowFrameMemory.windowClosed(wc.window)
        controllers.removeAll { $0 === wc }
        ProxyGate.shared.windowClosed(wc.ref)
        LoginTerms.windowClosed(wc.ref)
        if case .privateSession(let sid) = wc.ref, !controllers.contains(where: { $0.ref == wc.ref }) {
            BrowserApp.shared.endPrivateSession(sid)
        }
        if wc.ref.isPrivate, !controllers.contains(where: { $0.ref == wc.ref }) { privateClosedTabs.removeAll { $0.ref == wc.ref } }
        onChange?()
    }

    private func cascade(_ wc: BrowserWindowController) {
        guard let w = wc.window else { return }
        if let top = frontmost?.window, top !== w {
            w.setFrame(top.frame.offsetBy(dx: 26, dy: -26), display: false)
        } else {
            w.center()
        }
    }

    // MARK: - Закрытые вкладки

    func rememberClosed(_ tab: BrowserTab, index: Int, stamp: UUID? = nil) {
        guard tab.url != nil else { return }
        let item = ClosedTab(ref: tab.ref, tab: tab.snapshot, index: index, stamp: stamp, icon: tab.favicon)
        if tab.ref.isPrivate {
            // Закрыта вместе с окном — возвращать некуда; живой вкладке частного окна — только память и только это окно.
            guard stamp == nil else { return }
            privateClosedTabs = Array((privateClosedTabs + [item]).suffix(ClosedTabsMemory.limit))
            return
        }
        closedTabs = Array((closedTabs + [item]).suffix(ClosedTabsMemory.limit))
    }

    /// Закрытые вкладки окна профиля для ⌘K: свежая последней. Закрытые вместе с окном (метка) сюда не входят — они
    /// вернутся вместе с профилем. Частное окно видит только свои.
    func closedTabs(for ref: ProfileRef) -> [ClosedTab] {
        (ref.isPrivate ? privateClosedTabs : closedTabs).filter { $0.ref == ref && $0.stamp == nil }
    }

    /// Вернуть именно эту закрытую вкладку (из ⌘K) на её прежнее место, с историей «назад», если она сохранена.
    /// false — вкладки уже нет (стёрта очисткой) или профиль ушёл в архив.
    @discardableResult
    func reopenClosed(id: UUID, preferring wc: BrowserWindowController?) -> Bool {
        let c: ClosedTab
        if let i = closedTabs.firstIndex(where: { $0.id == id }) {
            guard profileIsWorking(closedTabs[i]) else { return false }
            c = closedTabs[i]
            var list = closedTabs
            list.remove(at: i)
            closedTabs = list
        } else if let i = privateClosedTabs.firstIndex(where: { $0.id == id }) {
            c = privateClosedTabs.remove(at: i)
        } else { return false }
        let target = (wc?.ref == c.ref ? wc : nil) ?? controllers.reversed().first { $0.ref == c.ref } ?? openWindow(profile: c.ref, urls: [], show: true)
        target.restoreTab(c.tab, at: c.index, select: true)
        KabanLock.shared.front(target.window, key: true)   // запертый Kaban окно не показывает
        return true
    }

    /// Профиль вкладки на месте (не в архиве, не удалён).
    private func profileIsWorking(_ c: ClosedTab) -> Bool { c.ref.profileID.map { BrowserApp.shared.workingProfile($0) != nil } ?? false }

    /// Список закрытых прочитать из настроек заново — как при следующем запуске Kaban (для проверок).
    func reloadClosedTabs() { closedStore = nil }

    /// История профиля очищена — его закрытые вкладки тоже не вернуть. `since` — очистка «за час» или «за сегодня»:
    /// уходят вкладки, закрытые в этот срок, и те, у которых время закрытия неизвестно (запись прежней версии).
    func forgetClosedTabs(of profileID: UUID, since: Date? = nil) {
        let goes: (ClosedTab) -> Bool = { c in
            guard c.ref.profileID == profileID else { return false }
            guard let since, let at = c.closedAt else { return true }
            return at >= since
        }
        if closedTabs.contains(where: goes) { closedTabs.removeAll(where: goes) }
    }

    /// Данные сайта стёрты — закрытые вкладки этого сайта и его поддоменов (по адресу, на котором вкладку закрыли)
    /// из списка уходят: ⇧⌘T не возвращает страницу, о которой профиль просили забыть.
    func forgetClosedTabs(of ref: ProfileRef, site: String) {
        let goes: (ClosedTab) -> Bool = { c in
            guard c.ref == ref, let host = c.tab.url?.host else { return false }
            return SiteData.matches(SiteSettingsStore.normalizedHost(host), site)
        }
        if closedTabs.contains(where: goes) { closedTabs.removeAll(where: goes) }
        privateClosedTabs.removeAll(where: goes)
    }

    /// Есть ли что вернуть по ⇧⌘T — тот же список и те же пропуски, что у `reopenClosedTab`: частное окно смотрит
    /// только свои вкладки, обычное — общий список без вкладок профилей, ушедших в архив.
    func canReopenClosedTab(preferring wc: BrowserWindowController?) -> Bool {
        if let wc, wc.ref.isPrivate { return privateClosedTabs.contains { $0.ref == wc.ref && $0.stamp == nil } }
        return closedTabs.contains { c in c.ref.profileID.map { BrowserApp.shared.workingProfile($0) != nil } ?? true }
    }

    func reopenClosedTab(preferring wc: BrowserWindowController?) {
        // Частное окно возвращает свои вкладки из своего списка (он живёт, пока открыто окно) — общий список их не знает.
        if let wc, wc.ref.isPrivate {
            guard let i = privateClosedTabs.lastIndex(where: { $0.ref == wc.ref && $0.stamp == nil }) else { AppFocus.beep(); return }
            let c = privateClosedTabs.remove(at: i)
            wc.restoreTab(c.tab, at: c.index, select: true)
            return
        }
        var list = closedTabs
        // Профиль с прошлого запуска мог уйти в архив — его вкладки пропускаем.
        while let last = list.last, let id = last.ref.profileID, BrowserApp.shared.workingProfile(id) == nil { list.removeLast() }
        guard let c = list.popLast() else { closedTabs = list; AppFocus.beep(); return }
        closedTabs = list
        // Вкладка закрыта вместе с последним окном профиля — возвращается всё окно, как и при открытии профиля.
        if let id = c.ref.profileID, let stamp = c.stamp, parkStamps[id] == stamp, topWindow(of: id) == nil {
            openWindow(profile: c.ref, urls: [])
            return
        }
        let target = (wc?.ref == c.ref ? wc : nil) ?? controllers.reversed().first { $0.ref == c.ref } ?? openWindow(profile: c.ref, urls: [], show: true)
        target.restoreTab(c.tab, at: c.index, select: true)
        // Вкладка вернулась в окно другого профиля (оно могло быть свёрнуто или позади): показать, куда она встала.
        if target !== wc {
            if target.window?.isMiniaturized == true, KabanLock.shared.isOpen { target.window?.deminiaturize(nil) }
            KabanLock.shared.present(target, key: true)
        }
    }

    // MARK: - Профили

    func closeAll(of profileID: UUID) {
        for wc in controllers where wc.ref.profileID == profileID { wc.closeWithoutSaving() }
        forgetClosedTabs(of: profileID)
        if lastActiveProfileID == profileID { lastActiveProfileID = nil }
    }

    func snapshotAndCloseTabs(of profileID: UUID) -> [WindowSnapshot] {
        var out: [WindowSnapshot] = []
        for wc in controllers where wc.ref.profileID == profileID {
            out.append(wc.snapshot())
            wc.closeWithoutSaving()
        }
        return out
    }

    func reopen(_ snaps: [WindowSnapshot], show: Bool = true) {
        for s in snaps {
            let wc = BrowserWindowController(ref: s.ref)
            controllers.append(wc)
            // Экран, где стояло окно, могли отключить: рамка подгоняется под нынешние экраны, а не ставится вслепую.
            if let f = s.frame { wc.window?.setFrame(WindowFrameMemory.onScreen(f), display: false) }
            if s.tabs.isEmpty { wc.newTab(url: nil, select: true) } else { wc.restoreTabs(s.tabs, selected: s.selected, split: s.split) }
            if show { KabanLock.shared.present(wc) }   // запертый Kaban окно не показывает
            ProxyGate.shared.windowOpened(wc)
        }
    }

    // MARK: - Рабочие наборы (`WorkSet`)

    /// Самое верхнее окно профиля; nil — профиль не открыт.
    func topWindow(of profileID: UUID) -> BrowserWindowController? { controllers.last { $0.ref.profileID == profileID } }

    /// Окна обычных профилей (частные окна — не окна профилей).
    var profileWindows: [BrowserWindowController] { controllers.filter { !$0.ref.isPrivate } }

    /// «Закрыть все окна профилей»: окна всех обычных профилей закрываются, пульт и частные окна остаются.
    /// Возвращает снимки закрытых окон (с вкладками) — по ним окна можно вернуть (`reopen`).
    /// Как и при закрытии окон одного профиля, ⇧⌘T их вкладки по одной не возвращает.
    @discardableResult
    func closeAllProfileWindows(except kept: Set<UUID> = []) -> [WindowSnapshot] {
        let wcs = profileWindows.filter { $0.ref.profileID.map(kept.contains) != true }
        guard !wcs.isEmpty else { return [] }
        let snaps = wcs.map { $0.snapshot() }
        wcs.forEach { $0.closeWithoutSaving() }
        closedTabs.removeAll { !$0.ref.isPrivate && $0.ref.profileID.map(kept.contains) != true }
        lastActiveProfileID = nil
        return snaps
    }

    // MARK: - Сессия

    /// Профили, окна которых отложены воротами прокси при восстановлении сеанса (строки `windows.held = 1`).
    private(set) var heldProfiles: Set<UUID> = []

    /// Сохранить открытые окна. Отложенные окна (`held`) в базе остаются как были: их вкладки не теряются,
    /// пока профиль не откроют (тогда они возвращаются) или не удалят.
    /// `changedOnly` — автосохранение по ходу работы: окна, у которых отпечаток (адреса вкладок, выбранная, рамка, половины)
    /// не менялся с прошлого сохранения, не запрашивают у страниц состояние и не переписываются. Выход и уход в фон
    /// пишут всё (по умолчанию).
    @discardableResult func saveSession(changedOnly: Bool = false) -> Bool {
        guard !isRestoring else { return false }   // окна ещё возвращаются: сеанс в базе остаётся прежним
        let db = BrowserApp.shared.database.db
        // Рамки окон — до общей записи сеанса, а не внутри неё: настройки держатся ещё и в памяти программы, и если бы
        // запись сеанса откатилась, в памяти осталась бы новая рамка, а в базе — старая (и повторная запись пропускалась).
        // У профиля с несколькими окнами остаётся рамка верхнего (оно в списке последнее).
        for wc in controllers { WindowFrameMemory.remember(wc) }
        var halves: [String: SplitSnapshot] = [:]
        var fresh: [ObjectIdentifier: SavedWindow] = [:]
        var rewritten = 0, skipped = 0
        // Окна, чья строка в базе осталась как есть (только при `changedOnly`).
        var kept = Set<String>()
        let known = changedOnly ? savedWindows : [:]
        let saved: Void? = try? db.transaction {
            var order: [(wc: BrowserWindowController, pid: UUID, index: Int, print: String)] = []
            for (wi, wc) in controllers.enumerated() {
                guard case .persistent(let pid) = wc.ref else { continue }
                order.append((wc, pid, wi, SessionAutosaver.windowSignature(wc)))
            }
            for o in order {
                let id = ObjectIdentifier(o.wc)
                if let old = known[id], old.controller === o.wc, old.fingerprint == o.print,
                   (try db.query("SELECT 1 AS x FROM windows WHERE id=? AND held=0", [old.rowID])).isEmpty == false {
                    kept.insert(old.rowID)
                }
            }
            if kept.isEmpty {
                try db.run("DELETE FROM tabs WHERE window_id NOT IN (SELECT id FROM windows WHERE held<>0)")
                try db.run("DELETE FROM windows WHERE held=0")
            } else {
                // Строки окон, которых больше нет или которые изменились, уходят; остальные остаются как были.
                let stale = try db.query("SELECT id FROM windows WHERE held=0").map { $0.string("id") }.filter { !kept.contains($0) }
                for id in stale {
                    try db.run("DELETE FROM tabs WHERE window_id=?", [id])
                    try db.run("DELETE FROM windows WHERE id=?", [id])
                }
            }
            for o in order {
                let id = ObjectIdentifier(o.wc)
                if let old = known[id], kept.contains(old.rowID), old.fingerprint == o.print, old.controller === o.wc {
                    if old.order != o.index { try db.run("UPDATE windows SET sort_order=? WHERE id=?", [o.index, old.rowID]) }
                    fresh[id] = SavedWindow(controller: o.wc, rowID: old.rowID, order: o.index, fingerprint: o.print)
                    skipped += 1
                    continue
                }
                let s = o.wc.snapshot()
                let rowID = try insert(s, profile: o.pid, order: o.index, held: 0)
                halves[rowID] = s.split
                fresh[id] = SavedWindow(controller: o.wc, rowID: rowID, order: o.index, fingerprint: o.print)
                rewritten += 1
            }
        }
        guard saved != nil else { return false }
        savedWindows = fresh
        lastSaveRewritten = rewritten; lastSaveSkipped = skipped
        SplitMemory.save(halves)   // настройка — после общей записи: откат её бы не вернул
        return true
    }

    /// Строки одного окна и его вкладок; ответ — номер строки окна.
    func insert(_ s: WindowSnapshot, profile pid: UUID, order: Int, held: Int) throws -> String {
        let db = BrowserApp.shared.database.db
        let wid = UUID()
        try db.run("INSERT INTO windows(id,profile_id,frame,selected_tab,sort_order,held) VALUES(?,?,?,?,?,?)",
                   [wid, pid, s.frame.map { NSStringFromRect($0) } ?? "", String(s.selected), order, held])
        for (ti, t) in s.tabs.enumerated() {
            try db.run("INSERT INTO tabs(id,window_id,profile_id,group_id,url,title,interaction_state,pinned,sort_order) VALUES(?,?,?,?,?,?,?,?,?)",
                       [UUID(), wid, pid, t.groupID?.uuidString, t.url?.absoluteString ?? "", t.storedTitle, t.state, t.pinned, ti])
        }
        return wid.uuidString
    }

    private func snapshot(row w: SQLRow, profile pid: UUID) -> WindowSnapshot? {
        guard let wid = w.optString("id") else { return nil }
        // Вкладки не прочитались — это не «окно без вкладок»: окна нет, строки в базе остаются.
        guard let rows = try? BrowserApp.shared.database.db.query("SELECT * FROM tabs WHERE window_id=? ORDER BY sort_order", [wid]) else { return nil }
        let tabs = rows.map {
            let t = TabSnapshot.split(storedTitle: $0.string("title"))
            return TabSnapshot(url: URL(string: $0.string("url")), title: t.title, state: $0.data("interaction_state"),
                               pinned: $0.bool("pinned"), groupID: $0.uuid("group_id"), name: t.name)
        }
        let frame = w.string("frame").isEmpty ? nil : NSRectFromString(w.string("frame"))
        return WindowSnapshot(ref: .persistent(pid), frame: frame, tabs: tabs, selected: Int(w.string("selected_tab")) ?? 0, split: SplitMemory.of(window: wid))
    }

    /// Сколько окон открывается за один виток главного цикла при возврате сеанса и пауза между витками, с.
    /// Открытие окна профиля — около 110 мс главного потока: 30 окон подряд держали бы пульт замороженным 3–4 секунды.
    static let restoreBatchSize = 3
    static let restoreGap: TimeInterval = 0.05

    /// true — что-то восстановлено. Окна профиля «только через прокси», чей прокси не проверен, не отвечает или удалён,
    /// не открываются, а откладываются (`held`): непроверенный прокси встаёт на проверку, и окно откроется само,
    /// когда он ответит; иначе оно ждёт решения человека. Напрямую такие окна не открываются никогда.
    /// Окна возвращаются порциями: первые `batch` — сразу, остальные — по `batch` за виток главного цикла через `gap` секунд,
    /// чтобы пульт и ввод не замирали. Порядок окон и итог — те же, что при открытии подряд; пока порции идут, сеанс в базе
    /// не переписывается (`isRestoring`), а выход оставляет его как был.
    func restoreSession(batch: Int = WindowManager.restoreBatchSize, gap: TimeInterval = WindowManager.restoreGap) -> Bool {
        let app = BrowserApp.shared
        let db = app.database.db
        guard !isRestoring else { return true }   // прошлый возврат ещё идёт
        guard let wins = try? db.query("SELECT * FROM windows WHERE held<>2 ORDER BY sort_order"), !wins.isEmpty else { return false }
        restoreQueue = wins
        restoreToCheck = []
        restoredCount = 0
        restoreBatches = 0
        let first = restoreStep(limit: max(1, batch), reread: false)
        if isRestoring { scheduleRestore(batch: max(1, batch), gap: gap) } else { finishRestore() }
        return first > 0
    }

    private func scheduleRestore(batch: Int, gap: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Последнее окно очереди человек открыл сам между порциями: отложенные проверки прокси всё равно запускаются.
                guard self.isRestoring else { self.finishRestore(); return }
                if BrowserApp.shared.isTerminating { self.restoreQueue = []; self.finishRestore(); return }   // выход: база остаётся прежней
                self.restoreBatches += 1
                // Пульт, что был впереди, впереди и остаётся: окна встают позади него.
                let pult = ControlCenter.window.flatMap { $0.isKeyWindow && $0.isVisible ? $0 : nil }
                self.restoreStep(limit: batch, reread: true)
                if let pult, pult.isVisible { pult.makeKeyAndOrderFront(nil) }
                if self.isRestoring { self.scheduleRestore(batch: batch, gap: gap) } else { self.finishRestore() }
            }
        }
    }

    /// «Закрыть все окна профилей» посреди возврата сеанса: окна, которые ещё ждут очереди, больше не открываются сами,
    /// а ждут каждое в своём профиле, как припаркованные (`held = 2`). `kept` — профили, которых команда не касается.
    func stopRestore(except kept: Set<UUID> = []) {
        guard isRestoring else { return }
        let db = BrowserApp.shared.database.db
        let goes = restoreQueue.filter { $0.uuid("profile_id").map(kept.contains) != true }
        for id in goes.compactMap({ $0.optString("id") }) { _ = try? db.run("UPDATE windows SET held=2 WHERE id=?", [id]) }
        restoreQueue.removeAll { $0.uuid("profile_id").map(kept.contains) != true }
        if !isRestoring { finishRestore() }
    }

    private func finishRestore() {
        restoreToCheck.forEach { ProxyGate.shared.ensureCheck($0) }
        restoreToCheck = []
        if !heldProfiles.isEmpty { NotificationCenter.default.post(name: .kabanProxyGateChanged, object: nil) }
    }

    /// Открыть из очереди окна до `limit` штук; пропущенные (профиль в архиве, прокси ждёт) в число не входят.
    /// `reread` — строка могла исчезнуть, пока ждала своей очереди (профиль удалили, окна профиля закрыли).
    @discardableResult
    private func restoreStep(limit: Int, reread: Bool) -> Int {
        let app = BrowserApp.shared
        let db = app.database.db
        var opened = 0
        while opened < limit, !restoreQueue.isEmpty {
            let w = restoreQueue.removeFirst()
            guard let wid = w.optString("id") else { continue }
            if reread {
                guard let row = try? db.query("SELECT * FROM windows WHERE id=? AND held<>2", [wid]), let now = row.first else { continue }
                if restoreOne(now, wid: wid, app: app, db: db) == true { opened += 1 }
                continue
            }
            if restoreOne(w, wid: wid, app: app, db: db) == true { opened += 1 }
        }
        restoredCount += opened
        return opened
    }

    /// nil — окно пропущено, true — открыто.
    private func restoreOne(_ w: SQLRow, wid: String, app: BrowserApp, db: SQLiteDatabase) -> Bool? {
        let owner = w.uuid("profile_id").flatMap { app.profiles.profile($0) }
        guard let p = owner, p.state == .active else {
            // Профиль в архиве — окно ждёт его возврата, как припаркованное; профиля нет — отложенное окно не нужно.
            // В архив профиль мог уйти и пока его обычное окно ждало очереди: без отметки ближайшее сохранение сеанса стёрло бы его вкладки.
            if owner?.state == .archived { _ = try? db.run("UPDATE windows SET held=2 WHERE id=?", [wid]) }
            else if w.bool("held") { _ = try? db.run("DELETE FROM windows WHERE id=?", [wid]) }
            return nil
        }
        let pid = p.id
        if let block = ProxyGate.shared.windowBlock(p) {
            _ = try? db.run("UPDATE windows SET held=1 WHERE id=?", [wid])
            heldProfiles.insert(pid)
            if block.isWaiting, !restoreToCheck.contains(where: { $0.id == pid }) { restoreToCheck.append(p) }
            return nil
        }
        guard let snap = snapshot(row: w, profile: pid) else { return nil }
        if w.bool("held") {
            // Строка живёт до ближайшего сохранения сеанса: оно заменит её открытым окном. Удалить сразу — потерять вкладки при сбое.
            _ = try? db.run("UPDATE windows SET held=0 WHERE id=?", [wid])
            heldProfiles.remove(pid)
        }
        reopen([snap])
        app.profiles.markOpened(pid)   // вернувшееся окно — тоже открытие: иначе «Недавние» отстают на весь сеанс
        return true
    }

    /// Открыть окна профиля, отложенные воротами прокси (ворота открылись или человек сам открыл профиль).
    /// Сами ворота решают, грузить ли вкладки: при закрытых окно покажет «Прокси не отвечает».
    /// `parked` — вместе с вкладками, которые остались от закрытого профиля (`WindowParking`). `urls` встают в верхнее
    /// окно последними, и грузится только последняя из них: остальные вкладки спят.
    @discardableResult
    func openHeld(_ profileID: UUID, parked: Bool = false, adding urls: [URL] = [], show: Bool = true) -> [BrowserWindowController] {
        let app = BrowserApp.shared, db = app.database.db
        // Профиль в архиве — отложенные окна ждут возврата: проверка прокси их не откроет.
        guard app.usableProfile(profileID)?.state != .archived else { return [] }
        let wasHeld = heldProfiles.remove(profileID) != nil
        guard wasHeld || parked, app.usableProfile(profileID) != nil else { return [] }
        let which = parked ? "held<>0" : "held=1"
        let found = try? db.query("SELECT * FROM windows WHERE \(which) AND profile_id=? ORDER BY sort_order", [profileID])
        let rows = found ?? []
        // «Начинать с чистого окна»: оставшееся от прошлого раза не возвращается и не копится.
        let wanted = rows.filter { !app.settings.startsClean || $0.int("held") == 1 }
        var snaps = wanted.compactMap { snapshot(row: $0, profile: profileID) }
        // База не прочиталась: ничего не удаляем, вкладки ждут следующего открытия.
        guard found != nil, snaps.count == wanted.count else {
            if wasHeld { heldProfiles.insert(profileID) }
            return []
        }
        if !rows.isEmpty {
            // Возвращаемые окна становятся обычными строками сеанса: ближайшее сохранение заменит их открытыми окнами,
            // а если до него Kaban упадёт, они вернутся при запуске. Не нужные («чистое окно») уходят сразу.
            let ids = wanted.compactMap { $0.optString("id") }
            for id in ids { _ = try? db.run("UPDATE windows SET held=0 WHERE id=?", [id]) }
            // Удаляются только ненужные строки и по номеру: строка, у которой отметка не сменилась (база отказала),
            // под «всё ещё отложенное» не попадает и остаётся запасом на случай сбоя.
            for row in rows where !wanted.contains(where: { $0.optString("id") == row.optString("id") }) {
                if let id = row.optString("id") { _ = try? db.run("DELETE FROM windows WHERE id=?", [id]) }
            }
            _ = try? db.run("DELETE FROM tabs WHERE window_id NOT IN (SELECT id FROM windows)")
            restoreQueue.removeAll { $0.optString("id").map(ids.contains) == true }   // возврат сеанса ещё идёт — второй раз не открываем
        }
        if parked, let stamp = parkStamps.removeValue(forKey: profileID) { closedTabs.removeAll { $0.stamp == stamp } }
        if wasHeld { NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID) }
        guard var top = snaps.popLast() else { return [] }
        if !urls.isEmpty {
            // Та же страница уже среди вернувшихся — показываем её, а не вторую такую же.
            for u in urls where !top.tabs.contains(where: { $0.url == u }) { top.tabs.append(TabSnapshot(url: u, title: "", state: nil, pinned: false, groupID: nil)) }
            top.selected = top.tabs.lastIndex { $0.url == urls.last } ?? top.tabs.count - 1
        }
        let before = controllers.count
        reopen(snaps + [top], show: show)
        let opened = Array(controllers.suffix(controllers.count - before))
        if let first = opened.first { ProfileSites.shared.catchUp(first, with: Array(opened.dropFirst())) }
        app.profiles.markOpened(profileID)
        onChange?()
        return opened
    }
}

/// Недавно закрытые вкладки между запусками: настройка `closedTabs` → `[{"p":профиль,"u":адрес,"t":заголовок,"i":место,"c":когда закрыта,…}]`.
/// Пишется адрес, заголовок, имя, место и закрепление — без снимка страницы. Частные окна в список не попадают вовсе;
/// вкладки, закрытые вместе с последним окном профиля, не пишутся: они вернутся вместе с профилем (`WindowParking`).
/// При «Начинать профиль с чистого окна» не хранится ничего.
@MainActor
enum ClosedTabsMemory {
    nonisolated static let key = "closedTabs"
    nonisolated static let limit = 50

    static func save(_ list: [ClosedTab]) {
        let app = BrowserApp.shared
        let keep = app.settings.startsClean ? [] : list.filter { $0.stamp == nil }
        app.database.setSetting(key, keep.isEmpty ? nil : encode(keep))
    }

    static func load() -> [ClosedTab] {
        let app = BrowserApp.shared
        guard !app.settings.startsClean else { return [] }
        return decode(app.database.setting(key)).filter { $0.ref.profileID.map { app.usableProfile($0) != nil } ?? false }
    }

    nonisolated static func encode(_ list: [ClosedTab]) -> String {
        let raw: [[String: Any]] = list.suffix(limit).compactMap { c in
            guard case .persistent(let id) = c.ref, let u = c.tab.url else { return nil }
            var d: [String: Any] = ["p": id.uuidString, "u": u.absoluteString, "t": c.tab.title, "i": c.index]
            if c.tab.pinned { d["pin"] = true }
            if let n = c.tab.name { d["n"] = n }
            if let g = c.tab.groupID { d["g"] = g.uuidString }
            if let at = c.closedAt { d["c"] = at.timeIntervalSince1970 }
            return d
        }
        return (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// Чтение терпит мусор: непонятная строка пропускается.
    nonisolated static func decode(_ json: String?) -> [ClosedTab] {
        guard let json, let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return [] }
        let list: [ClosedTab] = raw.compactMap { x in
            guard let d = x as? [String: Any], let id = (d["p"] as? String).flatMap(UUID.init(uuidString:)),
                  let u = (d["u"] as? String).flatMap(URL.init(string:)), u.scheme != nil else { return nil }
            let tab = TabSnapshot(url: u, title: d["t"] as? String ?? "", state: nil, pinned: d["pin"] as? Bool ?? false,
                                  groupID: (d["g"] as? String).flatMap(UUID.init(uuidString:)), name: d["n"] as? String)
            return ClosedTab(ref: .persistent(id), tab: tab, index: max(0, d["i"] as? Int ?? 0), stamp: nil,
                             closedAt: (d["c"] as? Double).map(Date.init(timeIntervalSince1970:)))
        }
        return Array(list.suffix(limit))
    }
}
