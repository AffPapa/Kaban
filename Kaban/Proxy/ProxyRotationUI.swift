import AppKit

// Что человек видит от смены адреса прокси (`ProxyRotation`): страница «Меняем адрес прокси…» во вкладке,
// полоска с итогом «было → стало» в окнах этого прокси и повтор загрузки. Вызывается только нажатием человека:
// кнопка на нашей странице kaban:// (ошибка или ворота прокси), кнопка полоски окна, меню раздела «Прокси».

extension ProxyRotation {
    static let barKey = "proxy.rotate"

    /// Текст страницы, пока адрес меняется.
    static var waitTexts: ProxyGate.Texts {
        ProxyGate.Texts(title: String(localized: "Меняем адрес прокси…"),
                        message: String(localized: "Просим у поставщика новый адрес и перепроверяем прокси. Обычно это занимает до минуты.")
                            + " " + String(localized: "Запрос поставщику идёт с настоящего адреса этого Mac, мимо прокси: поставщик его видит.")
                            + " " + String(localized: "Сам профиль напрямую, мимо прокси, не ходит."))
    }

    /// Вопрос перед первым прямым запросом: на какой сайт он уйдёт и что этот сайт увидит.
    static func askDirect(_ hosts: [String]) -> Bool {
        let a = NSAlert()
        a.alertStyle = .warning
        let list = hosts.prefix(6).joined(separator: ", ") + (hosts.count > 6 ? String(localized: " и ещё \(hosts.count - 6)") : "")
        a.messageText = hosts.count == 1 ? String(localized: "Отправить запрос напрямую на \(list)?") : String(localized: "Отправить запросы напрямую на сайты: \(hosts.count)?")
        a.informativeText = String(localized: "Ссылка смены адреса ведёт на \(list). Запрос уйдёт с настоящего адреса этого Mac, мимо прокси: владелец сайта его увидит. Соглашайтесь, только если это сайт вашего поставщика прокси. Об этой ссылке Kaban больше не спросит.")
        a.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\r"
        let go = a.addButton(withTitle: String(localized: "Отправить напрямую"))
        go.keyEquivalent = ""
        return a.runModal() == .alertSecondButtonReturn
    }

    /// Вкладки, которые ходят через этот прокси (окна профилей и частные окна).
    private static func tabs(with proxyID: UUID) -> [BrowserTab] {
        BrowserApp.shared.windows.controllers.flatMap(\.tabs).filter { $0.context.proxy?.proxyID == proxyID }
    }

    /// Смена началась или закончилась: вкладки за воротами этого прокси показывают «Меняем адрес…» или снова свои кнопки.
    static func redrawGatePages(_ proxyID: UUID) {
        for tab in tabs(with: proxyID) where tab.context.gate != nil && tab.errorPage.token != nil
            && tab.webViewIfLoaded != nil && !tab.isHibernated && !tab.isClosed {
            tab.showProxyGate()
        }
    }

    /// «Сменить адрес» в полоске окна профиля.
    func rotateFromBar(profileID: UUID) {
        guard let pid = BrowserApp.shared.usableProfile(profileID)?.proxyID else { return }
        rotateFromUI(pid, tab: nil, target: nil, waitToken: nil)
    }

    /// Сменить адрес по нажатию человека и показать итог. `tab` — вкладка, на странице которой нажали кнопку;
    /// `waitToken` — номер её страницы «Меняем адрес…» (если человек за это время ушёл со страницы, её не трогаем).
    func rotateFromUI(_ proxyID: UUID, tab: BrowserTab?, target: URL?, waitToken: String?) {
        Task { @MainActor [weak tab] in
            let outcome = await self.rotate(proxyID)
            self.present(outcome, proxyID: proxyID, tab: tab, target: target, waitToken: waitToken)
        }
    }

    /// Показать итог: полоска в окнах этого прокси; во вкладке, откуда нажали, — повтор загрузки или причина отказа.
    func present(_ outcome: Outcome, proxyID: UUID, tab: BrowserTab?, target: URL?, waitToken: String?) {
        let text = Self.text(outcome)
        if !SmokeTest.isActive {
            for wc in BrowserApp.shared.windows.controllers where wc.tabs.contains(where: { $0.context.proxy?.proxyID == proxyID }) {
                let bar = InfoBarView(key: Self.barKey, symbol: outcome.isSuccess ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle",
                                      tint: outcome.isSuccess ? .systemGreen : .systemOrange, text: text, actions: [])
                wc.showInfoBar(bar, expireAfter: outcome.isSuccess ? 15 : 30)
            }
        }
        guard let tab, !tab.isClosed else { return }
        if tab.context.gate != nil {
            // Ворота остались закрытыми (прокси так и не ответил, отказ поставщика, «подождите») — причина на странице.
            // Открылись — вкладка уже сама грузит свой адрес (`ProxyGate.refresh`), сюда не попадаем.
            tab.showProxyGate(note: text)
            return
        }
        // Обычная страница ошибки: человек всё ещё на нашей странице «Меняем адрес…».
        guard let waitToken, tab.errorPage.token == waitToken else { return }
        if outcome.proxyWorks, let target {
            tab.load(target, byUser: true)   // «…и повторить»
        } else {
            tab.showErrorPage(title: String(localized: "Адрес прокси сменить не удалось"), message: text, failing: target,
                              viaProxy: true, description: text)
        }
    }
}

extension BrowserTab {
    /// «Сменить адрес и повторить» — нажата на нашей странице ошибки или на странице ворот прокси (`decideInternal`).
    /// Прокси профиля не меняется; сама вкладка в сеть мимо прокси не ходит ни до, ни после.
    func rotateProxyAndRetry() {
        guard !isClosed, let pid = context.proxy?.proxyID, ProxyRotation.canRotate(pid) else { return }
        let target = errorPage.failingURL ?? gatedURL ?? pendingURL
        var waitToken: String?
        if context.gate == nil {
            // Страница ошибки при открытых воротах: показываем «Меняем адрес…» сами. За воротами это делает
            // `ProxyRotation.redrawGatePages` — сразу во всех вкладках профиля.
            let t = ProxyRotation.waitTexts
            lastError = t.title
            let token = UUID().uuidString
            errorPage.token = token
            errorPage.failingURL = target
            errorPage.html = ProxyGatePage.html(t, url: target?.absoluteString ?? "", buttons: [])
            let page = ErrorPage.pageURL(token: token, failing: target)
            nav.appURL = page
            webView.load(URLRequest(url: page))
            if let target { url = target }
            notifyOwner()
            waitToken = token
        }
        ProxyRotation.shared.rotateFromUI(pid, tab: self, target: target, waitToken: waitToken)
    }
}
