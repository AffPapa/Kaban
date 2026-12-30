// Вкладка браузера: страница WebKit, её адрес, заголовок и состояние. Остальное — в файлах `BrowserTab+…`.
import AppKit
import WebKit

@MainActor
protocol BrowserTabOwner: AnyObject {
    func tabDidChange(_ tab: BrowserTab)
    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab?
    func tabRequestsClose(_ tab: BrowserTab)
    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload)
    func tabDidCommitNavigation(_ tab: BrowserTab)
    func tabWindow(_ tab: BrowserTab) -> NSWindow?
    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?)
    /// У вкладки появился или снят вопрос сайта (показать поверх её страницы или отметить вкладку).
    func tabQuestionsChanged(_ tab: BrowserTab)
}

/// Переход, который начало само приложение, и что реально загружено. Менять только из файлов `Core/Tab`.
struct TabNavigationState {
    /// Переход, который начало само приложение (адресная строка, меню, своя страница ошибки), а не сайт.
    var appURL: URL?
    /// Переход `appURL` начал человек (адресная строка, закладка, меню, «Повторить»), а не робот,
    /// синхронизатор или восстановление: только он даёт право на загрузку без вопроса.
    var byUser = false
    var restoring = false
    /// Адрес, который реально загружен в главном кадре (а не просто запрошен): по нему решаем про пароли.
    var committedURL: URL?
    /// Адрес, записанный в историю без заголовка (заголовок ещё не пришёл); nil — дописывать нечего.
    var untitledHistoryURL: URL?
    /// Когда последний раз переход в главном кадре начал пользователь (нажатие, адресная строка).
    var lastGestureAt: Date?
}

/// Ворота вкладки: вопросы «другое приложение» и «скачать файл» — не больше одного за раз.
struct TabGates {
    var externalPromptOpen = false
    var externalAskedWithoutGesture = false
    var lastExternalPromptAt: Date?
    var downloadPromptOpen = false
    /// Сайты, которым в этой вкладке разрешили загрузки без нажатия.
    var downloadHosts: Set<String> = []
}

/// Своя страница ошибки kaban://error, показанная сейчас.
struct TabErrorPageState {
    /// Адрес, который не открылся.
    var failingURL: URL?
    /// Номер текущей страницы ошибки и её текст: InternalPages отдаёт его только этой вкладке и только с этим номером.
    var token: String?
    var html: String?
}

/// Падения процесса страницы подряд (сбрасывается, если страница прожила дольше минуты).
struct TabCrashState {
    var count = 0
    var lastAt: Date?
}

/// Одна вкладка = один WKWebView в хранилище своего профиля. WKWebView (и процесс страницы) есть не всегда:
/// у спящей и у восстановленной, но ещё не показанной вкладки его нет — он создаётся при первом показе (`webView`).
/// Файлы: состояние и загрузка — здесь; сон и сеанс — `+Sleep`; сообщения со страницы — `+Bridge`;
/// решения о переходах — `+Navigation`; страница ошибки и падения — `+ErrorPage`; загрузки и «другое приложение» — `+Gates`;
/// окна и вопросы сайта — `+SiteUI`; очередь вопросов — `TabQuestions`.
@MainActor
final class BrowserTab: NSObject {
    let id: UUID
    /// Страница сайта или своя вкладка без страницы («Настройки», `BrowserTab+Settings`).
    let kind: TabKind
    private(set) var context: TabContext
    /// WKWebView вкладки, если он сейчас есть. nil — вкладка спит или восстановлена и ещё не показана:
    /// такая вкладка не держит ни WKWebView, ни процесс страницы. Читать состояние — отсюда, чтобы не разбудить.
    private(set) var webViewIfLoaded: KabanWebView?
    /// WKWebView вкладки; если его ещё нет — создаётся. Для действий (загрузить, показать), а не для чтения состояния.
    var webView: KabanWebView { webViewIfLoaded ?? (kind == .page ? makeWebView() : Self.inertWebView()) }
    /// Свой вид вкладки без страницы (`kind` не `.page`): окно кладёт его в область страницы вместо WKWebView.
    var hostedView: NSView?
    /// Конфигурация от WebKit для окна, которое открыл сайт: её нельзя подменять (window.opener, вход через окна).
    private var givenConfiguration: WKWebViewConfiguration?
    /// Вкладку открыла страница (ссылка в новой вкладке, окно скриптом), а не человек и не сам Kaban.
    private(set) var openedByPage = false
    /// Вкладка, из которой сайт открыл эту скриптом, и вкладки, открытые скриптом из этой: пока живы обе стороны,
    /// ни одну не усыпляем — иначе порвётся их связь (window.opener, вход через всплывающее окно).
    weak var openerTab: BrowserTab?
    let scriptedPopups = NSHashTable<BrowserTab>.weakObjects()
    private(set) var isClosed = false
    weak var owner: BrowserTabOwner?
    /// Страница панели «Мессенджеры», а не вкладка окна: те же обработчики (файлы, загрузки, вопросы, новые окна),
    /// но в историю профиля не пишется, а воротами прокси управляет само окно мессенджеров (закрывается и перезапускается).
    var isPanelPage = false
    /// Последнее окно со страницы открыл скрипт (у него есть window.opener), а не нажатие на ссылку target=_blank.
    var lastPopupWasScripted = false

