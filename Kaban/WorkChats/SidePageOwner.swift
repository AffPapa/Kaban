// Страницы панели сайтов: где каждая показана, вызовы для вида панели (показать, закрыть, переставить, ширина,
// добавить, удалить) и хозяин страниц — что страница делает со ссылками, окнами и загрузками.
import AppKit
import WebKit

/// Колонка окна и страница, выбранная в ней.
struct SideColumn {
    var window: WeakBrowserWindow
    var page: UUID
}

/// Страницу собираются открыть заново или закрыть по воле человека (вид страницы, путь в сеть, перенос между окном
/// «Мессенджеры» и колонкой): набранный и не отправленный текст пропал бы. Сначала спрашиваем страницу, потом человека.
@MainActor
enum SidePageReload {
    /// «Открыть заново, хотя набран текст?» Подменяется в тестах.
    static var confirm: @MainActor (NSWindow?) -> Bool = { _ in
        KabanLock.shared.ask(NSAlert(String(localized: "Открыть страницу заново?"), String(localized: "На странице набран текст, который не отправлен. Он может пропасть."),
                                     buttons: [String(localized: "Открыть заново"), String(localized: "Отмена")])) == .alertFirstButtonReturn
    }

    /// Набранного нет или человек согласен — `go` (его довод: спрашивали ли страницу). true — `go` уже выполнен, сразу:
    /// страницы нет, она спит или человек в неё ни разу не нажимал (тогда и набранного в ней нет).
    @discardableResult
    static func ifAgreed(_ t: BrowserTab?, near w: NSWindow?, _ go: @escaping @MainActor (_ asked: Bool) -> Void) -> Bool {
        guard let t, t.canHoldText, t.webViewIfLoaded?.lastUserInput != nil else { go(false); return true }
        Task { @MainActor in
            if await t.hasUnsentText(), !confirm(w) { return }
            go(true)
        }
        return false
    }
}

/// Куда идёт переход главного кадра страницы панели.
enum SidePageRoute: Equatable { case stay, outside, drop }

// MARK: - Место показа

extension WorkChatsModel {
    /// Звонок и видео на весь экран переезда не переживут.
    static func captive(_ t: BrowserTab) -> Bool {
        guard let wv = t.webViewIfLoaded else { return false }
        return wv.fullscreenState != .notInFullscreen || wv.cameraCaptureState != .none || wv.microphoneCaptureState != .none
    }

    /// Окно, в колонке которого стоит страница; nil — пульт (Telegram) или нигде (сайт).
    func place(_ id: UUID) -> BrowserWindowController? {
        guard let w = placed[id] else { return nil }
        if w.value == nil { placed[id] = nil }
        return w.value
    }

    /// Страница, выбранная в колонке окна; nil — колонка пуста или её нет.
    func page(in wc: BrowserWindowController) -> UUID? { columns[ObjectIdentifier(wc)]?.page }

    /// Окно, в котором показывать вопросы и подсказки страницы.
    func window(of id: UUID?) -> NSWindow? { id.flatMap(place)?.window ?? window() }

    /// Имя окна, где стоит страница, — как его показывают при «Скрывать имя профиля».
    func hostName(_ id: UUID) -> String { place(id).map { ProfileNameMask.name($0.ref) } ?? "" }

    /// Страница занята звонком или видео на весь экран: с места её не трогаем. Говорит человеку и возвращает true.
    func isHeld(_ id: UUID?, near w: NSWindow?) -> Bool {
        guard let t = id.flatMap(tab), isCaptive(t) else { return false }
        Toast.show("Сначала закончите звонок или видео", in: w ?? ControlCenter.window)
        return true
    }

