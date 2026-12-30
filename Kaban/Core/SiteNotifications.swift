import AppKit
import WebKit

// Уведомления сайтов, пока вкладка открыта.
//
// У WKWebView на Mac объект `Notification` у страницы есть, но разрешение всегда «отказано», а показа нет.
// Скрипт защиты (`ShieldScript`, блок «уведомления сайтов») отвечает странице как Safari и передаёт сюда три вещи:
// «сайт просит разрешение», «сайт показал уведомление», «сайт закрыл уведомление». Отсюда — карточка вопроса во вкладке,
// системное уведомление macOS с именем профиля и обратные события странице (нажали, закрыли).
//
// Чему не верим: странице. Сайт уведомления берётся из адреса кадра, который прислал сообщение (его сообщает WebKit),
// а разрешение каждый раз сверяется с записанным решением человека — подделать «разрешено» страница не может.

/// Настройки уведомлений сайтов (в общей таблице настроек, без новой версии базы).
@MainActor
enum SiteNotificationSettings {
    private static var db: AppDatabase { BrowserApp.shared.database }

    /// «Показывать уведомления сайтов». Выключено — сайты разрешение не спрашивают, показа нет.
    static var enabled: Bool {
        get { (db.setting("siteNotifications") ?? "1") == "1" }
        set { db.setSetting("siteNotifications", newValue ? "1" : "0") }
    }

    /// «Показывать текст сообщения в уведомлении». По умолчанию выключено: текст попал бы в Центр уведомлений и на экран блокировки.
    static var showText: Bool {
        get { (db.setting("siteNotificationText") ?? "0") == "1" }
        set { db.setSetting("siteNotificationText", newValue ? "1" : "0") }
    }

    /// «Показывать имя профиля в уведомлении». Включено по умолчанию; выключено — в заголовке вместо имени профиля «Kaban»:
    /// имя профиля не попадает в Центр уведомлений и на экран блокировки.
    static var showProfile: Bool {
        get { (db.setting("siteNotificationProfile") ?? "1") == "1" }
        set { db.setSetting("siteNotificationProfile", newValue ? "1" : "0") }
    }

    /// Системное разрешение уже спрашивали (значит, при запуске можно слушать нажатия на уведомления).
    static var systemAsked: Bool {
        get { db.setting("siteNotificationsAsked") == "1" }
        set { db.setSetting("siteNotificationsAsked", newValue ? "1" : "0") }
    }

    /// macOS отказала Kaban в уведомлениях (человек запретил в Системных настройках) — подсказка в настройках.
    static var systemDenied: Bool {
        get { db.setting("siteNotificationsDenied") == "1" }
        set { db.setSetting("siteNotificationsDenied", newValue ? "1" : "0") }
    }
}

/// Что показать человеку. Текста сообщения здесь нет, если не включён выключатель в настройках.
struct SiteNotificationContent: Equatable, Sendable {
    /// Номер в системе. У уведомлений с одной меткой сайта (`tag`) он одинаковый: новое заменяет прошлое.
    var id: String
    var title: String
    var body: String
    /// Группа в Центре уведомлений — профиль.
    var thread: String
    var silent: Bool
    /// Профиль и сайт — чтобы нажатие сработало и после перезапуска Kaban. Только номер профиля и имя сайта.
    var profile: String
    var host: String
}

/// Куда уходят уведомления — Центр уведомлений macOS. Под автотестами подменяется: настоящих уведомлений нет.
@MainActor
protocol SiteNotificationPresenter: AnyObject {
    /// Спросить у macOS разрешение на уведомления Kaban (системное окно — один раз за жизнь программы).
    func authorize(_ done: @escaping @MainActor (Bool) -> Void)
    func show(_ content: SiteNotificationContent)
    func remove(_ ids: [String])
    /// Убрать из Центра уведомлений всё показанное для профиля (в том числе в прошлых запусках Kaban).
    func removeAll(profile: String)
}

/// Запись «в никуда» с памятью — под автотестами и в проверочном запуске вместо настоящих уведомлений.
@MainActor
final class RecordingNotificationPresenter: SiteNotificationPresenter {
    /// Что ответит «система» на вопрос о разрешении.
    var grants = true
    private(set) var authorizations = 0
    private(set) var shown: [SiteNotificationContent] = []
    private(set) var removed: [String] = []
    private(set) var removedProfiles: [String] = []

