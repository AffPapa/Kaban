import AppKit

/// Левое меню вкладок окна: состояние (полное, значки, скрыто), переключение, всплытие над страницей, ширина при перетаскивании границы.
/// Сам список рисует `VerticalTabsView`; здесь только решения. Страницу меню сдвигает на `width` (скрытое — на ноль);
/// всплывшее меню страницу не двигает и не перерисовывает — оно ложится поверх.
@MainActor
final class TabSidebar: SidebarPeekDriver {
    private unowned let controller: BrowserWindowController
    private(set) var state: TabSidebarState
    /// Последний показанный вид: к нему возвращает «показать» после «скрыть».
    private(set) var lastShown: TabSidebarState
    /// Граница в руках: меню шириной под мышью, состояние сменится только при отпускании.
    private(set) var isDragging = false
    private var dragX: CGFloat = 0
    private var hot: TabSidebarHotEdge?
    /// Что сейчас нарисовано (чтобы не пересчитывать впустую).
    private var applied: Applied?
    /// Раскладка при прошлой расстановке: по ней видно, что «Только слева» выбрали только что.
    private var settledLayout: TabLayout?

    private struct Applied: Equatable { var vertical: Bool; var state: TabSidebarState; var peeking: Bool }

    init(controller: BrowserWindowController) {
        self.controller = controller
        let s = TabSidebarMemory.state(for: controller.ref)
        state = s
        lastShown = s == .hidden ? .full : s
        super.init { [weak controller] _ in controller?.updateChrome() }
        pointerProbe = { [weak self] in self?.pointerIsOver() ?? false }
    }

    // MARK: Что показано

    /// Левое меню в этой раскладке есть: «Сверху и слева» или «Только слева».
    var isEnabled: Bool { BrowserApp.shared.settings.tabLayout.hasSideList }
    /// Меню заменяет полосу вкладок сверху: только при явном выборе «Только слева» и пока меню показано (полное или значки).
    /// Меню скрыто — полоса возвращается: состояния, в котором вкладок не видно нигде, нет.
    var hidesStrip: Bool { BrowserApp.shared.settings.tabLayout == .vertical && state != .hidden }
    /// Место, которое меню занимает у страницы.
    var width: CGFloat {
        guard isEnabled else { return 0 }
        if isDragging { return max(TabSidebarMetrics.railWidth, min(TabSidebarMetrics.fullWidth, dragX)) }
        return state.width
    }
    var isPeeking: Bool { peek.isOpen }

    // MARK: Смена состояния

    /// Поставить состояние. Окна того же профиля меняются вместе; профиль запоминает его.
    func set(_ new: TabSidebarState, remember: Bool = true) {
        resetPeek()
        isDragging = false
        // Меню позвали из раскладки «Сверху»: оно встаёт рядом с полосой вкладок, полоса остаётся.
        let layoutChanged = !isEnabled
        if layoutChanged { BrowserApp.shared.settings.tabLayout = .both }
        adopt(new)
        if remember { TabSidebarMemory.set(new, for: controller.ref) }
        for w in BrowserApp.shared.windows.controllers where w !== controller && w.ref == controller.ref { w.sidebar.adopt(new) }
        // Раскладка вкладок общая для всех окон; состояние меню — у окон одного профиля.
        for w in BrowserApp.shared.windows.controllers where layoutChanged || w.ref == controller.ref { w.updateChrome() }
        if !BrowserApp.shared.windows.controllers.contains(where: { $0 === controller }) { controller.updateChrome() }
    }

    /// Принять состояние, пришедшее от окна того же профиля (без запоминания и без перерисовки).
    func adopt(_ new: TabSidebarState) {
        resetPeek()
        state = new
        if new != .hidden { lastShown = new }
        applied = nil
    }

    /// Кнопка в строке окна и ⇧⌘L: показать меню или спрятать.
    func toggleVisible() {
        if !isEnabled { set(lastShown) } else { set(state == .hidden ? lastShown : .hidden) }
    }

    /// «Значки ↔ полное»: двойной щелчок по границе и пункт меню.
    func toggleRail() {
        if peek.isOpen { set(.full); return }
        set(state == .full ? .icons : .full)
    }

    /// Кнопка в шапке полного меню: сжать до значков, а у всплывшего — закрепить как есть.
    func collapseOrPin() { peek.isOpen ? set(.full) : set(.icons) }

    // MARK: Всплытие

    /// Мышь пришла на полосу значков или на край окна при скрытом меню.
    func pointerEntered() {
        guard isEnabled, state != .full, !isDragging else { return }
        entered()
    }

    func pointerExited() {
        guard isEnabled, state != .full else { return }
        exited()
    }

    private func pointerIsOver() -> Bool {
        guard let w = controller.window, w.isVisible else { return false }
        let p = w.convertPoint(fromScreen: NSEvent.mouseLocation)
        let r = controller.root
        let local = r.convert(p, from: nil)
        if let v = controller.verticalTabsIfBuilt, !v.isHidden, v.frame.contains(local) { return true }
        return state == .hidden && local.x >= 0 && local.x <= TabSidebarMetrics.hotEdge && r.bounds.contains(local)
    }

