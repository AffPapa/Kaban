import AppKit

/// Панель инструментов окна: как в Safari — назад/вперёд слева, адресная строка по центру, справа поделиться/вкладки.
@MainActor
final class BrowserToolbar: NSObject, NSToolbarDelegate {
    let toolbar: NSToolbar
    weak var controller: BrowserWindowController?
    private let nav = NSSegmentedControl()
    private var reloadButton: NSButton!
    private var downloadsButton: DownloadsToolbarButton!
    private var shieldButton: NSButton!
    private var progressTimer: Timer?
    /// Загрузки показаны, даже если их ещё не было (⌥⌘L) — до конца запуска.
    private var downloadsRevealed = false

    static let navID = NSToolbarItem.Identifier("kaban.nav")
    static let addressID = NSToolbarItem.Identifier("kaban.address")
    static let reloadID = NSToolbarItem.Identifier("kaban.reload")
    static let shareID = NSToolbarItem.Identifier("kaban.share")
    static let newTabID = NSToolbarItem.Identifier("kaban.newtab")
    static let overviewID = NSToolbarItem.Identifier("kaban.overview")
    static let downloadsID = NSToolbarItem.Identifier("kaban.downloads")
    static let sidebarID = NSToolbarItem.Identifier("kaban.sidebar")
    static let shieldID = NSToolbarItem.Identifier("kaban.shield")
    static let controlCenterID = NSToolbarItem.Identifier("kaban.controlcenter")
    /// «Панель сайтов»: показать и скрыть полосу значков справа (⌃⌘S) — зеркало «Боковой панели вкладок» слева.
    static let sidePanelID = NSToolbarItem.Identifier("kaban.sidepanel")
    /// Шестерёнка: вкладка «Настройки» (⌘,). Стоит справа рядом с пультом — оба открывают «настройку и управление».
    static let settingsID = NSToolbarItem.Identifier("kaban.settings")
    /// Прежняя кнопка «Telegram» («Мессенджер рядом»). В строке её больше нет (KK27): Telegram открывают значком
    /// панели сайтов, ⌃⌘M и пунктом меню. Номер остался только для переноса сохранённой расстановки (`migrateSaved`).
    static let messengerID = NSToolbarItem.Identifier("kaban.messenger")

    // Кнопки, которых нет в наборе по умолчанию: человек ставит их сам («Вид» → «Настроить панель инструментов…»).
    static let homeID = NSToolbarItem.Identifier("kaban.home")
    static let bookmarksID = NSToolbarItem.Identifier("kaban.bookmarks")
    static let historyID = NSToolbarItem.Identifier("kaban.history")
    static let passwordsID = NSToolbarItem.Identifier("kaban.passwords")
    static let pageShotID = NSToolbarItem.Identifier("kaban.pageshot")
    static let translateID = NSToolbarItem.Identifier("kaban.translate")
    static let quickRepliesID = NSToolbarItem.Identifier("kaban.quickreplies")

    /// Значок пульта — один во всём приложении (панель, меню профиля, палитра, приветствие).
    static let controlCenterSymbol = "person.crop.rectangle.stack"

    /// Самое узкое окно: адресная строка сжимается до этой ширины, дальше кнопки уходят в «»».
    static let addressMinWidth: CGFloat = 220
    /// В окне средней ширины строка не уже этой: пусть лучше «Поделиться» и «Защита» уйдут в «»»,
    /// чем адрес обрежется до пары букв.
    static let addressComfortWidth: CGFloat = 280
    /// Желаемая ширина адресной строки в широком окне (как в Safari).
    static let addressPreferredWidth: CGFloat = 620
    /// Уже этой ширины окна адресная строка не держится строго по центру — место нужнее кнопкам.
    static let centeringMinWindowWidth: CGFloat = 1000

