// «Видео в отдельном окне»: вынести, вернуть, почему нельзя.
import AppKit
import WebKit

/// Почему видео нельзя вынести в отдельное окно.
enum VideoRefusal: Equatable {
    case asleep, noVideo, notOpened, syncing, fullscreen, closed

    var text: String {
        switch self {
        case .asleep: String(localized: "Вкладка спит. Откройте её — и видео можно будет вынести в отдельное окно")
        case .noVideo: String(localized: "На этой странице нет видео")
        case .notOpened: String(localized: "Страница ещё не открыта — видео нет")
        case .syncing: String(localized: "Окно участвует в синхронизации — видео в отдельное окно не выносится")
        case .fullscreen: String(localized: "Сначала выйдите из полноэкранного режима видео")
        case .closed: String(localized: "Вкладка уже закрыта")
        }
    }
}

/// Одно видео в отдельном окне: вкладка, её WKWebView (тот же самый), окно видео и заглушка на месте страницы.
@MainActor
final class VideoSession: NSObject, NSWindowDelegate {
    private(set) weak var tab: BrowserTab?
    private(set) weak var webView: KabanWebView?
    let panel: VideoPanel
    let placeholder = VideoPlaceholderView()
    /// Видео нашли в странице (`video`) или это плеер в кадре с чужого сайта (`frame`) — им управляем через WebKit.
    fileprivate(set) var kind: String
    fileprivate(set) var isPaused = false
    /// Воспроизведение остановлено нами через WebKit (плеер в чужом кадре): при возврате обязательно отпустить.
    fileprivate var suspended = false
    fileprivate var misses = 0
    fileprivate var busy = false
    fileprivate var timer: Timer?

    fileprivate init(tab: BrowserTab, webView: KabanWebView, kind: String, ratio: CGFloat) {
        self.tab = tab
        self.webView = webView
        self.kind = kind
        panel = VideoPanel(ratio: ratio)
        super.init()
        panel.delegate = self
        panel.restoreFrame(ratio: ratio)
    }

    var host: VideoHostView { panel.host }

    /// Заглушка встаёт на место страницы, только если вкладка сейчас открыта в своём окне.
    fileprivate func showPlaceholder() {
        guard let tab, let wc = tab.owner as? BrowserWindowController, let area = wc.pageArea(for: tab) else { return }
        placeholder.attach(to: area)
        placeholder.takesKeys = wc.selectedTab === tab
    }

    fileprivate func updateTitle() {
        let t = String(localized: "Видео: \(tab?.displayTitle ?? "")")
        if panel.title != t { panel.title = t }
    }

    func windowDidMove(_ notification: Notification) { panel.saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { panel.saveFrame() }
}

/// «Видео в отдельном окне»: вкладка целиком переезжает в плавающее окно — тот же WKWebView, тот же профиль, прокси
/// и маскировка, новых страниц и новой дороги в сеть нет. На странице включается режим «только видео» (`VideoOnlyScript`).
/// Одновременно — одно окно видео на всё приложение: новое возвращает прежнее в его вкладку.
@MainActor
final class VideoWindows: NSObject, NSMenuItemValidation {
    static let shared = VideoWindows()

    private(set) var session: VideoSession?
    /// Показывать ли окно видео на экране. В автотестах — нет: окно тестов не должно вставать поверх работы человека.
    var showsOnScreen = !AppFocus.isTestRun
    private var opening = false

    static let menuTitle = String(localized: "Видео в отдельном окне")
    static let returnTitle = String(localized: "Вернуть видео во вкладку")

    func isInPanel(_ tab: BrowserTab) -> Bool { session?.tab === tab }
    /// Вкладка встала в половину окна: на её месте — заглушка, само видео остаётся в своём окне.
    func showPlaceholder(for tab: BrowserTab) { if let s = session, s.tab === tab { s.showPlaceholder() } }
    func title(for tab: BrowserTab) -> String { isInPanel(tab) ? Self.returnTitle : Self.menuTitle }

    // MARK: - Вход

