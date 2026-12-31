import AppKit
import UniformTypeIdentifiers
import WebKit

/// Команды меню и панели — доходят до окна по цепочке ответчиков.
extension BrowserWindowController: NSMenuItemValidation {
    // MARK: Вкладки и окна

    @objc func newTabAction(_ sender: Any?) { newTab(url: nil, select: true) }
    @objc func closeTabAction(_ sender: Any?) { if let t = selectedTab { if !keepsPinned(t) { closeByUser(t) } } else { window?.close() } }

    /// Закрыть вкладку по команде человека. Последняя вкладка последнего окна профиля уносит с собой страницы профиля
    /// в панели сайтов — о набранном в них тексте сначала спрашиваем (`remove` закрывает окно мимо `windowShouldClose`).
    func closeByUser(_ tab: BrowserTab) {
        if tabs.count == 1, tabs.first === tab,
           UnsentTextGuard.holdsPanel(self, close: { [weak self, weak tab] in if let self, let tab { self.close(tab) } }) { return }
        close(tab)
    }
    @objc func closeWindowAction(_ sender: Any?) { window?.performClose(sender) }
    @objc func reopenClosedTab(_ sender: Any?) { BrowserApp.shared.windows.reopenClosedTab(preferring: self) }
    @objc func showNextTab(_ sender: Any?) { switchTab(step: 1, from: sender) }
    @objc func showPreviousTab(_ sender: Any?) { switchTab(step: -1, from: sender) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        let n = sender.tag
        if n == 9 { select(index: tabs.count - 1) } else { select(index: n - 1) }
    }
    @objc func togglePinTab(_ sender: Any?) { if let t = selectedTab { togglePin(t) } }
    @objc func toggleMuteTab(_ sender: Any?) { if let t = selectedTab { t.setMuted(!t.isMuted) } }
    @objc func showTabOverview(_ sender: Any?) { TabOverview.show(for: self) }

    @objc func saveWindowAsTabGroup(_ sender: Any?) {
        guard let pid = ref.profileID else { AppFocus.beep(); return }
        let a = NSAlert(String(localized: "Новая группа вкладок"),
                        String(localized: "Все вкладки этого окна сохранятся в группу. Открыть её можно в меню «Закладки» → «Группы вкладок»."),
                        buttons: [String(localized: "Сохранить"), String(localized: "Отмена")])
        let f = NSTextField(string: String(localized: "Группа \(BrowserApp.shared.tabGroups.groups(for: ref).count + 1)"))
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = f
        guard a.confirmed() else { return }
        let items = tabs.compactMap { t in t.url.map { ($0.absoluteString, t.title) } }.filter { !$0.0.hasPrefix("kaban:") }
        BrowserApp.shared.tabGroups.create(name: f.stringValue, profileID: pid, tabs: items)
    }

    /// «Назвать вкладку…»: своё имя вместо заголовка страницы; пустое поле возвращает заголовок.
    func askTabName(_ tab: BrowserTab) {
        let a = NSAlert(String(localized: "Имя вкладки"),
                        String(localized: "Имя видно вместо заголовка страницы. У закреплённой вкладки оно остаётся за сайтом профиля. Пустое поле вернёт заголовок."),
                        buttons: [String(localized: "Сохранить"), String(localized: "Отмена")])
        let f = NSTextField(string: tab.customName ?? "")
        f.placeholderString = tab.title
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        a.whenConfirmed(in: window) { [weak tab] in tab?.rename(f.stringValue) }
    }

    @objc func openTabGroup(_ sender: NSMenuItem) {
        guard let gid = sender.representedObject as? UUID else { return }
        let items = BrowserApp.shared.tabGroups.items(gid)
        let wc = BrowserApp.shared.windows.openWindow(profile: ref, urls: items.compactMap { URL(string: $0.url) })
        wc.window?.title = sender.title
    }

    // MARK: Навигация