    // Состояние для окна и полосы вкладок. Читать — откуда угодно; менять — только из файлов `Core/Tab`.
    var title = "" { didSet { if title != oldValue { noteUnread() } } }
    var url: URL? { didSet { if url?.host != oldValue?.host { noteUnread() } } }
    /// Число непрочитанного из заголовка страницы («(3) Telegram», см. `UnreadTitle`). Только чтение уже известного
    /// заголовка — в страницу ничего не добавляется. У спящей вкладки — последнее известное число.
    private(set) var unreadCount = 0
    /// Число, которое страница Telegram сама поставила на значок (`setAppBadge`): главнее числа из заголовка. nil — не ставила.
    var badgeCount: Int?
    private(set) var isLoading = false
    private(set) var progress = 0.0
    var faviconURL: URL?
    var hasPasswordField = false
    var lastError: String?
    var lastContextLink: URL?
    var favicon: NSImage?
    var pinned = false
    /// Закреплённый сайт профиля, который держит вкладка (`ProfileSites`): на какой бы странице она сейчас ни была.
    var pinnedURL: String?
    var groupID: UUID?
    /// Имя, которое вкладке дал человек («Назвать вкладку…»): видно вместо заголовка страницы. Хранится в сеансе,
    /// у закреплённой — ещё и в «Сайтах профиля».
    var customName: String?
    var isMuted = false
    /// «Обновлять каждые…» (`TabAutoReload`): раз в сколько минут страница перезагружается сама; nil — не обновлять.
    var reloadMinutes: Int?
    var reloadTimer: Timer?
    var lastAutoReload = Date()
    /// Сколько раз вкладка обновилась сама (для проверок).
    var autoReloadCount = 0
    /// Страница главного кадра получена отправкой данных (форма, запрос не GET): перезагрузка отправила бы их ещё раз —
    /// заявку, перевод, оплату. Такую страницу «Обновлять каждые…» не трогает. Ставится при фиксации страницы.
    var reloadHeldByForm = false
    /// Последний решённый переход главного кадра — отправка данных; станет `reloadHeldByForm`, когда страница зафиксируется.
    var pendingFormPost = false
    /// Когда автообновление начало перезагрузку: если движок назовёт её «повторной отправкой формы», переход отменяется.
    /// Отметка живёт до первого решения по главному кадру и не дольше пяти секунд: перезагрузка, которая так и не
    /// началась, не должна отменить отправку формы, которую человек сделает потом сам.
    var autoReloadStarted: Date?
    var lastActive = Date()
    /// Вкладка выгружена ради памяти: webView пустой, вернём из interactionState.
    var isHibernated = false
    /// Фоновая вкладка упала — перезагрузим, когда её покажут (как Safari), а не сразу.
    var needsReloadAfterCrash = false
    /// Часы — для тестов.
    var clock: () -> Date = Date.init