    /// Порядок ухода в «»» в узком окне (меньше — раньше): «Поделиться» и «Защита» первыми,
    /// затем «+», «Обзор», «Загрузки», «Боковая панель», потом «Пульт»; «Назад/Вперёд» и «Обновить» — последними,
    /// адресная строка (с плашкой профиля) не уходит никогда.
    static func visibilityPriority(_ id: NSToolbarItem.Identifier) -> NSToolbarItem.VisibilityPriority {
        switch id {
        case addressID: .user
        case navID, reloadID: .high
        case controlCenterID: NSToolbarItem.VisibilityPriority(rawValue: 900)
        case shareID, shieldID, homeID, bookmarksID, historyID, passwordsID, pageShotID, translateID, quickRepliesID: .low
        default: .standard
        }
    }

    init(controller: BrowserWindowController) {
        self.controller = controller
        // Номер в имени меняется вместе с набором по умолчанию: иначе сохранённое расположение оставит прежний порядок.
        Self.migrateSaved()
        Self.addSettingsButton()
        toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.centeredItemIdentifiers = [Self.addressID]
    }

    /// Наименьшая ширина адресной строки для окна такой ширины: 40 % окна, от addressMinWidth до addressComfortWidth.
    static func addressMinWidth(forWindowWidth w: CGFloat) -> CGFloat {
        max(addressMinWidth, min(addressComfortWidth, (w * 0.4).rounded()))
    }

    private var addressMinConstraint: NSLayoutConstraint?
    private var lastWindowWidth: CGFloat = 1280

    /// Окно сменило ширину: строго по центру адрес стоит только в широком окне (в узком центровка
    /// съедает место у кнопок), наименьшая ширина строки растёт вместе с окном.
    func windowResized(width: CGFloat) {
        lastWindowWidth = width
        let want: Set<NSToolbarItem.Identifier> = width >= Self.centeringMinWindowWidth ? [Self.addressID] : []
        if toolbar.centeredItemIdentifiers != want { toolbar.centeredItemIdentifiers = want }
        let m = Self.addressMinWidth(forWindowWidth: width)
        if let c = addressMinConstraint, c.constant != m { c.constant = m }
    }

    static let toolbarIdentifier = "KabanBrowserToolbar.v5"

    /// Расстановка кнопок, которую человек сохранил до KK27: на месте кнопки «Telegram» встаёт «Панель сайтов»
    /// (а если она там уже есть — место просто закрывается). Остальное — как человек расставил; номер набора тот же.
    /// Без этого macOS спросила бы у нас кнопку, которой больше нет.
    static func migrateSaved(_ defaults: UserDefaults = .standard) {
        let key = "NSToolbar Configuration " + toolbarIdentifier
        guard var cfg = defaults.dictionary(forKey: key) else { return }
        var changed = false
        // Расставленное человеком и «набор по умолчанию на момент сохранения» (macOS его хранит рядом и по нему
        // просит кнопки при «вернуть как было»): в обоих кнопка «Telegram» меняется на панель, а неизвестные номера
        // (из другой сборки, из набора, которого уже нет) уходят — иначе macOS спросит кнопку, которой нет.
        for field in ["TB Item Identifiers", "TB Default Item Identifiers"] {
            guard let ids = cfg[field] as? [String] else { continue }
            let fixed = migrated(ids).filter(isKnown)
            if fixed != ids { cfg[field] = fixed; changed = true }
        }
        if changed { defaults.set(cfg, forKey: key) }
    }

    /// Все номера кнопок этой сборки и системные («NSToolbar…» — пробелы, разделители).
    static var knownIdentifiers: Set<String> {
        Set((defaultIdentifiers + [shareID, shieldID, messengerID, settingsID, homeID, bookmarksID, historyID, passwordsID, pageShotID, translateID, quickRepliesID]).map(\.rawValue))
    }

    static func isKnown(_ id: String) -> Bool { id.hasPrefix("NSToolbar") || knownIdentifiers.contains(id) }

    static let settingsButtonAddedKey = "toolbar.settingsButtonAdded"

