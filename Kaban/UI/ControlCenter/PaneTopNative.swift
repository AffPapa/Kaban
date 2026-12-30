// Кнопки раздела в строке окна родным элементом AppKit (T7). Кнопки SwiftUI в строке окна стоили 45–58 мс на каждый
// вход в раздел (замер K6), один `NSSegmentedControl` дешевле. Таких элементов два: группа кнопок раздела и главная
// кнопка «+ …»; место для них в строке окна одно на весь пульт (`paneTopBar`), у раздела без кнопок оно скрыто.
// В основном окне ими владеет PultBar. Отдельные представления используют PaneBarSlot.
// Что показывать, решает `PaneTop.swift`; здесь — только рисование, нажатие, клавиши и подписи для меню «»» узкого окна.
import AppKit
import Combine
import SwiftUI

/// Одна кнопка родного элемента: всё видимое и действие.
@MainActor
struct PaneBarSegment {
    var title: String
    var symbol: String
    var help: String
    /// Слово видно на кнопке; иначе — только значок, слово остаётся в подсказке и для VoiceOver.
    var titled = false
    var enabled = true
    /// nil — обычная кнопка; true и false — переключатель и его состояние.
    var on: Bool?
    var key: KeyboardShortcut?
    var run: @MainActor () -> Void

    fileprivate var look: String { "\(title)|\(symbol)|\(help)|\(titled)|\(enabled)|\(on.map { $0 ? "1" : "0" } ?? "-")" }
}

/// Родной элемент строки окна: сегмент на кнопку. Нажатие сегмента-переключателя отмечает его на миг само, но настоящее
/// состояние приходит только из объявления раздела — после нажатия вид возвращается к объявленному.
@MainActor
final class PaneBarControl: NSSegmentedControl, NSMenuDelegate {
    private(set) var segments: [PaneBarSegment] = []
    private var look = "\u{0}"
    /// Подпись элемента строки окна (у «+» — слово кнопки) и строка в меню «»», куда элемент уходит в узком окне.
    private var itemLabel = "", overflowTitle = ""
    private(set) lazy var overflow: NSMenuItem = {
        let it = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let m = NSMenu()
        m.autoenablesItems = false
        m.delegate = self
        it.submenu = m
        return it
    }()
    /// Все живые элементы пульта — для клавиш (`PaneBarControl.handleKey`) и проверок.
    private static let live = NSHashTable<PaneBarControl>.weakObjects()
    enum Place { case nav, buttons, plus }
    let place: Place

    /// Родные элементы строки окна этого окна (для проверок).
    static func controls(in window: NSWindow) -> [PaneBarControl] { live.allObjects.filter { $0.window === window } }