    @objc func focusAddressBar(_ sender: Any?) {
        if selectedTab?.isSettings == true { newTab(url: nil, select: true, after: selectedTab); return }   // у «Настроек» адреса нет: ⌘L открывает новую вкладку
        addressBar.focus()
    }
    @objc func reloadPage(_ sender: Any?) {
        guard let t = selectedTab else { return }
        t.isLoading ? t.stop() : t.reload()
    }
    @objc func reloadWithoutCache(_ sender: Any?) { selectedTab?.reload(fromOrigin: true) }
    @objc func stopPageLoading(_ sender: Any?) { selectedTab?.stop() }
    @objc func goBackAction(_ sender: Any?) { selectedTab?.goBack() }
    @objc func goForwardAction(_ sender: Any?) { selectedTab?.goForward() }
    @objc func goHome(_ sender: Any?) {
        let home = profile?.startURL ?? ""
        selectedTab?.load(URL(string: home.isEmpty ? "kaban://start" : home) ?? URL(string: "kaban://start")!, byUser: true)
    }

    // MARK: Вид

    @objc func zoomInAction(_ sender: Any?) { selectedTab?.zoom(1) }
    @objc func zoomOutAction(_ sender: Any?) { selectedTab?.zoom(-1) }
    @objc func zoomResetAction(_ sender: Any?) { selectedTab?.zoom(0) }
    @objc func showFind(_ sender: Any?) { findBar.show() }
    @objc func findNextAction(_ sender: Any?) { if findBarIfBuilt?.isHidden != false { findBar.show() } else { findBar.findNext() } }
    @objc func findPreviousAction(_ sender: Any?) { if findBarIfBuilt?.isHidden != false { findBar.show() } else { findBar.findPrev() } }
    @objc func toggleBookmarksBar(_ sender: Any?) {
        BrowserApp.shared.settings.showBookmarksBar.toggle()
        BrowserApp.shared.windows.controllers.forEach { $0.updateChrome() }
    }
    @objc func setTabLayout(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let l = TabLayout(rawValue: raw) else { return }
        BrowserApp.shared.settings.tabLayout = l
        BrowserApp.shared.windows.controllers.forEach { $0.updateChrome() }
        if !BrowserApp.shared.windows.controllers.contains(where: { $0 === self }) { updateChrome() }
    }
    /// Показать или спрятать левое меню вкладок (кнопка в строке окна, ⇧⌘L); вернётся оно в том виде, в каком было.
    @objc func toggleTabSidebar(_ sender: Any?) { sidebar.toggleVisible() }
    /// «Значки ↔ полное» (⌥⇧⌘L, двойной щелчок по границе меню).
    @objc func toggleTabRail(_ sender: Any?) { sidebar.toggleRail() }
    @objc func setTabSidebarState(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let st = TabSidebarState(rawValue: raw) else { return }
        sidebar.set(st)
    }
    @objc func toggleReader(_ sender: Any?) { if let t = selectedTab { ReaderMode.toggle(tab: t, in: self) } }

    // MARK: Закладки, история, загрузки

    @objc func addBookmark(_ sender: Any?) {
        QuickBookmark.add(in: self)   // ⌘D — сразу в «Избранное», правка — кнопкой «Изменить» в полоске
    }
    @objc func showBookmarks(_ sender: Any?) { ControlCenter.show(.bookmarks(profile: ref.isPrivate ? nil : ref)) }
    @objc func showHistory(_ sender: Any?) { ControlCenter.show(.history(profile: ref.isPrivate ? nil : ref)) }
    @objc func showDownloads(_ sender: Any?) {
        (window?.toolbar?.delegate as? BrowserToolbar)?.revealDownloads()   // кнопка появляется, даже если загрузок ещё не было
        DownloadsPanel.shared.toggle(relativeTo: window)
    }
    @objc func importBookmarks(_ sender: Any?) { BookmarkFiles.importHTML(profileID: ref.profileID, window: window) }
    @objc func exportBookmarks(_ sender: Any?) { BookmarkFiles.exportHTML(profileID: ref.profileID) }

    // MARK: Страница

    @objc func printPage(_ sender: Any?) {
        guard selectedTab?.isSettings != true, let wv = selectedTab?.webView, let w = window else { return }
        let op = wv.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = wv.bounds
        op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
    }

    @objc func exportPDF(_ sender: Any?) {
        guard let t = selectedTab else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = DownloadManager.safeName((t.title.isEmpty ? String(localized: "Страница") : t.title) + ".pdf")
        p.allowedContentTypes = [.pdf]
        guard p.runModal() == .OK, let url = p.url else { return }
        t.webView.createPDF { [weak self] r in
            MainActor.assumeIsolated { Self.report(Result { try r.get().write(to: url) }, saved: url, in: self?.window) }
        }
    }