    /// Показать страницу в колонке окна (значок панели, «Показать здесь»). Объект страницы тот же, загрузки нет —
    /// черновик и прокрутка остаются. false — переезду мешает звонок или видео: и у этой страницы, если она стоит
    /// в другом месте, и у той, что сейчас в этой колонке.
    @discardableResult
    func show(_ id: UUID, in wc: BrowserWindowController) -> Bool {
        guard store.chat(id) != nil else { return false }
        let standing = placed.first { $0.key != id && $0.value.value === wc }?.key
        if place(id) !== wc, isHeld(id, near: wc.window) { return false }
        if isHeld(standing, near: wc.window) { return false }
        // В колонке стоит страница «только этого профиля» (значок, ⌘K, новая страница — все идут сюда): звонок или
        // видео в ней — отказ, до любых перестановок; иначе она уступает место.
        if !ProfileSidePages.shared.close(in: wc) { return false }
        if let standing { unplace(standing, from: wc) }
        if pultColumn == id { takeFromPultColumn(id) }   // страница уходит из колонки пульта в это окно
        placed[id] = WeakBrowserWindow(wc)
        columns[ObjectIdentifier(wc)] = SideColumn(window: WeakBrowserWindow(wc), page: id)
        UserDefaults.standard.set(id.uuidString, forKey: Self.panelPageKey)
        revision += 1
        prepare(id)
        return true
    }

    /// То же, но сначала ставит в окно саму колонку, если её там нет (уведомление сайта, команда).
    @discardableResult
    func present(_ id: UUID, in wc: BrowserWindowController) -> Bool {
        guard store.chat(id) != nil else { return false }
        openColumnView(wc)
        return show(id, in: wc)
    }

    /// Вернуть аккаунт Telegram из колонки окна в раздел пульта. false — мешает звонок или видео.
    @discardableResult
    func showInPult(_ id: UUID) -> Bool {
        guard store.chat(id)?.isTelegram == true else { return false }
        if pultColumn == id {
            if isHeld(id, near: window()) { return false }   // звонок в колонке пульта: раздел страницу не забирает
            takeFromPultColumn(id)
        }
        guard let wc = place(id) else { return true }
        if isHeld(id, near: wc.window) { return false }
        placed[id] = nil
        revision += 1
        return true
    }

    /// Пульт показывает раздел Telegram: выбрать аккаунт (если назван) и забрать его из колонки окна.
    func bringToPult(_ id: UUID?) {
        if let id { select(id) }
        if let id = pultTelegram { showInPult(id) }
    }

    /// Человек закрывает колонку окна. false — в ней звонок или видео: колонка остаётся.
    @discardableResult
    func close(in wc: BrowserWindowController) -> Bool {
        if isHeld(placed.first { $0.value.value === wc }?.key, near: wc.window) { return false }
        leave(wc)
        return true
    }

    /// Колонки или окна больше нет (без вопросов: окно закрывается): страница жива, Telegram отходит пульту.
    func leave(_ wc: BrowserWindowController) {
        let had = columns.removeValue(forKey: ObjectIdentifier(wc)) != nil
        let standing = placed.filter { $0.value.value === wc }.map(\.key)
        standing.forEach { unplace($0, from: wc) }
        columns = columns.filter { $0.value.window.value != nil }
        if had || !standing.isEmpty { revision += 1 }
    }

    func unplace(_ id: UUID, from wc: BrowserWindowController) {
        if let wv = tabs[id]?.webViewIfLoaded, wv.window === wc.window { wv.removeFromSuperview() }
        tabs[id]?.lastActive = clock()   // с этой минуты страница не перед человеком: через полчаса уснёт
        if tabs[id] != nil { seenAt[id] = clock() }
        placed[id] = nil
    }

    /// Колонку открыли без выбора страницы (⌃⌘M, кнопка «Telegram»): в ней Telegram — тот, что был в колонке
    /// последним, иначе выбранный в пульте, иначе первый.
    func openColumn(in wc: BrowserWindowController) {
        if opensFirst { addFirst() }
        let last = UserDefaults.standard.string(forKey: Self.panelPageKey).flatMap(UUID.init(uuidString:)).flatMap(store.chat)
        if let id = (last?.isTelegram == true ? last?.id : nil) ?? pultTelegram { show(id, in: wc) }
    }