    /// Можно ли вынести видео этой вкладки (без вопросов к странице).
    func refusal(for tab: BrowserTab) -> VideoRefusal? {
        if tab.isClosed { return .closed }
        guard !tab.isHibernated, let wv = tab.webViewIfLoaded else { return .asleep }
        // За воротами прокси, на странице ошибки и на своих страницах видео нет; ворота панель не обходит.
        if tab.context.gate != nil || tab.context.isUnavailable || tab.isShowingErrorPage { return .notOpened }
        guard let scheme = wv.url?.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return .noVideo }
        if let wc = tab.owner as? BrowserWindowController, wc.syncRole != .none { return .syncing }
        if wv.fullscreenState != .notInFullscreen { return .fullscreen }
        return nil
    }

    /// Вынести видео вкладки в отдельное окно. nil — получилось; иначе причина отказа (страница не тронута).
    @discardableResult
    func open(_ tab: BrowserTab) async -> VideoRefusal? {
        if isInPanel(tab) { return nil }
        if let r = refusal(for: tab) { return r }
        guard !opening, let wv = tab.webViewIfLoaded else { return .asleep }
        opening = true
        defer { opening = false }
        let anyFrame = await wv.requestMediaPlaybackState() != .none
        guard let found = await call(wv, VideoOnlyScript.probe, anyFrame), found["ok"] as? Bool == true else { return .noVideo }
        guard tab.webViewIfLoaded === wv else { return .asleep }
        if let r = refusal(for: tab) { return r }
        closeCurrent()   // одно окно видео на приложение
        guard let info = await call(wv, VideoOnlyScript.enter, anyFrame), info["ok"] as? Bool == true else { return .noVideo }
        // Пока страница отвечала, вкладку могли закрыть, усыпить или увести за ворота прокси.
        guard tab.webViewIfLoaded === wv, refusal(for: tab) == nil else {
            if tab.webViewIfLoaded === wv { _ = await call(wv, VideoOnlyScript.exit, anyFrame) }
            return refusal(for: tab) ?? .asleep
        }
        let s = VideoSession(tab: tab, webView: wv, kind: info["kind"] as? String ?? "video", ratio: Self.ratio(info))
        session = s
        s.isPaused = info["paused"] as? Bool ?? !anyFrame
        s.panel.controls.setPaused(s.isPaused)
        s.panel.controls.onClose = { [weak self, weak s] in if let s { self?.end(s, select: false, pause: true) } }
        s.panel.controls.onReturn = { [weak self, weak s] in if let s { self?.end(s, select: true, pause: false) } }
        s.panel.controls.onPlayPause = { [weak self] in self?.togglePlayback() }
        s.placeholder.onReturn = { [weak self, weak s] in if let s { self?.end(s, select: true, pause: false) } }
        s.host.onLost = { [weak self, weak s] in if let s { self?.webViewLeftPanel(s) } }
        s.host.take(wv)   // тот же WKWebView: страница не перезагружается, видео играет дальше
        s.showPlaceholder()
        s.updateTitle()
        // Запертый или скрытый Kaban: окно видео на экран не выходит вовсе (а не «выйдет и будет убрано») — появится после возврата.
        if showsOnScreen { VideoShow.front(s.panel) }
        s.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tab.notifyOwner()
        return nil
    }

    private static func ratio(_ info: [String: Any]) -> CGFloat {
        let w = (info["w"] as? NSNumber)?.doubleValue ?? 16, h = (info["h"] as? NSNumber)?.doubleValue ?? 9
        guard w > 0, h > 0 else { return 16.0 / 9.0 }
        return min(max(w / h, 0.4), 4)
    }

    private func call(_ wv: WKWebView, _ body: String, _ anyFrame: Bool) async -> [String: Any]? {
        (try? await wv.callAsyncJavaScript(body, arguments: ["anyFrame": anyFrame], in: nil, contentWorld: .defaultClient)) as? [String: Any]
    }

    // MARK: - Выход

    /// Вернуть видео во вкладку. `select` — открыть эту вкладку и вывести её окно вперёд; `pause` — поставить видео на паузу.
    func returnToTab(select: Bool = true, pause: Bool = false) {
        if let s = session { end(s, select: select, pause: pause) }
    }

    /// Вернуть текущее окно видео в его вкладку, не трогая окна (перед открытием нового, при сбое).
    func closeCurrent() { returnToTab(select: false) }