    /// Итог сохранения файла: «Сохранено · Показать в Finder» или ошибка с причиной — не молчим ни в том, ни в другом случае.
    static func report(_ result: Result<Void, any Error>, saved url: URL, in window: NSWindow?) {
        switch result {
        case .success: Toast.showSaved(String(localized: "Сохранено: \(url.lastPathComponent)"), files: [url], in: window)
        case .failure(let e): Toast.showError(String(localized: "Файл не сохранён"), details: ErrorWords.say(e, at: "сохранение файла"), in: window)
        }
    }

    @objc func sharePage(_ sender: Any?) {
        guard let u = selectedTab?.url, let view = popoverAnchor(sender as? NSView) else { return }
        guard OffProxy.allowed(.share, tab: selectedTab, window: window) else { return }
        NSSharingServicePicker(items: [u]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    @objc func fillPassword(_ sender: Any?) {
        guard let tab = selectedTab else { return }
        if ref.isPrivate { Toast.show("В частном окне пароли не хранятся", in: window); return }
        Task { @MainActor in await PasswordFill.fill(tab: tab, window: window) }
    }

    @objc func insertGeneratedPassword(_ sender: Any?) {
        guard let tab = selectedTab else { return }
        let pwd = PasswordStore.generate()
        let js = "const a=document.activeElement;const t=(a&&a.type==='password')?a:document.querySelector('input[autocomplete=new-password]')||document.querySelector('input[type=password]');if(!t)return 0;const all=t.form?Array.from(t.form.querySelectorAll('input[type=password]')):[t];const d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');let n=0;for(const i of all){if(i===t||/new|confirm|repeat|again|2/i.test((i.name||'')+(i.id||'')+(i.autocomplete||''))){d.set.call(i,p);i.dispatchEvent(new Event('input',{bubbles:true}));n++;}}return n;"
        Task { @MainActor in
            let n = (try? await tab.webView.callAsyncJavaScript(js, arguments: ["p": pwd], in: nil, contentWorld: .defaultClient)) as? Int ?? 0
            if n > 0 {
                NSPasteboard.general.putConcealed(pwd)
                Toast.show(verbatim: Self.generatedPasswordNote(ref: self.ref, host: tab.host), in: window)
            } else { Toast.show("На странице нет поля пароля", in: window) }
        }
    }

    /// Что сказать после вставки пароля. Сохранение не обещаем: его предложат после отправки формы, и то если
    /// предложения включены и сайт не в списке «Никогда».
    static func generatedPasswordNote(ref: ProfileRef, host: String?, app: BrowserApp = .shared) -> String {
        guard let pid = ref.profileID, !ref.isPrivate else {
            return String(localized: "Надёжный пароль вставлен и скопирован. В частном окне он не сохраняется.")
        }
        if !app.settings.offerSavePasswords || host.map({ app.passwords.isNeverSave(pid, host: $0) }) == true {
            return String(localized: "Надёжный пароль вставлен и скопирован. Сохранять пароли здесь выключено — запишите его сами.")
        }
        return String(localized: "Надёжный пароль вставлен и скопирован. После отправки формы Kaban предложит его сохранить.")
    }

    @objc func showPasswords(_ sender: Any?) { ControlCenter.show(.passwords(profile: ref.profileID)) }
    @objc func showMessengers(_ sender: Any?) {
        guard let pid = ref.profileID else { Toast.show("Мессенджеры работают в обычном профиле", in: window); return }
        MessengersWindow.show(profileID: pid)
    }

    /// Адрес страницы — без метки того, кто им поделился (`CleanLink`); с ⌥ и пунктом «…как есть» — буква в букву.
    @objc func copyPageURL(_ sender: Any?) { copyPageURL(asIs: CleanLink.asIs()) }
    @objc func copyPageURLAsIs(_ sender: Any?) { copyPageURL(asIs: true) }

    private func copyPageURL(asIs: Bool) {
        guard let u = selectedTab?.url else { return }
        let out = asIs ? u : CleanLink.clean(u)
        TabClipboard.board.clearContents()
        TabClipboard.board.setString(out.absoluteString, forType: .string)
        if out != u { Toast.show("Адрес скопирован без метки отправителя. С ⌥ — как есть.", in: window) }
    }

    @objc func openInSafari(_ sender: Any?) {
        guard let u = selectedTab?.url, u.scheme?.hasPrefix("http") == true else { return }
        guard OffProxy.allowed(.safari, tab: selectedTab, window: window) else { return }
        OffProxy.openInSafari(u)
    }

    @objc func openLinkInProfileFromMenu(_ sender: NSMenuItem) {
        guard let pid = sender.representedObject as? UUID, let link = selectedTab?.lastContextLink else { return }
        BrowserApp.shared.windows.open(urls: [CleanLink.shared(link)], in: .persistent(pid))
    }

    @objc func openPageInProfile(_ sender: NSMenuItem) {
        guard let pid = sender.representedObject as? UUID, let u = selectedTab?.url else { return }
        BrowserApp.shared.windows.open(urls: [CleanLink.shared(u)], in: .persistent(pid))
    }

    @objc func showSiteShield(_ sender: Any?) {
        // Из меню — от замка в адресной строке (как в Safari), из панели — от кнопки «Защита».
        let anchor: NSView = addressBar.lock.isHidden ? addressBar : addressBar.lock
        guard let view = (sender as? NSView) ?? Optional(anchor) else { return }
        SiteShield.show(for: self, relativeTo: view)
    }

    /// «Стереть данные этого сайта…» — сначала спрашиваем листом: удаление не отменить.
    @objc func clearSiteData(_ sender: Any?) { if let t = selectedTab { clearSiteData(of: t) } }

    func clearSiteData(of t: BrowserTab) {
        guard let host = t.host else { return }
        let name = SiteSettingsStore.normalizedHost(host)
        let a = Self.clearSiteDataAlert(host: name, profile: ref.isPrivate ? String(localized: "Частное окно") : ProfileNameMask.name(ref))
        a.whenConfirmed(in: window) { [weak self, weak t] in
            guard let self, let t else { return }
            SiteData.clear(host: host, ref: self.ref, store: t.context.store) { [weak self, weak t] in
                // Пока WebKit стирал, во вкладке могли уйти на другой сайт: чужую страницу не перезагружаем.
                if let t, Self.stillShows(t, site: name) { t.reload() }
                Toast.show("Данные сайта \(name) удалены в этом профиле", in: self?.window)
            }
        }
    }

    /// Вкладка жива и показывает тот же сайт, что в начале стирания.
    static func stillShows(_ t: BrowserTab, site name: String) -> Bool {
        !t.isClosed && t.host.map(SiteSettingsStore.normalizedHost) == name
    }

    /// Вопрос перед стиранием данных сайта (отдельно — для проверок).
    static func clearSiteDataAlert(host: String, profile: String) -> NSAlert {
        let a = NSAlert(String(localized: "Стереть данные сайта \(host)?"),
                        String(localized: "В профиле «\(profile)» удалятся куки, входы, кэш и история этого сайта. Вернуть их нельзя."),
                        buttons: [String(localized: "Стереть"), String(localized: "Отмена")], destructive: true)
        a.buttons[1].keyEquivalent = "\u{1b}"
        return a
    }

    @objc func toggleWebInspector(_ sender: Any?) {
        let s = BrowserApp.shared.settings
        s.developerMode.toggle()
        LivePages.applyInspector()
        if s.developerMode { Toast.show("Отладка включена: Safari → Разработка → этот Mac", in: window) } else { Toast.show("Отладка выключена", in: window) }
    }

    @objc func viewSource(_ sender: Any?) {
        guard let t = selectedTab else { return }
        t.webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] v, _ in
            MainActor.assumeIsolated {
                guard let html = v as? String else { return }
                SourceWindow.show(html: html, title: t.displayTitle, parent: self?.window)
            }
        }
    }

