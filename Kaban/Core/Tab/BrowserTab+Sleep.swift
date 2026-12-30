// Вкладка: усыпить, разбудить, занята ли она; сохранённое состояние страницы.
import WebKit

// MARK: - Сон вкладки (память) и восстановление сеанса

extension BrowserTab {
    /// Усыпить, только если вкладка ничем не занята: нет звука, камеры, микрофона и недописанной формы.
    /// `still` — условия сна у хозяина вкладки, сверяются перед самой выгрузкой: пока страницу спрашивали, человек мог
    /// к ней вернуться.
    @discardableResult
    func hibernateIfIdle(still: @MainActor () -> Bool = { true }) async -> Bool {
        guard !isHibernated, !isCheckingSleep, sleepCheck == nil, !isLoading, url != nil, questions.isEmpty, !isTiedToLivePopup, !isInVideoPanel else { return false }
        isCheckingSleep = true
        defer { isCheckingSleep = false }
        // Какой была вкладка в начале проверки: та же страница, там же (не в окне или в том же месте окна), и человек
        // её с тех пор не выбирал. Проверка идёт в несколько шагов с ожиданием — за это время вкладку успевают открыть.
        let page = webViewIfLoaded, place = page?.superview, seen = lastActive
        if await isBusy() { return false }
        let epoch = sessionDataEpoch
        let session = await Self.sessionFetch(self)
        guard questions.isEmpty, !isLoading, !isInVideoPanel, still() else { return false }   // пока спрашивали страницу, что-то началось
        // Человек вернулся на вкладку (или её показали рядом) — эта попытка усыпить отменена: иначе страница исчезла бы из окна.
        guard !isClosed, sleepCheck == nil, webViewIfLoaded === page, page?.superview === place, lastActive == seen, !isTiedToLivePopup else { return false }
        hibernate()
        // Пока снимок снимался, данные сайта стёрли (`SleptSessionData.forget`): он старый, с ним вернулось бы стёртое.
        // За воротами прокси страница — служебная, снимка у неё нет: прежний (от настоящей страницы) остаётся ждать.
        if isHibernated, epoch == sessionDataEpoch, context.gate == nil { sleptSessionData = session }
        return isHibernated
    }

    /// Больше этого данные сеанса страницы на время сна не держим: спящая вкладка должна освобождать память.
    static let sessionDataLimit = 2_000_000
    /// Выключатель для проверок: сравнить со сном без данных сеанса.
    static var keepsSessionData = true

    /// Чем снимаются данные сеанса перед сном. В тестах — с управляемой задержкой.
    static var sessionFetch: @MainActor (BrowserTab) async -> Data? = { await $0.fetchSessionData() }

    /// Данные сеанса страницы (sessionStorage): шаг формы, корзина, отметка входа у части сайтов. В снимок состояния
    /// (`interactionState`) они не входят, и после сна страница начинала с чистого листа. Движок отдаёт их одним куском
    /// с macOS 26; на прежних системах — nil, вкладка спит как раньше.
    func fetchSessionData() async -> Data? {
        guard Self.keepsSessionData, #available(macOS 26.0, *), context.gate == nil, let wv = webViewIfLoaded,
              ["http", "https"].contains(url?.scheme?.lowercased() ?? "") else { return nil }
        guard let data = try? await wv.fetchData(of: .sessionStorage), data.count <= Self.sessionDataLimit else { return nil }
        return data
    }

