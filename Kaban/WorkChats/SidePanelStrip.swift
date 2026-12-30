// Полоса значков панели сайтов: узкая полоса у правого края окна профиля. Сверху общие страницы панели, ниже черты —
// страницы этого профиля (`ProfileSidePages`), сразу под последним значком «+». Число непрочитанного на значке,
// отметка открытой страницы и состояния (спит, путь закрыт). Значков больше, чем помещается, — полоса прокручивается.
// Значок рисует `icon(for:)`, меню — `menu(for:in:)`.
import AppKit
import Combine

@MainActor
final class SidePanelStrip: NSView {
    static let width: CGFloat = 40
    static let cellHeight: CGFloat = 38, iconSize: CGFloat = 26, topGap: CGFloat = 6, plusHeight: CGFloat = 38
    /// Место под черту между общими страницами и страницами профиля.
    static let dividerGap: CGFloat = 9

    /// Вид → «Панель сайтов»: показывать ли полосу в окнах профилей. В окнах синхронизатора её нет никогда.
    static var isShown: Bool {
        get { BrowserApp.shared.settings.showSidePanel }
        set {
            guard BrowserApp.shared.settings.showSidePanel != newValue else { return }
            BrowserApp.shared.settings.showSidePanel = newValue
            BrowserApp.shared.windows.controllers.forEach { $0.layoutSidePanel() }
            WorkChatsModel.shared.revision += 1   // шапка колонки: без полосы страницу выбирают в ней
        }
    }

    private(set) weak var controller: BrowserWindowController?
    private(set) var cells: [SidePageCell] = []
    /// Значки страниц этого профиля (ниже черты). В окне другого профиля их нет.
    private(set) var ownCells: [SidePageCell] = []
    /// Высота черты между двумя видами страниц; nil — черты нет (одного из видов нет).
    private(set) var dividerY: CGFloat?
    let plus = SidePageCell()
    /// Встроенный значок «Заметки» над полосой (`NotesStripButton`): не страница, в дорожку не входит.
    var tools: NSView?
    /// «Дорожка» со значками: в низком окне она прокручивается (значки не сжимаются), а «+» остаётся на виду у нижнего края.
    let track = SidePanelTrack()
    /// На сколько дорожка прокручена вниз.
    private(set) var scroll: CGFloat = 0
    private let fadeTop = SidePanelFade(up: true), fadeBottom = SidePanelFade(up: false)
    /// Страница, открытая в колонке на прошлой сверке, и значок, который надо показать целиком при раскладке.
    private var lastOpen: UUID?, revealing: UUID?
    private var watch: AnyCancellable?
    private var stale = false
    /// Значок, который тащат: чей, где его верх сейчас, на какое место он встанет и своя ли это страница профиля
    /// (общие двигаются среди общих, страницы профиля — среди своих).
    private(set) var drag: (id: UUID, y: CGFloat, index: Int, own: Bool)?

    /// Полоса пульта (KK37): окна нет (`controller` — nil), страницы профиля и заметок не показываются.
    var isPult: Bool { controller == nil }