    // MARK: Профили

    @objc func newProfileWindow(_ sender: NSMenuItem) {
        guard let pid = sender.representedObject as? UUID else { return }
        BrowserApp.shared.windows.openWindow(profile: .persistent(pid), urls: [])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let ok = validateSplitItem(item) { return ok }
        if item.action == #selector(showMessengers(_:)) {   // остался только у тех, кто уже собрал мессенджеры в профиле
            item.isHidden = !MessengerStore.hasAny(ref.profileID)
            return !item.isHidden
        }
        switch item.action {
        case #selector(goBackAction(_:)): return selectedTab?.canGoBack ?? false
        case #selector(goForwardAction(_:)): return selectedTab?.canGoForward ?? false
        case #selector(reopenClosedTab(_:)): return BrowserApp.shared.windows.canReopenClosedTab(preferring: self)
        case #selector(togglePinTab(_:)):
            item.title = (selectedTab?.pinned ?? false) ? String(localized: "Открепить вкладку") : String(localized: "Закрепить вкладку"); return selectedTab != nil
        case #selector(toggleMuteTab(_:)):
            item.title = (selectedTab?.isMuted ?? false) ? String(localized: "Включить звук вкладки") : String(localized: "Выключить звук вкладки"); return selectedTab != nil
        case #selector(toggleBookmarksBar(_:)):
            item.title = BrowserApp.shared.settings.showBookmarksBar ? String(localized: "Скрыть панель избранного") : String(localized: "Показать панель избранного"); return true
        case #selector(toggleTabRail(_:)):
            let rail = sidebar.isEnabled && sidebar.state == .icons
            item.title = rail ? String(localized: "Развернуть вкладки") : String(localized: "Сжать вкладки до значков"); return true
        case #selector(setTabSidebarState(_:)):
            item.state = sidebar.isEnabled && (item.representedObject as? String) == sidebar.state.rawValue ? .on : .off; return true
        case #selector(setTabLayout(_:)):
            item.state = (item.representedObject as? String) == BrowserApp.shared.settings.tabLayout.shown.rawValue ? .on : .off; return true
        case #selector(toggleWebInspector(_:)):
            item.state = BrowserApp.shared.settings.developerMode ? .on : .off; return true
        case #selector(addBookmark(_:)), #selector(sharePage(_:)), #selector(openInSafari(_:)), #selector(clearSiteData(_:)),
             #selector(copyPageURL(_:)), #selector(copyPageURLAsIs(_:)), #selector(viewSource(_:)), #selector(exportPDF(_:)), #selector(toggleReader(_:)),
             #selector(savePageShot(_:)), #selector(copyPageShot(_:)):
            return selectedTab?.url != nil && !(selectedTab?.isStartPage ?? true)
        case #selector(translatePage(_:)):
            let on = selectedTab.map { PageTranslation.of($0).isOn } ?? false
            item.title = PageTranslation.title(on: on); return on || (selectedTab?.url != nil && !(selectedTab?.isStartPage ?? true))
        case #selector(toggleTabRecording(_:)):
            item.title = PageCaptureMenu.recordTitle(on: TabRecorder.shared.isOn); return TabRecorder.shared.isOn || selectedTab?.url != nil
        case #selector(saveWindowAsTabGroup(_:)): return !ref.isPrivate
        default: return true
        }
    }
}