    /// Показать страницу человеку (уведомление, «Входящие»): там, где она стоит; Telegram — в колонке, где Telegram
    /// сейчас открыт, а если нигде — в пульте; сайт — в колонке переднего окна, а без окон — в окне последнего профиля.
    func reveal(_ id: UUID) {
        guard let c = store.chat(id) else { return }
        func front(_ wc: BrowserWindowController) {
            wc.window?.makeKeyAndOrderFront(nil)
            AppFocus.activate()
        }
        if let wc = place(id), wc.window?.isVisible == true { prepare(id); front(wc); return }
        if pultHolds(id), isPultShown() { prepare(id); ControlCenter.window?.makeKeyAndOrderFront(nil); AppFocus.activate(); return }   // она в колонке пульта
        if c.isTelegram {
            let open = columns.values.first { store.chat($0.page)?.isTelegram == true && $0.window.value?.window?.isVisible == true }
            guard let wc = open?.window.value, show(id, in: wc) else { ControlCenter.show(.workChats(id)); return }
            front(wc)
        } else {
            // Запертый Kaban окон не открывает: страница покажется после подтверждения.
            guard KabanLock.shared.gate("sidePage." + id.uuidString, later: { WorkChatsModel.shared.reveal(id) }) else { return }
            let wc = app.windows.frontmost ?? app.windows.openWindow(profile: nil, urls: [])
            if present(id, in: wc) { front(wc) }
        }
    }

    // MARK: - Вызовы для вида панели

    /// Добавить страницу по адресу. nil — мест нет (страниц не больше пятнадцати) или это не адрес сайта.
    /// Адрес самого Telegram заводит аккаунт Telegram. Хранилище WebKit сайт получит при первом открытии.
    @discardableResult
    func addPage(_ address: String, title: String? = nil, path: WorkChatPath, phone: Bool? = nil) -> UUID? {
        guard let u = WorkChat.pageURL(address) else { return nil }
        if Self.isHome(u) { return add(title: title, path: path, phone: phone) }
        guard store.canAddPage else { return nil }
        var c = WorkChat(site: u, title: title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", path: path, store: WorkChat.newStore())
        c.mobile = phone ?? SidePageLook.newPagesPhone   // вид новой страницы: выбор в листе, иначе общий выбор
        store.add(c)
        redraw()
        return c.id
    }

    /// Удалить страницу вместе с её данными (по шагам, с продолжением после обрыва).
    func remove(_ id: UUID) { WorkChatDeletion.start(id) }

    /// Переставить страницу на место `index` в полосе значков.
    func reorder(_ id: UUID, to index: Int) {
        store.move(id, to: index)
        revision += 1
    }

    /// Ширина колонки с этой страницей. Своей нет — общая прежняя (`TelegramPanel.savedWidth`). Не шире
    /// `maxWidth(of:)`: Telegram «как на телефоне» держится в одной колонке.
    func width(of id: UUID) -> CGFloat {
        let own = store.chat(id)?.width.map { CGFloat(max($0, WorkChat.minWidth)) } ?? TelegramPanel.savedWidth
        return min(own, maxWidth(of: id))
    }

    /// Наибольшая ширина колонки с этой страницей (край колонки дальше не тянется).
    func maxWidth(of id: UUID) -> CGFloat {
        guard let c = store.chat(id) else { return CGFloat(WorkChat.maxWidth) }
        return CGFloat(SidePageLook.maxWidth(c, zoom: zoom(of: id)))
    }

    /// Запомнить ширину страницы. Пишет весь список в базу: звать, когда мышь отпустили, а не на каждое движение.
    func setWidth(_ id: UUID, _ width: CGFloat) {
        let w = (min(max(Double(width), WorkChat.minWidth), WorkChat.maxWidth)).rounded()
        guard let c = store.chat(id), c.width != w else { return }
        store.update(id) { $0.width = w }
        revision += 1
    }

    /// Непрочитанное по всем страницам панели (число раздела пульта — `unread`, только Telegram).
    var unreadInPanel: Int { store.chats.reduce(0) { $0 + unread($1.id) } }
}

// MARK: - Хозяин страниц

extension WorkChatsModel: BrowserTabOwner {
    private func name(_ tab: BrowserTab) -> String { app.profileName(tab.ref) }
    private func page(_ tab: BrowserTab) -> WorkChat? { tab.ref.workChatID.flatMap(store.chat) }

    func tabDidChange(_ tab: BrowserTab) {
        if !tab.isHibernated { pageViews[tab.id]?.view?.attach() }   // страницу разбудили или пересоздали после падения
        if tab.isLoading != loading.contains(tab.id) {
            if tab.isLoading { loading.insert(tab.id) } else { loading.remove(tab.id) }
            revision += 1
        }
        // Заставка «Открываем…» снимается на половине загрузки, а не когда догрузится последняя картинка.
        if (tab.progress >= 0.5) != halfway.contains(tab.id) {
            if tab.progress >= 0.5 { halfway.insert(tab.id) } else { halfway.remove(tab.id) }
            revision += 1
        }
        if tab.badgeCount != nil || tab.unreadCount > 0, store.chat(tab.id)?.signedIn == false {
            store.update(tab.id) { $0.signedIn = true }
            revision += 1
        }
    }

