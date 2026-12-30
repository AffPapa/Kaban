import AppKit

/// Полоса вкладок в стиле Safari 26–27: вкладки лежат в скруглённой «дорожке» с отступом от краёв окна и делят её
/// ширину поровну, при нехватке места — минимальная ширина и прокрутка; закреплённые — узкие, со значком, всегда слева.
/// Вкладка перетаскивается «под пальцем», соседи расступаются; открытие, закрытие и перестановка — плавные
/// (`Motion`, с уважением «Уменьшить движение»). Пока курсор над полосой, после закрытия вкладки ширины не меняются —
/// можно закрывать подряд, не двигая мышь.
/// Кнопки «+» на полосе нет — как в Safari, она в панели окна; двойной щелчок по пустому месту — новая вкладка.
///
/// Раскладка файлов: здесь — полоса (раскладка, наведение, перетаскивание, прокрутка); `TabItemView` — одна вкладка
/// и её крестик; `TabMenu` — меню вкладки; `VerticalTabsView` — вкладки списком слева.
/// Все цвета и размеры — в `UI/Design/TabStripStyle.swift`.
@MainActor
final class TabStripView: NSView {
    weak var controller: BrowserWindowController?
    private var items: [TabItemView] = []
    private let scroll = TabScrollView()
    private let content = TabStripContentView()
    private var lastSelected: ObjectIdentifier?
    private var lastCount = 0
    private var lastWidth: CGFloat = 0
    /// Сколько раз полоса пересобиралась целиком (для проверок: смена выбранной вкладки её не пересобирает).
    private(set) var reloadCount = 0
    /// Следующую раскладку провести плавно (сменился набор или порядок вкладок, отпустили вкладку, курсор ушёл с полосы).
    private var animateNextLayout = false
    /// Вкладки, которые только что появились: проявляются, пока соседи освобождают место.
    private var appearing: Set<ObjectIdentifier> = []
    /// Ширина обычной вкладки, которую держим после закрытия вкладки мышью, пока курсор над полосой.
    private(set) var heldWidth: CGFloat?
    private var normalWidth: CGFloat = 0
    /// Место каждой вкладки в её родителе (для перетаскивания: вкладка под курсором стоит не на своём месте).
    private var slots: [ObjectIdentifier: NSRect] = [:]
    private var dragging: (item: TabItemView, startX: CGFloat)?