extension BrowserWindowController {
    func navigateSpecial(_ input: String) -> Bool {
        if input.hasPrefix("kaban-tab:"), let id = UUID(uuidString: String(input.dropFirst(10))) {
            if let t = tabs.first(where: { $0.id == id }) { select(t) }
            return true
        }
        return false
    }
}

/// Раскладки вкладок, которые предлагаются человеку. «Компактная» с виду убрана: окно при ней выглядит так же,
/// как при «Раздельной». Значение в базе остаётся как есть и ничем не переписывается.
extension TabLayout {
    static var offered: [TabLayout] { [.separate, .both, .vertical] }
    /// Какой из предлагаемых пунктов отмечать для сохранённого значения.
    var shown: TabLayout { self == .compact ? .separate : self }
}

/// «Импорт закладок из HTML…» и «Экспорт закладок в HTML…» (меню «Файл»): из окна профиля — в его закладки,
/// из пульта — в закладки профиля, выбранного там (`ControlCenterMenus.bookmarksProfile`). `named` — имя профиля
/// для подписи в окне выбора файла: в пульте не видно, чьи это закладки, пока не написано.
@MainActor
enum BookmarkFiles {
    static func importHTML(profileID: UUID?, named name: String? = nil, window: NSWindow?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.html]
        let how = String(localized: "Выберите файл закладок (Safari: Файл → Экспорт → Закладки; Chrome/Arc: Менеджер закладок → Экспорт)")
        p.message = name.map { String(localized: "Закладки добавятся в профиль «\($0)».") + " " + how } ?? how
        guard p.runModal() == .OK, let url = p.url else { return }
        var encoding = String.Encoding.utf8
        guard let html = try? String(contentsOf: url, usedEncoding: &encoding) else {
            Toast.showError(String(localized: "Файл закладок не прочитан"), details: url.lastPathComponent, in: window); return
        }
        guard let n = try? BrowserApp.shared.bookmarks.importHTML(html, profileID: profileID) else {
            Toast.show("Закладки не сохранились. Проверьте свободное место на диске", in: window, isError: true); return
        }
        Toast.show(verbatim: importedText(n), in: window, isError: n == .init())
    }

    static func importedText(_ n: BookmarkStore.Imported) -> String {
        if n == .init() { return String(localized: "В этом файле закладок нет") }
        let text = String(localized: "Импортировано закладок: \(n.added)")
        return n.already == 0 ? text : text + ". " + String(localized: "Уже были: \(n.already)")
    }

    static func exportHTML(profileID: UUID?, named name: String? = nil) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Kaban Bookmarks.html"
        p.allowedContentTypes = [.html]
        if let name { p.message = String(localized: "Закладки профиля «\(name)»") }
        guard p.runModal() == .OK, let url = p.url else { return }
        // База не прочиталась — прежний файл не трогаем: пустой документ поверх исправной копии хуже ошибки.
        BrowserWindowController.report(Result { try BrowserApp.shared.bookmarks.exportHTML(profileID: profileID).write(to: url, atomically: true, encoding: .utf8) },
                                       saved: url, in: Toast.controlCenterWindow)
    }
}