    // Внутреннее состояние вкладки (общее для её файлов в `Core/Tab`; снаружи не трогать).
    var savedState: Any?
    /// Данные сеанса страницы (sessionStorage) спящей вкладки: возвращаются при пробуждении (`fetchSessionData`).
    var sleptSessionData: Data?
    /// Растёт, когда данные сайта этой страницы стёрли: снимок, который в это время ещё снимался, уже старый.
    var sessionDataEpoch = 0
    /// Идёт короткое пробуждение спящей вкладки (`SleepWatch`): прежнее состояние, которое потом вернётся.
    var sleepCheck: TabSleepCheck?
    /// Идёт проверка «можно ли усыпить» (`hibernateIfIdle`): вторая на ту же вкладку не начинается.
    var isCheckingSleep = false
    /// Вложенные кадры страницы, которые назвались сами (`PageTyper.frameScript`): по ним «Напечатать из буфера»
    /// узнаёт, в каком поле курсор внутри кадра. Обнуляется с новой страницей главного кадра.
    var typingFrames: [WKFrameInfo] = []
    var pendingURL: URL?
    /// Куда вкладка пойдёт, когда ворота прокси откроются (`pendingURL` сбрасывает загрузка страницы состояния ворот).
    var gatedURL: URL?
    var nav = TabNavigationState()
    var gates = TabGates()
    var errorPage = TabErrorPageState()
    /// Одноразовый номер показанной стартовой страницы: без него её ссылка «Добавить прокси…» не выполняется (`StartPage.action`).
    var startPageToken: String?
    var crash = TabCrashState()
    /// Вопросы сайта этой вкладки по очереди: показываются поверх её страницы, когда вкладка открыта.
    var questions: [PendingTabQuestion] = []
    private var observers: [NSKeyValueObservation] = []
    private var blockerAppliedFor: String??
    private var ownerNoticePending = false