    /// WKWebView вкладки сейчас отпустят (вкладка, окно или профиль закрываются): окно видео закрывается, ничего не держит.
    func tabWillReleaseWebView(_ tab: BrowserTab) {
        guard let s = session, s.tab === tab else { return }
        end(s, select: false, pause: false, gone: true)
    }

    private func end(_ s: VideoSession, select: Bool, pause: Bool, gone: Bool = false) {
        guard session === s else { return }
        session = nil
        s.timer?.invalidate()
        s.timer = nil
        s.panel.saveFrame()
        s.host.releasing = true
        s.host.onLost = nil
        let tab = s.tab
        let wv = s.webView
        s.placeholder.removeFromSuperview()
        if !gone, let wv {
            // Сначала пауза (скрипту ещё нужно состояние режима), потом режим «только видео» снимается без перезагрузки.
            if s.suspended { wv.setAllMediaPlaybackSuspended(false, completionHandler: nil) }   // остановленное нами — отпускаем
            if pause {
                if s.kind == "video" {
                    wv.callAsyncJavaScript(VideoOnlyScript.toggle, arguments: ["want": true], in: nil, in: .defaultClient, completionHandler: nil)
                } else {
                    wv.pauseAllMediaPlayback(completionHandler: nil)
                }
            }
            wv.callAsyncJavaScript(VideoOnlyScript.exit, arguments: ["anyFrame": false], in: nil, in: .defaultClient, completionHandler: nil)
            wv.removeFromSuperview()
        }
        s.panel.delegate = nil
        s.panel.orderOut(nil)
        s.panel.close()
        guard !gone, let tab, !tab.isClosed else { return }
        let wc = tab.owner as? BrowserWindowController
        if select, let wc {
            wc.select(tab)
            if showsOnScreen { KabanLock.shared.front(wc.window, key: true); if KabanLock.shared.isOpen { AppFocus.activate() } }
        } else {
            tab.notifyOwner()   // открытая вкладка получает WKWebView обратно, фоновая — когда её покажут
        }
    }

    /// WKWebView ушёл из окна видео не по нашей воле: окно браузера показало вкладку и забрало страницу себе.
    /// Возвращаем его в окно видео, а на место страницы ставим заглушку. Полноэкранный режим страницы не трогаем —
    /// WebKit сам вернёт WKWebView на место.
    private func webViewLeftPanel(_ s: VideoSession) {
        guard session === s else { return }
        guard let tab = s.tab, let wv = s.webView, !tab.isClosed, tab.webViewIfLoaded === wv else {
            end(s, select: false, pause: false, gone: true)
            return
        }
        if wv.superview === s.host || wv.fullscreenState != .notInFullscreen { return }
        s.host.take(wv)
        s.showPlaceholder()
        if let wc = tab.owner as? BrowserWindowController, wc.selectedTab === tab, !wc.addressBar.isEditing {
            wc.window?.makeFirstResponder(s.placeholder.button)
        }
    }

    // MARK: - Вкладка в окне видео

    /// Вкладка в окне видео изменилась (заголовок, адрес, загрузка). true — окно браузера обновлено здесь:
    /// обычный путь (`tabDidChange`) вернул бы WKWebView открытой вкладки в окно браузера.
    func handlesChange(of tab: BrowserTab) -> Bool {
        guard let s = session, s.tab === tab else { return false }
        s.updateTitle()
        guard let wc = tab.owner as? BrowserWindowController, wc.selectedTab === tab else { return false }
        wc.addressBar.update(from: tab)
        wc.updateWindowTitle()
        wc.refreshToolbar()
        wc.updateHandoff()
        wc.split.tabChanged(tab)
        wc.tabStrip.update(tab)
        wc.verticalTabsIfBuilt?.update(tab)
        s.showPlaceholder()
        return true
    }