// MARK: - Действия, которые уводят адрес страницы мимо прокси профиля

/// «Открыть страницу в Safari» и «Поделиться»: Safari и чужая программа откроют страницу без прокси профиля, и сайт
/// увидит настоящий адрес этого Mac. У профиля с прокси (и у частного окна с прокси) — сначала вопрос, кнопка
/// по умолчанию «Отмена». У профиля без прокси — без вопроса, как раньше: он и так ходит напрямую.
@MainActor
enum OffProxy {
    enum Action { case safari, share }

    struct Words: Equatable {
        var title: String, info: String, button: String
    }

    static func words(_ a: Action) -> Words {
        switch a {
        case .safari:
            Words(title: String(localized: "Открыть страницу в Safari без прокси?"),
                  info: String(localized: "Safari откроет страницу без прокси профиля, сайт увидит настоящий адрес этого Mac."),
                  button: String(localized: "Открыть в Safari"))
        case .share:
            Words(title: String(localized: "Поделиться адресом страницы?"),
                  info: String(localized: "Программа, которую вы выберете, может открыть страницу без прокси профиля — тогда сайт увидит настоящий адрес этого Mac."),
                  button: String(localized: "Поделиться"))
        }
    }

    /// Нужен ли вопрос: у страницы есть прокси (или её ворота закрыты — прокси был, но не отвечает или удалён).
    static func needsAsk(_ tab: BrowserTab?) -> Bool {
        guard let c = tab?.context else { return false }
        return c.proxy != nil || c.gate != nil
    }

    /// Сам вопрос. Подменяется в тестах; под XCTest без подмены окно не показывается, ответ — «Отмена».
    static var confirm: @MainActor (Words, NSWindow?) -> Bool = { w, _ in
        guard NSClassFromString("XCTestCase") == nil else { return false }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = w.title
        a.informativeText = w.info
        a.addButton(withTitle: String(localized: "Отмена"))   // первая кнопка — по умолчанию (Return)
        a.addButton(withTitle: w.button)
        return a.runModal() == .alertSecondButtonReturn
    }

    /// Можно ли выполнить действие: без прокси — да, с прокси — только после явного «да».
    static func allowed(_ a: Action, tab: BrowserTab?, window: NSWindow?) -> Bool {
        needsAsk(tab) ? confirm(words(a), window) : true
    }

    /// Открыть адрес в Safari. Подменяется в тестах.
    static var openInSafari: @MainActor (URL) -> Void = { u in
        guard NSClassFromString("XCTestCase") == nil else { return }
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            NSWorkspace.shared.open([u], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(u)
        }
    }
}