    init(_ place: Place) {
        self.place = place
        super.init(frame: .zero)
        trackingMode = .selectAny
        segmentCount = 0
        target = self
        action = #selector(pressed)
        setContentHuggingPriority(.required, for: .horizontal)
        if place != .nav { Self.live.add(self) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Показать кнопки. Действия берутся свежие всегда; сегменты перестраиваются, только когда сменилось видимое.
    func show(_ new: [PaneBarSegment], label: String, overflow title: String) {
        segments = new
        (itemLabel, overflowTitle) = (label, title)
        let l = new.map(\.look).joined(separator: "\u{1F}")
        if l != look {
            look = l
            if segmentCount != new.count { segmentCount = new.count }
            for (i, s) in new.enumerated() {
                let image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: s.title)
                setImage(image, forSegment: i)
                setLabel(s.titled || image == nil ? s.title : "", forSegment: i)
                setToolTip(s.help, forSegment: i)
                setEnabled(s.enabled, forSegment: i)
                setSelected(s.on == true, forSegment: i)
                setWidth(0, forSegment: i)
            }
            invalidateIntrinsicContentSize()
        }
        syncItem()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncItem()
    }

    /// Элемент строки окна, в котором стоит этот вид.
    var barItem: NSToolbarItem? {
        guard let bar = window?.toolbar ?? ControlCenter.window?.toolbar else { return nil }
        return bar.items.first { $0.view.map { self.isDescendant(of: $0) } ?? false }
    }

    /// Подпись, подсказка и меню переполнения узкого окна.
    fileprivate func syncItem(_ direct: NSToolbarItem? = nil) {
        guard let item = direct ?? barItem else { return }
        if item.label != itemLabel { item.label = itemLabel }
        let tip = itemLabel.isEmpty ? "" : segments.first?.help ?? ""
        if (item.toolTip ?? "") != tip { item.toolTip = tip.isEmpty ? nil : tip }
        if overflow.title != overflowTitle { overflow.title = overflowTitle }
        if item.menuFormRepresentation !== overflow { item.menuFormRepresentation = overflow }
    }

    /// Меню «»» узкого окна: те же кнопки словами, собираются в момент показа.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (i, s) in segments.enumerated() {
            let it = ClosureMenuItem(plain: s.title) { [weak self] in self?.press(i) }
            it.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            it.state = s.on == true ? .on : .off
            it.isEnabled = s.enabled
            it.toolTip = s.help
            menu.addItem(it)
        }
    }

    /// Нажали сегмент: это тот, чья отметка разошлась с объявленной.
    @objc private func pressed(_ sender: Any?) {
        let hit = segments.indices.first { isSelected(forSegment: $0) != (segments[$0].on == true) }
        for (i, s) in segments.enumerated() { setSelected(s.on == true, forSegment: i) }
        if let hit { press(hit) }
    }

    /// Действие кнопки по номеру (нажатие, меню «»», клавиша, проверки).
    func press(_ i: Int) {
        guard segments.indices.contains(i), segments[i].enabled else { return }
        segments[i].run()
    }

    /// Клавиша кнопки раздела (например, ⌥⌘I — карточка профиля): пульт спрашивает до главного меню.
    static func handleKey(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, let typed = event.charactersIgnoringModifiers?.lowercased(), !typed.isEmpty else { return false }
        let held = event.modifierFlags.intersection([.command, .option, .shift, .control])
        for c in live.allObjects where c.window === window && !c.isHiddenOrHasHiddenAncestor {
            for (i, s) in c.segments.enumerated() where s.enabled {
                guard let k = s.key, String(k.key.character).lowercased() == typed, flags(k.modifiers) == held else { continue }
                c.press(i)
                return true
            }
        }
        return false
    }

    private static func flags(_ m: EventModifiers) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if m.contains(.command) { f.insert(.command) }
        if m.contains(.option) { f.insert(.option) }
        if m.contains(.shift) { f.insert(.shift) }
        if m.contains(.control) { f.insert(.control) }
        return f
    }
}

/// Место родного элемента в строке окна SwiftUI.
struct PaneBarSlot: NSViewRepresentable {
    let place: PaneBarControl.Place
    let segments: [PaneBarSegment]
    /// Подпись элемента строки окна и его строка в меню «»».
    var label = ""
    let overflow: String

    func makeNSView(context: Context) -> PaneBarControl { PaneBarControl(place) }
    func updateNSView(_ c: PaneBarControl, context: Context) { c.show(segments, label: label, overflow: overflow) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PaneBarControl, context: Context) -> CGSize? { nsView.fittingSize }
}

// Панель окна на основе опыта T8. Кнопки Главной уже входят в объявление раздела.
@MainActor
final class PultBar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {

    enum ID {
        static let nav = NSToolbarItem.Identifier("kaban.pult.nav")
        static let custom = NSToolbarItem.Identifier("kaban.pult.custom")
        static let buttons = NSToolbarItem.Identifier("kaban.pult.buttons")
        static let plus = NSToolbarItem.Identifier("kaban.pult.plus")
        static let sitePanel = NSToolbarItem.Identifier("kaban.pult.sitepanel")
        static let gear = NSToolbarItem.Identifier("kaban.pult.gear")
        static let search = NSToolbarItem.Identifier("kaban.pult.search")
    }

