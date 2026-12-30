// Счётчики непрочитанного по вкладкам и профилям и число на значке в Dock.
import AppKit

extension Notification.Name {
    /// Число непрочитанного у каких-то профилей изменилось (или переключили выключатель в настройках).
    /// `userInfo[UnreadCenter.changedProfilesKey]` — `Set<UUID>` затронутых профилей. Приходит на главном потоке,
    /// не чаще раза за проход главного цикла.
    static let kabanUnreadChanged = Notification.Name("kaban.unread.changed")
}

/// Куда пишется общее число непрочитанного — значок программы в Dock. В тестах подменяется: настоящий Dock не трогаем.
@MainActor
protocol UnreadDockBadge: AnyObject {
    /// nil — убрать число со значка.
    func show(_ text: String?)
}

/// Настоящий значок программы в Dock.
@MainActor
final class SystemDockBadge: UnreadDockBadge {
    func show(_ text: String?) { NSApp.dockTile.badgeLabel = text }
}

/// Запись «в никуда» с памятью — под автотестами вместо настоящего Dock.
@MainActor
final class RecordingDockBadge: UnreadDockBadge {
    private(set) var text: String?
    private(set) var writes = 0
    func show(_ text: String?) { self.text = text; writes += 1 }
}

/// Одна точка правды о непрочитанном. Вкладка сообщает сюда число из своего заголовка (`UnreadTitle`),
/// отсюда его берут таблица профилей в пульте и значок программы в Dock.
///
/// Правила счёта:
/// - у профиля — сумма по сайтам; несколько вкладок одного сайта (две вкладки Telegram, вкладка и панель «Мессенджеры»)
///   показывают одно и то же число, поэтому в сумму идёт наибольшее из них, а не все сразу;
/// - спящая вкладка хранит последнее известное число, закрытая — убирает своё;
/// - частные окна не считаются вовсе: ни в общий счёт, ни на Dock;
/// - выключатель «Показывать число непрочитанного» в настройках выключен — все ответы 0, значок Dock пуст.
@MainActor
final class UnreadCenter {
    static let shared = UnreadCenter()
    nonisolated static let changedProfilesKey = "profiles"

    /// Значок Dock. Под автотестами — запись с памятью, настоящий Dock не трогается.
    var dock: UnreadDockBadge
    private let enabled: () -> Bool

    private struct Entry {
        let profile: UUID
        var host: String
        var count: Int
        /// Когда число появилось или последний раз выросло — «когда» во «Входящих».
        var since: Date
        /// `profile` — номер рабочего чата: в общий счёт и «Входящие» идёт, в счёт профилей — нет.
        var isChat = false
    }
    /// Чьё это непрочитанное; nil — частное окно, не считается.
    private static func owner(_ ref: ProfileRef) -> UUID? { ref.profileID ?? ref.workChatID }
    /// Вкладки с непрочитанным (нулевые здесь не лежат): номер вкладки → профиль, сайт, число.
    private var entries: [UUID: Entry] = [:]
    /// Вкладки, чей сайт прислал уведомление, пока на них не смотрели (`SiteNotifications`): номер вкладки → профиль,
    /// сайт, сколько уведомлений, когда последнее. В счёт профиля и на значок Dock не идут — только во «Входящие»:
    /// у сайта без числа в заголовке иначе не видно, что там новое.
    private var notes: [UUID: Entry] = [:]
    /// Часы и «когда на вкладку последний раз смотрели» — подменяются в тестах.
    var clock: () -> Date = Date.init
    var tabSeenAt: (UUID) -> Date? = { id in
        for wc in BrowserApp.shared.windows.controllers { if let t = wc.tabs.first(where: { $0.id == id }) { return t.lastActive } }
        return WorkChatsModel.shared.tab(id).flatMap { _ in WorkChatsModel.shared.seenAt[id] }   // не `lastActive`: его обновляет и минутный обход
    }
    private var byProfile: [UUID: Int]?
    private var changed: Set<UUID> = []
    private var flushPending = false
    private var shownBadge: String??

    init(dock: UnreadDockBadge? = nil, enabled: (() -> Bool)? = nil) {
        let underTests = NSClassFromString("XCTestCase") != nil
        self.dock = dock ?? (underTests ? RecordingDockBadge() : SystemDockBadge())
        self.enabled = enabled ?? { BrowserApp.shared.settings.showUnread }
    }

