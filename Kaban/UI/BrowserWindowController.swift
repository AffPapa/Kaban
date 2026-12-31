import AppKit
import WebKit

/// Окно браузера. Одно окно = один профиль (или частная сессия). Цвет и имя профиля видны в панели.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let ref: ProfileRef
    private(set) var tabs: [BrowserTab] = [] { didSet { if syncRole == .leader { SyncSession.shared.leaderTabsChanged() } } }
    private(set) var selectedIndex = -1
    var selectedTab: BrowserTab? { tabs.indices.contains(selectedIndex) ? tabs[selectedIndex] : nil }

    let tabStrip = TabStripView()
    let addressBar = AddressBar()
    let bookmarksBar = BookmarksBarView()
    /// Поиск по странице и вкладки списком слева строятся при первом показе: в обычном окне их не видно,
    /// а стоят они ~20 мс на каждое окно. `…IfBuilt` — посмотреть, не строя.
    private(set) var findBarIfBuilt: FindBarView?
    var findBar: FindBarView { findBarIfBuilt ?? buildFindBar() }
    private(set) var verticalTabsIfBuilt: VerticalTabsView?
    var verticalTabs: VerticalTabsView { verticalTabsIfBuilt ?? buildVerticalTabs() }
    /// Состояние левого меню вкладок (полное, значки, скрыто) и его всплытие; список строится только в раскладке «Вертикальные вкладки».
    private(set) lazy var sidebar = TabSidebar(controller: self)
    /// Место, которое левое меню отнимает у страницы (ноль, если раскладка другая или меню скрыто).
    var tabsListWidth: CGFloat { sidebar.width }
    /// Полоски под адресной строкой: «Сохранить пароль?», «Прокси сменил страну», «Добавлено в избранное».
    let infoBarStack = NSStackView()
    /// Тонкая полоска цвета профиля под панелью окна: по ней окно узнают раньше, чем прочитают имя.
    /// У «Личного» и частного окна её нет.
    let accentStrip = ProfileAccentView()
    let webContainer = NSView()
    /// Две страницы рядом (`UI/Split`). Пока половин нет, страница лежит прямо в `webContainer`.
    private(set) lazy var split = SplitPages(controller: self)
    let root = NSView()
    let stack = NSStackView()
    /// Колонка панели сайтов справа (`SidePanel`), полоса её значков (`SidePanelStrip`) и место, которое они занимают у страницы.
    var sidePanel: SidePanel?
    var sideStrip: SidePanelStrip?
    private(set) var stackTrailing: NSLayoutConstraint?
    private var toolbarCtl: BrowserToolbar!
    private var closingWithoutSave = false
    /// Метка закрытия этого окна (`WindowParking`).
    private let closeStamp = UUID()
    /// Про неотправленный текст уже спросили (`UnsentTextGuard`).
    private var textAsked = false
    /// Лист «Вход на сайт» открытой вкладки (nil — не показан).
    private(set) var loginSheet: SiteLoginSheet?
    private var profileObserver: Any?
    var syncRole: SyncRole = .none { didSet { updateChrome(); if oldValue != syncRole { split.syncRoleChanged(); layoutSidePanel() } } }

    var profile: Profile? { ref.profileID.flatMap { BrowserApp.shared.profiles.profile($0) } }

    init(ref: ProfileRef) {
        self.ref = ref
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.minSize = NSSize(width: 520, height: 360)
        w.titleVisibility = .hidden
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: w)
        w.delegate = self
        setupLayout()
        toolbarCtl = BrowserToolbar(controller: self)
        w.toolbar = toolbarCtl.toolbar
        BrowserLook.toolbarReady(toolbarCtl.toolbar)
        w.toolbarStyle = .unified
        toolbarCtl.windowResized(width: w.frame.width)
        updateChrome()
        profileObserver = NotificationCenter.default.addObserver(forName: .kabanProfilesChanged, object: nil, queue: .main) { [weak self] note in
            // Правка чужих профилей (в рассылке есть их номера, и нашего среди них нет) заголовок и плашку окна не меняет.
            let changed = note.userInfo?[ProfileStore.changedIDsKey] as? Set<UUID>
            MainActor.assumeIsolated {
                guard let self else { return }
                if let changed, let own = self.ref.profileID, !changed.contains(own) { return }
                self.updateWindowTitle(); self.refreshIdentity()
                self.refreshBookmarksBar()   // в профиле выключили «общие закладки» — панель открытого окна их больше не показывает
                self.updateHandoff()         // и «только через прокси»: адрес на другое устройство не предлагается
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayout() {
        guard let content = window?.contentView else { return }
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        infoBarStack.orientation = .vertical
        infoBarStack.spacing = 0
        infoBarStack.isHidden = true
        for v in [tabStrip, bookmarksBar, infoBarStack, webContainer] as [NSView] {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        webContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        tabStrip.fix(height: TabStripMetrics.stripHeight)
        bookmarksBar.fix(height: 26)

        root.place(stack, bottom: 0)
        let lead = stack.leadingAnchor.constraint(equalTo: root.leadingAnchor)   // место под вкладки слева — отступом
        let trail = stack.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        stackTrailing = trail
        let top = stack.topAnchor.constraint(equalTo: root.topAnchor)   // место под полоску цвета профиля — отступом
        NSLayoutConstraint.activate([lead, trail, top])
        root.place(accentStrip, top: 0, leading: 0, trailing: 0, height: AddressBarStyle.accentHeight)
        stackLeading = lead
        stackTop = top

        tabStrip.controller = self
        bookmarksBar.controller = self
        addressBar.controller = self
    }

    private var stackLeading: NSLayoutConstraint?
    private var stackTop: NSLayoutConstraint?

    /// Цвет профиля в окне: полоска под панелью и плашка в адресной строке — всё окно не красим.
    private func refreshIdentity() {
        addressBar.refreshChip()
        let color = WindowIdentity.of(ref).color
        accentStrip.color = color
        let inset: CGFloat = color == nil ? 0 : AddressBarStyle.accentHeight
        if stackTop?.constant != inset { stackTop?.constant = inset }
    }

    private func buildFindBar() -> FindBarView {
        let v = FindBarView()
        v.isHidden = true
        v.controller = self
        stack.insertArrangedSubview(v, at: stack.arrangedSubviews.firstIndex(of: webContainer) ?? stack.arrangedSubviews.count)
        v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        v.fix(height: 34)
        findBarIfBuilt = v
        return v
    }

    private func buildVerticalTabs() -> VerticalTabsView {
        let v = VerticalTabsView()
        v.isHidden = true
        v.controller = self
        v.install(in: root, above: nil)
        verticalTabsIfBuilt = v
        return v
    }

    /// Полосы под панелью (поиск, вопросы, избранное, полоса вкладок) и боковой список появляются и уходят плавно:
    /// страница не прыгает, а съезжает (как в Safari). Свойства меняются сразу, движется только картинка.
    func animateBars(_ changes: () -> Void) {
        guard Motion.allowed(in: window) else { changes(); return }
        Motion.run(Motion.bars, in: window) {
            changes()
            self.root.layoutSubtreeIfNeeded()
        }
    }

    /// Применить раскладку вкладок, панель закладок, цвет профиля.
    func updateChrome() {
        // Левое меню вкладок есть в раскладках «Сверху и слева» и «Только слева».
        let vertical = sidebar.isEnabled
        sidebar.settle(vertical: vertical)   // состояние меню — до расчёта отступа страницы и до решения о полосе
        // Полоса вкладок сверху есть всегда; её заменяет только показанное левое меню при «Только слева» (`hidesStrip`).
        // Одна вкладка тоже стоит полосой (N7: «пусть табы будут всегда»); прежнее «как в Safari» — выключатель
        // «Прятать полосу при одной вкладке» в «Настройки → Вид».
        let hideStrip = sidebar.hidesStrip || (tabs.count <= 1 && BrowserApp.shared.settings.hideLoneTabStrip)
        let sideWidth: CGFloat = tabsListWidth
        if stackLeading?.constant != sideWidth || tabStrip.isHidden != hideStrip || sidebar.needsLayout(vertical: vertical) {
            animateBars {
                sidebar.apply(vertical: vertical, animated: true)
                stackLeading?.constant = sideWidth
                tabStrip.isHidden = hideStrip
            }
        }
        refreshBookmarksBar()
        layoutSidePanel()
        updateWindowTitle()
        refreshIdentity()
        let tint: NSColor? = ref.isPrivate ? NSColor(white: 0.18, alpha: 1) : nil
        window?.appearance = ref.isPrivate ? NSAppearance(named: .darkAqua) : nil
        window?.backgroundColor = tint ?? .windowBackgroundColor
        toolbarCtl?.refresh()
        tabStrip.reload()
        verticalTabsIfBuilt?.reload()
    }

    /// Сменилась только выбранная вкладка (набор вкладок тот же): полосу не пересобираем — обновляются две вкладки.
    private func selectionChanged() {
        updateWindowTitle()
        toolbarCtl?.refresh()
        tabStrip.selectionChanged()
        verticalTabsIfBuilt?.selectionChanged()
    }

    /// Панель избранного: включена в настройках и в «Избранном» что-то есть. Пустую не показываем.
    func refreshBookmarksBar() {
        guard BrowserApp.shared.settings.showBookmarksBar else {   // панель выключена — закладки не читаем вовсе
            if !bookmarksBar.isHidden { animateBars { bookmarksBar.isHidden = true } }
            return
        }
        let content = bookmarksBar.favoritesContent()
        let show = bookmarksBar.hasContent(content)
        if bookmarksBar.isHidden == show { animateBars { bookmarksBar.isHidden = !show } }
        bookmarksBar.reload(content)
    }

    /// Подпись окна: «Страница — Профиль». Заголовок скрыт, но виден в меню «Окно», Mission Control и при ⌘`.
    static func windowTitle(page: String?, ref: ProfileRef) -> String {
        let who = ref.isPrivate ? String(localized: "Частное окно") : ProfileNameMask.name(ref)
        let p = (page?.isEmpty == false) ? page! : "Kaban"
        return "\(p) — \(who)"
    }

    func updateWindowTitle() {
        let t = Self.windowTitle(page: selectedTab?.displayTitle, ref: ref)
        if window?.title != t { window?.title = t }
    }

    /// Пульт Kaban на профиле этого окна (кнопка в панели, ⇧⌘P).
    @objc func showControlCenter(_ sender: Any?) {
        ControlCenter.show(.profiles(select: ref.profileID))
    }

    // MARK: - Вкладки

    @discardableResult
    func newTab(url: URL?, select: Bool, configuration: WKWebViewConfiguration? = nil, after current: BrowserTab? = nil, background: Bool = false, byUser: Bool = false) -> BrowserTab {
        let ctx = BrowserApp.shared.makeContext(ref)
        let tab = BrowserTab(context: ctx, configuration: configuration)
        tab.owner = self
        let index: Int
        if let current, let i = tabs.firstIndex(where: { $0 === current }) {
            var j = i + 1
            while j < tabs.count, tabs[j].pinned { j += 1 }
            index = j
        } else {
            index = tabs.count
        }
        tabs.insert(tab, at: index)
        if configuration == nil {
            if let url { tab.load(url, byUser: byUser) } else { tab.load(URL(string: "kaban://start")!) }
        }
        if index <= selectedIndex { selectedIndex += 1 }   // до показа: «прежняя» вкладка — та, что была выбрана, а не новая
        if select && !background { show(index: index, tabsChanged: true) } else { updateChrome() }
        if url == nil && configuration == nil && select {
            // К отложенному вызову вкладку могли превратить в копию страницы, унести в другое окно, закрыть или увести
            // выбор на «Настройки» (там ⌘L открывает ещё одну вкладку): фокус — только своей пустой выбранной вкладке.
            Task { @MainActor [weak self, weak tab] in
                guard let self, let tab, !tab.isClosed, tab.isStartPage, self.selectedTab === tab else { return }
                self.focusAddressBar(nil)
            }
        }
        return tab
    }

    func restoreTab(_ s: TabSnapshot, at index: Int?, select: Bool) {
        let i = insertRestored(s, at: index, lazy: !select)
        // Вставили перед выбранной — указатель выбора сдвигается до показа: иначе «прежней» считалась бы сама возвращённая
        // вкладка, и недописанный адрес соседки остался бы в строке (и ушёл бы по Вводу в чужую вкладку).
        if i <= selectedIndex { selectedIndex += 1 }
        if select { show(index: i, tabsChanged: true) } else { updateChrome() }
    }

    /// Восстановление окна целиком: вкладки встают без WKWebView (он появится при первом показе), окно обновляется один раз.
    func restoreTabs(_ snaps: [TabSnapshot], selected: Int, split halves: SplitSnapshot? = nil) {
        guard !snaps.isEmpty else { return }
        let first = tabs.count
        for s in snaps { insertRestored(s, at: nil, lazy: true) }
        split.restore(halves, tabs: Array(tabs[first...]))
        show(index: min(max(selected, 0), tabs.count - 1), tabsChanged: true)
        ProfileSites.shared.restored(self)
    }

    @discardableResult
    private func insertRestored(_ s: TabSnapshot, at index: Int?, lazy: Bool) -> Int {
        let tab = BrowserTab(context: BrowserApp.shared.makeContext(ref))
        tab.owner = self
        tab.pinned = s.pinned
        tab.groupID = s.groupID
        tab.customName = s.name
        // Прежнее место могло оказаться по другую сторону границы закреплённых (с тех пор закрепили другую вкладку).
        let i = TabDropPlan.fit(min(index ?? tabs.count, tabs.count), pinned: tab.pinned, pinnedOthers: tabs.filter(\.pinned).count)
        tabs.insert(tab, at: i)
        tab.restore(state: s.state, url: s.url, title: s.title, lazy: lazy)
        return i
    }

    func select(index: Int) { show(index: index, tabsChanged: false) }
    /// Выбрать вкладку, не уводя клавиатуру со списка вкладок: стрелками в левом меню можно идти дальше.
    func select(index: Int, takesFocus: Bool) { show(index: index, tabsChanged: false, takesFocus: takesFocus) }

    /// Вкладка «Настройки» — одна на окно: есть — переключаемся, нет — заводим рядом с текущей (`BrowserWindowController+Settings`).
    @discardableResult
    func openSettingsTab(_ section: SettingsTab?, row: SettingsRow?) -> BrowserTab {
        let tab: BrowserTab
        if let have = tabs.first(where: \.isSettings) {
            tab = have
            select(have)
        } else {
            tab = BrowserTab(context: BrowserApp.shared.makeContext(ref), kind: .settings)
            tab.owner = self
            var at = selectedIndex + 1
            while tabs.indices.contains(at), tabs[at].pinned { at += 1 }
            tabs.insert(tab, at: min(max(at, 0), tabs.count))
            show(index: tabs.firstIndex { $0 === tab } ?? tabs.count - 1, tabsChanged: true)
        }
        SettingsPageModel.shared.go(section, row: row)
        return tab
    }

    /// `tabsChanged` — вкладку добавили, убрали или вернули: тогда окно обновляется целиком, иначе — только выбор.
    /// `takesFocus` = false — клавиатура уже у этой страницы (или остаётся где была): фокус не переставляем.
    func show(index: Int, tabsChanged: Bool, takesFocus: Bool = true) {
        guard tabs.indices.contains(index) else { return }
        // Другая вкладка — правка адреса прежней заканчивается: строка покажет адрес новой (как в Safari).
        let previous = selectedTab
        if previous !== tabs[index] { addressBar.tabWillSwitch(from: previous) }
        let tab = tabs[index]
        // Та же вкладка, и её страница в полноэкранном режиме элемента (видео на весь экран): WebKit унёс WKWebView
        // в своё окно и оставил здесь заглушку. Тронуть их (соседнюю вкладку закрыли, открыли фоновую) — выбить видео
        // из полного экрана. Область страницы не перестраиваем.
        let keepsPage = (previous === tab || split.shows(tab)) && Self.isInElementFullscreen(tab)
        let beside = split.willShow(tab)
        if !keepsPage, !beside { split.unmount(); webContainer.subviews.forEach { $0.removeFromSuperview() } }   // прошлая вкладка и режим чтения
        selectedIndex = index
        if syncRole == .leader { Task { @MainActor in SyncSession.shared.leaderTabChanged() } }
        if previous !== tab { ScenarioRecorder.shared.tabShown(tab, in: self) }
        tab.lastActive = Date()
        UnreadCenter.shared.clearNotifications(tabID: tab.id)   // на вкладку посмотрели — «Входящие» и значки обновляются сразу
        SleepWatch.shared.humanCame(to: tab)
        tab.wake()
        let wv: KabanWebView? = tab.isSettings ? nil : tab.webView   // у спящей и ещё не показанной вкладки WKWebView появляется здесь
        if beside { split.mount() } else if keepsPage { split.keepOnly(tab) } else if let wv { webContainer.fill(with: wv, below: true) } else { webContainer.fill(with: settingsView(of: tab)); SettingsLive.shared.changed() }
        if !keepsPage, takesFocus, !addressBar.isEditing, let wv, wv.window === window { window?.makeFirstResponder(wv) }
        refreshQuestionOverlay()
        infoBarsChanged()
        findBarIfBuilt?.tabChanged()
        addressBar.update(from: tab)
        if previous !== tab, takesFocus { addressBar.restoreDraft(for: tab) }
        if tabsChanged { updateChrome() } else { selectionChanged() }
        if previous !== tab { updateHandoff() }   // уже загруженная вкладка события «изменилась» не даст: Handoff предлагал бы прежнюю страницу
        SyncSession.shared.windowLayoutChanged()
    }

    /// Страница вкладки сейчас в полноэкранном режиме элемента (или входит в него / выходит).
    static func isInElementFullscreen(_ tab: BrowserTab) -> Bool {
        tab.webViewIfLoaded.map { $0.fullscreenState != .notInFullscreen } ?? false
    }

    /// Место страницы вкладки: её половина или вся область страницы. nil — вкладки сейчас нет на экране.
    /// Всё, что ложится поверх страницы, спрашивает место здесь — так оно не попадёт на соседнюю половину.
    func pageArea(for tab: BrowserTab) -> NSView? {
        split.area(of: tab) ?? (tab === selectedTab && split.view == nil ? webContainer : nil)
    }

    /// Вкладка на виду: выбранная или вторая половина.
    func isShowing(_ tab: BrowserTab) -> Bool { tab === selectedTab || split.shows(tab) }

    /// Клавиатура перешла в другую половину сама — рабочей становится она, фокус не трогаем.
    func focusHalf(_ tab: BrowserTab) {
        if let i = tabs.firstIndex(where: { $0 === tab }) { show(index: i, tabsChanged: false, takesFocus: false) }
    }

    /// Состав половин сменился: переложить страницы и выбрать вкладку.
    func relayout(select tab: BrowserTab) {
        if let i = tabs.firstIndex(where: { $0 === tab }) { show(index: i, tabsChanged: true) }
    }

    func select(_ tab: BrowserTab) { if let i = tabs.firstIndex(where: { $0 === tab }) { select(index: i) } }

    func close(_ tab: BrowserTab) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        BrowserApp.shared.windows.rememberClosed(tab, index: i)
        discard(tab)
    }

    /// Закрыть вкладку без следа в «Недавно закрытых».
    func discard(_ tab: BrowserTab) { remove(tab) { tab.close() } }

    /// Вкладка пришла из другого окна этого же профиля вместе со своей страницей (`move`).
    func adopt(_ tab: BrowserTab) {
        tab.owner = self
        let i = tab.pinned ? tabs.prefix(while: \.pinned).count : tabs.count
        tabs.insert(tab, at: i)
        if i <= selectedIndex { selectedIndex += 1 }
        show(index: i, tabsChanged: true)
    }

    /// Убрать вкладку из окна; `release` решает её судьбу. Последняя ушла — окно закрывается.
    func remove(_ tab: BrowserTab, release: () -> Void = {}) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        // Закрыли половину — остаётся вторая; закрыли окно входа, открытое из половины, — возвращаемся в неё.
        let wasHalf = split.shows(tab)
        let next = wasHalf ? split.partner(of: tab) : tab.openerTab.flatMap { split.contains($0) ? $0 : nil }
        split.tabClosed(tab)
        release()
        tabs.remove(at: i)
        if tabs.isEmpty {
            selectedIndex = -1
            window?.close()
            return
        }
        if i == selectedIndex {
            selectedIndex = -1
            show(index: next.flatMap { n in tabs.firstIndex { $0 === n } } ?? min(i, tabs.count - 1), tabsChanged: true)
        } else {
            if i < selectedIndex { selectedIndex -= 1 }
            if wasHalf {
                let typing = window?.firstResponder is NSText   // адрес или поиск по странице — курсор не отбираем
                show(index: selectedIndex, tabsChanged: true, takesFocus: !typing)
                return
            }
            updateChrome()
            infoBarsChanged()
        }
    }

    // MARK: - Вопросы сайтов: внутри своей вкладки

    /// Вопрос открытой вкладки — поверх её страницы; вопрос фоновой ждёт, пока вкладку откроют (на ней отметка).
    /// «Вход на сайт» — листом окна, а не карточкой в области страницы (см. `SiteLoginSheet`).
    /// Вопрос второй половины встаёт поверх её же страницы и клавиш не забирает; лист входа ждёт, пока в неё перейдут.
    func refreshQuestionOverlay() {
        if let other = split.otherShown, let area = pageArea(for: other) { placeCard(of: other, in: area, focused: false) }
        split.refresh()
        let area = selectedTab.flatMap(pageArea) ?? webContainer
        let shown = area.subviews.compactMap { $0 as? TabQuestionView }
        guard let tab = selectedTab, let q = tab.pendingQuestion else {
            shown.forEach { $0.removeFromSuperview() }
            closeLoginSheet()
            // Ответили — клавиши снова у страницы.
            if !shown.isEmpty, !addressBar.isEditing, let wv = selectedTab?.webViewIfLoaded { window?.makeFirstResponder(wv) }
            return
        }
        if q.question.input == .login {
            shown.forEach { $0.removeFromSuperview() }
            guard loginSheet?.questionID != q.id else { return }
            closeLoginSheet()
            guard let window else { return }
            let sheet = SiteLoginSheet(questionID: q.id, question: q.question)
            loginSheet = sheet
            sheet.begin(in: window) { [weak self, weak tab] a in
                if self?.loginSheet === sheet { self?.loginSheet = nil }
                guard let tab, tab.pendingQuestion?.id == sheet.questionID else { return }
                tab.answerQuestion(a)
            }
            return
        }
        closeLoginSheet()
        placeCard(of: tab, in: area, focused: true)
    }

    /// Карточка вопроса вкладки — в её месте страницы. Клавиши она берёт, только если вкладка рабочая.
    private func placeCard(of tab: BrowserTab, in area: NSView, focused: Bool) {
        let shown = area.subviews.compactMap { $0 as? TabQuestionView }
        guard let q = tab.pendingQuestion, q.question.input != .login else { shown.forEach { $0.removeFromSuperview() }; return }
        if let v = shown.first, v.questionID == q.id, shown.count == 1 {
            v.takesKeys = focused
            // Перешли в половину, где вопрос уже ждал: клавиатура у страницы под ним — отдаём вопросу.
            if focused, split.isShown, let w = window, w.firstResponder === tab.webViewIfLoaded { v.focus() }
            return
        }
        shown.forEach { $0.removeFromSuperview() }
        let v = TabQuestionView(question: q.question) { [weak tab] a in tab?.answerQuestion(a) }
        v.takesKeys = focused
        area.fill(with: v)
        v.questionID = q.id
        if focused, !addressBar.isEditing { v.focus() }
    }

    private func closeLoginSheet() {
        guard let s = loginSheet else { return }
        loginSheet = nil
        s.dismiss()
    }

    /// Вопрос, показанный сейчас поверх страницы (для проверок).
    var questionOverlay: TabQuestionView? { selectedTab.flatMap(questionOverlay(of:)) }
    func questionOverlay(of tab: BrowserTab) -> TabQuestionView? { pageArea(for: tab)?.subviews.compactMap { $0 as? TabQuestionView }.first }

    func move(tab: BrowserTab, to newIndex: Int) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        let sel = selectedTab
        tabs.remove(at: i)
        tabs.insert(tab, at: max(0, min(newIndex, tabs.count)))
        selectedIndex = sel.flatMap { s in tabs.firstIndex { $0 === s } } ?? 0
        updateChrome()
        if tab.pinned { ProfileSites.shared.reordered(self) }
    }

    func togglePin(_ tab: BrowserTab) {
        guard !tab.isSettings else { AppFocus.beep(); return }   // настройки общие для профилей: закреплять нечего
        tab.pinned.toggle()
        // Закреплённые — слева.
        let pinned = tabs.filter(\.pinned), others = tabs.filter { !$0.pinned }
        let sel = selectedTab
        tabs = pinned + others
        selectedIndex = sel.flatMap { s in tabs.firstIndex { $0 === s } } ?? 0
        updateChrome()
        ProfileSites.shared.pinChanged(tab)   // закреплённый сайт — за профилем, а не за окном
    }

    func snapshot() -> WindowSnapshot {
        // «Настройки» в сеанс не пишутся: человек открывает их сам (⌘,), а выбранной после восстановления станет соседняя вкладка.
        let kept = tabs.filter { !$0.isSettings }
        let before = tabs.prefix(max(selectedIndex, 0)).filter { !$0.isSettings }.count
        return WindowSnapshot(ref: ref, frame: window?.frame,
                       tabs: kept.map(\.snapshot),
                       selected: min(before, max(kept.count - 1, 0)), split: split.snapshot())
    }

    func refreshToolbar() { toolbarCtl?.refresh() }

    func closeWithoutSaving() {
        closingWithoutSave = true
        window?.close()
    }

    // MARK: - Навигация

    /// false — адрес не принят, набранное остаётся в поле (`AddressBar.commit`).
    @discardableResult
    func navigate(input: String) -> Bool {
        if navigateSpecial(input) { return true }
        // Адрес «data:…» и строку прокси с паролем поисковику не отдаём — говорим об этом строкой, набранное остаётся в поле.
        if let refusal = AddressParser.refusal(input) { Toast.show(verbatim: refusal, in: window); return false }
        guard let tab = selectedTab.flatMap({ $0.isSettings ? nil : $0 }) ?? Optional(newTab(url: nil, select: true)) else { return true }
        tab.load(input: input)
        window?.makeFirstResponder(tab.webView)
        return true
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        if let w = window { toolbarCtl?.windowResized(width: w.frame.width) }
        layoutSidePanel()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        BrowserApp.shared.windows.windowBecameKey(self)
        toolbarCtl?.refresh()
        selectedTab?.lastActive = Date()
        if let tab = selectedTab { UnreadCenter.shared.clearNotifications(tabID: tab.id) }
        updateHandoff()
    }

    /// Handoff: текущая страница доступна на iPhone. Кроме частных окон и профилей «только через прокси»: на другом
    /// устройстве тот же адрес открылся бы без прокси.
    func updateHandoff() {
        guard !ref.isPrivate, ref.profileID.flatMap({ BrowserApp.shared.profiles.profile($0) })?.proxyOnly == false,
              let u = selectedTab?.url, u.scheme?.hasPrefix("http") == true else {
            userActivity?.invalidate(); userActivity = nil; return
        }
        if userActivity == nil { userActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb) }
        userActivity?.webpageURL = u
        userActivity?.title = selectedTab?.title
        if window?.isKeyWindow == true { userActivity?.becomeCurrent() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !closingWithoutSave, !textAsked, !BrowserApp.shared.isTerminating, UnsentTextGuard.holds(self, close: { [weak self] in
            guard let self, let window = self.window else { return }
            self.textAsked = true
            if self.windowShouldClose(window) { window.close() }
        }) { return false }
        // Не последнее окно профиля возвращает ⇧⌘T и с одной вкладкой: последнее вернётся целиком вместе с профилем
        // (`park`), а этому больше неоткуда. Частное окно закрытое вместе с окном не запоминает (`rememberClosed`).
        let hasSibling = BrowserApp.shared.windows.controllers.contains { $0 !== self && $0.ref == ref }
        if !closingWithoutSave, tabs.count > 1 || (hasSibling && !tabs.isEmpty), !BrowserApp.shared.isTerminating {
            // Как Safari: молча закрываем, но запоминаем вкладки для ⇧⌘T.
            for (i, t) in tabs.enumerated() where t.pinnedURL == nil { BrowserApp.shared.windows.rememberClosed(t, index: i, stamp: closeStamp) }   // закреплённые вернутся сами
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        let windows = BrowserApp.shared.windows
        if !closingWithoutSave, !BrowserApp.shared.isTerminating, windows.controllers.filter({ $0.ref == ref }).count == 1 {
            windows.park([snapshot()], stamp: closeStamp)   // последнее окно профиля — вкладки вернутся вместе с ним
        }
        if let profileObserver { NotificationCenter.default.removeObserver(profileObserver); self.profileObserver = nil }
        closeSidePanel()
        split.tearDown()
        verticalTabsIfBuilt?.windowClosed()   // контекстное меню полосы держало бы вкладки закрытого окна
        TabRecency.shared.windowClosed(self)
        tabs.forEach { $0.close() }
        tabs.removeAll()
        SyncSession.shared.windowClosed(self)
        ScenarioRecorder.shared.windowClosed(self)
        BrowserApp.shared.windows.windowClosed(self)
    }
}