    func authorize(_ done: @escaping @MainActor (Bool) -> Void) { authorizations += 1; done(grants) }
    func show(_ content: SiteNotificationContent) { shown.append(content) }
    func remove(_ ids: [String]) { removed.append(contentsOf: ids) }
    func removeAll(profile: String) { removedProfiles.append(profile) }
}

@MainActor
final class SiteNotifications {
    static let shared = SiteNotifications()

    /// Под автотестами и в тихом проверочном запуске — запись с памятью; системные уведомления не трогаются вовсе.
    static var isUnderChecks: Bool { KabanLock.isUnderChecks }   // только в отладочной сборке; в сборке для людей — false

    private var realPresenter: SiteNotificationPresenter?
    /// Подмена для тестов (nil — выбрать самому).
    var presenterOverride: SiteNotificationPresenter?
    var presenter: SiteNotificationPresenter {
        if let presenterOverride { return presenterOverride }
        if let realPresenter { return realPresenter }
        let p: SiteNotificationPresenter = Self.isUnderChecks ? RecordingNotificationPresenter() : SystemNotificationPresenter()
        realPresenter = p
        return p
    }

    /// Показанное уведомление: откуда оно, чтобы вернуть странице «нажали» и «закрыли».
    private struct Record {
        weak var tab: BrowserTab?
        let frame: WKFrameInfo?
        let pageID: String
        let host: String
        let profile: String
        /// Сайт страницы вкладки на миг показа; пусто — уведомление от самого Kaban (о вкладке, а не о странице).
        var page = ""
    }
    private var records: [String: Record] = [:]
    /// Заперли — показанные до этого уведомления (в них имя профиля и текст) уходят из Центра уведомлений.
    /// Записи остаются: страница о них помнит. Зовёт `KabanLock.lock`.
    func hideShownIfLocked() {
        guard KabanLock.shared.isLocked, !records.isEmpty else { return }
        presenter.remove(Array(records.keys))
    }
    private var order: [String] = []
    /// Вопросы, которые сейчас заданы: вкладка и сайт → кто ждёт ответа (кадр и номер запроса).
    private var asking: [String: [(frame: WKFrameInfo?, id: String)]] = [:]

    static let recordLimit = 200
    /// Когда сайт профиля показывал уведомления (для ограничения частоты) и часы — в тестах подменяются.
    private var shownAt: [String: [Date]] = [:]
    var clock: () -> Date = { Date() }

    // MARK: - Имена событий моста (см. `ShieldScript`, блок «уведомления сайтов»)

    // «Страница → приложение» — событие `ntf`, «приложение → страница» — `ntf-in`; оба с приставкой меток вкладки
    // (`ShieldTokens.event`): имя сайту неизвестно и у каждой вкладки своё.

    nonisolated static func jsString(_ s: String) -> String {
        (try? String(data: JSONEncoder().encode(s), encoding: .utf8)) ?? "\"\""
    }

    // MARK: - Правила

    /// Сайт кадра, который прислал сообщение. Берётся у WebKit, а не у страницы. nil — спрашивать не о чем.
    /// Как в Safari, уведомления — только у защищённых страниц (https); без защиты — лишь местные адреса этого Mac:
    /// в открытой сети страницу по http может подменить посторонний и воспользоваться разрешением сайта.
    static func host(tab: BrowserTab, frame: WKFrameInfo?) -> String? {
        if let o = frame?.securityOrigin { return secure(scheme: o.protocol, host: o.host) }
        return secure(scheme: tab.url?.scheme ?? "", host: tab.url?.host ?? "")
    }

    static func secure(scheme: String, host: String) -> String? {
        guard !host.isEmpty else { return nil }
        switch scheme.lowercased() {
        case "https": return host
        case "http": return PasswordFill.isLocal(host) ? host : nil
        default: return nil
        }
    }