    /// Раз в секунду: видео на месте? пропорции и кнопка паузы; окно попало в синхронизатор или видео пропало — возврат.
    private func tick() {
        guard let s = session, !s.busy else { return }
        guard let tab = s.tab, let wv = s.webView, !tab.isClosed, tab.webViewIfLoaded === wv else {
            end(s, select: false, pause: false, gone: true)
            return
        }
        if let wc = tab.owner as? BrowserWindowController, wc.syncRole != .none {
            end(s, select: false, pause: false)
            Toast.show(verbatim: VideoRefusal.syncing.text, in: wc.window)
            return
        }
        if wv.fullscreenState != .notInFullscreen { return }
        s.busy = true
        Task { @MainActor in
            defer { s.busy = false }
            let state = await wv.requestMediaPlaybackState()
            let info = await self.call(wv, VideoOnlyScript.status, state != .none)
            guard self.session === s else { return }
            guard let info, info["ok"] as? Bool == true else {
                // Страница ушла на другую или сайт убрал плеер: ждём несколько секунд (новая страница грузится), потом возвращаем.
                if !wv.isLoading { s.misses += 1 }
                if s.misses >= 5 { self.end(s, select: false, pause: false) }
                return
            }
            s.misses = 0
            s.kind = info["kind"] as? String ?? s.kind
            s.panel.apply(ratio: Self.ratio(info))
            s.isPaused = info["paused"] as? Bool ?? (state != .playing)
            s.panel.controls.setPaused(s.isPaused)
        }
    }

    /// Пауза/пуск из окна видео.
    func togglePlayback() {
        guard let s = session, let wv = s.webView else { return }
        Task { @MainActor in
            // Видео успели вернуть во вкладку раньше, чем дошла очередь до паузы: в возвращённой странице ничего не трогаем
            // (иначе она осталась бы остановленной, а снять приостановку уже некому).
            guard self.session === s else { return }
            if s.kind == "video" {
                let r = try? await wv.callAsyncJavaScript(VideoOnlyScript.toggle, arguments: ["want": NSNull()], in: nil, contentWorld: .defaultClient)
                if let paused = r as? Bool { s.isPaused = paused }
            } else {
                // Плеер в кадре с чужого сайта: внутрь не заглядываем, останавливаем и отпускаем воспроизведение через WebKit.
                s.suspended.toggle()
                await wv.setAllMediaPlaybackSuspended(s.suspended)
                s.isPaused = s.suspended
                // Вернули, пока WebKit отвечал: приостановку, поставленную нами, снимаем сами.
                if self.session !== s, s.suspended {
                    s.suspended = false
                    wv.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                }
            }
            guard self.session === s else { return }
            s.panel.controls.setPaused(s.isPaused)
        }
    }

    // MARK: - Меню

    /// Пункт меню вкладки и страницы: вынести видео этой вкладки или вернуть его.
    func toggle(_ tab: BrowserTab) {
        if isInPanel(tab) { returnToTab(select: true); return }
        Task { @MainActor in
            guard let r = await self.open(tab) else { return }
            AppFocus.beep()
            Toast.show(verbatim: r.text, in: tab.owner?.tabWindow(tab))
        }
    }

    /// Вкладка, к которой относится пункт главного меню: открытая вкладка переднего окна браузера.
    private var menuTab: BrowserTab? { BrowserApp.shared.windows.keyBrowser?.selectedTab }

    /// Пункт «Вид → Видео в отдельном окне» (⌃⌘V). Если окно видео уже есть и впереди оно или его вкладка — возвращает.
    @objc func toggleFromMenu(_ sender: Any?) {
        if let s = session, menuTab == nil || menuTab === s.tab || NSApp.keyWindow === s.panel {
            returnToTab(select: true)
            return
        }
        guard let tab = menuTab else { AppFocus.beep(); return }
        toggle(tab)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(toggleFromMenu(_:)) else { return true }
        let returning = session.map { s in menuTab == nil || menuTab === s.tab || NSApp.keyWindow === s.panel } ?? false
        item.title = returning ? Self.returnTitle : Self.menuTitle
        return returning || menuTab != nil
    }
}

/// Показ окна видео с оглядкой на замок: фоновый код не выводит окно на экран у запертого Kaban.
@MainActor
enum VideoShow {
    static func front(_ panel: NSPanel) {
        if KabanLock.shared.isOpen { panel.orderFrontRegardless() } else { KabanLock.shared.front(panel) }
    }
}