    // MARK: - Для таблицы профилей, пульта и окна

    /// Показывать ли числа (настройка «Показывать число непрочитанного»).
    var isEnabled: Bool { enabled() }

    /// Сколько непрочитанного у профиля `id` во всех его открытых вкладках (и в панели «Мессенджеры»).
    /// 0 — нет непрочитанного, профиль не открыт или числа выключены в настройках. Вызов дешёвый: ответ лежит в памяти.
    func count(forProfile id: UUID) -> Int {
        isEnabled ? counts()[id] ?? 0 : 0
    }

    /// Все профили с непрочитанным разом: профиль → число (профилей с нулём здесь нет).
    var countsByProfile: [UUID: Int] {
        guard isEnabled else { return [:] }
        let chats = Set(entries.values.lazy.filter(\.isChat).map(\.profile))
        return chats.isEmpty ? counts() : counts().filter { !chats.contains($0.key) }
    }

    /// Сумма по всем профилям — то, что стоит на значке программы в Dock.
    var total: Int { isEnabled ? counts().values.reduce(0, +) : 0 }

    /// Число для значка на вкладке: её собственное (в частном окне тоже), 0 — если числа выключены.
    func shownCount(for tab: BrowserTab) -> Int { isEnabled ? tab.unreadCount : 0 }

    // MARK: - Для вкладок

    /// Вкладка узнала своё число (сменился заголовок или сайт). Частные окна не учитываются.
    func set(tabID: UUID, ref: ProfileRef, host: String?, count: Int) {
        guard let profile = Self.owner(ref) else { return }
        let host = host.map(SiteSettingsStore.normalizedHost) ?? ""
        if count <= 0 {
            guard let old = entries.removeValue(forKey: tabID) else { return }
            touch(old.profile)
            return
        }
        if let old = entries[tabID], old.profile == profile, old.host == host, old.count == count { return }
        // «Когда» — время, когда число появилось или выросло; уменьшилось (часть прочитали) — время прежнее.
        let since = entries[tabID].flatMap { $0.profile == profile && $0.host == host && count <= $0.count ? $0.since : nil } ?? clock()
        entries[tabID] = Entry(profile: profile, host: host, count: count, since: since, isChat: ref.workChatID != nil)
        touch(profile)
    }

    /// Вкладку закрыли — её число уходит.
    func remove(tabID: UUID) {
        let note = notes.removeValue(forKey: tabID)
        let old = entries.removeValue(forKey: tabID)
        if let p = old?.profile ?? note?.profile { touch(p) }
    }

    // MARK: - Уведомления сайтов (для «Входящих»)

    /// Сайт во вкладке показал уведомление, а человек на вкладку не смотрел. Частные окна не учитываются.
    func noteNotification(tabID: UUID, ref: ProfileRef, host: String?) {
        guard let profile = Self.owner(ref) else { return }
        let host = SiteSettingsStore.normalizedHost(host)
        let before = notes[tabID].flatMap { $0.profile == profile && $0.host == host ? $0.count : nil } ?? 0
        notes[tabID] = Entry(profile: profile, host: host, count: before + 1, since: clock(), isChat: ref.workChatID != nil)
        touch(profile)
    }

    /// Человек посмотрел на вкладку (выбрал её, вернулся в её окно, нажал на уведомление или на строку «Входящих») —
    /// её уведомления больше не «новое». Запись убирается сразу и рассылается «непрочитанное изменилось»: иначе значок
    /// «Входящие» в пульте и сам список висели с прежним числом до следующего постороннего события.
    func clearNotifications(tabID: UUID) {
        guard let old = notes.removeValue(forKey: tabID) else { return }
        touch(old.profile)
    }

    // MARK: - «Входящие»

    /// Строка «Входящих»: профиль · сайт · сколько непрочитанного · когда.
    struct InboxItem: Equatable, Identifiable {
        let profile: UUID
        let host: String
        /// Число из заголовка страницы; 0 — числа нет, но сайт прислал уведомление («новое»).
        let count: Int
        let since: Date
        /// Вкладка, которую открыть по щелчку.
        let tabID: UUID
        var id: String { profile.uuidString + "|" + host + (host.isEmpty ? tabID.uuidString : "") }
    }