    /// Кто вправе задать вопрос человеку: сама страница вкладки или кадр того же сайта, что вкладка. Чужой фрейм
    /// (реклама, счётчик) карточку «Разрешить уведомления?» поверх доверенной страницы не показывает.
    static func mayAsk(tab: BrowserTab, frame: WKFrameInfo?, host: String) -> Bool {
        guard let frame, !frame.isMainFrame else { return true }
        guard let main = tab.url?.host else { return false }
        return SiteSettingsStore.normalizedHost(main) == SiteSettingsStore.normalizedHost(host)
    }

    /// Сколько уведомлений подряд может показать один сайт профиля: не больше `burstLimit` за `burstWindow` секунд.
    static let burstLimit = 5
    static let burstWindow: TimeInterval = 10

    /// Вкладку сайта с разрешёнными уведомлениями не усыпляем: уснёт — уведомления перестанут приходить.
    static func keepsAwake(_ tab: BrowserTab) -> Bool {
        guard let u = tab.url, let host = secure(scheme: u.scheme ?? "", host: u.host ?? "") else { return false }
        guard SiteNotificationSettings.enabled else { return false }
        return BrowserApp.shared.siteSettings.permission(tab.ref, host: host, .notifications) == .allow
    }

    /// Списки сайтов профиля для скрипта страницы: кому человек разрешил уведомления и кому запретил.
    static func scriptLists(_ ref: ProfileRef) -> (allowed: [String], denied: [String]) {
        let store = BrowserApp.shared.siteSettings
        return (store.hosts(ref, with: .notifications, .allow), store.hosts(ref, with: .notifications, .deny))
    }

    static func question(host: String, profile: String, showsText: Bool) -> TabQuestion {
        let what = showsText
            ? String(localized: "Уведомления придут с именем профиля «\(profile)» и текстом сообщения.")
            : String(localized: "Уведомления придут с именем профиля «\(profile)», без текста сообщения. Текст включается в настройках Kaban.")
        return TabQuestion(title: String(localized: "Сайт «\(host)» хочет показывать уведомления"),
                           message: what + " " + String(localized: "Они приходят, пока вкладка сайта открыта."),
                           buttons: [String(localized: "Разрешить"), String(localized: "Запретить")], cancelIndex: 1, defaultIndex: nil)
    }

    /// Запертый Kaban не показывает в уведомлении ни имени профиля, ни текста сообщения, что бы ни стояло в настройках:
    /// замок — шторка от чужих глаз, а плашка уведомления видна поверх экрана.
    static func showsProfile(locked: Bool) -> Bool { !locked && SiteNotificationSettings.showProfile && !ProfileNameMask.isOn }
    static func showsText(locked: Bool) -> Bool { !locked && SiteNotificationSettings.showText }