    /// Переход главного кадра. Telegram держит только свой адрес: остальное по нажатию уходит в профиль, без
    /// нажатия — никуда. Сайт — правило закреплённой вкладки: уходит только нажатая человеком ссылка на другой
    /// сайт, а переадресации и отправка форм (вход через общий адрес) остаются в странице. Окно входа не уходит никуда.
    func route(_ url: URL, in tab: BrowserTab, clicked: Bool, gesture: Bool) -> SidePageRoute {
        if SidePagePopup.owns(tab) { return .stay }   // окно входа: служба входа и дорога обратно — всё в нём, в профиль ничего
        guard let c = page(tab), !c.isTelegram else { return Self.isHome(url) ? .stay : gesture ? .outside : .drop }
        return clicked && !keeps(url, in: tab) ? .outside : .stay
    }

    /// Одно правило для всех способов открыть ссылку — обычный переход, `target=_blank`, ⌘-щелчок, пункт меню: адрес
    /// остаётся в хранилище панели и в профиль не уходит. У сайта это он сам (нынешний адрес страницы и её домашний
    /// адрес — в том числе дорога обратно со службы входа) и известная служба входа; у Telegram — только его адрес;
    /// у окна входа — всё. В профиле такой адрес получил бы параметры входа и связал бы профиль со страницей панели.
    func keeps(_ url: URL, in tab: BrowserTab) -> Bool {
        if SidePagePopup.owns(tab) { return true }
        guard let c = page(tab), !c.isTelegram else { return Self.isHome(url) }
        return !BrowserTab.leavesSite(from: tab.url ?? c.url, to: url) || !BrowserTab.leavesSite(from: c.url, to: url) || SidePageSite.isSignIn(url)
    }

    /// Новое окно страницы. Нажатая ссылка — по правилам `openLink`. Окно, которое открыл скрипт сайта (вход через
    /// другой адрес), вкладке профиля не отдаём никогда: это своё окно входа с тем же хранилищем и тем же путём в сеть
    /// (`SidePagePopup`). Telegram окон не открывает: свой адрес — в самой странице, чужой — в профиль, как было.
    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab? {
        if let c = page(tab), !c.isTelegram, let configuration, tab.lastPopupWasScripted {
            let popup = SidePagePopup.open(from: tab, chat: c, configuration: configuration, near: window(of: tab.id))
            if popup == nil, SidePagePopup.popups(of: c.id).count < SidePagePopup.limit { self.tab(tab, blockedPopupTo: request?.url) }
            return popup
        }
        guard let u = request?.url else { return nil }
        // Ссылка «в новом окне» (`target=_blank`) уходит в профиль только после настоящего нажатия человека — как обычный
        // переход (`route`). «Нажатие» скриптом вкладок в профиле не открывает и права качать файл без вопроса не даёт.
        // Окно скрипта (Telegram открывает так внешние ссылки) без нажатия не пускает сам WebKit — оно идёт как раньше.
        openLink(u, from: tab, byUser: tab.lastPopupWasScripted || tab.hasUserGesture)
        return nil
    }

    /// Чужой сайт внутри страницы панели не открывается: ссылка идёт в профиль — по правилам ссылок из других программ.
    /// `byUser` — ссылку нажал человек; это заверяет тот, кто зовёт (`route` нажатие уже проверил). Без нажатия в
    /// профиль не уходит ничего; свой адрес страницы и служба входа открываются в ней самой (`keeps`).
    func openLink(_ u: URL, from tab: BrowserTab, byUser: Bool = true) {
        guard ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return }
        let c = page(tab)
        // Свой адрес (другой аккаунт Telegram в «новом окне», страница того же сайта, служба входа и возврат с неё)
        // остаётся в этой странице — то же правило, что у обычного перехода (`keeps`).
        if keeps(u, in: tab) { loadHere(tab, u); return }
        // В профиль адрес уходит без метки отправителя (`fbclid`, `igshid`…): страница панели одна на все окна, и та же
        // метка в куках двух профилей связала бы их.
        guard byUser else { return }
        let u = CleanLink.clean(u)
        let viaProxy = c?.path != .direct
        // Рядом с колонкой — вкладкой того же окна. Сайт со своим профилем и всё, что показало бы адрес Mac, — общим путём:
        // там правила ссылок и вопрос «В каком профиле открыть?».
        guard let wc = place(tab.id), LinkRules.shared.plan([u]).routed.isEmpty, opensBeside(wc.ref, viaProxy: viaProxy) else { openLinks([u], viaProxy); return }
        _ = wc.newTab(url: u, select: true, byUser: true)
    }