    init(controller: BrowserWindowController?) {
        self.controller = controller
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        plus.strip = self
        clipsToBounds = true
        addSubview(track)
        addSubview(fadeTop)
        addSubview(fadeBottom)
        addSubview(plus)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Панель сайтов"))
        watch = WorkChatsModel.shared.objectWillChange.merge(with: ProfileSidePages.shared.objectWillChange).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.stale else { return }
                self.stale = true
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.stale = false
                        self?.reload()
                    }
                }
            }
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        if let dividerY, dividerY >= 0, dividerY < track.frame.maxY { NSRect(x: 9, y: dividerY, width: bounds.width - 18, height: 1).fill() }
        if overflows { NSRect(x: 1, y: track.frame.maxY, width: bounds.width - 1, height: 1).fill() }   // «+» стоит отдельно от прокрутки
    }

    /// Привести значки к списку страниц: кто открыт в колонке этого окна, сколько у кого непрочитанного.
    func reload() {
        let store = WorkChatStore.shared, model = WorkChatsModel.shared, pages = store.chats
        if cells.compactMap(\.page?.id) != pages.map(\.id) {
            cells.forEach { $0.removeFromSuperview() }
            cells = pages.map { _ in SidePageCell() }
            cells.forEach { $0.strip = self; track.addSubview($0) }
            if let d = drag, !d.own, !pages.contains(where: { $0.id == d.id }) { drag = nil }
        }
        let open = controller.map { $0.sidePanel == nil ? nil : model.page(in: $0) } ?? model.pultPage
        for (cell, page) in zip(cells, pages) {
            // «Без звука» число не прячет. В пульте: Telegram, которого показывает раздел слева, помечен «открыт слева».
            cell.show(page, open: page.id == open, unread: model.shownUnread(page), state: model.state(of: page), left: isPult && model.sectionHolds(page.id))
        }
        let mine = ProfileSidePages.shared, own = controller.map { mine.pages(of: $0.ref) } ?? []
        if ownCells.compactMap(\.own?.id) != own.map(\.id) {
            ownCells.forEach { $0.removeFromSuperview() }
            ownCells = own.map { _ in SidePageCell() }
            ownCells.forEach { $0.strip = self; track.addSubview($0) }
            if let d = drag, d.own, !own.contains(where: { $0.id == d.id }) { drag = nil }
        }
        let openOwn = controller.flatMap { $0.sidePanel == nil ? nil : mine.page(in: $0) }, mark = Self.mark(for: controller?.ref)
        for (cell, p) in zip(ownCells, own) { cell.show(own: p, mark: mark, open: p.id == openOwn, unread: mine.unread(p.id), state: mine.state(of: p)) }
        // Открыли другую страницу (значком, ⌘K, уведомлением) — её значок прокручивается на вид.
        if (open ?? openOwn) != lastOpen { lastOpen = open ?? openOwn; revealing = lastOpen }
        // Общих страниц пятнадцать, а странице профиля место есть — «+» работает: лист предложит её.
        plus.isEnabled = store.canAddPage || (!isPult && mine.canAdd(controller?.ref))
        // Запись, которая не открывается, видна здесь же: отметка на «+», слова в подсказке, «Убрать запись…» в его меню.
        plus.warns = !model.brokenPages.isEmpty
        plus.toolTip = Self.plusTip(canAdd: plus.isEnabled, broken: plus.warns)
        needsLayout = true
    }

    // MARK: Раскладка и порядок

    private var hasDivider: Bool { !cells.isEmpty && !ownCells.isEmpty }

    /// Верх первого значка страниц профиля (ниже общих и черты) — в точках дорожки, без прокрутки.
    private var ownTop: CGFloat { Self.topGap + CGFloat(cells.count) * Self.cellHeight + (hasDivider ? Self.dividerGap : 0) }
    /// Высота всех значков (без «+»).
    private var contentHeight: CGFloat { ownTop + CGFloat(ownCells.count) * Self.cellHeight }
    /// Значки и «+» по высоте не помещаются: дорожка прокручивается, «+» стоит у нижнего края.
    var overflows: Bool { contentHeight + Self.plusHeight > bounds.height + 0.5 }
    /// Дальше этого дорожка не прокручивается.
    var maxScroll: CGFloat { overflows ? max(0, contentHeight + Self.topGap - (bounds.height - Self.plusHeight)) : 0 }

    /// Прокрутить дорожку (колесо, перетаскивание у края, показ открытой страницы).
    func scroll(to y: CGFloat) {
        let v = min(max(y, 0), maxScroll)
        guard v != scroll else { return }
        scroll = v
        needsLayout = true
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard overflows else { super.scrollWheel(with: event); return }
        scroll(to: scroll - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10))
    }

    /// Значок целиком на виду.
    func reveal(_ cell: SidePageCell) {
        let top = cell.frame.minY + scroll, h = Self.cellHeight, room = track.bounds.height
        if top - Self.topGap < scroll { scroll(to: top - Self.topGap) } else if top + h + Self.topGap > scroll + room { scroll(to: top + h + Self.topGap - room) }
    }

    override func layout() {
        super.layout()
        let h = Self.cellHeight, over = overflows
        track.frame = NSRect(x: 0, y: 0, width: bounds.width, height: over ? bounds.height - Self.plusHeight : bounds.height)
        scroll = min(max(scroll, 0), maxScroll)
        func arrange() {
            func place(_ group: [SidePageCell], from top: CGFloat, own: Bool) {
                var place = 0
                for cell in group {
                    if let d = drag, d.own == own, (own ? cell.own?.id : cell.page?.id) == d.id {
                        cell.frame = NSRect(x: 0, y: d.y - scroll, width: Self.width, height: h)
                        continue
                    }
                    if let d = drag, d.own == own, place == d.index { place += 1 }   // место, куда встанет значок, который тащат
                    cell.frame = NSRect(x: 0, y: top + CGFloat(place) * h - scroll, width: Self.width, height: h)
                    place += 1
                }
            }
            place(cells, from: Self.topGap, own: false)
            place(ownCells, from: ownTop, own: true)
        }
        arrange()
        if let id = revealing {
            revealing = nil
            let before = scroll
            if let cell = (cells + ownCells).first(where: { ($0.page?.id ?? $0.own?.id) == id }) { reveal(cell) }
            if scroll != before { arrange() }
        }
        let line: CGFloat? = hasDivider ? (Self.topGap + CGFloat(cells.count) * h + Self.dividerGap / 2).rounded() - scroll : nil
        if line != dividerY { dividerY = line; needsDisplay = true }
        // «+» — сразу под последним значком: так он рядом с тем, к чему относится. Не помещается — у нижнего края, на виду.
        plus.frame = NSRect(x: 0, y: over ? bounds.height - Self.plusHeight : contentHeight, width: Self.width, height: Self.plusHeight)
        // Края дорожки: видно, что выше или ниже есть ещё значки.
        fadeTop.frame = NSRect(x: 1, y: 0, width: bounds.width - 1, height: SidePanelFade.height)
        fadeBottom.frame = NSRect(x: 1, y: track.frame.maxY - SidePanelFade.height, width: bounds.width - 1, height: SidePanelFade.height)
        fadeTop.isHidden = scroll < 0.5
        fadeBottom.isHidden = scroll > maxScroll - 0.5
    }

    /// Место в полосе, на которое встанет значок общей страницы, если его верх окажется на высоте `y` (в видимых точках полосы).
    func index(forTop y: CGFloat) -> Int {
        min(max(Int(((y + scroll - Self.topGap) / Self.cellHeight).rounded()), 0), max(cells.count - 1, 0))
    }

    /// Значок тащат: его верх — на `y` (в видимых точках полосы). Остальные значки того же вида расступаются;
    /// у края прокрученной полосы она едет следом.
    func dragMoved(_ id: UUID, toTop y: CGFloat) {
        let own = ownCells.contains { $0.own?.id == id }, h = Self.cellHeight
        let group = own ? ownCells : cells, first = own ? ownTop : Self.topGap, last = max(group.count - 1, 0)
        guard let cell = group.first(where: { (own ? $0.own?.id : $0.page?.id) == id }) else { return }
        if y < 0 { scroll(to: scroll - 12) } else if y + h > track.bounds.height { scroll(to: scroll + 12) }
        let top = min(max(y + scroll, first), first + CGFloat(last) * h)
        drag = (id, top, min(max(Int(((top - first) / h).rounded()), 0), last), own)
        track.addSubview(cell, positioned: .above, relativeTo: nil)
        needsLayout = true
    }

    /// Значок отпустили: страница встаёт на новое место в списке (общая — у всех окон сразу, страница профиля — у
    /// окон своего профиля).
    func dragEnded() {
        guard let d = drag else { return }
        drag = nil
        if d.own { ProfileSidePages.shared.reorder(d.id, to: d.index) } else { WorkChatsModel.shared.reorder(d.id, to: d.index) }
        reload()
    }

    /// Нажали значок: страница открывается в колонке; значок открытой страницы колонку закрывает. «+» — добавить.
    func pressed(_ cell: SidePageCell) {
        guard let wc = controller else { pressedInPult(cell); return }
        if let own = cell.own { ProfileSidePages.shared.toggle(own.id, in: wc) } else if let page = cell.page { wc.toggleSidePage(page.id) } else if let menu = Self.plusMenu(in: wc, canAdd: cell.isEnabled) {
            Self.popUp(menu, cell)   // есть повреждённая запись — «+» сначала показывает её
        } else if cell.isEnabled { SidePageAsk.present(.add(nil), in: wc) } else {
            Toast.show(verbatim: SidePanelWords.full, in: wc.window)
        }
    }

    // MARK: Значок

    private static let tints: [(CGFloat, CGFloat, CGFloat)] = [
        (0.16, 0.47, 0.93), (0.11, 0.57, 0.42), (0.82, 0.36, 0.13), (0.62, 0.27, 0.78),
        (0.80, 0.21, 0.35), (0.08, 0.53, 0.63), (0.40, 0.36, 0.84), (0.50, 0.43, 0.18),
    ]

    /// Цвет значка: у Telegram один, у сайта — по его адресу (тот же после перезапуска).
    static func tint(for c: WorkChat) -> NSColor { tint(host: c.url?.host) }

    /// `host` nil — Telegram.
    static func tint(host: String?) -> NSColor {
        var n = 0
        if let host = host?.lowercased() {
            var h: UInt32 = 2_166_136_261
            for b in host.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
            n = 1 + Int(h % UInt32(tints.count - 1))
        }
        let t = tints[n]
        return NSColor(srgbRed: t.0, green: t.1, blue: t.2, alpha: 1)
    }

    /// Что написано на значке: первая буква названия; у нескольких аккаунтов Telegram — «T» с номером по порядку.
    static func letters(for c: WorkChat) -> String {
        if c.isTelegram {
            let all = WorkChatStore.shared.telegrams
            guard all.count > 1, let i = all.firstIndex(where: { $0.id == c.id }) else { return "T" }
            return "T\(i + 1)"
        }
        return c.title.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "•"
    }

    /// Значок страницы — одна функция на полосу, лист добавления и снимки: буква на цветном квадрате.
    /// Значок, который отдал сам сайт (`WorkChat.icon`), подставляется здесь же (KK13); чужих фирменных знаков в сборке нет.
    static func icon(for c: WorkChat, size: CGFloat = iconSize) -> NSImage {
        SidePageSite.siteIcon(c, size: size) ?? letterIcon(letters(for: c), tint(for: c), size: size)
    }

    static func letterIcon(_ text: String, _ color: NSColor, size: CGFloat = iconSize) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: size * 0.27, yRadius: size * 0.27).fill()
            let font = NSFont.systemFont(ofSize: size * (text.count > 1 ? 0.42 : 0.54), weight: .semibold)
            let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
            let box = s.size()
            s.draw(at: NSPoint(x: rect.midX - box.width / 2, y: rect.midY - box.height / 2))
            return true
        }
    }

    // MARK: Меню значка

    /// Меню страницы панели — одно на значок полосы (правая кнопка) и на кнопку «…» в шапке колонки.
    /// Пункты про вид страницы (масштаб, вид для телефона) добавляет сюда KK13.
    static func menu(for c: WorkChat, in wc: BrowserWindowController?) -> NSMenu {
        let m = NSMenu(), model = WorkChatsModel.shared, id = c.id
        m.autoenablesItems = false
        @discardableResult
        func add(_ key: String, _ title: String, enabled: Bool = true, on: Bool = false, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let it = ClosureMenuItem(plain: title, action: action)
            it.identifier = NSUserInterfaceItemIdentifier(key)
            it.isEnabled = enabled
            it.state = on ? .on : .off
            m.addItem(it)
            return it
        }
        m.addItem(note(SidePageKindWords.shared, tip: SidePageKindWords.sharedTip))   // чья страница — первой строкой, как у страницы профиля
        // Сообщения не проверяются — сказано словами; спящую можно разбудить, не открывая колонку.
        let state = model.state(of: c)
        if state != .working { m.addItem(note(SidePageStateWords.line(state), key: "side.state")) }
        if state.isSleeping { add("side.wake", SidePageStateWords.wake) { model.wakeUp(id) }.toolTip = SidePageStateWords.wakeTip }
        add("side.reload", String(localized: "Обновить"), enabled: model.block(c) == nil) { [weak wc] in reload(id, in: wc) }
        add("side.tab", SidePageKindWords.openInTab) { [weak wc] in openInTab(id, in: wc) }.toolTip = SidePageKindWords.openInTabTip
        if c.isTelegram { add("side.pult", String(localized: "Показать в пульте")) { ControlCenter.show(.workChats(id)) } }
        m.addItem(.separator())
        // Звук, уведомления и число — три отдельных решения: одно другого не выключает.
        add("side.mute", String(localized: "Без звука"), on: c.muted) { model.setSound(id, muted: !c.muted) }.toolTip = SidePageSignalWords.mute
        add("side.notify", String(localized: "Уведомления"), on: c.notifies) { model.setNotifies(id, !c.notifies) }.toolTip = SidePageSignalWords.notify
        add("side.count", String(localized: "Показывать число"), on: c.showsCount) { model.setShowsCount(id, !c.showsCount) }.toolTip = SidePageSignalWords.count
        m.addItem(.separator())
        let always = add("side.always", String(localized: "Всегда на связи"), enabled: model.canStayOn(c), on: c.alwaysOn) { model.setAlwaysOn(id, !c.alwaysOn) }
        always.toolTip = SidePanelWords.alwaysOn(c, canTurnOn: model.canStayOn(c))
        always.subtitle = SidePageStateWords.alwaysOnLimit(used: model.alwaysOnCount)   // предел — рядом с переключателем
        add("side.path", String(localized: "Путь в сеть…")) { [weak wc] in SidePageAsk.present(.path(id), in: wc) }
        m.addItem(.separator())
        // Порядок значков: мышью (перетащить) и отсюда, с клавиатуры.
        add("side.up", String(localized: "Поднять выше"), enabled: model.canMove(id, by: -1)) { model.moveInStrip(id, by: -1) }
        add("side.down", String(localized: "Опустить ниже"), enabled: model.canMove(id, by: 1)) { model.moveInStrip(id, by: 1) }
        m.addItem(.separator())
        add("side.rename", String(localized: "Переименовать…")) { [weak wc] in SidePageAsk.present(.rename(id), in: wc) }
        add("side.delete", String(localized: "Удалить…")) { [weak wc] in SidePageAsk.present(.delete(id), in: wc) }
        m.addItem(.separator())
        SidePageSiteMenu.items(for: id).forEach(m.addItem)   // масштаб, вид для телефона, камера и микрофон (KK13) — в конце
        return m
    }

    /// Строка-пояснение в меню: не нажимается.
    static func note(_ title: String, tip: String? = nil, key: String = "side.note") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.identifier = NSUserInterfaceItemIdentifier(key)
        it.isEnabled = false
        it.toolTip = tip
        return it
    }

    /// Пункт меню страницы по его имени («side.reload», «side.mute»…) — для проверок.
    static func item(_ key: String, in m: NSMenu) -> NSMenuItem? { m.items.first { $0.identifier?.rawValue == key } }

    /// Показать меню страницы под мышью (кнопка «…» в шапке колонки).
    static func popUpMenu(for c: WorkChat, in wc: BrowserWindowController?) {
        guard let w = wc?.window ?? ControlCenter.window, let v = w.contentView else { return }
        menu(for: c, in: wc).popUp(positioning: nil, at: v.convert(w.mouseLocationOutsideOfEventStream, from: nil), in: v)
    }

    /// «Обновить»: загруженную страницу перезагрузить; спящую или ещё не открытую — открыть в колонке.
    static func reload(_ id: UUID, in wc: BrowserWindowController?) {
        let model = WorkChatsModel.shared
        // Перезагружает только место, где страница стоит. Из другого окна (в нём «Страница сейчас не в этом окне») она
        // сначала переезжает сюда как есть, без загрузки: набранный в ней текст цел, звонок переезд не пустит.
        let here = wc.map { model.place(id) === $0 } ?? (model.place(id) == nil)
        if let t = model.tab(id), !t.isHibernated, here { t.reload() } else if let wc { model.present(id, in: wc) } else { model.showInPultColumn(id) }
    }

    /// «Открыть во вкладке профиля»: адрес страницы — обычной вкладкой окна, с куками профиля, а не панели. Страница с прокси
    /// и сайт со своим профилем идут общим путём — с правилами ссылок и вопросом, как любая ссылка из панели.
    static func openInTab(_ id: UUID, in wc: BrowserWindowController?) {
        let model = WorkChatsModel.shared
        guard let c = WorkChatStore.shared.chat(id) else { return }
        let u = model.tabAddress(c)   // без разовых кодов, номеров аккаунта и меток отправителя
        let viaProxy = c.path != .direct
        guard let wc, LinkRules.shared.plan([u]).routed.isEmpty, model.opensBeside(wc.ref, viaProxy: viaProxy) else { model.openLinks([u], viaProxy); return }
        _ = wc.newTab(url: u, select: true, byUser: true)
    }
}