    /// Звонок, звук или набранный, но не отправленный текст — такую вкладку не выгружаем.
    func isBusy() async -> Bool {
        guard let webView = webViewIfLoaded else { return false }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return true }
        if await webView.requestMediaPlaybackState() == .playing { return true }
        let dirty = try? await webView.callAsyncJavaScript(ref.workChatID == nil ? Self.dirtyFormScript : Self.draftScript, arguments: [:], in: nil, contentWorld: .defaultClient)
        if (dirty as? Bool) == true { return true }
        return await hasUnsentText()   // редактор без курсора и вложенные кадры — та же проверка, что перед закрытием
    }

    /// Рабочий чат: в каком-нибудь поле что-то набрано. Ответ — только «да» или «нет», сам текст страницу не покидает.
    static let draftScript = """
    for(const e of document.querySelectorAll('[contenteditable]:not([contenteditable="false"]),textarea,input')){
      if(e.isContentEditable){if((e.textContent||'').trim())return true;continue}
      const t=(e.type||'').toLowerCase();if(!['text','tel','password','textarea','search',''].includes(t)||e.disabled||e.readOnly)continue;
      if(e.value!==''&&e.value!==e.defaultValue)return true}
    return false;
    """

    static let dirtyFormScript = """
    const skip=['hidden','submit','button','reset','image','file'];
    for(const e of document.querySelectorAll('input,textarea,select')){
      if(e.disabled||e.readOnly)continue;const t=(e.type||'').toLowerCase();if(skip.includes(t))continue;
      if(t==='checkbox'||t==='radio'){if(e.checked!==e.defaultChecked)return true;continue}
      if(e.tagName==='SELECT'){const o=[...e.options];
        if(!e.multiple&&!o.some(x=>x.defaultSelected)){const f=o.findIndex(x=>!x.disabled);if(e.selectedIndex!==(f<0?(o.length?0:-1):f)&&e.size<=1)return true;
          if(e.size>1&&e.selectedIndex!==-1)return true;continue}
        for(const x of o)if(x.selected!==x.defaultSelected)return true;continue}
      if((t==='range'||t==='color')&&e.defaultValue===''){const c=document.createElement('input');c.type=t;
        if(t==='range'){c.min=e.min;c.max=e.max;c.step=e.step}if(e.value!==c.value)return true;continue}
      if(e.value!==''&&e.value!==e.defaultValue)return true}
    const a=document.activeElement;if(a&&a.isContentEditable&&(a.textContent||'').trim())return true;
    return false;
    """

    /// Сайт открыл окно скриптом, и обе вкладки ещё открыты: связь между ними (window.opener) живёт только в их WKWebView.
    var isTiedToLivePopup: Bool {
        if let o = openerTab, !o.isClosed, o.webViewIfLoaded != nil, webViewIfLoaded != nil { return true }
        return scriptedPopups.allObjects.contains { !$0.isClosed && $0.webViewIfLoaded != nil && $0.openerTab === self }
    }

    /// Сон: снимок состояния (история переходов, позиция, поля) остаётся во вкладке, а WKWebView и процесс страницы уходят.
    /// Адрес, заголовок и значок — как были.
    func hibernate() {
        guard !isHibernated, !isLoading, url != nil, !isInVideoPanel, let wv = webViewIfLoaded else { return }
        // За воротами прокси в WKWebView — страница состояния; настоящее состояние вкладки уже лежит в `savedState`.
        if context.gate == nil {
            savedState = wv.interactionState
            pendingURL = url
        } else {
            pendingURL = gatedURL ?? pendingURL
        }
        isHibernated = true
        releaseWebView()
        notifyOwner()
    }

    func wake() {
        if needsReloadAfterCrash, !isHibernated {
            needsReloadAfterCrash = false
            webViewIfLoaded?.reload()
            return
        }
        guard isHibernated else { return }
        gateIfNeeded()
        isHibernated = false
        if context.gate != nil { showProxyGate(); return }   // ворота прокси закрыты: состояние вкладки бережём до их открытия
        if context.isUnavailable { savedState = nil; showUnavailable(pendingURL); return }
        // Данные сеанса страницы — в новую страницу до того, как она начнёт грузиться. При короткой проверке спящей
        // вкладки (`sleepCheck`) они остаются и за вкладкой: она снова уснёт.
        if savedState != nil { restoreSleptData(into: webView) } else if sleepCheck == nil { sleptSessionData = nil }
        if let st = savedState { nav.restoring = true; webView.interactionState = st } else if let u = pendingURL { load(u) }
        savedState = nil
    }

    /// Данные сеанса спящей вкладки — в страницу, до того как в неё ляжет сохранённое состояние. Один путь для
    /// пробуждения и для открывшихся ворот прокси. При короткой проверке спящей вкладки данные остаются и за вкладкой.
    func restoreSleptData(into wv: WKWebView) {
        if #available(macOS 26.0, *), let data = sleptSessionData { wv.restoreData(data) { _ in } }
        if sleepCheck == nil { sleptSessionData = nil }
    }

    // MARK: - Сессия

    var sessionState: Data? {
        if let sleepCheck { return sleepCheck.savedState as? Data }
        if isHibernated || context.gate != nil { return savedState as? Data }
        return webViewIfLoaded?.interactionState as? Data
    }

    func restore(state: Data?, url: URL?, title: String, lazy: Bool) {
        // Запись прежней версии: служебная страница с номером без адреса сайта заново не откроется — стартовая вместо неё.
        var state = state, url = url, title = title
        // С адресом сайта внутри — берём сам сайт: вкладка не должна зваться «error» и при закрытых воротах прокси
        // обязана помнить, куда шла.
        if let u = url, let page = ErrorPage.parsePage(u) {
            let site = page.failing.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            // Историю вкладки («Назад») при этом не теряем: состояние сбрасывается, только когда сайта за страницей нет.
            url = site ?? URL(string: "kaban://start"); title = ""
            if site == nil { state = nil }
        }
        self.title = title
        self.url = url
        pendingURL = url
        if context.gate != nil {
            // Ворота прокси закрыты: вкладка ждёт с сохранённым состоянием и в сеть не идёт.
            savedState = state
            if lazy { isHibernated = true } else { showProxyGate() }
        } else if context.isUnavailable {
            showUnavailable(url)
        } else if lazy {
            savedState = state
            isHibernated = true
        } else if let state {
            nav.restoring = true
            webView.interactionState = state
        } else if let url {
            load(url)
        }
    }
}