    // MARK: Граница в руках

    func dragBegan() {
        guard isEnabled, !peek.isOpen else { return }
        cancelTimers()
        isDragging = true
        dragX = state.width
    }

    /// `x` — положение мыши от левого края окна.
    func dragMoved(toX x: CGFloat) {
        guard isDragging else { return }
        dragX = x
        controller.updateChrome()
    }

    func dragEnded() {
        guard isDragging else { return }
        let target = TabSidebarState.snapped(width: dragX)
        isDragging = false
        set(target)
    }

    /// Куда прилипнет меню, если границу отпустить сейчас (для живого вида и проверок).
    var dragTarget: TabSidebarState { TabSidebarState.snapped(width: dragX) }

    // MARK: Раскладка окна

    /// Расставить меню по состоянию. Зовёт `BrowserWindowController.updateChrome` внутри плавного перехода.
    /// true — что-то поменялось и нужен переход.
    func needsLayout(vertical: Bool) -> Bool {
        applied != Applied(vertical: vertical, state: state, peeking: peek.isOpen) || isDragging
    }

    /// Вертикальные вкладки включили из настроек или меню «Раскладка», а меню было скрыто: человек ждёт увидеть вкладки.
    /// Зовётся до расчёта отступа страницы (`updateChrome`): иначе отступ считался по скрытому меню, и меню ложилось
    /// поверх страницы до следующего обновления.
    /// То же, когда из «Сверху и слева» со скрытым меню выбрали «Только слева». Окно, которое открылось уже таким
    /// (перезапуск, новое окно), меню не раскрывает: скрытое меню — выбор человека, вкладки у него сверху.
    func settle(vertical: Bool) {
        let layout = BrowserApp.shared.settings.tabLayout
        defer { settledLayout = layout }
        guard vertical, state == .hidden else { return }
        let turnedOn = applied?.vertical == false
        let onlySide = layout == .vertical && settledLayout != nil && settledLayout != .vertical
        if turnedOn || onlySide { state = lastShown; TabSidebarMemory.set(state, for: controller.ref) }
    }

    func apply(vertical: Bool, animated: Bool) {
        settle(vertical: vertical)
        let now = Applied(vertical: vertical, state: state, peeking: peek.isOpen)
        defer { applied = now }
        let showList = vertical && (state != .hidden || peek.isOpen)
        hotEdge(visible: vertical && state == .hidden && !peek.isOpen)
        guard showList || controller.verticalTabsIfBuilt != nil else { return }
        let v = controller.verticalTabs
        let rail = vertical && state == .icons && !peek.isOpen
        var look: VerticalTabsView.Look = rail ? .rail : .full
        var width: CGFloat = rail ? TabSidebarMetrics.railWidth : TabSidebarMetrics.fullWidth
        if isDragging {   // за границей идёт мышь: ширина под ней, вид — по середине между значками и полным
            width = max(TabSidebarMetrics.railWidth, min(TabSidebarMetrics.fullWidth, dragX))
            look = dragX >= TabSidebarMetrics.fullBelow ? .full : .rail
            v.alphaValue = dragX < TabSidebarMetrics.hideBelow ? 0.4 : 1
        } else if v.alphaValue != 1 { v.alphaValue = 1 }
        let wasHidden = v.isHidden
        if wasHidden, showList {
            // Выезжает слева: сначала за краем, потом на место.
            v.leadingConstraint.constant = -TabSidebarMetrics.fullWidth
            v.isHidden = false
            controller.root.layoutSubtreeIfNeeded()
        }
        v.setLook(look, peeking: peek.isOpen)
        if peek.isOpen || (wasHidden && showList) { controller.root.addSubview(v, positioned: .above, relativeTo: controller.stack) }
        v.widthConstraint.constant = width
        v.leadingConstraint.constant = showList ? 0 : -TabSidebarMetrics.fullWidth
        if wasHidden, showList { v.reload() }
        if !showList { hideAfterSlide(v, animated: animated) }
    }

    /// Скрытое меню уезжает за край; убрать его с экрана, когда доехало (если за это время его не позвали обратно).
    private func hideAfterSlide(_ v: VerticalTabsView, animated: Bool) {
        guard animated, Motion.allowed(in: controller.window) else { v.isHidden = true; return }
        Task { @MainActor [weak self, weak v] in
            try? await Task.sleep(nanoseconds: UInt64((Motion.bars + 0.05) * 1_000_000_000))
            guard let self, let v, !self.listShown else { return }
            v.isHidden = true
        }
    }

    /// Список на экране: меню показано, либо всплыло над страницей.
    var listShown: Bool { isEnabled && (state != .hidden || peek.isOpen) }

    private func hotEdge(visible: Bool) {
        if visible {
            if hot == nil {
                let h = TabSidebarHotEdge()
                h.controller = controller
                controller.root.place(h, top: 0, leading: 0, bottom: 0, width: TabSidebarMetrics.hotEdge)
                hot = h
            }
            hot?.isHidden = false
        } else {
            hot?.isHidden = true
        }
    }

    /// Для проверок: зона у края окна.
    var hotEdgeView: NSView? { hot }
}