// MARK: - Владелец вкладок

extension BrowserWindowController: BrowserTabOwner {
    func tab(_ tab: BrowserTab, blockedPopupTo url: URL?) {
        guard tab === selectedTab else { return }
        if let h = url?.host { Toast.show("Всплывающее окно заблокировано: \(h)", in: window) } else { Toast.show("Всплывающее окно заблокировано", in: window) }
    }

    func tabDidChange(_ tab: BrowserTab) {
        if isShowing(tab), let wv = tab.webViewIfLoaded, wv.superview == nil, !Self.isInElementFullscreen(tab), let area = pageArea(for: tab) {
            // Открытую вкладку разбудили не переключением («Обновить» на спящей): её новый WKWebView — в окно.
            // Только «ничей» WKWebView: в полноэкранном режиме элемента он в окне WebKit, у окна видео — в его окне;
            // забрать его оттуда на каждое изменение заголовка или хода загрузки — выбить видео из полного экрана.
            area.fill(with: wv, below: true)
        }
        if tab === selectedTab {
            addressBar.update(from: tab)
            updateWindowTitle()
            toolbarCtl?.refresh()
            updateHandoff()
        }
        split.tabChanged(tab)
        tabStrip.update(tab)
        verticalTabsIfBuilt?.update(tab)
    }