/// Дорожка значков: обрезает то, что прокручено за край.
final class SidePanelTrack: NSView {
    override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

/// Край прокрученной дорожки: значки уходят в фон, и малая стрелка говорит, что там есть ещё. Нажатий не берёт.
final class SidePanelFade: NSView {
    static let height: CGFloat = 16
    private let up: Bool

    init(up: Bool) { self.up = up; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let back = NSColor.windowBackgroundColor
        NSGradient(starting: back, ending: back.withAlphaComponent(0))?.draw(in: bounds, angle: up ? 90 : 270)
        let conf = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.secondaryLabelColor]))
        guard let g = NSImage(systemSymbolName: up ? "chevron.compact.up" : "chevron.compact.down", accessibilityDescription: nil)?.withSymbolConfiguration(conf) else { return }
        g.draw(in: NSRect(x: bounds.midX - g.size.width / 2, y: up ? 1 : bounds.height - g.size.height - 1, width: g.size.width, height: g.size.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Значок страницы на полосе (или «+», если страницы нет): рисует себя сам, нажимается, тащится, отдаёт меню.
final class SidePageCell: NSView {
    private(set) var page: WorkChat?
    /// Страница этого профиля (тогда `page` нет): значок с меткой цвета профиля, без перетаскивания.
    private(set) var own: MessengerPanel?
    private var mark = NSColor.secondaryLabelColor
    private(set) var isOpen = false
    private(set) var unread = 0
    /// Проверяет ли страница сообщения: спящая и закрытая приглушены и помечены, число у спящей — серое.
    private(set) var state = SidePageState.working
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    /// У «+»: в списке есть запись, которая не открывается, — оранжевая отметка, как у страницы, которой нужен человек.
    var warns = false { didSet { if warns != oldValue { needsDisplay = true } } }
    weak var strip: SidePanelStrip?
    private var hovered = false
    private var area: NSTrackingArea?

    /// В пульте: страницу сейчас показывает раздел «Telegram» слева (`WorkChatsModel.sectionHolds`).
    private(set) var heldLeft = false

    func show(_ page: WorkChat, open: Bool, unread: Int, state: SidePageState = .working, left: Bool = false) {
        (self.page, isOpen, self.unread, self.state, heldLeft) = (page, open, unread, state, left)
        toolTip = SidePageKindWords.tip(page) + "\n" + SidePageStateWords.tip(state, unread: unread) + (left ? "\n" + PultSideWords.heldLeft : "")
        needsDisplay = true
    }

    func show(own: MessengerPanel, mark: NSColor, open: Bool, unread: Int, state: SidePageState = .working) {
        (self.own, self.mark, isOpen, self.unread, self.state) = (own, mark, open, unread, state)
        toolTip = ProfilePageWords.tip(own) + "\n" + SidePageStateWords.tip(state, unread: unread, own: true)
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    /// Число на значке — как на вкладке: больше 99 — «99+».
    var badge: String? { UnreadCenter.tabText(unread) }

    override func draw(_ dirtyRect: NSRect) {
        let size = min(SidePanelStrip.iconSize, bounds.height - 8)
        let box = NSRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        if isOpen || hovered {
            (isOpen ? NSColor.controlAccentColor.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -4, dy: -4), xRadius: 8, yRadius: 8).fill()
        }
        if isOpen {   // отметка открытой страницы — у края, обращённого к колонке
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: box.midY - 9, width: 3, height: 18), xRadius: 1.5, yRadius: 1.5).fill()
        }
        let image: NSImage
        if let own { image = SidePanelStrip.icon(forOwn: own, mark: mark, size: size) } else if let page { image = SidePanelStrip.icon(for: page, size: size) } else {
            // «+»: кнопка того же размера, что значки, — на своей подложке и обычным вторичным цветом подписи.
            if !hovered {
                NSColor.labelColor.withAlphaComponent(isEnabled ? 0.07 : 0.03).setFill()
                NSBezierPath(roundedRect: box, xRadius: size * 0.27, yRadius: size * 0.27).fill()
            }
            let color: NSColor = isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
            let conf = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold).applying(.init(paletteColors: [color]))
            if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(conf) {
                plus.draw(in: NSRect(x: (bounds.width - plus.size.width) / 2, y: (bounds.height - plus.size.height) / 2, width: plus.size.width, height: plus.size.height))
            }
            if warns { drawMark(box, "exclamationmark", .systemOrange) }
            return
        }
        // Сообщения не проверяются — значок приглушён; почему — отметка в углу и подсказка. «Без звука» вид не меняет.
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: state.isQuiet || heldLeft ? 0.45 : 1, respectFlipped: true, hints: nil)
        drawStateMark(box)
        if heldLeft { drawMark(box, "sidebar.left", .systemBlue) }   // «открыт слева»: значок ведёт в раздел пульта
        guard let badge else { return }
        let text = NSAttributedString(string: badge, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white])
        let w = max(13, text.size().width + 7)
        let pill = NSRect(x: min(box.maxX - w / 2 + 2, bounds.width - w - 1), y: box.minY - 5, width: w, height: 13)
        badgeColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6.5, yRadius: 6.5).fill()
        text.draw(at: NSPoint(x: pill.midX - text.size().width / 2, y: pill.midY - text.size().height / 2))
    }

    /// Число спящей страницы — серое: это последнее известное, а не свежее.
    var badgeColor: NSColor { state.isStale ? .systemGray : .systemRed }

    /// Отметка состояния в нижнем левом углу значка: «луна» — спит, «!» — путь закрыт или страница ждёт человека.
    var stateSymbol: String? { state.isSleeping ? "moon.fill" : state.needsHuman ? "exclamationmark" : nil }

    private func drawStateMark(_ box: NSRect) {
        if heldLeft { return }
        if let stateSymbol { drawMark(box, stateSymbol, state.isSleeping ? .systemIndigo : .systemOrange) }
    }

    private func drawMark(_ box: NSRect, _ symbol: String, _ color: NSColor) {
        let d: CGFloat = 12, dot = NSRect(x: box.minX - 4, y: box.maxY - d + 4, width: d, height: d)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        let conf = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold).applying(.init(paletteColors: [.white]))
        guard let g = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(conf) else { return }
        g.draw(in: NSRect(x: dot.midX - g.size.width / 2, y: dot.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: Мышь

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Нажатие — открыть или закрыть; повели мышь по вертикали — значок переезжает на новое место.
    override func mouseDown(with event: NSEvent) {
        guard let strip else { return }
        let start = strip.convert(event.locationInWindow, from: nil), grab = start.y - frame.minY
        var moved = false, inside = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let at = strip.convert(next.locationInWindow, from: nil)
            inside = frame.contains(at)
            if next.type == .leftMouseUp { break }
            guard let id = page?.id ?? own?.id else { continue }
            if !moved, abs(at.y - start.y) > 4 { moved = true }
            if moved { strip.dragMoved(id, toTop: at.y - grab) }
        }
        if moved { strip.dragEnded() } else if inside { strip.pressed(self) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        own.map { SidePanelStrip.menu(forOwn: $0, in: strip?.controller) } ?? page.map { SidePanelStrip.menu(for: $0, in: strip?.controller) }
            ?? strip.flatMap { self === $0.plus ? SidePanelStrip.plusMenu(in: $0.controller, canAdd: isEnabled) : nil }
    }

    // MARK: VoiceOver и «Команды»

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        guard let title = own.map(ProfilePageWords.tip) ?? page?.title else { return toolTip ?? String(localized: "Добавить страницу") }
        var s = title
        if state != .working { s += ", " + SidePageStateWords.line(state, own: own != nil) }
        if unread > 0 { s += ", " + String(localized: "непрочитанных: \(unread)") }
        if isOpen { s += ", " + String(localized: "открыта") }
        if heldLeft { s += ", " + PultSideWords.heldLeft }
        return s
    }
    override func accessibilityPerformPress() -> Bool { strip?.pressed(self); return strip != nil }

    /// «Команды» VoiceOver: порядок значка без мыши.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        func action(_ name: String, _ step: Int) -> NSAccessibilityCustomAction? {
            if let id = own?.id {
                return ProfileSidePages.shared.canMove(id, by: step) ? NSAccessibilityCustomAction(name: name) { ProfileSidePages.shared.move(id, by: step); return true } : nil
            }
            guard let id = page?.id, WorkChatsModel.shared.canMove(id, by: step) else { return nil }
            return NSAccessibilityCustomAction(name: name) { WorkChatsModel.shared.moveInStrip(id, by: step); return true }
        }
        return [action(String(localized: "Поднять выше"), -1), action(String(localized: "Опустить ниже"), 1)].compactMap { $0 }
    }
}