/// Данные сеанса страницы, сохранённые для спящих вкладок (`sleptSessionData`), — тоже данные сайта: у части сайтов
/// там отметка входа. Человек стёр данные сайта или куки профиля — сохранённое стирается сразу, иначе вкладка,
/// проснувшись, вернула бы стёртое.
@MainActor
enum SleptSessionData {
    /// `host` — сайт, чьи данные стёрты (он сам, его домен и поддомены); nil — все сайты профиля.
    /// Обходит всех, кто держит страницы этого хранилища: вкладки окон, страницы панели сайтов (и «этого профиля»,
    /// и общие), окна «Мессенджеры» и окна входа. Снимок, который в эту минуту ещё снимается, тоже считается старым.
    static func forget(ref: ProfileRef, host: String?) {
        let base = host.map(SiteSettingsStore.normalizedHost)
        for tab in pages(of: ref) {
            // Сайт вкладки неизвестен — стираем: лучше потерять шаг формы, чем вернуть стёртый вход.
            // Вкладку будят для проверки (`sleepCheck`), и её увели на другой сайт: снимок — от прежнего, он и сверяется.
            let own = [tab.host, tab.sleepCheck?.url?.host, tab.sleepCheck?.pendingURL?.host].compactMap { $0 }.map(SiteSettingsStore.normalizedHost)
            if let base, !own.isEmpty, !own.contains(where: { SiteData.matches($0, base) }) { continue }
            tab.sessionDataEpoch += 1
            tab.sleptSessionData = nil
        }
    }

    /// Все страницы хранилища `ref`, у кого бы они ни жили.
    static func pages(of ref: ProfileRef) -> [BrowserTab] {
        (QuietSound.liveTabs() + SidePagePopup.all.map(\.tab)).filter { $0.ref == ref }
    }
}