    func tab(_ tab: BrowserTab, openNewTabWith configuration: WKWebViewConfiguration?, request: URLRequest?, background: Bool) -> BrowserTab? {
        // Ворота прокси закрыты: связанную со страницей вкладку WebKit создать нельзя (её переход отменится, а адрес
        // потеряется). Адрес открывается обычной вкладкой за воротами и подождёт прокси там (как в панели сайтов).
        if configuration != nil, tab.context.gate != nil {
            if let u = request?.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                _ = newTab(url: u, select: !background, after: tab, background: background)
            }
            return nil
        }
        if !background, split.takesLinks(from: tab) {
            let new = newTab(url: request?.url, select: false, configuration: configuration, after: tab)
            split.open(new, beside: tab, focus: new)
            return new
        }
        if let configuration {
            return newTab(url: nil, select: true, configuration: configuration, after: tab)
        }
        return newTab(url: request?.url, select: !background, after: tab, background: background)
    }

    func tabRequestsClose(_ tab: BrowserTab) { if !tab.pinned { close(tab) } }   // закреплённую ни сайт, ни случайный щелчок не закрывают

    func tab(_ tab: BrowserTab, didStartDownload download: WKDownload) {
        BrowserApp.shared.downloads.add(download, profileName: BrowserApp.shared.profileName(ref), ref: ref)
    }

    func tabDidCommitNavigation(_ tab: BrowserTab) {
        ReaderMode.close(tab: tab, in: self)   // новая страница — режим чтения прежней статьи снимается
        if tab === selectedTab { findBarIfBuilt?.tabChanged() }
        if syncRole == .leader { SyncSession.shared.leaderCommitted(tab) }
    }

    func tabWindow(_ tab: BrowserTab) -> NSWindow? { window }

    func tabQuestionsChanged(_ tab: BrowserTab) {
        if isShowing(tab) { refreshQuestionOverlay() }
        tabStrip.update(tab)
        verticalTabsIfBuilt?.update(tab)
    }
}