    /// Порядок слева направо — как был у строки окна SwiftUI.
    static let order: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, ID.sitePanel, ID.gear, ID.nav,
                                                    ID.buttons, ID.plus, ID.custom, ID.search]

    /// Ширина поля поиска — одна во всех разделах (P9). Без неё система растягивала поле на всё свободное место:
    /// 325 точек в «Загрузках», 262 в «Профилях», 193 в «Прокси» — при переходе поле и «+» рядом с ним прыгали.
    /// Самая длинная подсказка («Имя, аккаунт, прокси») помещается целиком; в тесной панели система поле по-прежнему сжимает.
    static let searchWidth: CGFloat = 240

    private(set) var toolbar: NSToolbar?
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    /// Что сейчас не показано. Системные элементы (кнопка меню, граница, пробел) видны всегда.
    private var hiddenIDs: Set<NSToolbarItem.Identifier> = [ID.custom, ID.buttons, ID.plus, ID.sitePanel, ID.gear, ID.search]
    private let navControl = PaneBarControl(.nav), buttonsControl = PaneBarControl(.buttons), plusControl = PaneBarControl(.plus)
    private var customHost: NSHostingView<AnyView>?
    private var search: PaneTop.Search?
    private var historyWatch: AnyCancellable?
    private var presented: ControlPane?
    /// Одна независимая панель на окно пульта.
    func make() -> NSToolbar {
        // AppKit синхронизирует вставки у панелей с общим идентификатором даже без autosave.
        let bar = NSToolbar(identifier: "KabanPultBar." + UUID().uuidString)
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.allowsUserCustomization = false
        bar.autosavesConfiguration = false
        if #available(macOS 15.0, *) { bar.allowsDisplayModeCustomization = false }
        toolbar = bar
        historyWatch = PultHistory.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.syncHistory() }
        }
        syncHistory()
        return bar
    }

    // MARK: Что показывать

    /// Ставить ли кнопки раздела в панель сразу при смене раздела. Выключают только проверки — чтобы стенд прыжков
    /// (`PaneJumpProbe`) показал, что без этого панель отстаёт от раздела на кадр.
    static var showsAhead = true

    /// Раздел сменился (P9): панель получает кнопки нового раздела сразу — из его прошлого объявления (`PaneTop.declared`),
    /// до того как SwiftUI построит сам раздел. Иначе объявление приходит посреди обновления SwiftUI, когда окно уже
    /// раскладывается, и панель на один кадр остаётся с кнопками прошлого раздела, а потом её элементы переезжают.
    /// Раздел ещё не открывали — панель пуста, пока он не объявит своё. Свежее объявление придёт следом и, если видимое
    /// не сменилось, ничего не тронет.
    func showAhead(_ pane: ControlPane) {
        guard Self.showsAhead, presented != pane else { return }
        let cached = PaneTop.declared[pane]
        show(cached ?? .none, pane: pane)
        // Ширина сегментов уже изменилась, а AppKit иногда оставляет в первом
        // кадре рамки прежнего раздела. Сверяем их до следующего прохода SwiftUI.
        if cached != nil, let window = toolbarWindow, window.toolbar === toolbar, window.isVisible {
            window.layoutIfNeeded()
        }
    }

    /// Объявление текущего раздела: кнопки, «+», поиск. Раздел не на экране сюда ничего не отдаёт (`\.paneOnScreen`).
    func show(_ top: PaneTop, pane: ControlPane? = nil) {
        if presented != pane, let field = searchItem?.searchField, field.currentEditor() != nil {
            // Редактор поля общий у окна. Завершить старый запрос до смены его привязки.
            _ = field.abortEditing()
        }
        let samePane = presented == pane
        presented = pane
        let buttons = top.items.filter { !$0.isView }.map(PaneTop.segment)
        let plus = top.create.flatMap { $0.custom == nil ? PaneTop.segments($0) : nil } ?? []
        // Снимаем пустые группы до изменения числа сегментов, чтобы в окне
        // не происходила промежуточная раскладка группы нулевой ширины.
        if buttons.isEmpty { setShown(ID.buttons, false) }
        if plus.isEmpty { setShown(ID.plus, false) }
        buttonsControl.show(buttons, label: "", overflow: String(localized: "Действия раздела"))
        plusControl.show(plus, label: plus.first?.title ?? "", overflow: plus.first?.title ?? "")
        if !buttons.isEmpty { setShown(ID.buttons, true) }
        if !plus.isEmpty { setShown(ID.plus, true) }
        // При первом присоединении элемента viewDidMoveToWindow может прийти до
        // включения его в toolbar.items. Метку и меню указываем и на самом элементе.
        buttonsControl.syncItem(items[ID.buttons])
        plusControl.syncItem(items[ID.plus])
        showCustom(top)
        search = top.search
        setShown(ID.search, top.search != nil)
        if let item = items[ID.search] as? NSSearchToolbarItem {
            let field = item.searchField, text = top.search?.text.wrappedValue ?? ""
            // Пока человек набирает в поле того же раздела, запоздалое объявление не переписывает набранное.
            if field.stringValue != text, !(samePane && field.currentEditor() != nil) { field.stringValue = text }
            let prompt = top.search?.prompt ?? ""
            if field.placeholderString != prompt { field.placeholderString = prompt }
            if (item.toolTip ?? "") != prompt { item.toolTip = prompt.isEmpty ? nil : prompt }
        }
    }

    /// Готовые виды раздела (`PaneTop.Item.view`, `PaneTop.Create.view`) — одним элементом; обычно его нет.
    private func showCustom(_ top: PaneTop) {
        var views: [AnyView] = top.items.compactMap { if case .view(let v) = $0.kind { v } else { nil } }
        if let v = top.create?.custom { views.append(v) }
        guard !views.isEmpty else {
            if !hiddenIDs.contains(ID.custom) { customHost?.rootView = AnyView(EmptyView()) }
            return setShown(ID.custom, false)
        }
        let row = AnyView(HStack(spacing: 8) { ForEach(views.indices, id: \.self) { views[$0] } })
        if let customHost { customHost.rootView = row } else { customHost = NSHostingView(rootView: row) }
        if let item = items[ID.custom], item.view !== customHost { item.view = customHost }
        setShown(ID.custom, true)
    }

    /// «Панель сайтов» и шестерёнка: показывать ли, решает `PultSidePanelView` (`PultScale`).
    func showPanel(_ panel: Bool, gear: Bool) {
        setShown(ID.sitePanel, panel)
        setShown(ID.gear, gear)
    }

    private func syncHistory() {
        let h = PultHistory.shared
        navControl.show([
            PaneBarSegment(title: String(localized: "Назад"), symbol: "chevron.backward", help: String(localized: "Вернуться туда, где вы были в пульте (⌘[)"),
                           enabled: h.canGoBack) { PultHistory.shared.goBack() },
            PaneBarSegment(title: String(localized: "Вперёд"), symbol: "chevron.forward", help: String(localized: "Вперёд (⌘])"),
                           enabled: h.canGoForward) { PultHistory.shared.goForward() },
        ], label: String(localized: "Назад"), overflow: String(localized: "Назад"))
    }

    private func setShown(_ id: NSToolbarItem.Identifier, _ shown: Bool) {
        guard hiddenIDs.contains(id) == shown else { return }
        if shown { hiddenIDs.remove(id) } else { hiddenIDs.insert(id) }
        guard let bar = toolbar else { return }
        if shown {
            let before = Self.order.prefix { $0 != id }.filter { !hiddenIDs.contains($0) }.count
            guard !bar.items.contains(where: { $0.itemIdentifier == id }) else { return }
            bar.insertItem(withItemIdentifier: id, at: min(before, bar.items.count))
        } else if let i = bar.items.firstIndex(where: { $0.itemIdentifier == id }) {
            bar.removeItem(at: i)
        }
    }

    // MARK: Поиск

    /// Поле поиска раздела, если оно сейчас показано (⌘F).
    func ensureTableSearch(in window: NSWindow) {
        guard let toolbar, toolbar === window.toolbar, !toolbar.items.contains(where: { $0.itemIdentifier == ID.search }) else { return }
        window.layoutIfNeeded()
        guard !toolbar.items.contains(where: { $0.itemIdentifier == ID.search }),
              ControlCenter.model.showsFullTable else { return }
        // Восстановить и элемент, и привязку. Следующее объявление таблицы вернёт её обычную задержку при наборе.
        let model = ProfilesWindow.model
        let prompt = PultScale.searchPrompt(PultScale.count, home: ControlCenter.model.pane == .today)
        search = PaneTop.Search(Binding(get: { model.query }, set: { model.query = $0 }), prompt: prompt)
        hiddenIDs.insert(ID.search)
        setShown(ID.search, true)
        searchItem?.searchField.placeholderString = prompt
        searchItem?.searchField.stringValue = model.query
    }

    var searchItem: NSSearchToolbarItem? { hiddenIDs.contains(ID.search) ? nil : items[ID.search] as? NSSearchToolbarItem }

    func controlTextDidChange(_ note: Notification) { pushSearch(note.object) }
    @objc private func searchAction(_ sender: Any?) { pushSearch(sender) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)),
              control === searchItem?.searchField, let submit = search?.submit else { return false }
        pushSearch(control)
        submit()
        return true
    }

    private func pushSearch(_ sender: Any?) {
        guard let field = sender as? NSSearchField, field === searchItem?.searchField,
              let search, search.text.wrappedValue != field.stringValue else { return }
        search.text.wrappedValue = field.stringValue
    }

    // MARK: Нажатия

    @objc private func toggleMenu(_ sender: Any?) {
        // Та же системная команда, что была у кнопки SwiftUI: её ловит `PultSidebar.systemChanged`.
        if let split = Self.splitController(in: toolbarWindow?.contentView) { split.toggleSidebar(sender) } else { PultSidebar.shared.toggleVisible() }
    }
    @objc private func sitePanelPressed(_ sender: Any?) { PultSidePanel.toggleStrip() }
    @objc private func gearPressed(_ sender: Any?) {
        if NSEvent.modifierFlags.contains(.option) { SettingsWindow.showWindow() } else { SettingsPlace.openInPult(nil, row: nil) }
    }

    private var toolbarWindow: NSWindow? { ControlCenter.window ?? NSApp.windows.first { $0.toolbar === toolbar } }

    private static func splitController(in view: NSView?) -> NSSplitViewController? {
        guard let view else { return nil }
        if let s = view as? NSSplitView, let c = s.delegate as? NSSplitViewController { return c }
        for v in view.subviews { if let c = splitController(in: v) { return c } }
        return nil
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Поле поиска удаляем целиком: иначе ⌘F и VoiceOver могут попасть в скрытый раздел.
        return Self.order.filter { !hiddenIDs.contains($0) }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.order }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if let made = items[id] { return made }
        let item: NSToolbarItem
        switch id {
        case ID.nav:
            item = NSToolbarItem(itemIdentifier: id)
            item.view = navControl
            item.isNavigational = true
        case ID.buttons:
            item = NSToolbarItem(itemIdentifier: id)
            item.view = buttonsControl
        case ID.plus:
            item = NSToolbarItem(itemIdentifier: id)
            item.view = plusControl
        case ID.custom:
            item = NSToolbarItem(itemIdentifier: id)
            item.view = customHost
        case ID.sitePanel:
            item = button(id, String(localized: "Панель сайтов"), PultSideWords.symbol, PultSideWords.button, #selector(sitePanelPressed))
        case ID.gear:
            item = button(id, String(localized: "Настройки"), "gearshape", String(localized: "Настройки Kaban (⌘,). С зажатым ⌥ — отдельным окном"), #selector(gearPressed))
        case ID.search:
            let s = NSSearchToolbarItem(itemIdentifier: id)
            s.label = String(localized: "Поиск")
            s.searchField.delegate = self
            s.searchField.target = self
            s.searchField.action = #selector(searchAction)
            s.searchField.sendsSearchStringImmediately = true
            // «Предпочтительная ширина» у системы — только для поля с курсором; в покое ширину держит ограничение.
            s.preferredWidthForSearchField = Self.searchWidth
            s.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: Self.searchWidth).isActive = true
            item = s
        default:
            return nil   // системные: кнопка левого меню, граница меню, пробел
        }
        items[id] = item
        if id == ID.nav { syncHistory() }
        return item
    }

    /// Системная кнопка левого меню (значок, подпись и подсказка — системные), но команду шлём сами: по цепочке окна
    /// она до разделителя SwiftUI доходит не всегда, и кнопка гасла бы. Зовётся, когда строка окна уже стоит в окне.
    func attached() {
        guard let item = toolbar?.items.first(where: { $0.itemIdentifier == .toggleSidebar }), item.target !== self else { return }
        item.target = self
        item.action = #selector(toggleMenu)
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ tip: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.paletteLabel = label
        item.toolTip = tip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
        item.autovalidates = false
        return item
    }
}

extension PaneTop {
    /// Кнопка раздела → кнопка родного элемента.
    static func segment(_ i: PaneTop.Item) -> PaneBarSegment {
        let run: @MainActor () -> Void = switch i.kind {
        case .action(let run): run
        case .menu(let make): { PaneTop.popUp(make()) }
        case .view: {}
        }
        return PaneBarSegment(title: i.title, symbol: i.symbol, help: i.help, titled: i.titled, enabled: i.enabled, on: i.on, key: i.key, run: run)
    }

    /// «+ слово»; у кнопки с действием и меню — ещё стрелка «Другие способы».
    static func segments(_ c: PaneTop.Create) -> [PaneBarSegment] {
        let menu: @MainActor () -> Void = { if let make = c.menu { PaneTop.popUp(make()) } }
        var all = [PaneBarSegment(title: c.title, symbol: "plus", help: c.help, titled: true, enabled: c.enabled, run: c.action ?? menu)]
        if c.action != nil, c.menu != nil {
            let other = String(localized: "Другие способы")
            all.append(PaneBarSegment(title: other, symbol: "chevron.down", help: other, enabled: c.enabled, run: menu))
        }
        return all
    }
}
