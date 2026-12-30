import AppKit

/// Выполнение пунктов быстрого поиска.
@MainActor
enum QuickOpenRunner {
    /// Вывести приложение вперёд после перехода. Тесты подменяют, чтобы не забирать фокус у человека за Mac.
    static var activateApp: @MainActor () -> Void = { AppFocus.activate() }

    /// Профиль: открыть окно (true) или показать в пульте (false). Ввод — открыть окно профиля (и в окне браузера, и в пульте:
    /// одинаково везде), ⌘Ввод — показать профиль в пульте.
    static func profileOpensWindow(scope: QuickOpenScope, alternate: Bool) -> Bool { !alternate }

    static func run(_ item: QuickOpenItem, alternate: Bool, scope: QuickOpenScope, origin: BrowserWindowController?) {
        let app = BrowserApp.shared
        // Окно-источник могли закрыть, пока было открыто окно поиска.
        let origin = origin.flatMap { o in app.windows.controllers.contains { $0 === o } ? o : nil }
        switch item.action {
        case .tab(let id):
            guard let wc = app.windows.controllers.first(where: { $0.tabs.contains { $0.id == id } }),
                  let tab = wc.tabs.first(where: { $0.id == id }) else { AppFocus.beep(); return }
            wc.select(tab)
            wc.window?.makeKeyAndOrderFront(nil)
            activateApp()

        case .reopen(let id):
            // Вкладку могла стереть очистка истории, пока было открыто окно поиска.
            if app.windows.reopenClosed(id: id, preferring: origin) { activateApp() } else { AppFocus.beep() }

        case .linkInProfile(let url):
            let anchor = origin?.window ?? ControlCenter.window
            LinkInProfile.start(url: url, scope: scope, origin: origin, anchor: anchor)

        case .openLink(let url, let id):
            LinkInProfile.open(url, profile: id, rememberSite: alternate)
            activateApp()

        case .profile(let id):
            guard app.usableProfile(id) != nil else { AppFocus.beep(); return }
            if profileOpensWindow(scope: scope, alternate: alternate) {
                app.windows.open(urls: [], in: .persistent(id))
            } else {
                ControlCenter.show(.profiles(select: id))
            }

        case .page(let url), .address(let url):
            open(url, newTab: alternate, origin: origin, scope: scope)

        case .search(let q):
            open(app.settings.searchEngine.searchURL(q), newTab: alternate, origin: origin, scope: scope)

        case .proxy(let line, let profile):
            if let profile { ProxyPasteAssign.run(line, profiles: [profile]) } else { ProxyPasteAssign.add(line) }

        case .copy(let text):
            copyText(text)

        case .message(let key, let filter, let owner):
            // Письмо могло исчезнуть, ящик могли перепривязать, профиль — убрать из группы.
            guard KabanLock.shared.isOpen,
                  QuickOpenFilter.allows(owner, in: filter.mailProfiles(in: scope)) else { return }
            Task {
                let mail = MailStorage.shared
                guard let header = try? await mail.index.header(key), KabanLock.shared.isOpen,
                      let box = mail.boxes.box(key.box), box.profileID == owner,
                      QuickOpenFilter.allows(owner, in: filter.mailProfiles(in: scope)) else { AppFocus.beep(); return }
                MailModel.shared.showLocal(header)
                ControlCenter.show(.mail)
            }

        case .command(let id):
            QuickOpenCommand.run(id, scope: scope, origin: origin)

        case .help(let section):
            HelpSearch.open(section)
            activateApp()

        case .list(let id):
            // Список могли удалить, пока было открыто окно поиска.
            guard ProfileSavedLists.list(id) != nil else { AppFocus.beep(); return }
            ControlCenter.model.sidebarSelection = .list(id)
            showControlCenter()
        }
    }

    /// Положить ответ счёта в буфер. Тесты подменяют: общий буфер обмена им не нужен.
    static var copyText: @MainActor (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Показать пульт после выбора своего списка. Тесты подменяют: окно пульта им не нужно.
    static var showControlCenter: @MainActor () -> Void = { ControlCenter.show() }

    /// Страница — в текущей вкладке окна-источника (⌘Ввод — в новой). Из пульта — новой вкладкой в переднем окне браузера.
    static func open(_ url: URL, newTab: Bool, origin: BrowserWindowController?, scope: QuickOpenScope) {
        let app = BrowserApp.shared
        if let wc = origin, !scope.isControlCenter {
            if !newTab, let tab = wc.selectedTab { tab.load(url, byUser: true); wc.window?.makeFirstResponder(tab.webView) }
            else { wc.newTab(url: url, select: true, byUser: true) }
            wc.window?.makeKeyAndOrderFront(nil)
        } else if case .browser(let ref) = scope {
            // Искали в окне профиля (его история и закладки), а окно закрылось, пока был открыт поиск: в переднее окно
            // другого профиля адрес не уходит. Обычный профиль открывается снова сам (архивному и удалённому откажут);
            // у частного окна без окна нет и сессии.
            guard case .persistent = ref else { AppFocus.beep(); return }
            app.windows.open(urls: [url], in: ref)
        } else if let wc = app.windows.frontmost {
            wc.newTab(url: url, select: true, byUser: true)
            wc.window?.makeKeyAndOrderFront(nil)
        } else {
            app.windows.openWindow(profile: nil, urls: [url])
        }
        activateApp()
    }
}