    var ref: ProfileRef { context.ref }
    var host: String? { url?.host }
    var displayTitle: String {
        if kind == .settings { return SettingsTabInfo.title }
        if let customName { return customName }
        if !title.isEmpty { return title }
        if isStartPage { return String(localized: "Новая вкладка") }   // пока страница грузится, в заголовке окна мелькало «start»
        // Своя служебная страница без заголовка (ещё грузится или не загрузилась): её адрес `kaban://error?…` — не имя.
        if let page = (url ?? pendingURL).flatMap(ErrorPage.parsePage) { return serviceTitle(failing: page.failing) }
        if let url { return AddressParser.displayHost(url) }
        return pendingURL.map { AddressParser.displayHost($0) } ?? String(localized: "Новая вкладка")
    }
    /// Как назвать вкладку со служебной страницей: за воротами прокси — словами ворот («Прокси не работает»),
    /// иначе именем сайта, который не открылся, а без сайта — «Не удалось открыть страницу».
    private func serviceTitle(failing: URL?) -> String {
        if let block = context.gate { return ProxyGate.texts(block).title }
        if let failing, ["http", "https"].contains(failing.scheme?.lowercased() ?? "") { return AddressParser.displayHost(failing) }
        return ErrorPage.title(for: nil)
    }
    /// Вкладка для записи сеанса, списка закрытых и переноса в другое окно.
    var snapshot: TabSnapshot {
        // Идёт короткая проверка спящей вкладки: адрес, заголовок и состояние — из одного снимка до пробуждения
        // (страницу могло увести на вход другого сайта, а состояние WebKit осталось от мессенджера).
        if let was = sleepCheck {
            return TabSnapshot(url: was.url ?? was.pendingURL, title: was.title, state: sessionState, pinned: pinned, groupID: groupID, name: customName)
        }
        // Показана своя служебная страница без адреса сайта (ворота прокси на новой вкладке): её адрес с номером после
        // возврата вкладки не откроется — запоминаем, куда вкладка шла, иначе стартовую страницу.
        if let u = url, ErrorPage.parsePage(u) != nil {
            let back = (gatedURL ?? pendingURL).flatMap { ErrorPage.parsePage($0) == nil ? $0 : nil }
            return TabSnapshot(url: back ?? ErrorPage.parsePage(u)?.failing ?? URL(string: "kaban://start"), title: "",
                               state: context.gate != nil ? sessionState : nil, pinned: pinned, groupID: groupID, name: customName)
        }
        return TabSnapshot(url: url, title: title, state: sessionState, pinned: pinned, groupID: groupID, name: customName)
    }
    /// Дать вкладке имя; пустое — снова заголовок страницы.
    func rename(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: TabSnapshot.nameMark, with: " ")
        customName = n.isEmpty ? nil : String(n.prefix(60))
        ProfileSites.shared.nameChanged(self)
        notifyOwner()
    }
    /// Страница вкладки сейчас в отдельном окне видео (тот же WKWebView): такую вкладку не усыпляем.
    var isInVideoPanel: Bool { VideoWindows.shared.isInPanel(self) }
    var isStartPage: Bool { (url ?? pendingURL)?.absoluteString.hasPrefix("kaban://start") ?? true }

    init(context: TabContext, configuration: WKWebViewConfiguration? = nil, id: UUID = UUID(), kind: TabKind = .page) {
        self.id = id
        self.kind = kind
        self.context = context
        givenConfiguration = configuration
        openedByPage = configuration != nil
        super.init()
        // Окно, открытое сайтом, WebKit ждёт сразу; обычная вкладка получает WKWebView при первой загрузке или показе.
        if configuration != nil { makeWebView() }
    }

    // MARK: - WKWebView: есть не всегда

    @discardableResult
    private func makeWebView() -> KabanWebView {
        if let webViewIfLoaded { return webViewIfLoaded }
        let cfg = givenConfiguration ?? WebViewFactory.configuration(for: context)
        let wv = KabanWebView(frame: .zero, configuration: cfg)
        SitePagesLook.register(wv, isPrivate: ref.isPrivate)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        // Предпросмотр ссылки сильным нажатием грузит страницу в системном окошке — чьи там прокси и маскировка, неизвестно.
        wv.allowsLinkPreview = context.allowsLinkPreview
        wv.isInspectable = BrowserApp.shared.settings.developerMode && ref.workChatID == nil   // переписку рабочего чата инспектору не открываем
        if let ua = context.userAgent { wv.customUserAgent = ua }
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.tab = self
        webViewIfLoaded = wv
        blockerAppliedFor = nil
        BridgeRouter.shared.register(self)
        observe(wv)
        return wv
    }

    /// Отпустить WKWebView (сон вкладки, закрытие): процесс страницы уходит, хранилище профиля вкладка больше не держит занятым.
    func releaseWebView() {
        guard let wv = webViewIfLoaded else { return }
        VideoWindows.shared.tabWillReleaseWebView(self)   // видео этой вкладки в отдельном окне — окно закрывается
        observers.removeAll()
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.removeFromSuperview()
        wv.tab = nil
        webViewIfLoaded = nil
        givenConfiguration = nil   // связь с открывшим окном уже не вернуть — дальше вкладка обычная
        blockerAppliedFor = nil
        isLoading = false
        progress = 0
    }

    /// Запрет геопозиции сменился: скрипты страниц пересобираются (у спящей вкладки — при пробуждении).
    func updateDeniedGeoHosts(_ hosts: [String]) {
        context.deniedGeoHosts = hosts
        if let wv = webViewIfLoaded { WebViewFactory.prepare(wv.configuration, ctx: context, isPopup: false) }
    }

    private func observe(_ wv: KabanWebView) {
        func watch<V>(_ path: KeyPath<KabanWebView, V>) -> NSKeyValueObservation {
            wv.observe(path, options: [.new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.syncFromWebView() } }
        }
        observers = [watch(\.title), watch(\.url), watch(\.isLoading), watch(\.estimatedProgress),
                     watch(\.canGoBack), watch(\.canGoForward), watch(\.hasOnlySecureContent), watch(\.themeColor)]
    }

    /// WebKit сообщает о каждом изменении отдельно (за загрузку маленькой страницы — 11 раз). Состояние вкладки обновляем сразу,
    /// а окно зовём один раз за проход главного цикла: панель, адресная строка и полоса вкладок перерисуются однажды.
    func syncFromWebView() {
        guard let wv = webViewIfLoaded else { return }
        if !isHibernated {
            title = wv.title ?? ""
            if let u = wv.url { url = displayURL(u) }
            if let u = nav.untitledHistoryURL, !title.isEmpty || wv.url != u {
                // Заголовок пришёл после конца загрузки — дописываем его в историю (адрес уже записан).
                if wv.url == u, case .persistent(let pid) = ref { BrowserApp.shared.history.setTitle(pid, url: u, title: title) }
                nav.untitledHistoryURL = nil
            }
        }
        isLoading = wv.isLoading
        progress = wv.estimatedProgress
        if ownerNoticePending { return }
        ownerNoticePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.ownerNoticePending else { return }   // окно уже позвали по другому поводу
                self.notifyOwner()
            }
        }
    }

    /// Сообщить окну, что вкладка изменилась. Отложенное обновление после этого уже не нужно.
    func notifyOwner() {
        ownerNoticePending = false
        if sleepCheck != nil { return }   // вкладку будят на полминуты — полоса вкладок об этом не узнаёт
        // Вкладка в окне видео: окно браузера обновляется без возврата WKWebView (см. `VideoWindows`).
        if VideoWindows.shared.handlesChange(of: self) { return }
        owner?.tabDidChange(self)
    }

    // MARK: - Ворота прокси (см. `ProxyGate`)

    /// Ворота прокси профиля закрылись: вкладка перестаёт ходить в сеть. Загруженная страница запоминается
    /// (вернётся, когда ворота откроются); показанная вкладка показывает состояние ворот, остальные — когда их покажут.
    func closeGate(_ gated: TabContext) {
        guard gated.gate != nil, !isClosed, !(context.isUnavailable && context.gate == nil) else { return }
        if isInVideoPanel { VideoWindows.shared.returnToTab(select: false) }   // за воротами видео не играет: страница возвращается во вкладку
        let changed = context.gate != gated.gate
        if context.gate == nil, let wv = webViewIfLoaded, !isHibernated {
            if errorPage.token == nil {
                savedState = wv.interactionState
                gatedURL = url ?? pendingURL
            } else {
                savedState = nil
                gatedURL = errorPage.failingURL ?? pendingURL
            }
            pendingURL = gatedURL
            cancelQuestions()
        }
        context = gated
        if webViewIfLoaded != nil, !isHibernated, changed || !isShowingErrorPage { showProxyGate() }
    }

    /// Ворота открылись: вкладка получает обычный контекст и возвращается туда, где была.
    /// false — хранилище вкладки уже другое, её нужно пересоздать (`BrowserApp.reapplyProfile`).
    @discardableResult
    func liftGate(_ fresh: TabContext) -> Bool {
        guard context.gate != nil, fresh.gate == nil, !fresh.isUnavailable, !isClosed else { return true }
        if let wv = webViewIfLoaded, wv.configuration.websiteDataStore !== fresh.store { return false }
        context = fresh
        errorPage = TabErrorPageState()
        lastError = nil
        let target = gatedURL ?? pendingURL
        gatedURL = nil
        guard let wv = webViewIfLoaded, !isHibernated else {
            if pendingURL == nil { pendingURL = target }
            notifyOwner()
            return true
        }
        WebViewFactory.prepare(wv.configuration, ctx: context, isPopup: false)
        blockerAppliedFor = nil
        if let st = savedState {
            savedState = nil
            restoreSleptData(into: wv)   // вкладку будили при закрытых воротах: данные сеанса ждали здесь
            nav.restoring = true
            wv.interactionState = st
            notifyOwner()
        } else {
            sleptSessionData = nil
            load(target ?? URL(string: "kaban://start")!)
        }
        return true
    }

    /// Запасная проверка перед загрузкой и пробуждением: ворота профиля закрыты, а вкладка ещё с обычным контекстом
    /// (спала или не была показана) — уводим её за ворота.
    func gateIfNeeded() {
        guard !isPanelPage, context.gate == nil, !context.isUnavailable else { return }
        if case .privateSession(let sid) = ref {   // частное окно с прокси: те же ворота
            if ProxyGate.shared.privateBlock(sid) != nil { closeGate(BrowserApp.shared.makeContext(ref)) }
            return
        }
        guard case .persistent(let id) = ref,
              let p = BrowserApp.shared.usableProfile(id), let block = ProxyGate.shared.windowBlock(p) else { return }
        closeGate(BrowserApp.shared.gatedContext(p, block))
    }

    // MARK: - Загрузка

    /// Можно ли заполнять и предлагать сохранить пароль: в главном кадре загружен настоящий сайт (http/https),
    /// не страница ошибки, не kaban://, не пустое окно, в которое пишет открывший его сайт.
    var canUsePasswords: Bool {
        guard lastError == nil, errorPage.token == nil, !isHibernated, !context.isUnavailable,
              let u = webViewIfLoaded?.url, let host = u.host, ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              host == url?.host, nav.committedURL?.host == host else { return false }
        return true
    }

    /// `byUser` — адрес открыл человек: его загрузка в ближайшие секунды скачивается без вопроса.
    func load(_ url: URL, byUser: Bool = false) {
        guard !isClosed else { return }   // закрытая вкладка не заводит себе новую страницу (отложенный вызов после закрытия)
        if kind == .settings { openInNewTab(url, byUser: byUser); return }   // у вкладки без страницы загружать нечего: адрес открывается рядом
        cancelQuestions()   // новая страница — вопросы старой больше не нужны
        lastError = nil
        gateIfNeeded()
        if context.gate != nil { loadBehindGate(url, byUser: byUser); return }   // ворота прокси закрыты — в сеть не идём
        if isHibernated { isHibernated = false; savedState = nil }
        pendingURL = url
        if context.isUnavailable { showUnavailable(url); return }
        nav.appURL = url
        nav.byUser = byUser
        if byUser { nav.lastGestureAt = clock() }
        if url.isFileURL {
            _ = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            _ = webView.load(URLRequest(url: url))
        }
        notifyOwner()
    }

    func load(input: String) {
        guard let u = AddressParser.resolve(input, engine: BrowserApp.shared.settings.searchEngine) else { return }
        load(u, byUser: true)   // адресная строка — всегда человек
    }

    func reload(fromOrigin: Bool = false) {
        guard !isClosed, kind == .page else { return }
        cancelQuestions()
        if isHibernated { wake(); return }
        // За воротами прокси «Обновить» = «Проверить ещё раз»: в сеть вкладка не идёт.
        if context.gate != nil {
            if let u = gatedURL ?? pendingURL { load(u, byUser: true) } else { showProxyGate() }
            return
        }
        if errorPage.token != nil, let u = errorPage.failingURL { load(u); return }   // «Обновить» на странице ошибки = «Повторить»
        needsReloadAfterCrash = false
        if webView.url == nil, let p = pendingURL { load(p); return }
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
    }

    func stop() { webViewIfLoaded?.stopLoading() }
    /// «Назад», «Вперёд», «Обновить» — человек уходит со страницы: её вопросы снимаются с ответом «нет».
    func goBack() { cancelQuestions(); webViewIfLoaded?.goBack() }
    func goForward() { cancelQuestions(); webViewIfLoaded?.goForward() }
    var canGoBack: Bool { webViewIfLoaded?.canGoBack ?? false }
    var canGoForward: Bool { webViewIfLoaded?.canGoForward ?? false }

    // MARK: - Масштаб (запоминается для сайта в профиле)

    static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    func zoom(_ direction: Int) {
        guard let webView = webViewIfLoaded else { return }
        let cur = webView.pageZoom
        let next: Double
        if direction == 0 { next = 1.0 }
        else if direction > 0 { next = Self.zoomSteps.first { $0 > cur + 0.001 } ?? cur }
        else { next = Self.zoomSteps.last { $0 < cur - 0.001 } ?? cur }
        webView.pageZoom = next
        BrowserApp.shared.siteSettings.setZoom(ref, host: host, next)
        notifyOwner()
    }

    func applySiteZoom() {
        guard let webView = webViewIfLoaded else { return }
        let z = BrowserApp.shared.siteSettings.zoom(ref, host: host)
        if abs(webView.pageZoom - z) > 0.001 { webView.pageZoom = z }
    }

    // MARK: - Блокировщик (выключатель на сайте — до начала загрузки страницы)

    func applyBlocker(host: String?) {
        guard let webView = webViewIfLoaded else { return }   // у спящей вкладки правила встанут перед первой загрузкой
        let app = BrowserApp.shared
        let off = !app.settings.blockerEnabled || app.siteSettings.blockerDisabled(ref, host: host)
        // Запрет местных адресов у профиля с прокси — отдельное правило: выключатели блокировщика его не снимают.
        let local = LocalNetGuard.applies(to: context) ? LocalNetGuard.shared.compiled : nil
        let lite = TrafficSaver.shared.rules(for: self, host: host)   // экономия трафика: картинки и видео не грузятся
        let key: String? = (off ? "off" : "on") + (local == nil ? "" : "+local") + (lite == nil ? "" : "+lite")
        if blockerAppliedFor == .some(key) { return }
        blockerAppliedFor = .some(key)
        let ucc = webView.configuration.userContentController
        ucc.removeAllContentRuleLists()
        if let local { ucc.add(local) }
        if let lite { ucc.add(lite) }
        if !off, let ads = app.blocker.compiled { ucc.add(ads) }
    }

    func resetBlockerState() { blockerAppliedFor = nil }

    func close() {
        cancelQuestions()
        isClosed = true
        reloadTimer?.invalidate()
        releaseWebView()
        UnreadCenter.shared.remove(tabID: id)   // закрытая вкладка в общий счёт непрочитанного не идёт
        SiteNotifications.shared.privateTabClosed(self)   // частное окно: уведомления вкладки убираются из Центра уведомлений
    }

    // MARK: - Непрочитанное

    /// Заголовок или сайт вкладки сменился: число из заголовка — в общий счёт (`UnreadCenter`).
    func noteUnread() {
        if sleepCheck != nil { return }   // страница ещё грузится: до конца проверки в счёте прежнее число
        unreadCount = badgeCount ?? UnreadTitle.count(in: title)
        if !isClosed { UnreadCenter.shared.set(tabID: id, ref: ref, host: host, count: unreadCount) }
    }
}