    /// Что увидит человек. Без выключателя «текст сообщения» от сайта не берётся ничего, кроме факта «пришло».
    /// `showsProfile` выключен — вместо имени профиля в заголовке «Kaban».
    static func content(id: String, profileName name: String, profileKey: String, host: String, title: String, body: String,
                        silent: Bool, showsText: Bool, messenger: Bool, showsProfile: Bool = true) -> SiteNotificationContent {
        let profileName = showsProfile ? name : "Kaban"
        let site = SiteSettingsStore.normalizedHost(host)
        if showsText {
            let t = clip(title, 120), b = clip(body, 400)
            return SiteNotificationContent(id: id, title: t.isEmpty ? profileName : "\(profileName): \(t)", body: b.isEmpty ? site : b,
                                           thread: profileKey, silent: silent, profile: profileKey, host: site)
        }
        let what = messenger ? String(localized: "Новое сообщение (\(site))") : String(localized: "Новое уведомление (\(site))")
        return SiteNotificationContent(id: id, title: profileName, body: what, thread: profileKey, silent: silent, profile: profileKey, host: site)
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// Номер уведомления в системе: с меткой сайта — один на «профиль + сайт + метка» (новое заменяет прошлое).
    static func systemID(profileKey: String, host: String, tag: String) -> String {
        guard !tag.isEmpty else { return "kaban.site." + UUID().uuidString }
        var h: UInt64 = 1469598103934665603
        for b in "\(profileKey)|\(host)|\(tag)".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return "kaban.site.t" + String(h, radix: 16)
    }

    static let chatPrefix = "chat."

    private func profileKey(_ ref: ProfileRef) -> String {
        switch ref {
        case .persistent(let id): id.uuidString
        case .privateSession(let sid): "private." + sid.uuidString
        case .workChat(let id): Self.chatPrefix + id.uuidString
        }
    }

    private func profileTitle(_ ref: ProfileRef) -> String {
        switch ref {
        case .persistent(let id):
            guard let p = BrowserApp.shared.profiles.profile(id) else { return String(localized: "Профиль") }
            return p.icon.isEmpty ? p.name : "\(p.icon) \(p.name)"
        case .privateSession: return String(localized: "Частный доступ")
        case .workChat: return BrowserApp.shared.profileName(ref)
        }
    }

    // MARK: - Сообщения со страницы

    /// Сообщение моста `{type:'ntf', data:'<JSON>'}`. `frame` — кадр, который его прислал.
    func received(_ body: [String: Any], tab: BrowserTab, frame: WKFrameInfo?) {
        guard let raw = body["data"] as? String, raw.utf8.count <= 16_384,
              let m = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let kind = m["t"] as? String, let id = m["id"] as? String, !id.isEmpty, id.count <= 64 else { return }
        guard !tab.isClosed, !tab.context.isUnavailable else { return }
        guard let host = Self.host(tab: tab, frame: frame) else {
            // Страница без защиты (http) или не сайт: вопроса человеку нет, сайту — «не решено».
            if kind == "ask" { post(["t": "perm", "id": id, "state": "default", "soft": true], to: tab, frame: frame) }
            return
        }
        switch kind {
        case "ask": ask(tab: tab, frame: frame, host: host, id: id)
        case "show":
            show(tab: tab, frame: frame, host: host, id: id, title: m["title"] as? String ?? "", body: m["body"] as? String ?? "",
                 tag: m["tag"] as? String ?? "", silent: m["silent"] as? Bool ?? false)
        case "close": close(tab: tab, id: id)
        default: break
        }
    }

    private func decisionName(_ d: PermissionDecision) -> String {
        switch d { case .allow: "granted"; case .deny: "denied"; case .ask: "default" }
    }

    private func ask(tab: BrowserTab, frame: WKFrameInfo?, host: String, id: String) {
        let store = BrowserApp.shared.siteSettings
        // «Не показывать уведомления сайтов» — как запрет сайтам спрашивать в Safari: ответ «отказано», решение не записывается.
        guard SiteNotificationSettings.enabled else {
            post(["t": "perm", "id": id, "state": "denied", "soft": true], to: tab, frame: frame)
            return
        }
        let now = store.permission(tab.ref, host: host, .notifications)
        guard now == .ask else {
            post(["t": "perm", "id": id, "state": decisionName(now)], to: tab, frame: frame)
            return
        }
        // Чужой фрейм вопроса человеку не задаёт: ему молча «не решено».
        guard Self.mayAsk(tab: tab, frame: frame, host: host) else {
            post(["t": "perm", "id": id, "state": "default", "soft": true], to: tab, frame: frame)
            return
        }
        let key = tab.id.uuidString + "|" + SiteSettingsStore.normalizedHost(host)
        if asking[key] != nil {   // вопрос уже задан — второй карточки нет, ответ получат оба
            asking[key]?.append((frame, id))
            return
        }
        asking[key] = [(frame, id)]
        let name = ProfileNameMask.name(tab.ref)
        var q = Self.question(host: SiteSettingsStore.normalizedHost(host), profile: name, showsText: SiteNotificationSettings.showText)
        if tab.ref.workChatID != nil { q.message = WorkChatWords.notifications(name, showsText: SiteNotificationSettings.showText) }
        Task { @MainActor [weak tab] in
            guard let tab else { self.asking[key] = nil; return }
            let a = await tab.ask(q)
            let waiting = self.asking.removeValue(forKey: key) ?? []
            // Вкладку закрыли, ушли со страницы или спросить некого — решения нет, сайт спросит в другой раз.
            if a.cancelled {
                for w in waiting { self.post(["t": "perm", "id": w.id, "state": "default", "soft": true], to: tab, frame: w.frame) }
                return
            }
            let allow = a.button == 0
            store.setPermission(tab.ref, host: host, .notifications, allow ? .allow : .deny)
            self.refreshScripts(tab)
            let answer = {
                for w in waiting { self.post(["t": "perm", "id": w.id, "state": allow ? "granted" : "denied"], to: tab, frame: w.frame) }
                self.announce(allow ? "granted" : "denied", host: host, tab: tab)
            }
            // Сайту отвечаем сразу, по решению человека в Kaban: системный вопрос macOS может остаться без ответа
            // (человек его не заметил) — страница тогда ждала бы своё «разрешено» без конца.
            answer()
            guard allow else { return }
            // Системное разрешение — только сейчас, при первом «Разрешить» сайту, а не при запуске Kaban.
            SiteNotificationSettings.systemAsked = true
            self.presenter.authorize { ok in SiteNotificationSettings.systemDenied = !ok }
        }
    }

    /// Решение по сайту — самой странице вкладки, если она того же сайта: спросить мог её фрейм, а знать должны все
    /// окна сайта (вложенным окнам того же сайта страница передаёт сама).
    private func announce(_ state: String, host: String, tab: BrowserTab) {
        guard let main = Self.host(tab: tab, frame: nil),
              SiteSettingsStore.normalizedHost(main) == SiteSettingsStore.normalizedHost(host) else { return }
        post(["t": "state", "state": state], to: tab, frame: nil)
    }

    /// Решение по сайту сменилось: скрипты страниц профиля пересобираются (действует со следующей загрузки страницы).
    func refreshScripts(_ tab: BrowserTab) {
        BrowserApp.shared.refreshPageScripts(tab.ref)
        tab.updateDeniedGeoHosts(tab.context.deniedGeoHosts)   // страница панели «Мессенджеры» в списке окон не числится
    }

    private func show(tab: BrowserTab, frame: WKFrameInfo?, host: String, id: String, title: String, body: String, tag: String, silent: Bool) {
        let decision = BrowserApp.shared.siteSettings.permission(tab.ref, host: host, .notifications)
        guard decision == .allow else {
            // У страницы устаревшее «разрешено» (решение сняли в «Защите на этом сайте») — сообщаем ей настоящее.
            post(["t": "state", "id": id, "state": decisionName(decision)], to: tab, frame: frame)
            announce(decisionName(decision), host: host, tab: tab)
            return
        }
        guard SiteNotificationSettings.enabled else { return }   // «не показывать»: сайту ничего не видно, человеку — тишина
        tab.sleepCheck?.notified = true
        // «Не беспокоить»: плашки и звука нет, но во «Входящих» новое отмечено — после тишины оно не потеряется.
        // «Уведомления» страницы панели выключены человеком — то же самое, только для неё одной.
        guard !DoNotDisturb.shared.isOn, !WorkChatsModel.shared.silenced(tab) else {
            if !Self.isInFront(tab) { UnreadCenter.shared.noteNotification(tabID: tab.id, ref: tab.ref, host: host) }
            return
        }
        let pkey = profileKey(tab.ref)
        // Не чаще `burstLimit` показов за `burstWindow` секунд на сайт профиля: лишние молча пропускаются.
        let burstKey = pkey + "|" + SiteSettingsStore.normalizedHost(host), t = clock()
        var recent = (shownAt[burstKey] ?? []).filter { t.timeIntervalSince($0) < Self.burstWindow }
        guard recent.count < Self.burstLimit else { shownAt[burstKey] = recent; return }
        recent.append(t)
        shownAt[burstKey] = recent
        if shownAt.count > 512 { shownAt = shownAt.filter { $0.value.contains { t.timeIntervalSince($0) < Self.burstWindow } } }
        let own = tab.ref.profileID.map(MessengerStore.ownHosts) ?? []
        let sid = Self.systemID(profileKey: pkey, host: SiteSettingsStore.normalizedHost(host), tag: String(tag.prefix(128)))
        let content = Self.content(id: sid, profileName: profileTitle(tab.ref), profileKey: pkey, host: host, title: title, body: body,
                                   silent: silent || (tab.ref.workChatID != nil && tab.isMuted), showsText: Self.showsText(locked: KabanLock.shared.isLocked),
                                   messenger: tab.isPanelPage || MessengerPanel.isMessenger(tab.url, ownHosts: own),
                                   showsProfile: Self.showsProfile(locked: KabanLock.shared.isLocked))
        if records[sid] == nil { order.append(sid) }
        records[sid] = Record(tab: tab, frame: frame, pageID: id, host: content.host, profile: pkey, page: SiteSettingsStore.normalizedHost(tab.host))
        // Запись вытеснена — её уведомление убирается и из Центра уведомлений: иначе оно осталось бы там без хозяина.
        var evicted: [String] = []
        while order.count > Self.recordLimit { let old = order.removeFirst(); records[old] = nil; evicted.append(old) }
        if !evicted.isEmpty { presenter.remove(evicted) }
        presenter.show(content)
        // Во «Входящие» — если человек сейчас не смотрит на эту вкладку.
        if !Self.isInFront(tab) { UnreadCenter.shared.noteNotification(tabID: tab.id, ref: tab.ref, host: host) }
    }

    /// Telegram открыт, но в нём давно ничего не нажимали: вход может пропасть (`WorkChatIdle`). Нажатие откроет этот чат.
    func chatNeedsTouch(_ tab: BrowserTab, body: String = WorkChatWords.idle) {
        guard SiteNotificationSettings.enabled, !SiteNotificationSettings.systemDenied else { return }
        let pkey = profileKey(tab.ref), sid = Self.systemID(profileKey: pkey, host: "", tag: "kaban.idle")
        if records[sid] == nil { order.append(sid) }
        records[sid] = Record(tab: tab, frame: nil, pageID: "", host: "", profile: pkey)
        let shows = Self.showsProfile(locked: KabanLock.shared.isLocked)
        presenter.show(SiteNotificationContent(id: sid, title: shows ? BrowserApp.shared.profileName(tab.ref) : "Kaban", body: body,
                                               thread: pkey, silent: true, profile: pkey, host: ""))
    }

    /// Спящую вкладку ненадолго разбудили (`SleepWatch`), и непрочитанного стало больше, а сама страница промолчала.
    /// Сайту разрешены уведомления — говорим за него, без текста: Kaban знает только число. Новое заменяет прошлое.
    func foundWhileAsleep(_ tab: BrowserTab) {
        guard Self.keepsAwake(tab), !DoNotDisturb.shared.isOn, !WorkChatsModel.shared.silenced(tab), let host = Self.host(tab: tab, frame: nil) else { return }
        let pkey = profileKey(tab.ref), site = SiteSettingsStore.normalizedHost(host)
        let sid = Self.systemID(profileKey: pkey, host: site, tag: "kaban.sleep")
        if records[sid] == nil { order.append(sid) }
        records[sid] = Record(tab: tab, frame: nil, pageID: "", host: site, profile: pkey)
        presenter.show(Self.content(id: sid, profileName: profileTitle(tab.ref), profileKey: pkey, host: host, title: "", body: "", silent: false,
                                    showsText: false, messenger: true, showsProfile: Self.showsProfile(locked: KabanLock.shared.isLocked)))
    }

    private func close(tab: BrowserTab, id: String) {
        guard let (sid, _) = records.first(where: { $0.value.tab === tab && $0.value.pageID == id }) else { return }
        forget(sid)
        presenter.remove([sid])
    }

    private func forget(_ sid: String) {
        records[sid] = nil
        order.removeAll { $0 == sid }
    }

    // MARK: - Уборка следов

    /// Вкладку частного окна закрыли: её уведомления убираются из Центра уведомлений — частное окно следов не оставляет.
    func privateTabClosed(_ tab: BrowserTab) {
        guard tab.ref.isPrivate else { return }
        let ids = records.filter { $0.value.tab === tab }.map(\.key)
        guard !ids.isEmpty else { return }
        ids.forEach(forget)
        presenter.remove(ids)
    }

    /// Профиль удалён (или частная сессия закончилась): убрать все его уведомления, в том числе показанные в прошлых запусках.
    func forgetProfile(_ ref: ProfileRef) {
        let key = profileKey(ref)
        let ids = records.filter { $0.value.profile == key }.map(\.key)
        ids.forEach(forget)
        if !ids.isEmpty { presenter.remove(ids) }
        presenter.removeAll(profile: key)
        shownAt = shownAt.filter { !$0.key.hasPrefix(key + "|") }
    }

    /// Человек сейчас смотрит на эту вкладку: Kaban впереди, окно вкладки главное, вкладка выбрана.
    static func isInFront(_ tab: BrowserTab) -> Bool {
        guard NSApp.isActive, let w = tab.owner?.tabWindow(tab), w.isKeyWindow else { return false }
        if let id = tab.ref.workChatID { return WorkChatsModel.shared.isOnScreen(id) }   // в пульте может быть открыт другой раздел
        if tab.owner === ProfileSidePages.shared { return ProfileSidePages.shared.stands(tab.id, in: w) }   // страница профиля в колонке окна — не его вкладка
        if let wc = w.windowController as? BrowserWindowController { return wc.selectedTab === tab }
        return isSelectedMessenger(tab)
    }

    /// В окне «Мессенджеры» перед человеком один мессенджер — выбранный в списке; остальные страницы окна скрыты.
    /// У страницы другого хозяина такого выбора нет — true.
    static func isSelectedMessenger(_ tab: BrowserTab) -> Bool {
        guard let m = tab.owner as? MessengersModel else { return true }
        return m.selected.flatMap { m.pages[$0] } === tab
    }

    /// Вкладка всё ещё на сайте, с которого показано уведомление (поддомен того же сайта — тот же сайт).
    static func stillOn(_ page: String, _ tab: BrowserTab) -> Bool {
        let now = SiteSettingsStore.normalizedHost(tab.host)
        return page.isEmpty || SiteSettingsStore.covers(page, now) || SiteSettingsStore.covers(now, page)
    }

    // MARK: - Нажатия в Центре уведомлений

    /// Человек нажал на уведомление: окно профиля и вкладка — вперёд, странице — событие «нажали».
    /// Вкладки уже нет (закрыли, Kaban перезапускали) — открываем окно профиля и вкладку этого сайта, если она есть.
    @discardableResult
    func clicked(id sid: String, profile: String, host: String) -> Bool {
        // Запертый Kaban вкладку не показывает: нажатие сработает после подтверждения.
        guard KabanLock.shared.gate(nil, later: { [weak self] in _ = self?.clicked(id: sid, profile: profile, host: host) }) else { return true }
        let known = records[sid]
        // Вкладка жива, но ушла на другой сайт: уведомление уже не её — чужую страницу не открываем, её «новое» не гасим,
        // события «нажали» ей не шлём. Дальше — как с закрытой вкладкой: ищем открытую вкладку того сайта.
        if let r = known, let tab = r.tab, !tab.isClosed, r.profile.hasPrefix(Self.chatPrefix) || Self.stillOn(r.page, tab) {
            TabReveal.reveal(tab)
            UnreadCenter.shared.clearNotifications(tabID: tab.id)
            post(["t": "click", "id": r.pageID], to: tab, frame: r.frame)
            return true
        }
        forget(sid)
        let owner = known?.profile ?? profile
        if owner.hasPrefix(Self.chatPrefix) {
            guard let id = UUID(uuidString: String(owner.dropFirst(Self.chatPrefix.count))), WorkChatStore.shared.chat(id) != nil else { return false }
            WorkChatsModel.shared.reveal(id)
            return true
        }
        guard let pid = UUID(uuidString: owner), BrowserApp.shared.usableProfile(pid) != nil else { return false }
        let ref = ProfileRef.persistent(pid)
        let site = known.flatMap { $0.page.isEmpty ? nil : $0.page } ?? SiteSettingsStore.normalizedHost(known?.host ?? host)
        if !site.isEmpty, let tab = TabReveal.tab(of: ref, host: site) {
            TabReveal.reveal(tab)
            UnreadCenter.shared.clearNotifications(tabID: tab.id)
        } else {
            BrowserApp.shared.windows.open(urls: [], in: ref)
        }
        return true
    }

    /// Уведомление убрали из Центра уведомлений: странице — событие «закрыли».
    func dismissed(id sid: String) {
        guard let r = records[sid] else { return }
        forget(sid)
        if let tab = r.tab, !tab.isClosed { post(["t": "closed", "id": r.pageID], to: tab, frame: r.frame) }
    }

    // MARK: - Ответ странице

    /// Событие в мир моста нужного кадра; скрипт защиты страницы слушает его по имени, которого сайт не знает.
    private func post(_ payload: [String: Any], to tab: BrowserTab, frame: WKFrameInfo?) {
        guard let wv = tab.webViewIfLoaded, let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let inEvent = ShieldTokens.of(wv.configuration.userContentController).event("ntf-in")
        let js = "window.dispatchEvent(new MessageEvent(\(Self.jsString(inEvent)),{lastEventId:\(Self.jsString(json))}));0"
        let target = frame.flatMap { $0.webView === wv ? $0 : nil }
        wv.evaluateJavaScript(js, in: target, in: .defaultClient, completionHandler: nil)
    }

    // MARK: - Запуск

    /// При запуске Kaban: слушать нажатия на уведомления — только если системное разрешение уже спрашивали раньше.
    /// Само разрешение при запуске не спрашивается никогда. Под проверками системные уведомления не трогаются.
    func startAtLaunch() {
        guard !Self.isUnderChecks, SiteNotificationSettings.systemAsked else { return }
        _ = presenter
    }

    /// Для проверок: забыть показанное.
    func resetForTests() {
        records = [:]; order = []; asking = [:]; shownAt = [:]; clock = { Date() }
    }

    /// Для проверок: сколько показанных уведомлений помним.
    var recordCount: Int { records.count }
}

/// Найти вкладку и показать её человеку: окно вперёд, вкладка выбрана. Общая часть для уведомлений и «Входящих».
@MainActor
enum TabReveal {
    /// Вкладка по номеру: в окнах профилей и в окнах «Мессенджеры».
    static func tab(id: UUID, profile: UUID?) -> BrowserTab? {
        for wc in BrowserApp.shared.windows.controllers {
            if let t = wc.tabs.first(where: { $0.id == id }) { return t }
        }
        if let profile, let m = MessengersWindow.model(profileID: profile), let t = m.pages.values.first(where: { $0.id == id }) { return t }
        return WorkChatsModel.shared.tab(id) ?? ProfileSidePages.shared.tab(id)
    }

