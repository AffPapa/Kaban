// Вкладка: показать страницу ошибки и какой адрес при этом виден человеку.
import WebKit

// MARK: - Своя страница ошибки и падение процесса страницы

extension BrowserTab {
    /// Пока показана своя страница ошибки, вкладка показывает адрес сайта, который не открылся.
    func displayURL(_ u: URL) -> URL {
        if let t = errorPage.token, ErrorPage.parsePage(u)?.token == t, let e = errorPage.failingURL { return e }
        return u
    }

    /// Показана ли сейчас именно наша текущая страница ошибки.
    var isShowingErrorPage: Bool {
        guard let t = errorPage.token, let u = webViewIfLoaded?.url else { return false }
        return ErrorPage.parsePage(u)?.token == t
    }

    /// Текст страницы ошибки для InternalPages — только с текущим номером.
    func errorPageHTML(for url: URL) -> String? {
        guard let t = errorPage.token, ErrorPage.parsePage(url)?.token == t else { return nil }
        return errorPage.html
    }

    func showError(_ error: any Error, title: String? = nil) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain", ns.code == 102 { return }   // кадр прерван загрузкой
        if SmokeTest.isActive { NSLog("Kaban smoke error \(ns)") }
        let failing = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? pendingURL ?? url
        // Сбой самой страницы ошибки (её адрес) — не показываем ошибку об ошибке.
        if let f = failing, f.scheme?.lowercased() == WebViewFactory.internalScheme, ErrorPage.parsePage(f) != nil { return }
        var message = ErrorPage.explain(ns, endpoint: context.proxy)
        // Объяснения нет — человеческий текст общий, а слова WebKit уходят мелко под «Подробнее».
        if message == ns.localizedDescription, ns.domain != "Kaban" {
            message = context.proxy != nil ? String(localized: "Страница не открылась. Проверьте прокси и попробуйте снова.")
                                           : String(localized: "Страница не открылась. Проверьте адрес и подключение и попробуйте снова.")
        }
        showErrorPage(title: title ?? ErrorPage.title(for: failing), message: message,
                      failing: failing, viaProxy: context.proxy != nil, description: ns.localizedDescription,
                      proxyAction: ErrorPage.proxyAction(for: ns))
        // Не умер ли прокси: проверка сразу; не отвечает — ворота закроются, и эта вкладка скажет «Прокси не работает».
        // Прокси уже числится неработающим (ворота закрыты, а у этой вкладки была открыта прежняя страница) — проверять
        // нечего: вкладка сразу уходит за ворота и говорит то же, что остальные.
        if ErrorPage.blamesProxy(ns), !ProxyGate.shared.pageFailed(self) { gateIfNeeded() }
    }

    /// Своя страница ошибки: схема kaban://error с одноразовым номером. Сайт не может её прочитать или подменить,
    /// даже если сам открыл это окно (у пустой страницы about:blank было бы его происхождение).
    func showErrorPage(title: String, message: String, failing: URL?, viaProxy: Bool, description: String, proxyAction: String = "check") {
        lastError = description
        let token = UUID().uuidString
        errorPage.token = token
        errorPage.failingURL = failing
        errorPage.html = ErrorPage.html(title: title, message: message, url: failing?.absoluteString ?? "", viaProxy: viaProxy,
                                   detail: description, proxyAction: proxyAction,
                                   rotate: viaProxy && ProxyRotation.canRotate(context.proxy?.proxyID), token: token)
        let page = ErrorPage.pageURL(token: token, failing: failing)
        nav.appURL = page
        GatePageLook.dress(webView)
        webView.load(URLRequest(url: page))
        if let failing { url = failing }
        notifyOwner()
    }

    /// Окно удалённого профиля: ничего не грузим, показываем объяснение.
    func showUnavailable(_ target: URL?) {
        let name = ProfileNameMask.name(ref)
        showErrorPage(title: String(localized: "Профиль удалён"),
                      message: String(localized: "Профиль «\(name)» удалён или удаляется. Его страницы больше не открываются — закройте это окно."),
                      failing: target.flatMap { $0.scheme?.lowercased() == WebViewFactory.internalScheme ? nil : $0 },
                      viaProxy: false, description: String(localized: "Профиль удалён"))
    }

    /// Процесс страницы упал (память, сбой). Первый раз — перезагружаем, как Safari; второй подряд — страница «упала».
    func pageProcessDidTerminate() {
        let now = clock()
        crash.count = CrashLoopGuard.next(count: crash.count, lastCrash: crash.lastAt, now: now)
        crash.lastAt = now
        if CrashLoopGuard.shouldShowError(crash.count) {
            needsReloadAfterCrash = false
            showError(NSError(domain: "Kaban", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Страница упала два раза подряд. Нажмите «Попробовать снова», чтобы открыть её ещё раз.")]),
                      title: String(localized: "Страница упала"))
            return
        }
        lastError = String(localized: "Страница была перезагружена из-за ошибки")
        if webViewIfLoaded?.window == nil {
            needsReloadAfterCrash = true   // фоновая вкладка: перезагрузим, когда её откроют
            notifyOwner()
        } else {
            webViewIfLoaded?.reload()
        }
    }
}

/// Фон под своей служебной страницей (ошибка, ворота прокси): пока страница не нарисована — и если не нарисуется, —
/// человек видит тот же цвет, что у неё, а не белый лист. У страниц сайтов фон остаётся системным.
@MainActor
enum GatePageLook {
    /// Цвет `--bg` из `ErrorPage.palette`.
    static func background(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0x1e / 255, green: 0x1e / 255, blue: 0x20 / 255, alpha: 1)
             : NSColor(srgbRed: 0xf5 / 255, green: 0xf5 / 255, blue: 0xf7 / 255, alpha: 1)
    }

    static func isDark(_ view: NSView) -> Bool { view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    static func dress(_ wv: WKWebView) { wv.underPageBackgroundColor = background(dark: isDark(wv)) }

    /// Открылась обычная страница: фон снова выбирает WebKit (по цвету самой страницы).
    static func undress(_ wv: WKWebView) { wv.underPageBackgroundColor = nil }
}
