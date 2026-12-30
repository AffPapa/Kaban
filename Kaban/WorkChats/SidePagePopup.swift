// Окно входа страницы панели сайтов: окошко, которое сайт открыл скриптом (`window.open` — вход через другой адрес).
import AppKit
import WebKit

/// Окно входа. Хранилище сайта, путь в сеть и скрипты — те же, что у страницы панели: WebKit сам отдаёт окну
/// конфигурацию родителя, и другую мы не принимаем. Вкладке профиля такое окно не достаётся никогда: всё, что в нём
/// открывается (ссылки, переадресации на службу входа и обратно, окна из окна), остаётся в окнах входа.
/// Закрывается страницей (`window.close()`), человеком и вместе со страницей панели. Окно обычное, с заголовком:
/// запертый Kaban прячет его как остальные (`WindowVault`).
@MainActor
final class SidePagePopup: NSObject, NSWindowDelegate, BrowserTabOwner {
    /// Окон входа на одну страницу панели — не больше.
    static let limit = 3
    private(set) static var all: [SidePagePopup] = []

    let pageID: UUID
    let tab: BrowserTab
    let window: NSWindow
    private let pageView: MessengerPageView

    static func popups(of pageID: UUID) -> [SidePagePopup] { all.filter { $0.pageID == pageID } }
    static func owns(_ tab: BrowserTab) -> Bool { all.contains { $0.tab === tab } }

    /// Открыть окно входа для страницы панели `chat`. `opener` — страница панели или её окно входа.
    /// nil — окна нет: Kaban заперт, путь страницы закрыт, окон уже три или конфигурация не от этой страницы.
    static func open(from opener: BrowserTab, chat: WorkChat, configuration: WKWebViewConfiguration, near: NSWindow?) -> BrowserTab? {
        let model = WorkChatsModel.shared
        guard !chat.isTelegram, !model.isLocked(), !opener.isClosed, !opener.context.isUnavailable,
              opener.ref == .workChat(chat.id), model.tab(chat.id) != nil,
              // Только конфигурация, которую WebKit снял с самой страницы: то же хранилище — значит, тот же путь в сеть.
              configuration.websiteDataStore === opener.context.store,
              configuration.userContentController === opener.webViewIfLoaded?.configuration.userContentController else { return nil }
        guard popups(of: chat.id).count < limit else {
            Toast.show("Всплывающее окно заблокировано", in: near)
            return nil
        }
        let p = SidePagePopup(chat: chat, context: opener.context, configuration: configuration)
        all.append(p)
        p.show(near: near)
        return p.tab
    }

    /// Страница панели закрыта, усыплена насильно или удалена — её окна входа закрываются с ней.
    static func closeAll(of pageID: UUID) { popups(of: pageID).forEach { $0.close() } }

    private init(chat: WorkChat, context: TabContext, configuration: WKWebViewConfiguration) {
        pageID = chat.id
        tab = BrowserTab(context: context, configuration: configuration)
        tab.isPanelPage = true
        tab.isMuted = chat.muted
        tab.badgeCount = 0   // число непрочитанного считает только сама страница панели
        pageView = MessengerPageView(page: tab)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        super.init()
        tab.owner = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 420)
        window.contentView = pageView
        window.delegate = self
        retitle()
    }

    private func show(near: NSWindow?) {
        if let f = near?.frame {
            let step = CGFloat(Self.popups(of: pageID).count - 1) * 24
            window.setFrameOrigin(NSPoint(x: f.midX - window.frame.width / 2 + step, y: f.midY - window.frame.height / 2 - step))
        } else { window.center() }
        KabanLock.shared.front(window, key: true)
    }

    /// В заголовке — адрес, куда человек вводит данные, и имя страницы панели: видно, чьё это окно.
    private func retitle() {
        let name = WorkChatStore.shared.chat(pageID)?.title ?? ""
        let host = tab.url?.host ?? tab.pendingURL?.host ?? ""
        let title = host.isEmpty ? name : "\(host) — \(name)"
        if window.title != title { window.title = title }
    }

    func close() {
        guard let i = Self.all.firstIndex(where: { $0 === self }) else { return }
        Self.all.remove(at: i)
        window.delegate = nil
        tab.close()
        window.close()
    }

    func windowWillClose(_ notification: Notification) { close() }

    // MARK: Хозяин страницы окна

    func tabDidChange(_ tab: BrowserTab) {
        if !tab.isClosed { pageView.attach() }
        retitle()
    }

    /// Окно из окна входа — ещё одно окно входа. Ссылка «в новой вкладке» открывается здесь же.
    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab? {
        if let configuration, tab.lastPopupWasScripted, let c = WorkChatStore.shared.chat(pageID) {
            return Self.open(from: tab, chat: c, configuration: configuration, near: window)
        }
        if let u = request?.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") { tab.load(u) }
        return nil
    }

    func tabRequestsClose(_ tab: BrowserTab) { close() }

    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload) {
        BrowserApp.shared.downloads.add(download, profileName: BrowserApp.shared.profileName(tab.ref), ref: tab.ref)   // владелец — страница панели
        Toast.show("Файл скачивается в папку «Загрузки»", in: window)
    }

    func tabDidCommitNavigation(_ tab: BrowserTab) {}
    func tabWindow(_ tab: BrowserTab) -> NSWindow? { window }
    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?) { Toast.show("Всплывающее окно заблокировано", in: window) }
    func tabQuestionsChanged(_ tab: BrowserTab) { pageView.refreshQuestion() }
}