extension BrowserWindowController {
    /// Поставить или убрать полосу значков; возвращает её ширину в этом окне.
    func placeSideStrip(shown: Bool) -> CGFloat {
        let want = shown && SidePanelStrip.isShown && stack.superview === root
        if want, sideStrip == nil {
            let v = SidePanelStrip(controller: self)
            root.addSubview(v)
            let notes = NotesStripButton(controller: self)   // «Заметки» — над страницами, отдельной кнопкой
            root.addSubview(notes)
            v.tools = notes
            NSLayoutConstraint.activate([v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.topAnchor.constraint(equalTo: notes.bottomAnchor),
                                         v.bottomAnchor.constraint(equalTo: root.bottomAnchor), v.widthAnchor.constraint(equalToConstant: SidePanelStrip.width),
                                         notes.trailingAnchor.constraint(equalTo: root.trailingAnchor), notes.topAnchor.constraint(equalTo: stack.topAnchor),
                                         notes.widthAnchor.constraint(equalToConstant: SidePanelStrip.width), notes.heightAnchor.constraint(equalToConstant: NotesStripButton.height)])
            sideStrip = v
        } else if !want, let v = sideStrip {
            v.tools?.removeFromSuperview()
            v.removeFromSuperview()
            sideStrip = nil
        }
        sideStrip?.reload()   // колонку открыли или закрыли — отметка на значке
        return sideStrip == nil ? 0 : SidePanelStrip.width
    }