    /// Всё «где новое» по всем профилям: свежее — сверху. Несколько вкладок одного сайта в профиле — одна строка
    /// (как и в счёте профиля). Числа выключены в настройках — список пуст.
    var inbox: [InboxItem] {
        guard isEnabled else { return [] }
        var rows: [String: InboxItem] = [:]
        for (tab, e) in entries {
            let host = SiteSettingsStore.normalizedHost(e.host)
            let item = InboxItem(profile: e.profile, host: host, count: e.count, since: e.since, tabID: tab)
            if let old = rows[item.id], old.count >= item.count { continue }
            rows[item.id] = item
        }
        for (tab, n) in notes {
            // На вкладку уже смотрели после уведомления — оно прочитано.
            if let seen = tabSeenAt(tab), seen >= n.since { continue }
            let item = InboxItem(profile: n.profile, host: n.host, count: 0, since: n.since, tabID: tab)
            if let old = rows[item.id] {
                // У сайта есть и число, и уведомление: строка одна, «когда» — самое свежее.
                if n.since > old.since { rows[item.id] = InboxItem(profile: old.profile, host: old.host, count: old.count, since: n.since, tabID: old.tabID) }
            } else {
                rows[item.id] = item
            }
        }
        return rows.values.sorted { $0.since != $1.since ? $0.since > $1.since : $0.id < $1.id }
    }

    /// Сколько строк во «Входящих» (значок у раздела в боковом меню пульта).
    var inboxCount: Int { inbox.count }

    /// Переключили выключатель в настройках: значок Dock и все, кто слушает, обновляются сразу.
    func settingChanged() {
        changed.formUnion(entries.values.map(\.profile))
        flush(force: true)
    }

    // MARK: - Счёт

    private func counts() -> [UUID: Int] {
        if let byProfile { return byProfile }
        var sites: [UUID: [String: Int]] = [:]
        for e in entries.values {
            let seen = sites[e.profile]?[e.host] ?? 0
            // Вкладка без сайта (пустой адрес) ни с кем не объединяется.
            sites[e.profile, default: [:]][e.host] = e.host.isEmpty ? seen + e.count : max(seen, e.count)
        }
        let out = sites.mapValues { $0.values.reduce(0, +) }
        byProfile = out
        return out
    }

    private func touch(_ profile: UUID) {
        byProfile = nil
        changed.insert(profile)
        guard !flushPending else { return }
        flushPending = true
        // Заголовок за одну загрузку страницы меняется несколько раз — Dock и слушатели обновляются один раз.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    }

    /// Обновить значок Dock и разослать уведомление сейчас (иначе — на следующем проходе главного цикла).
    func flush(force: Bool = false) {
        flushPending = false
        guard force || !changed.isEmpty else { return }
        let ids = changed
        changed = []
        let text = Self.dockText(total)
        if shownBadge != .some(text) {
            shownBadge = .some(text)
            dock.show(text)
        }
        NotificationCenter.default.post(name: .kabanUnreadChanged, object: self, userInfo: [Self.changedProfilesKey: ids])
    }

    // MARK: - Подписи

    /// Число на значке Dock: пусто при нуле.
    static func dockText(_ n: Int) -> String? {
        n <= 0 ? nil : n > UnreadTitle.limit ? "\(UnreadTitle.limit)+" : String(n)
    }

    /// Число на значке вкладки: больше 99 — «99+» (значок маленький).
    static func tabText(_ n: Int) -> String? {
        n <= 0 ? nil : n > 99 ? "99+" : String(n)
    }

    /// Число на значке закреплённой вкладки: места — угол значка сайта, поэтому больше 9 — «9+».
    static func pinnedText(_ n: Int) -> String? {
        n <= 0 ? nil : n > 9 ? "9+" : String(n)
    }

    /// Заголовок для вкладки: пока число показано значком, счётчик в начале заголовка не повторяем («(3) Telegram» → «Telegram»).
    func shownTitle(for tab: BrowserTab) -> String {
        let title = tab.displayTitle
        return shownCount(for: tab) > 0 ? UnreadTitle.withoutLeadingCount(title) : title
    }
}