    /// Открытая вкладка сайта в профиле (самое верхнее окно — первым).
    static func tab(of ref: ProfileRef, host: String) -> BrowserTab? {
        for wc in BrowserApp.shared.windows.controllers.reversed() where wc.ref == ref {
            if let t = wc.tabs.first(where: { SiteSettingsStore.normalizedHost($0.host) == host }) { return t }
        }
        if let pid = ref.profileID, let m = MessengersWindow.model(profileID: pid),
           let t = m.pages.values.first(where: { SiteSettingsStore.normalizedHost($0.host) == host }) { return t }
        return ref.profileID.flatMap { ProfileSidePages.shared.liveTabs(of: $0).first { SiteSettingsStore.normalizedHost($0.host) == host } }
    }

    @discardableResult
    static func reveal(_ tab: BrowserTab) -> Bool {
        guard KabanLock.shared.gate(nil, later: { _ = reveal(tab) }) else { return true }   // запертый Kaban — после подтверждения
        if let id = tab.ref.workChatID { WorkChatsModel.shared.reveal(id); return true }
        if let wc = BrowserApp.shared.windows.controllers.first(where: { $0.tabs.contains { $0 === tab } }) {
            wc.select(tab)
            wc.showWindow(nil)
            wc.window?.makeKeyAndOrderFront(nil)
            AppFocus.activate()
            return true
        }
        // Страница профиля в панели сайтов: окно профиля вперёд, страница — в его колонке.
        if ProfileSidePages.shared.tab(tab.id) === tab, let wc = ProfileSidePages.shared.window(of: tab.id), ProfileSidePages.shared.show(tab.id, in: wc) {
            wc.window?.makeKeyAndOrderFront(nil)
            AppFocus.activate()
            return true
        }
        // Страница окна «Мессенджеры»: окно вперёд и нужный мессенджер выбран.
        if let pid = tab.ref.profileID, let m = MessengersWindow.model(profileID: pid), let panel = m.pages.first(where: { $0.value === tab })?.key {
            m.selected = panel
            MessengersWindow.window(profileID: pid)?.makeKeyAndOrderFront(nil)
            AppFocus.activate()
            return true
        }
        return false
    }
}