    /// Вид → «Панель сайтов» (⌃⌘S): показать или скрыть полосу значков — во всех окнах сразу.
    @objc func toggleSidePanelStrip(_ sender: Any?) { SidePanelStrip.isShown.toggle() }
}

extension SidePanelStrip {
    /// ⌘K: показать или скрыть полосу и по команде на каждую страницу — «Панель сайтов: <название>». Страницы профиля —
    /// только в окне своего профиля (`ProfileSidePages.quickOpenCommands`).
    static var quickOpenCommands: [QuickOpenCommand] {
        typealias W = BrowserWindowController
        let words = ["панель сайтов", "панель", "сбоку", "колонка", "мессенджер", "side panel", "web panel", "sidebar", "messenger"]
        let toggle = QuickOpenCommand("sidePanel", isShown ? String(localized: "Скрыть панель сайтов") : String(localized: "Показать панель сайтов"),
                                      PultSideWords.symbol, keys: "⌃⌘S", words, in: .browser) { $0.send(#selector(W.toggleSidePanelStrip(_:))) }
        return [toggle] + ProfileSidePages.shared.quickOpenCommands + WorkChatStore.shared.chats.map { c in
            QuickOpenCommand("sidePage." + c.id.uuidString, String(localized: "Панель сайтов: \(c.title)"), "sidebar.right",
                             words + [c.title, c.url?.host ?? "telegram"]) { ctx in
                // Из пульта страница открывается в его колонке — туда же, куда ведёт её значок.
                if ctx.scope.isControlCenter {
                    let m = WorkChatsModel.shared
                    if !m.pultHolds(c.id) { m.togglePultPage(c.id) }
                    return
                }
                guard let wc = ctx.origin else { AppFocus.beep(); return }
                WorkChatsModel.shared.present(c.id, in: wc)
            }
        }
    }
}