    /// Адрес для «Открыть во вкладке». Нынешний адрес страницы профиль получает, только если он на сайте страницы и
    /// не несёт параметров, якоря, имени и пароля: в них бывают номер аккаунта и разовый код входа. Иначе — домашний
    /// адрес страницы. В обоих случаях — без меток отправителя.
    func tabAddress(_ c: WorkChat) -> URL {
        CleanLink.clean(Self.tabAddress(current: tabs[c.id].flatMap { $0.isHibernated ? nil : $0.url }, home: c.address))
    }

    nonisolated static func tabAddress(current: URL?, home: URL) -> URL {
        guard let u = current, ["http", "https"].contains(u.scheme?.lowercased() ?? ""), !BrowserTab.leavesSite(from: home, to: u),
              (u.query ?? "").isEmpty, (u.fragment ?? "").isEmpty, u.user == nil, u.password == nil else { return safeHome(home) }
        return u
    }

    /// Домашний адрес страницы для вкладки профиля: без имени и пароля, без якоря и без параметров, в которых бывает
    /// разовый код, ключ или номер сеанса (человек мог сохранить страницу по ссылке-приглашению). Обычные рабочие
    /// параметры (`room`, `lang`…) остаются.
    nonisolated static func safeHome(_ u: URL) -> URL {
        guard var parts = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        if let items = parts.percentEncodedQueryItems {
            let kept = items.filter { item in !secretWords.contains { item.name.lowercased().contains($0) } }
            parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        }
        return parts.url ?? u
    }
    nonisolated static let secretWords = ["code", "token", "auth", "key", "secret", "session", "sid", "otp", "pass", "pwd", "pin", "ticket",
                                          "sig", "login", "invite", "hash", "nonce", "state", "account", "user", "email", "phone"]

    /// Ссылка из страницы с прокси — только в окно профиля, который напрямую не ходит (как в `BrowserApp.openExternal`).
    func opensBeside(_ ref: ProfileRef, viaProxy: Bool) -> Bool {
        !viaProxy || ref.profileID.flatMap(app.profiles.profile)?.proxyOnly == true
    }

    /// Страница самого Telegram: только она открывается в рабочем чате целиком.
    static func isHome(_ u: URL) -> Bool {
        guard ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return true }
        return u.host?.lowercased() == WorkChat.home.host && u.scheme == WorkChat.home.scheme && u.port == WorkChat.home.port
    }

    func tabRequestsClose(_ tab: BrowserTab) {}   // страницу панели закрывает человек, а не она сама

    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload) {
        app.downloads.add(download, profileName: name(tab), ref: tab.ref)   // владелец — страница панели: список, папка, «Повторить»
        Toast.show("Файл скачивается в папку «Загрузки»", in: window(of: tab.id), action: .init(String(localized: "Открыть «Загрузки»")) {
            NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        })
    }

    /// Переход случился: масштаб страницы — из её записи; клавиши колонки (⌘+, ⌘R, ⌘F…) с этого времени слушаются.
    func tabDidCommitNavigation(_ tab: BrowserTab) {
        SidePageSite.newDocument(tab)
        applyZoom(tab)
        SidePageKeys.install()
    }
    func tabWindow(_ tab: BrowserTab) -> NSWindow? { window(of: tab.id) }

    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?) { Toast.show("Всплывающее окно заблокировано", in: window(of: tab.id)) }

    func tabQuestionsChanged(_ tab: BrowserTab) {
        pageViews[tab.id]?.view?.refreshQuestion()
        revision += 1
    }
}
