import AppKit
import SwiftUI
import WebKit

// Страницы окна «Мессенджеры» ведут себя как вкладка окна профиля: прикрепить файл, скачать файл, открыть ссылку
// «в новом окне», ответить на вопрос страницы, дать камеру и микрофон. Обработчики — те же, что у вкладки (`BrowserTab`),
// здесь только их хозяин: куда показать вопрос, куда положить загрузку, где открыть новую вкладку.
// Сеть — как была: хранилище, прокси и маскировка профиля (`BrowserApp.availableContext`), прямых выходов нет.

final class WeakPageView {
    weak var view: MessengerPageView?
    init(_ v: MessengerPageView) { view = v }
}

extension MessengersWindow {
    /// Куда уходят ссылки «в новом окне» из мессенджера: вкладка окна этого же профиля (подменяется в тестах).
    static var openInProfile: @MainActor (ProfileRef, [URL]) -> Void = { ref, urls in BrowserApp.shared.windows.open(urls: urls, in: ref) }
}

extension MessengersModel: BrowserTabOwner {
    private var window: NSWindow? { MessengersWindow.window(profileID: profileID) }
    private func panelID(_ tab: BrowserTab) -> UUID? { pages.first { $0.value === tab }?.key }

    func tabDidChange(_ tab: BrowserTab) {
        // Страницу разбудили или пересоздали (падение процесса) — её новый WKWebView ставится на место.
        if let id = panelID(tab) { pageViews[id]?.view?.attach() }
    }

    /// Ссылка «в новом окне» из мессенджера открывается вкладкой окна этого же профиля (тот же прокси и входы).
    /// Окно, которое страница открыла скриптом (вход через всплывающее окно), сохраняет связь с ней, если окно профиля
    /// уже открыто и его ворота прокси открыты; иначе адрес открывается обычной вкладкой — через ворота, как всегда.
    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab? {
        let ref = ProfileRef.persistent(profileID)
        guard BrowserApp.shared.usableProfile(profileID) != nil else { return nil }
        if let configuration, tab.lastPopupWasScripted, ProxyGate.shared.windowBlock(profileID) == nil,
           let wc = BrowserApp.shared.windows.controllers.last(where: { $0.ref == ref }) {
            let t = wc.newTab(url: nil, select: true, configuration: configuration)
            KabanLock.shared.present(wc, key: true)   // скрытый или запертый Kaban окно не показывает
            if KabanLock.shared.isOpen { AppFocus.activate() }
            return t
        }
        guard let u = request?.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        MessengersWindow.openInProfile(ref, [u])
        return nil
    }

    func tabRequestsClose(_ tab: BrowserTab) {}   // мессенджер закрывает человек, а не страница

    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload) {
        BrowserApp.shared.downloads.add(download, profileName: BrowserApp.shared.profileName(.persistent(profileID)), ref: .persistent(profileID))
        Toast.show("Файл скачивается в папку «Загрузки»", in: window, action: .init(String(localized: "Открыть «Загрузки»")) {
            NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
        })
    }

    func tabDidCommitNavigation(_ tab: BrowserTab) {}
    func tabWindow(_ tab: BrowserTab) -> NSWindow? { window }

    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?) {
        if let h = url?.host { Toast.show("Всплывающее окно заблокировано: \(h)", in: window) } else { Toast.show("Всплывающее окно заблокировано", in: window) }
    }

    func tabQuestionsChanged(_ tab: BrowserTab) {
        guard let id = panelID(tab) else { return }
        if tab.pendingQuestion == nil { asking.remove(id) } else { asking.insert(id) }
        pageViews[id]?.view?.refreshQuestion()
    }
}

/// Область страницы мессенджера: её WKWebView и, поверх, вопрос страницы (та же карточка, что во вкладке).
/// «Вход на сайт» — листом окна (`SiteLoginSheet`), как во вкладке.
@MainActor
final class MessengerPageView: NSView {
    private weak var page: BrowserTab?
    private var loginSheet: SiteLoginSheet?

    init(page: BrowserTab) {
        self.page = page
        super.init(frame: .zero)
        attach()
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach() {
        guard let page, !page.isClosed else { return }
        let wv = page.webView
        guard wv.superview !== self else { return }
        subviews.filter { $0 is WKWebView }.forEach { $0.removeFromSuperview() }
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = true
        wv.frame = bounds
        wv.autoresizingMask = [.width, .height]
        addSubview(wv, positioned: .below, relativeTo: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refreshQuestion() }
    }

    /// Карточка вопроса, показанная сейчас (для проверок).
    var questionView: TabQuestionView? { subviews.compactMap { $0 as? TabQuestionView }.first }

    func refreshQuestion() {
        let shown = subviews.compactMap { $0 as? TabQuestionView }
        guard let page, let q = page.pendingQuestion else {
            shown.forEach { $0.removeFromSuperview() }
            closeLoginSheet()
            if !shown.isEmpty, let wv = page?.webViewIfLoaded { window?.makeFirstResponder(wv) }
            return
        }
        if q.question.input == .login {
            shown.forEach { $0.removeFromSuperview() }
            guard loginSheet?.questionID != q.id, let window else { return }
            closeLoginSheet()
            let sheet = SiteLoginSheet(questionID: q.id, question: q.question)
            loginSheet = sheet
            sheet.begin(in: window) { [weak self, weak page] a in
                if self?.loginSheet === sheet { self?.loginSheet = nil }
                guard let page, page.pendingQuestion?.id == sheet.questionID else { return }
                page.answerQuestion(a)
            }
            return
        }
        closeLoginSheet()
        if let v = shown.first, v.questionID == q.id, shown.count == 1 { return }
        shown.forEach { $0.removeFromSuperview() }
        let v = TabQuestionView(question: q.question) { [weak page] a in page?.answerQuestion(a) }
        addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        v.questionID = q.id
        v.focus()
    }

    private func closeLoginSheet() {
        guard let s = loginSheet else { return }
        loginSheet = nil
        s.dismiss()
    }
}

struct MessengerPageHost: NSViewRepresentable {
    let model: MessengersModel
    let panelID: UUID
    let page: BrowserTab

    func makeNSView(context: Context) -> MessengerPageView {
        let v = MessengerPageView(page: page)
        model.pageViews[panelID] = WeakPageView(v)
        return v
    }

    func updateNSView(_ v: MessengerPageView, context: Context) { v.attach() }
}