    /// Расстановка, сохранённая до вкладки «Настройки»: шестерёнка встаёт после пульта один раз. Убрал её человек потом — не возвращается.
    static func addSettingsButton(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: settingsButtonAddedKey) else { return }
        defaults.set(true, forKey: settingsButtonAddedKey)
        let key = "NSToolbar Configuration " + toolbarIdentifier
        guard var cfg = defaults.dictionary(forKey: key), let ids = cfg["TB Item Identifiers"] as? [String] else { return }
        cfg["TB Item Identifiers"] = withSettings(ids)
        defaults.set(cfg, forKey: key)
    }

    static func withSettings(_ ids: [String]) -> [String] {
        guard !ids.contains(settingsID.rawValue) else { return ids }
        var out = ids
        out.insert(settingsID.rawValue, at: (ids.firstIndex(of: controlCenterID.rawValue) ?? ids.indices.last ?? -1) + 1)
        return out
    }

    static func migrated(_ ids: [String]) -> [String] {
        let has = ids.contains(sidePanelID.rawValue)
        return ids.compactMap { $0 != messengerID.rawValue ? $0 : has ? nil : sidePanelID.rawValue }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultIdentifiers }

    static var defaultIdentifiers: [NSToolbarItem.Identifier] {
        [Self.sidebarID, Self.navID, .flexibleSpace, Self.addressID, Self.reloadID, .space, Self.newTabID, .flexibleSpace,
         Self.sidePanelID, Self.controlCenterID, Self.settingsID, Self.downloadsID, Self.overviewID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let all = toolbarDefaultItemIdentifiers(toolbar) + [Self.shareID, Self.shieldID] + Self.extraIdentifiers
        return all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }   // «Адаптивный пробел» в листе — один раз
    }

    /// Только команды, которые уже есть в меню; переводчика на macOS 14 нет — нет и кнопки.
    static var extraIdentifiers: [NSToolbarItem.Identifier] {
        [homeID, bookmarksID, historyID, passwordsID, pageShotID] + (PageTranslation.isSupported ? [translateID] : []) + [quickRepliesID]
    }

    /// Адресную строку нельзя убрать или утащить: в ней имя профиля и прокси.
    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> { [Self.addressID] }

    /// Расставить кнопки заново («Вернуть вид как был» и отмена). По остальным окнам расстановку разносит сама macOS.
    static func arrange(_ toolbar: NSToolbar, _ ids: [NSToolbarItem.Identifier]) {
        guard toolbar.items.map(\.itemIdentifier) != ids else { return }
        // Адресная строка не снимается ни на миг: в ней может стоять курсор, а новый пункт панели получает вид не сразу.
        for i in toolbar.items.indices.reversed() where toolbar.items[i].itemIdentifier != addressID { toolbar.removeItem(at: i) }
        for (i, id) in ids.enumerated() {
            if toolbar.items.indices.contains(i), toolbar.items[i].itemIdentifier == id, id == addressID { continue }
            toolbar.insertItem(withItemIdentifier: id, at: min(i, toolbar.items.count))
        }
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        // Лист «Настроить панель» просит образцы (flag = false). Настоящие кнопки и адресную строку ему отдавать нельзя:
        // вид живёт в одном месте, и строка уехала бы из окна в лист.
        let sample = !flag
        switch id {
        case Self.navID:
            let nav = sample ? NSSegmentedControl() : self.nav
            nav.segmentCount = 2
            nav.setImage(.symbol("chevron.left", String(localized: "Назад")), forSegment: 0)
            nav.setImage(.symbol("chevron.right", String(localized: "Вперёд")), forSegment: 1)
            nav.setToolTip(String(localized: "Назад (⌘[)"), forSegment: 0)
            nav.setToolTip(String(localized: "Вперёд (⌘])"), forSegment: 1)
            nav.trackingMode = .momentary
            nav.segmentStyle = .separated
            nav.on(self, #selector(navClicked))
            nav.setAccessibilityLabel(String(localized: "Назад/Вперёд"))
            item.view = nav
            item.label = String(localized: "Назад/Вперёд")
            item.paletteLabel = String(localized: "Назад/Вперёд")
            // В «»» — подменю «Назад» и «Вперёд» (сам переключатель туда не переносится).
            let sub = NSMenu()
            sub.addItem(withTitle: String(localized: "Назад"), action: #selector(BrowserWindowController.goBackAction(_:)), keyEquivalent: "")
            sub.addItem(withTitle: String(localized: "Вперёд"), action: #selector(BrowserWindowController.goForwardAction(_:)), keyEquivalent: "")
            item.menuFormRepresentation = .parent(item.label, sub)
        case Self.addressID:
            if sample {
                let f = NSTextField(string: "")
                f.placeholderString = String(localized: "Адрес")
                f.isEditable = false
                f.bezelStyle = .roundedBezel
                f.widthAnchor.constraint(equalToConstant: 180).isActive = true
                item.view = f
                item.label = String(localized: "Адрес")
                item.paletteLabel = item.label
                return item
            }
            guard let bar = controller?.addressBar else { return nil }
            item.view = bar
            item.label = String(localized: "Адрес")
            // Ширина: от addressMinWidth до addressPreferredWidth. Панель берёт наименьшую ширину строки
            // за обязательную, поэтому «желаемой» ширины в ограничениях нет: с ней в узком окне
            // все кнопки уходили в «»». Свободное место панель отдаёт строке сама.
            if addressMinConstraint == nil {
                let minW = bar.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.addressMinWidth(forWindowWidth: lastWindowWidth))
                minW.isActive = true
                addressMinConstraint = minW
                bar.widthAnchor.constraint(lessThanOrEqualToConstant: Self.addressPreferredWidth).isActive = true
            }
        case Self.reloadID:
            let b = button("arrow.clockwise", String(localized: "Обновить страницу"), String(localized: "Обновить страницу (⌘R)"), #selector(BrowserWindowController.reloadPage(_:)))
            if !sample { reloadButton = b; shownLoading = nil }
            configure(item, b, String(localized: "Обновить"))
        case Self.shareID:
            pageButton(item, sample, "square.and.arrow.up", String(localized: "Поделиться"), String(localized: "Поделиться"), #selector(BrowserWindowController.sharePage(_:)))
        case Self.homeID:
            configure(item, button("house", String(localized: "Домой"), String(localized: "Домой") + " (⇧⌘H)", #selector(BrowserWindowController.goHome(_:))), String(localized: "Домой"))
        case Self.bookmarksID:
            configure(item, button("book", String(localized: "Закладки"), String(localized: "Закладки") + " (⌥⌘B)", #selector(BrowserWindowController.showBookmarks(_:))), String(localized: "Закладки"))
        case Self.historyID:
            configure(item, button("clock", String(localized: "История"), String(localized: "История") + " (⌘Y)", #selector(BrowserWindowController.showHistory(_:))), String(localized: "История"))
        case Self.passwordsID:
            configure(item, button("key", String(localized: "Пароли"), String(localized: "Пароли"), #selector(BrowserWindowController.showPasswords(_:))), String(localized: "Пароли"))
        case Self.pageShotID:
            pageButton(item, sample, "camera.viewfinder", String(localized: "Снимок страницы"), String(localized: "Сохранить снимок всей страницы") + " (⌥⌘S)", #selector(BrowserWindowController.savePageShot(_:)))
        case Self.translateID where PageTranslation.isSupported:
            pageButton(item, sample, "translate", String(localized: "Перевод"), String(localized: "Перевести страницу или показать оригинал"), #selector(BrowserWindowController.translatePage(_:)))
        case Self.quickRepliesID:
            let b = button("text.bubble", String(localized: "Быстрые ответы"), String(localized: "Быстрые ответы") + " (⌃⌘R)", #selector(QuickReplyActions.showMenu(_:)))
            b.target = QuickReplyActions.shared
            configure(item, b, String(localized: "Быстрые ответы"))
        case Self.newTabID:
            let b = button("plus", String(localized: "Новая вкладка"), String(localized: "Новая вкладка (⌘T)"), #selector(BrowserWindowController.newTabAction(_:)))
            b.menu = TabClipboard.plusMenu { [weak controller] in controller }   // правая кнопка: «Вставить и перейти»
            configure(item, b, String(localized: "Новая вкладка"))
        case Self.overviewID:
            configure(item, button("square.on.square", String(localized: "Обзор вкладок"), String(localized: "Обзор вкладок (⇧⌘\\)"), #selector(BrowserWindowController.showTabOverview(_:))), String(localized: "Обзор вкладок"))
        case Self.downloadsID:
            let b = DownloadsToolbarButton(target: nil, action: #selector(BrowserWindowController.showDownloads(_:)))
            b.toolTip = String(localized: "Загрузки (⌥⌘L)")
            b.setAccessibilityLabel(String(localized: "Загрузки"))
            if !sample { downloadsButton = b }
            configure(item, b, String(localized: "Загрузки"))
        case Self.sidebarID:
            let b = button("sidebar.left", String(localized: "Боковая панель вкладок"), String(localized: "Боковая панель вкладок: показать или скрыть (⇧⌘L). Правая кнопка — значки, полное, скрыто"), #selector(BrowserWindowController.toggleTabSidebar(_:)))
            b.menu = Self.sidebarMenu()
            configure(item, b, String(localized: "Боковая панель"))
        case Self.controlCenterID:
            configure(item, button(Self.controlCenterSymbol, String(localized: "Пульт Kaban"), String(localized: "Пульт Kaban — ⇧⌘P"), #selector(BrowserWindowController.showControlCenter(_:))), String(localized: "Пульт"))
            item.toolTip = String(localized: "Пульт Kaban — ⇧⌘P")
        case Self.settingsID:
            configure(item, button(SettingsTabInfo.symbol, String(localized: "Настройки"), String(localized: "Настройки (⌘,)"), #selector(BrowserWindowController.showSettingsTab(_:))), String(localized: "Настройки"))
        case Self.sidePanelID:
            configure(item, button(PultSideWords.symbol, String(localized: "Панель сайтов"), String(localized: "Панель сайтов: показать или скрыть значки справа (⌃⌘S)"), #selector(BrowserWindowController.toggleSidePanelStrip(_:))), String(localized: "Панель сайтов"))
        case Self.shieldID:
            let b = button("shield.lefthalf.filled", String(localized: "Защита на этом сайте"), String(localized: "Защита на этом сайте"), #selector(BrowserWindowController.showSiteShield(_:)))
            if !sample { shieldButton = b; shownShield = nil }
            configure(item, b, String(localized: "Защита"))
        default:
            break   // неизвестный номер из старой расстановки: пустое место, а не nil — AppKit на nil жалуется
        }
        item.visibilityPriority = Self.visibilityPriority(id)
        if flag { Task { @MainActor [weak self] in self?.refresh() } }
        return item
    }

    /// Подпись для VoiceOver — без клавиш, подсказка при наведении — с клавишами.
    private func button(_ symbol: String, _ label: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: .symbol(symbol, label), target: nil, action: action)
        b.bezelStyle = .toolbar
        b.toolTip = tip
        b.isBordered = true
        b.setAccessibilityLabel(label)
        return b
    }

    /// Правая кнопка по значку левого меню: три состояния и возврат к полосе вкладок сверху (галочки ставит окно).
    static func sidebarMenu() -> NSMenu {
        let m = NSMenu()
        for st in TabSidebarState.allCases {
            let it = NSMenuItem(title: st.title, action: #selector(BrowserWindowController.setTabSidebarState(_:)), keyEquivalent: "")
            it.representedObject = st.rawValue
            m.addItem(it)
        }
        m.addItem(.separator())
        let top = NSMenuItem(title: String(localized: "Вкладки полосой сверху"), action: #selector(BrowserWindowController.setTabLayout(_:)), keyEquivalent: "")
        top.representedObject = TabLayout.separate.rawValue
        m.addItem(top)
        return m
    }

    /// Пункт панели с кнопкой; в меню «»» (узкое окно) — пункт с тем же действием.
    private func configure(_ item: NSToolbarItem, _ b: NSButton, _ label: String) {
        item.view = b
        item.label = label
        item.paletteLabel = label
        let m = NSMenuItem(title: label, action: b.action, keyEquivalent: "")
        m.image = b.image
        m.target = b.target
        item.menuFormRepresentation = m
    }

    /// Кнопки, которым нужна открытая страница сайта: в новой вкладке они гаснут, как и пункты меню.
    private var pageButtons: [NSToolbarItem.Identifier: NSButton] = [:]
    private func pageButton(_ item: NSToolbarItem, _ sample: Bool, _ symbol: String, _ label: String, _ tip: String, _ action: Selector) {
        let b = button(symbol, label, tip, action)
        if !sample { pageButtons[item.itemIdentifier] = b }
        configure(item, b, label)
    }

    @objc private func navClicked() {
        guard let t = controller?.selectedTab else { return }
        if nav.selectedSegment == 0 { t.goBack() } else { t.goForward() }
    }

    /// Показать кнопку «Загрузки», даже если загрузок не было (⌥⌘L).
    func revealDownloads() {
        downloadsRevealed = true
        refresh()
        controller?.window?.layoutIfNeeded()
    }

    /// Что сейчас нарисовано на «Обновить» и «Защите». `refresh` зовётся на каждое событие страницы, а новая картинка
    /// на кнопке заставляет панель заново разложить и нарисовать её (0,4 мс за вызов, замер KK15) — картинка, подсказка
    /// и подпись меняются только вместе с состоянием. Новая кнопка (панель пересобрали) сбрасывает отметку.
    private var shownLoading: Bool?
    private var shownShield: ShieldState?

    func refresh() {
        let t = controller?.selectedTab
        let back = t?.canGoBack ?? false, forward = t?.canGoForward ?? false
        if nav.isEnabled(forSegment: 0) != back { nav.setEnabled(back, forSegment: 0) }
        if nav.isEnabled(forSegment: 1) != forward { nav.setEnabled(forward, forSegment: 1) }
        let loading = t?.isLoading ?? false
        if shownLoading != loading, let reloadButton {
            shownLoading = loading
            let reloadLabel = loading ? String(localized: "Остановить загрузку") : String(localized: "Обновить страницу")
            reloadButton.image = .symbol(loading ? "xmark" : "arrow.clockwise", reloadLabel)
            reloadButton.toolTip = loading ? String(localized: "Остановить загрузку (⌘.)") : String(localized: "Обновить страницу (⌘R)")
            reloadButton.setAccessibilityLabel(reloadLabel)
        }
        let onSite = t?.url != nil && t?.isStartPage == false
        for b in pageButtons.values where b.isEnabled != onSite { b.isEnabled = onSite }
        refreshDownloads()
        refreshShield(t)
    }

    // MARK: Загрузки: кнопка только когда в этом запуске что-то качали; ход — кольцом

    private func refreshDownloads() {
        let items = BrowserApp.shared.downloads.items
        let running = items.filter { $0.state == .running }
        downloadsButton?.progress = running.isEmpty ? nil : running.map(\.progress).reduce(0, +) / Double(running.count)
        let visible = downloadsRevealed || !items.isEmpty
        if #available(macOS 15.0, *) {
            if let item = toolbar.items.first(where: { $0.itemIdentifier == Self.downloadsID }), item.isHidden == visible { item.isHidden = !visible }
        }
        if running.isEmpty {
            progressTimer?.invalidate(); progressTimer = nil
        } else if progressTimer == nil {
            // Пока что-то качается — обновляем кольцо; таймер гасит себя сам, когда загрузки кончились.
            progressTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] t in
                guard let self else { t.invalidate(); return }
                MainActor.assumeIsolated { self.refreshDownloads() }
            }
        }
    }

    // MARK: Защита: значок показывает, работает ли блокировщик на этом сайте

    private func refreshShield(_ t: BrowserTab?) {
        guard let shieldButton, let c = controller else { return }
        let s = Self.shieldState(ref: c.ref, host: t?.isStartPage == false ? t?.host : nil)
        guard shownShield != s else { return }
        shownShield = s
        shieldButton.image = .symbol(s.symbol, s.label)
        shieldButton.toolTip = s.tip
        shieldButton.setAccessibilityLabel(s.label)
    }

    struct ShieldState: Equatable { let symbol: String; let label: String; let tip: String }

    /// Состояние значка «Защита» (чистая логика — проверяется тестами).
    static func shieldState(ref: ProfileRef, host: String?) -> ShieldState {
        let app = BrowserApp.shared
        guard let host else {
            return ShieldState(symbol: "shield.lefthalf.filled", label: String(localized: "Защита на этом сайте"), tip: String(localized: "Защита на этом сайте"))
        }
        let name = SiteSettingsStore.normalizedHost(host)
        if !app.settings.blockerEnabled {
            return ShieldState(symbol: "shield.slash", label: String(localized: "Блокировщик выключен"),
                               tip: String(localized: "Блокировщик рекламы выключен в настройках. Щёлкните — защита на \(name)"))
        }
        if app.siteSettings.blockerDisabled(ref, host: host) {
            return ShieldState(symbol: "shield.slash", label: String(localized: "Блокировщик выключен на этом сайте"),
                               tip: String(localized: "На \(name) реклама и трекеры не блокируются. Щёлкните, чтобы включить"))
        }
        // Правила не собрались: во вкладках их нет, и обещать «блокируются» нельзя.
        if app.blocker.isSettled, app.blocker.compiled == nil {
            return ShieldState(symbol: "exclamationmark.shield", label: String(localized: "Блокировщик не работает"),
                               tip: String(localized: "Правила блокировщика не удалось подготовить: реклама и трекеры на \(name) не блокируются. Перезапустите Kaban. Щёлкните — настройки сайта"))
        }
        let n = app.blocker.ruleCount
        return ShieldState(symbol: "shield.lefthalf.filled", label: String(localized: "Защита включена"),
                           tip: String(localized: "Реклама и трекеры на \(name) блокируются (правил: \(n)). Щёлкните — настройки сайта"))
    }
}

/// Кнопка «Загрузки» с кольцом хода загрузки, как в Safari.
@MainActor
final class DownloadsToolbarButton: NSButton {
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    /// Доля 0…1, nil — ничего не качается.
    var progress: Double? {
        didSet { if oldValue != progress { updateRing() } }
    }

    init(target: AnyObject?, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 24))
        image = .symbol("arrow.down.circle", String(localized: "Загрузки"))
        self.target = target
        self.action = action
        bezelStyle = .toolbar
        isBordered = true
        wantsLayer = true
        for l in [track, ring] {
            l.fillColor = nil
            l.lineWidth = 2
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        track.strokeColor = NSColor.tertiaryLabelColor.cgColor
        ring.strokeColor = NSColor.controlAccentColor.cgColor
        updateRing()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let d: CGFloat = 17
        let r = NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
        // Кольцо идёт по часовой стрелке от верхней точки.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: d / 2, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.path = path; track.path = path
        CATransaction.commit()
    }

    private func updateRing() {
        let running = progress != nil
        image = .symbol(running ? "arrow.down" : "arrow.down.circle", String(localized: "Загрузки"))
        track.isHidden = !running
        ring.isHidden = !running
        ring.strokeEnd = CGFloat(max(0.02, min(1, progress ?? 0)))
        if let p = progress {
            setAccessibilityValue("\(Int(p * 100))%")
        } else {
            setAccessibilityValue(nil)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.strokeColor = NSColor.tertiaryLabelColor.cgColor
            ring.strokeColor = NSColor.controlAccentColor.cgColor
        }
    }
}
