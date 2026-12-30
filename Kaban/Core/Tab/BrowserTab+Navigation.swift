// Вкладка: можно ли идти по адресу, ход загрузки страницы, ошибки, передача файла в загрузки.
import AppKit
import WebKit

// MARK: - WKNavigationDelegate

extension BrowserTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return (.cancel, preferences) }
        let isMain = action.targetFrame?.isMainFrame ?? true
        // Переход начало само приложение? Отметка одноразовая: снимается первым же решением по главному кадру.
        var appInitiated = false, byUser = false
        if isMain {
            let ownURL = nav.appURL.map { Self.sameURL($0, url) } ?? false
            appInitiated = nav.restoring || ownURL
            byUser = ownURL && nav.byUser
            nav.restoring = false
            nav.appURL = nil
            nav.byUser = false
            // Отправка данных (форма): страницу-ответ нельзя перезагружать самим — данные ушли бы ещё раз (`TabAutoReload`).
            let posts = action.navigationType == .formResubmitted || !["GET", "HEAD"].contains((action.request.httpMethod ?? "GET").uppercased())
            let byTimer = autoReloadStarted.map { Date().timeIntervalSince($0) < 5 } ?? false
            autoReloadStarted = nil
            // Отправка формы самим человеком (или скриптом страницы), ссылка и «Назад» — не перезагрузка: их не отменяем.
            let own: [WKNavigationType] = [.formSubmitted, .linkActivated, .backForward]
            if byTimer, posts, !own.contains(action.navigationType) {
                reloadHeldByForm = true
                notifyOwner()
                return (.cancel, preferences)
            }
            pendingFormPost = posts
        }
        // Право на загрузку без вопроса — только от действий человека: нажатие в странице или адрес, открытый им.
        // Робот, синхронизатор, восстановление и скрипт страницы его не дают.
        let gesture = byUser || hasUserGesture
        if isMain, gesture { nav.lastGestureAt = clock() }
        // Следующий переход начала сама программа (робот, синхронизатор, восстановление): прежнее нажатие человека
        // к нему не относится, и файл в ответ без вопроса не скачается. Перенаправления начатого человеком перехода
        // и переходы самой страницы отметку не снимают (страницы «загрузка сейчас начнётся»).
        else if isMain, appInitiated { nav.lastGestureAt = nil }

        // Удалённый профиль: в сеть не ходим совсем.
        if context.isUnavailable, scheme != WebViewFactory.internalScheme, scheme != "about" { return (.cancel, preferences) }

        if scheme == WebViewFactory.internalScheme {
            return (decideInternal(action, url: url, isMain: isMain, appInitiated: appInitiated) ? .allow : .cancel, preferences)
        }

        if action.shouldPerformDownload {
            return (await allowDownload(gesture: gesture) ? .download : .cancel, preferences)
        }

        // ⌘-клик / средняя кнопка → новая вкладка
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command) || action.buttonNumber == 2 {
            _ = owner?.tab(self, openNewTabWith: nil, request: action.request, background: !action.modifierFlags.contains(.shift))
            return (.cancel, preferences)
        }
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.option) {
            return (.download, preferences)
        }

        // Закреплённая вкладка держит свой сайт: нажатие человека на ссылку другого сайта открывает её рядом.
        // Переадресации и отправка форм (вход через общий адрес) остаются в самой вкладке.
        if isMain, pinned, action.navigationType == .linkActivated, hasUserGesture, Self.leavesSite(from: self.url, to: url) {
            _ = owner?.tab(self, openNewTabWith: nil, request: action.request, background: false)
            return (.cancel, preferences)
        }

        // Внешние схемы (почта, телефон, приложения) — спросить листом на окне и открыть системой
        if !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            if isMain { askExternal(url) }
            return (.cancel, preferences)
        }

        // Страница панели: Telegram держит только свой адрес, сайт — правило закреплённой вкладки (`WorkChatsModel.route`).
        if isMain, ref.workChatID != nil {
            switch WorkChatsModel.shared.route(url, in: self, clicked: action.navigationType == .linkActivated && hasUserGesture, gesture: gesture) {
            case .stay: break
            case .outside: WorkChatsModel.shared.openLink(url, from: self); return (.cancel, preferences)
            case .drop: return (.cancel, preferences)
            }
        }

        if isMain {
            // Профиль с прокси: страница не начинает грузиться, пока запрет местных адресов не готов (доли секунды при запуске).
            // Правило не собралось и со второй попытки — сайт не открываем: он достал бы до этого Mac и домашней сети мимо прокси.
            // Отказ — для любой схемы: страница `data:`, `blob:`, `file:` и пустая `about:` без правила так же достала бы
            // до местных адресов своими запросами. Страница отказа — своя (`kaban://`), она решается выше.
            if LocalNetGuard.applies(to: context), await !LocalNetGuard.shared.ensure() {
                showErrorPage(title: String(localized: "Защита не включилась"),
                              message: String(localized: "Kaban не смог включить запрет обращений к этому Mac и домашней сети мимо прокси, поэтому страница не открыта. Попробуйте снова или перезапустите Kaban."),
                              failing: url, viaProxy: false, description: LocalNetGuard.shared.lastError ?? "")
                return (.cancel, preferences)
            }
            if TrafficSaver.shared.isOn(ref) { await TrafficSaver.shared.settle() }   // и пока правило экономии трафика не готово
            applyBlocker(host: url.host)
            StrictSite.apply(to: preferences, ref: ref, url: url)   // «Строгий режим» и сигнал сайта — средствами движка
        }
        return (.allow, preferences)
    }

    /// kaban://: кнопки страницы ошибки, сама страница ошибки и встроенные страницы.
    private func decideInternal(_ action: WKNavigationAction, url: URL, isMain: Bool, appInitiated: Bool) -> Bool {
        // «Повторить», «Проверить/Изменить прокси» — только нажатием на нашей же странице ошибки в главном кадре.
        let isRetry = ErrorPage.isRetryLink(url)
        let proxyAction = ErrorPage.parseProxyLink(url)
        if isRetry || proxyAction != nil {
            if isMain, action.navigationType == .linkActivated, isShowingErrorPage, cameFromOwnErrorPage(action, link: url) {
                if isRetry, let u = errorPage.failingURL {
                    DispatchQueue.main.async { [weak self] in self?.load(u, byUser: true) }   // нажатие «Повторить загрузку»
                } else if proxyAction == "rotate" {
                    DispatchQueue.main.async { [weak self] in self?.rotateProxyAndRetry() }   // «Сменить адрес и повторить»
                } else if proxyAction == "replace" || proxyAction == "choose" {
                    // Прокси у профиля может уже не быть вовсе — эти две кнопки знают профиль, а не прокси.
                    DispatchQueue.main.async { [weak self] in self?.fixProxy(replace: proxyAction == "replace") }
                } else if let link = proxyAction, let pid = context.proxy?.proxyID {
                    ProxiesWindow.reveal(pid, action: link)
                }
            }
            return false
        }
        if let page = ErrorPage.parsePage(url) {
            guard isMain else { return false }
            // Своя нынешняя страница (ошибка, ворота прокси) грузится всегда. Одноразовой отметке «переход начала программа»
            // здесь верить нельзя: страницу ворот показывают и дважды подряд («Обновить» = страница + новая проверка),
            // решение по первой загрузке снимало отметку, вторую вкладка отменяла сама — оставалась пустая белая
            // страница с заголовком «error». Номер одноразовый и сайту неизвестен; нажатия ссылок и формы сюда не ведут.
            if page.token == errorPage.token, !page.token.isEmpty, ![.linkActivated, .formSubmitted, .formResubmitted].contains(action.navigationType) { return true }
            // Старая страница ошибки (назад/вперёд, восстановление, «Обновить») — открыть сам сайт заново.
            if appInitiated || action.navigationType == .backForward || action.navigationType == .reload,
               let u = page.failing, ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                DispatchQueue.main.async { [weak self] in self?.load(u) }
            }
            return false
        }
        // «Откуда» — по зафиксированному адресу, а не по `webView.url`: у загрузки, начатой программой, тот меняется
        // ещё до фиксации, пока прежняя страница сайта жива.
        return InternalNavigationPolicy.allows(isMainFrame: isMain, appInitiated: appInitiated,
                                               navigationType: action.navigationType, currentURL: nav.committedURL)
    }

    /// Нажатие пришло с нашей страницы ошибки: в главном кадре вкладки зафиксирована именно она (с текущим номером),
    /// и переход начал главный кадр этой же вкладки. Что зафиксировано, считаем сами (`didCommit`): пока наша страница
    /// только грузится, прежняя страница сайта ещё жива — её нажатия сюда не проходят.
    /// Происхождению из `sourceFrame` верить нельзя: после страницы сайта WebKit отдаёт в нём данные прежней страницы
    /// (`WProxyRotationN3Tests`), и кнопки страницы ошибки, показанной после сайта, молчали.
    ///
    /// И последнее, верное при любом порядке событий: в адресе самой кнопки стоит одноразовый номер страницы
    /// (`ErrorPage.linkToken`). Сайту он неизвестен, поэтому его «нажатие» на `kaban://retry` или `kaban://proxy?do=rotate`
    /// не пройдёт, даже если решение по нему будет принято уже после фиксации нашей страницы.
    private func cameFromOwnErrorPage(_ action: WKNavigationAction, link: URL) -> Bool {
        guard let token = errorPage.token, ErrorPage.linkToken(link) == token else { return false }
        guard let committed = nav.committedURL, ErrorPage.parsePage(committed)?.token == token else { return false }
        // sourceFrame у переходов без источника бывает пустым, хотя объявлен обязательным, — берём осторожно.
        guard let src = action.value(forKey: "sourceFrame") as? WKFrameInfo else { return false }
        return src.isMainFrame && src.webView === webView
    }

    /// Ссылка ведёт на другой сайт: имена разные и общего своего сайта у них нет (`ads.vk.com` и `vk.com` — один сайт;
    /// `a.co.uk` и `b.co.uk`, числовые адреса — разные). Не сайт (своя страница, файл) — никуда не «уходит».
    nonisolated static func leavesSite(from: URL?, to: URL) -> Bool {
        guard let from, ProfileSites.isSite(from), ProfileSites.isSite(to) else { return false }
        let a = SiteSettingsStore.normalizedHost(from.host), b = SiteSettingsStore.normalizedHost(to.host)
        if a == b { return false }
        let x = a.split(separator: "."), y = b.split(separator: ".")
        var n = 0
        while n < min(x.count, y.count), x[x.count - 1 - n] == y[y.count - 1 - n] { n += 1 }
        return !SiteMatch.isOwnSite(x.suffix(n).joined(separator: "."))
    }

    static func sameURL(_ a: URL, _ b: URL) -> Bool {
        func norm(_ u: URL) -> String { var s = u.absoluteString; while s.hasSuffix("/") { s.removeLast() }; return s }
        return norm(a) == norm(b)
    }

    /// Переход в главном кадре начал человек меньше `DownloadGate.navigationGestureWindow` секунд назад (для проверок).
    var hasRecentNavigationGesture: Bool {
        nav.lastGestureAt.map { clock().timeIntervalSince($0) <= DownloadGate.navigationGestureWindow } ?? false
    }

    /// Было ли настоящее нажатие мыши или клавиши в странице только что.
    var hasUserGesture: Bool {
        guard let t = webViewIfLoaded?.lastUserInput else { return false }
        return clock().timeIntervalSince(t) <= ExternalOpenGate.gestureWindow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Значок «маскировка на этом сайте неполная» — по заголовкам ответа главной страницы.
        if response.isForMainFrame, MaskingMarks.note(self, responseHeaders: (response.response as? HTTPURLResponse)?.allHeaderFields ?? [:]) { notifyOwner() }
        var download = !response.canShowMIMEType
        if let http = response.response as? HTTPURLResponse,
           let disp = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(), disp.hasPrefix("attachment") {
            download = true
        }
        guard download else { return .allow }
        let gesture = response.isForMainFrame ? hasRecentNavigationGesture : hasUserGesture
        return await allowDownload(gesture: gesture) ? .download : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        owner?.tab(self, didStartDownload: download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        owner?.tab(self, didStartDownload: download)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        typingFrames = []   // новая страница: её кадры назовутся заново
        if isHibernated { return }
        cancelQuestions()   // открылась другая страница (ссылка, скрипт, синхронизатор) — вопросы прежней сняты с ответом «нет»
        applyPopupPolicy()
        gates.externalAskedWithoutGesture = false
        if !isShowingErrorPage {   // своя страница ошибки не стирает ошибку
            lastError = nil; errorPage.failingURL = nil; errorPage.token = nil; errorPage.html = nil
            GatePageLook.undress(webView)
        }
        hasPasswordField = false
        reloadHeldByForm = pendingFormPost
        autoReloadStarted = nil
        nav.committedURL = webView.url
        nav.untitledHistoryURL = nil
        if let u = webView.url { url = displayURL(u); pendingURL = nil }
        TrafficSaver.shared.tabCommitted(self, host: host)   // ушли с сайта — «показать картинки на этой странице» кончилось
        if ref.workChatID == nil { PageTranslation.of(self).pageCommitted() }
        applySiteZoom()
        if isSilenced { applySound() }
        owner?.tabDidCommitNavigation(self)
        notifyOwner()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if case .persistent(let pid) = ref, let u = webView.url, !SmokeTest.isActive, !isShowingErrorPage, !isPanelPage, sleepCheck == nil {
            let title = webView.title ?? ""
            BrowserApp.shared.history.record(pid, url: u, title: title)
            // Заголовок к концу загрузки обычно ещё пуст — он допишется, когда придёт (`syncFromWebView`).
            nav.untitledHistoryURL = title.isEmpty ? u : nil
        }
        if ref.workChatID == nil { PageTranslation.of(self).pageFinished() }   // язык узнаётся по тексту страницы, а переписку Kaban не читает
        if SmokeTest.isActive {
            webView.evaluateJavaScript("document.title") { v, err in
                MainActor.assumeIsolated {
                    NSLog("Kaban smoke finish url=\(webView.url?.absoluteString ?? "nil") title=\(String(describing: v)) err=\(String(describing: err))")
                    SmokeTest.pageDidFinish(title: (v as? String) ?? "")
                }
            }
        }
        notifyOwner()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { showError(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { showError(error) }


    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { pageProcessDidTerminate() }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // Вопрос от прокси: отдаём логин и пароль профиля один раз; не подошли — отмена (страница ошибки), а не окно «Вход на сайт» с адресом прокси.
        if challenge.protectionSpace.isProxy() {
            return ProxyAuthDelegate(proxy: context.proxy).decide(challenge)
        }
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest else {
            return (.performDefaultHandling, nil)
        }
        guard owner?.tabWindow(self) != nil else { return (.cancelAuthenticationChallenge, nil) }
        let host = challenge.protectionSpace.host
        let a = await ask(TabQuestion(title: String(localized: "Вход на сайт \(host)"), message: challenge.previousFailureCount > 0 ? String(localized: "Сайт не принял имя или пароль. Попробуйте ещё раз.")
                                                          : String(localized: "Сайт просит имя пользователя и пароль."),
                                      input: .login, buttons: [String(localized: "Войти"), String(localized: "Отмена")], cancelIndex: 1))
        if a.button == 0, !a.cancelled {
            return (.useCredential, URLCredential(user: a.text, password: a.password, persistence: .forSession))
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}