    static let pinnedWidth = TabStripMetrics.pinnedWidth
    static let minTabWidth = TabStripMetrics.minTabWidth
    static let sideInset = TabStripMetrics.sideInset

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(String(localized: "Вкладки"))

        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .allowed
        scroll.documentView = content
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        content.strip = self
        addSubview(scroll)
        registerForDraggedTypes([TabDragPayload.type])
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
        }
    }

    /// Окно закрывается — отпускаем вкладки сразу. Само окно AppKit может держать ещё долго (оно уже закрыто, но объект
    /// жив, пока не опустеет пул автоосвобождения главного потока), а через «окно → полоса → вкладка → WKWebView»
    /// всё это время оставалось бы занятым хранилище WebKit профиля: его нельзя удалить, пока жив хоть один WKWebView.
    @objc private func windowWillClose() { releaseTabs() }

    func releaseTabs() {
        items.forEach { $0.removeFromSuperview() }
        items = []
        lastSelected = nil
        slots = [:]
        appearing = []
        dragging = nil
    }

    /// Дорожка, в которой лежат вкладки: капсула с отступом от краёв окна. Сама полоса прозрачная.
    var trackRect: NSRect {
        NSRect(x: Self.sideInset, y: TabStripMetrics.trackInsetBottom, width: max(0, bounds.width - 2 * Self.sideInset),
               height: max(0, bounds.height - TabStripMetrics.trackInsetBottom - TabStripMetrics.trackInsetTop))
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = trackRect
        TabStripColors.bar.setFill()
        NSBezierPath(roundedRect: t, xRadius: t.height / 2, yRadius: t.height / 2).fill()
    }

    @objc private func newTab() { controller?.newTab(url: nil, select: true) }

    /// Правая кнопка по пустому месту полосы — то же меню, что у «+».
    override func menu(for event: NSEvent) -> NSMenu? { TabClipboard.plusMenu { [weak self] in self?.controller } }

    /// Двойной щелчок по пустому месту полосы — новая вкладка (как в Safari).
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { newTab() } else { super.mouseDown(with: event) }
    }

    func reload() {
        guard let c = controller else { return }
        reloadCount += 1
        // Вкладки переиспользуются: не мигают, не теряют наведение и перетаскивание.
        var old: [ObjectIdentifier: TabItemView] = [:]
        for v in items { old[ObjectIdentifier(v.tab)] = v }
        let before = items.map { ObjectIdentifier($0.tab) }
        let hadTabs = !items.isEmpty
        items = c.tabs.map { tab in
            let id = ObjectIdentifier(tab)
            let v: TabItemView
            if let known = old.removeValue(forKey: id) { v = known } else {
                v = TabItemView(tab: tab, strip: self)
                if hadTabs { appearing.insert(id) }
                heldWidth = nil   // новая вкладка — ширины считаются заново
            }
            let parent: NSView = tab.pinned ? self : content
            if v.superview !== parent { v.removeFromSuperview(); parent.addSubview(v) }
            return v
        }
        old.values.forEach { $0.removeFromSuperview() }
        for id in old.keys { slots[id] = nil; appearing.remove(id) }
        if let d = dragging, d.item.superview == nil { dragging = nil }
        if hadTabs, before != items.map({ ObjectIdentifier($0.tab) }) { animateNextLayout = true }
        let beside = c.split.otherShown
        items.forEach { $0.isBeside = $0.tab === beside; $0.refresh(selected: $0.tab === c.selectedTab) }
        needsLayout = true
    }

    func update(_ tab: BrowserTab) {
        items.first { $0.tab === tab }?.refresh(selected: tab === controller?.selectedTab)
    }

    /// Сменилась только выбранная вкладка: обновляются бывшая и новая, остальные не трогаются.
    /// Если набор вкладок на полосе уже не тот, что в окне, — обычная пересборка.
    func selectionChanged() {
        guard let c = controller else { return }
        guard items.count == c.tabs.count, zip(items, c.tabs).allSatisfy({ $0.tab === $1 }) else { reload(); return }
        let sel = c.selectedTab
        let beside = c.split.otherShown
        for v in items { v.isBeside = v.tab === beside }
        for v in items where v.isSelected != (v.tab === sel) { v.refresh(selected: v.tab === sel) }
        updateDividers()
        if sel.map(ObjectIdentifier.init) != lastSelected { needsLayout = true }   // раскладка подвинет выбранную в поле зрения
    }

    /// Вкладка на полосе (для проверок).
    func itemView(for tab: BrowserTab) -> TabItemView? { items.first { $0.tab === tab } }

    /// Уже этого закреплённая не становится: значок 16 пт с полями.
    static let pinnedFloor: CGFloat = 24

    /// Ширина закреплённой вкладки. Обычно 40 пт; когда закреплённых столько, что обычным не остаётся места даже на
    /// одну вкладку (узкое окно, 13–14 закреплённых), закреплённые сужаются — обычные и крайние закреплённые остаются видны.
    static func pinnedWidth(count: Int, normal: Int, track: CGFloat) -> CGFloat {
        guard count > 0 else { return pinnedWidth }
        let reserve = normal > 0 ? minTabWidth : 0
        return max(pinnedFloor, min(pinnedWidth, floor((track - reserve) / CGFloat(count))))
    }

    override func layout() {
        super.layout()
        let track = trackRect
        let h = track.height
        let pinned = items.filter { $0.tab.pinned }
        let normal = items.filter { !$0.tab.pinned }
        let pw = Self.pinnedWidth(count: pinned.count, normal: normal.count, track: track.width)
        let scrollFrame = NSRect(x: track.minX + pw * CGFloat(pinned.count), y: track.minY,
                                 width: max(0, track.width - pw * CGFloat(pinned.count)), height: h)
        let avail = scrollFrame.width
        if avail != lastWidth { heldWidth = nil }   // окно сменило ширину — ширины считаются заново
        let n = CGFloat(normal.count)
        let fair = normal.isEmpty ? 0 : max(Self.minTabWidth, floor(avail / n))
        let w = heldWidth.map { min($0, fair) } ?? fair
        normalWidth = w
        let total = max(avail, w * n)
        let animated = animateNextLayout && Motion.allowed(in: window)
        animateNextLayout = false

        // Новые вкладки встают на место сразу, прозрачными, и проявляются; остальные съезжаются плавно.
        var fresh: [TabItemView] = []
        func target(_ v: TabItemView, _ r: NSRect) {
            let id = ObjectIdentifier(v.tab)
            if appearing.contains(id), animated { v.frame = r; v.alphaValue = 0; fresh.append(v) }
            slots[id] = r
        }
        var x = track.minX
        for v in pinned { target(v, NSRect(x: x, y: track.minY, width: pw, height: h)); x += pw }
        for (i, v) in normal.enumerated() {
            let isLast = i == normal.count - 1
            // Последняя добирает остаток до края (кроме случая, когда ширины придержаны после закрытия мышью).
            let vw = isLast && heldWidth == nil ? total - w * CGFloat(i) : w
            target(v, NSRect(x: w * CGFloat(i), y: 0, width: vw, height: h))
        }
        appearing = []

        let apply = {
            self.scroll.frame = scrollFrame
            self.scroll.layer?.cornerRadius = h / 2
            self.content.frame = NSRect(x: 0, y: 0, width: total, height: h)
            for v in self.items {
                guard let r = self.slots[ObjectIdentifier(v.tab)] else { continue }
                if let d = self.dragging, d.item === v {   // вкладка под курсором: место ей держим, но стоит она там, где курсор
                    var f = r; f.origin.x = v.frame.minX
                    self.place(v, f)
                } else {
                    self.place(v, r)
                }
                if animated { v.layoutSubtreeIfNeeded() }   // содержимое вкладки едет вместе с ней, а не прыгает
            }
            fresh.forEach { $0.alphaValue = 1 }
        }
        if animated { Motion.run(Motion.tabs, in: window, apply) } else { apply() }

        // Выбранную вкладку держим в поле зрения, когда сменился выбор или число вкладок.
        let sel = controller?.selectedTab.map(ObjectIdentifier.init)
        if dragging == nil, sel != lastSelected || items.count != lastCount || avail != lastWidth,
           let v = normal.first(where: { $0.isSelected }), let r = slots[ObjectIdentifier(v.tab)] {
            content.scrollToVisible(r)
        }
        lastSelected = sel
        lastCount = items.count
        lastWidth = avail
        updateHover()
    }

    /// Поставить вкладку на место; её собственная раскладка нужна, только если изменился размер.
    private func place(_ v: TabItemView, _ r: NSRect) {
        guard v.frame != r else { return }
        let resized = v.frame.size != r.size
        v.frame = r
        if resized { v.needsLayout = true }
    }

    /// Закрытие вкладки крестиком или средней кнопкой мыши: пока курсор над полосой, ширины остальных вкладок
    /// не меняются — следующая вкладка оказывается под курсором, и её можно закрыть тем же щелчком (как в Safari).
    func closeByPointer(_ tab: BrowserTab) {
        if tab.pinned { return }   // колёсиком мыши закреплённую не закрыть
        let inside = pointerInsideOverride ?? window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        if !tab.pinned, normalWidth > 0, inside { heldWidth = normalWidth }
        controller?.closeByUser(tab)
    }

    /// Для проверок: считать, что курсор над полосой (true) или вне её (false); nil — смотреть на настоящий курсор.
    var pointerInsideOverride: Bool?

    /// Курсор ушёл с полосы — вкладки плавно занимают всю дорожку.
    func releaseHeldWidth() {
        guard heldWidth != nil else { return }
        heldWidth = nil
        animateNextLayout = true
        needsLayout = true
    }

    // MARK: Наведение и разделители


    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp, moves: true)
    }

    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { updateHover(clear: true); releaseHeldWidth() }
    @objc private func clipScrolled() { updateHover() }

    /// Подсветка по положению курсора считается здесь, а не в каждой вкладке: после закрытия вкладки
    /// под курсором оказывается соседняя — она сразу подсвечена, и её можно закрыть следующим щелчком.
    func updateHover(clear: Bool = false) {
        var hovered: TabItemView?
        if !clear, let win = window {
            let p = win.mouseLocationOutsideOfEventStream
            let inStrip = bounds.contains(convert(p, from: nil))
            let inScroll = scroll.bounds.contains(scroll.convert(p, from: nil))
            hovered = inStrip ? items.first { v in
                guard v.superview != nil, v.bounds.contains(v.convert(p, from: nil)) else { return false }
                return v.tab.pinned || inScroll
            } : nil
        }
        for v in items { v.hovering = v === hovered }
        updateDividers()
    }

    /// Тонкие вертикальные разделители между неактивными вкладками; рядом с активной и под курсором — скрыты.
    private func updateDividers() {
        for (i, v) in items.enumerated() {
            guard i + 1 < items.count else { v.showsDivider = false; continue }
            let next = items[i + 1]
            v.showsDivider = !(v.isSelected || v.hovering || next.isSelected || next.hovering)
        }
    }

    // MARK: Перетаскивание вкладок

    /// Вкладку тащат: она едет за курсором (в пределах своих — закреплённых или обычных), а когда её край
    /// проходит середину соседа, они меняются местами — сосед плавно переезжает на освободившееся место.
    func dragMoved(_ item: TabItemView, deltaX: CGFloat) {
        guard let c = controller, items.contains(where: { $0 === item }) else { return }
        if dragging?.item !== item {
            dragging = (item, item.frame.minX)
            item.isDragged = true
        }
        guard let start = dragging?.startX else { return }
        let group = items.filter { $0.tab.pinned == item.tab.pinned }.compactMap { slots[ObjectIdentifier($0.tab)] }
        guard let lo = group.map(\.minX).min(), let hi = group.map(\.minX).max() else { return }
        var f = item.frame
        f.origin.x = max(lo, min(hi, start + deltaX))
        item.frame = f
        // Перестановка: по одной вкладке за шаг, пока край вкладки дальше середины соседа.
        for _ in 0..<items.count {
            guard let i = items.firstIndex(where: { $0 === item }) else { break }
            if i + 1 < items.count, items[i + 1].tab.pinned == item.tab.pinned,
               let next = slots[ObjectIdentifier(items[i + 1].tab)], item.frame.maxX > next.midX {
                c.move(tab: item.tab, to: i + 1)
            } else if i > 0, items[i - 1].tab.pinned == item.tab.pinned,
                      let prev = slots[ObjectIdentifier(items[i - 1].tab)], item.frame.minX < prev.midX {
                c.move(tab: item.tab, to: i - 1)
            } else {
                break
            }
            animateNextLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    // MARK: Вкладки из других окон

    /// Курсор (в координатах окна) далеко за пределами полосы: пора нести вкладку, а не двигать по полосе.
    func isFarOut(_ windowPoint: NSPoint) -> Bool {
        let p = convert(windowPoint, from: nil), d = TabTearOff.distance
        return p.y < -d || p.y > bounds.height + d || p.x < -d || p.x > bounds.width + d
    }

    /// Номер, над которым встанет вкладка, брошенная в точку `x` (в координатах полосы): перед первой, чья середина правее.
    func dropRow(atX x: CGFloat) -> Int {
        guard let c = controller else { return 0 }
        for v in items {
            if convert(v.bounds, from: v).midX > x, let i = c.tabs.firstIndex(where: { $0 === v.tab }) { return i }
        }
        return c.tabs.count
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { TabDragPayload.accepted(sender, by: controller) == nil ? [] : .move }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let c = controller, let d = TabDragPayload.accepted(sender, by: c) else { return false }
        guard c.drop(d.tab, from: d.from, above: dropRow(atX: convert(sender.draggingLocation, from: nil).x)) else { return false }
        if d.from !== c { KabanLock.shared.present(c, key: true) }
        return true
    }

    /// Вкладку отпустили — плавно встаёт на своё место.
    func dragEnded(_ item: TabItemView) {
        guard dragging?.item === item else { return }
        dragging = nil
        item.isDragged = false
        animateNextLayout = true
        needsLayout = true
    }

    /// Сдвиг вкладки на одно место (для проверок и клавиатуры): больше половины ширины — меняется местами с соседом.
    func drag(_ item: TabItemView, deltaX: CGFloat) {
        guard let c = controller, let i = items.firstIndex(where: { $0 === item }) else { return }
        let w = item.frame.width
        if deltaX > w / 2, i + 1 < items.count, items[i + 1].tab.pinned == item.tab.pinned {
            c.move(tab: item.tab, to: i + 1)
        } else if deltaX < -w / 2, i > 0, items[i - 1].tab.pinned == item.tab.pinned {
            c.move(tab: item.tab, to: i - 1)
        }
    }
}

/// Холст прокручиваемой части полосы. Двойной щелчок по пустому месту — новая вкладка.
@MainActor
final class TabStripContentView: NSView {
    weak var strip: TabStripView?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { strip?.controller?.newTab(url: nil, select: true) } else { super.mouseDown(with: event) }
    }
}

/// Горизонтальная прокрутка вкладок: обычное колесо мыши тоже листает вбок.
@MainActor
final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let doc = documentView else {
            super.scrollWheel(with: event); return
        }
        let clip = contentView
        let maxX = max(0, doc.frame.width - clip.bounds.width)
        guard maxX > 0 else { return }
        var o = clip.bounds.origin
        o.x = min(maxX, max(0, o.x - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : TabStripMetrics.wheelStep)))
        clip.scroll(to: o)
        reflectScrolledClipView(clip)
    }
}
