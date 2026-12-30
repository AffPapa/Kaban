import AppKit
import WebKit

/// Две страницы рядом в одном окне.
///
/// Главное правило: рабочая половина — это всегда выбранная вкладка окна (`selectedTab`). Поэтому адресная строка, замок,
/// ключ, поиск по странице, печать и все команды меню сами относятся к ней, а половину меняет только обычный выбор вкладки.
/// Рабочей половина становится от щелчка в любом её месте (`pointed`) и от перехода фокуса клавиатуры (`webViewFocused`).
/// Вопрос сайта, режим чтения и заглушка видео кладутся в половину своей вкладки (`BrowserWindowController.pageArea`).
///
/// Пара одна на окно. Открыли третью вкладку — она показана одна, пара ждёт; вернулись к любой из двух — снова рядом.
/// Пока половин нет, здесь ничего не построено: страница лежит прямо в `webContainer`, как всегда.
@MainActor
final class SplitPages {
    private weak var wc: BrowserWindowController?
    var controller: BrowserWindowController? { wc }
    private(set) var pair: SplitPair?
    private(set) var view: SplitView?
    private var monitor: Any?

    init(controller: BrowserWindowController) { wc = controller }

    // MARK: Кто где

    func tab(_ side: SplitSide) -> BrowserTab? { pair.flatMap { p in wc?.tabs.first { $0.id == p[side] } } }

    /// Вторая вкладка пары (показана пара или нет).
    func partner(of tab: BrowserTab) -> BrowserTab? { pair?.side(of: tab.id).flatMap { self.tab($0.other) } }
    func contains(_ tab: BrowserTab) -> Bool { pair?.side(of: tab.id) != nil }

    /// Синхронизатор повторяет действия рабочей страницы: две страницы в таком окне смешали бы, что повторять, —
    /// пока окно в синхронизации, страница показывается одна, а пара возвращается после.
    var isPausedBySync: Bool { wc?.syncRole != SyncRole.none }

    /// Если выбрать эту вкладку, она встанет рядом со своей парой.
    func willShow(_ tab: BrowserTab) -> Bool { !isPausedBySync && partner(of: tab) != nil }

    /// Половины сейчас на экране.
    var isShown: Bool { view != nil && view?.solo == nil }

    private func pane(of tab: BrowserTab) -> SplitPaneView? { view?.panes.first { $0.tab === tab } }
    /// Место страницы вкладки в половине; nil — вкладка сейчас не в половине.
    func area(of tab: BrowserTab) -> NSView? { pane(of: tab)?.content }
    func shows(_ tab: BrowserTab) -> Bool { pane(of: tab) != nil }

    /// Вторая видимая вкладка — не та, где человек работает.
    var otherShown: BrowserTab? {
        guard isShown, let sel = wc?.selectedTab else { return nil }
        return view?.panes.compactMap(\.tab).first { $0 !== sel }
    }

    // MARK: Показ (зовёт окно)

    /// Поставить обе страницы. Повторный вызов с той же парой страницы не трогает: меняется только рабочая половина.
    func mount() {
        guard let wc, let pair, let l = tab(.leading), let t = tab(.trailing) else { return }
        let v: SplitView
        if let view { v = view } else {
            wc.webContainer.subviews.forEach { $0.removeFromSuperview() }
            v = SplitView(split: self)
            view = v
            wc.webContainer.fill(with: v, below: true)
            listen()
        }
        v.arrange(pair)
        fill(v.leading, l)
        fill(v.trailing, t)
        refresh()
    }

    private func fill(_ pane: SplitPaneView, _ tab: BrowserTab) {
        pane.take(tab)
        tab.lastActive = Date()
        SleepWatch.shared.humanCame(to: tab)   // половину показали посреди короткой проверки спящей вкладки — она остаётся бодрствовать
        tab.wake()
        attachPage(of: tab)
    }

    /// Страница встаёт в свою половину, если она «ничья». Страницу на весь экран и страницу в окне видео не забираем.
    func attachPage(of tab: BrowserTab) {
        guard let area = area(of: tab) else { return }
        if tab.isInVideoPanel { VideoWindows.shared.showPlaceholder(for: tab); return }
        let wv = tab.webView
        guard wv.superview !== area, !BrowserWindowController.isInElementFullscreen(tab) else { return }
        area.fill(with: wv, below: true)
    }

    /// Половины убраны с экрана (пара при этом может остаться).
    func unmount() {
        guard let v = view else { return }
        view = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for p in [v.leading, v.trailing] {
            p.tab?.lastActive = Date()   // обе были на виду: срок сна считается с этой минуты
            p.clear()
        }
        v.removeFromSuperview()
    }

    /// Осталась одна вкладка, а её страница на весь экран: из половины её не вынимаем, половина занимает всё место.
    func keepOnly(_ tab: BrowserTab) { if let v = view, let p = pane(of: tab) { v.showOnly(p) } }

    /// Заголовки половин и чьи сейчас клавиши.
    func refresh() {
        guard let wc, let view, view.solo == nil else { return }
        for p in view.panes {
            guard let t = p.tab else { continue }
            p.refresh(focused: t === wc.selectedTab, waits: waits(t))
        }
    }

    func tabChanged(_ tab: BrowserTab) { if view != nil, shows(tab) { refresh() } }

    /// Вторая половина ждёт человека: вопрос сайта, вход на сайт или полоска («Сохранить пароль?»). Лист входа и полоски
    /// показываются только рабочей половине — иначе непонятно, чьи они; на второй стоит отметка.
    private func waits(_ tab: BrowserTab) -> Bool {
        guard let wc, tab !== wc.selectedTab else { return false }
        return tab.pendingQuestion != nil || wc.infoBars.contains { $0.tabID == tab.id }
    }

    // MARK: Рабочая половина

    func focus(_ tab: BrowserTab) {
        guard let wc, shows(tab), wc.selectedTab !== tab else { return }
        wc.select(tab)
    }

    /// Страница получила клавиатуру (щелчок или обход клавишей Tab): печатают в неё — значит, она и рабочая.
    func webViewFocused(_ tab: BrowserTab) {
        guard let wc, view != nil, shows(tab), wc.selectedTab !== tab else { return }
        wc.focusHalf(tab)
        // Поверх страницы вопрос сайта — клавиши ему, а не странице под ним (после того как окно закончит смену фокуса).
        if tab.pendingQuestion != nil { Task { @MainActor [weak wc] in wc?.refreshQuestionOverlay() } }
    }

    private func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.pointed(in: e.window, at: e.locationInWindow) }
            return e
        }
    }

    /// Нажали мышью где угодно в половине — в странице, в вопросе сайта, в режиме чтения: она рабочая ещё до самого нажатия,
    /// поэтому и меню правой кнопки, и ответ относятся к ней. Кнопки заголовка половину не переключают.
    func pointed(in window: NSWindow?, at point: NSPoint) {
        guard let window, window === wc?.window, window.attachedSheet == nil, let v = view, let frame = window.contentView?.superview,
              let hit = frame.hitTest(frame.convert(point, from: nil)) else { return }
        guard let p = v.panes.first(where: { hit.isDescendant(of: $0) }), let tab = p.tab, !(hit is NSButton && hit.isDescendant(of: p.header)) else { return }
        focus(tab)
    }

    // MARK: Составить и разобрать пару

    /// Поставить вкладку рядом с другой. `focus` — в какой половине работать дальше.
    @discardableResult
    func open(_ tab: BrowserTab, beside anchor: BrowserTab, side: SplitSide = .trailing, narrow: Bool = false, focus: BrowserTab) -> Bool {
        guard let wc, tab !== anchor, canChange() else { return false }
        guard !tab.isSettings, !anchor.isSettings else { AppFocus.beep(); return false }   // у «Настроек» страницы нет — половина была бы пустой
        var p = SplitPair(leading: anchor.id, trailing: tab.id)
        if side == .leading { p = p.swapped }
        if let old = pair, let s = old.side(of: anchor.id), old.narrow != nil || !narrow {
            // У страницы пара уже есть: новая вкладка встаёт на место второй, ширины и стороны прежние.
            p = old
            p[s.other] = tab.id
            if narrow { p.narrow = s.other } else if p.narrow == s.other { p.narrow = nil }
        } else if narrow { p.narrow = side }
        pair = p
        wc.relayout(select: focus)
        return true
    }

    /// Менять половины нельзя, пока окно в синхронизаторе или страница на весь экран.
    func canChange() -> Bool {
        guard let wc else { return false }
        if isPausedBySync {
            Toast.show("Окно участвует в синхронизации — страницы рядом вернутся после неё", in: wc.window)
            return false
        }
        if wc.tabs.contains(where: { (shows($0) || $0 === wc.selectedTab) && BrowserWindowController.isInElementFullscreen($0) }) { AppFocus.beep(); return false }
        return true
    }

    func swapHalves() {
        guard let p = pair, canChange() else { return }
        pair = p.swapped
        guard let view, let pair else { return }
        view.swapPanes()
        view.arrange(pair)
        refresh()
    }

    /// Показывать по одной: обе вкладки остаются, рабочая — на экране.
    func separate() {
        guard let wc, let sel = wc.selectedTab, canChange() else { return }
        pair = nil
        wc.relayout(select: sel)
    }

    /// Убрать половину с экрана: её вкладка остаётся в окне, вторая занимает всё место.
    func removeHalf(_ tab: BrowserTab) {
        guard let wc, let other = partner(of: tab), canChange() else { return }
        pair = nil
        wc.relayout(select: wc.selectedTab === tab ? other : wc.selectedTab ?? other)
    }

    func setNarrow(_ tab: BrowserTab, _ on: Bool) {
        guard var p = pair, let s = p.side(of: tab.id), canChange() else { return }
        p.narrow = on ? s : nil
        pair = p
        view?.arrange(p)
        refresh()
    }

    /// Вкладку закрывают: пары больше нет.
    func tabClosed(_ tab: BrowserTab) { if contains(tab) { pair = nil } }

    func syncRoleChanged() {
        guard let wc, pair != nil, let sel = wc.selectedTab, contains(sel), (view != nil) != willShow(sel) else { return }
        wc.relayout(select: sel)
    }

    func tearDown() { unmount(); pair = nil }

    /// Ссылка из узкой колонки (переписки) открывается на месте рабочей страницы, а не вместо обеих:
    /// иначе каждая ссылка из чата прятала бы сам чат. Окна, которые открыл скрипт сайта, — обычной вкладкой.
    func takesLinks(from tab: BrowserTab) -> Bool {
        guard isShown, let p = pair, let s = p.side(of: tab.id) else { return false }
        return p.narrow == s && !tab.lastPopupWasScripted
    }

    // MARK: Ширины

    /// Доля левой половины сейчас (0…1).
    var leadingShare: Double? {
        guard isShown, let v = view, v.bounds.width > 0 else { return nil }
        return Double(v.leading.frame.width / v.bounds.width)
    }

    /// Граница на `x` точек от левого края.
    func dragDivider(to x: CGFloat) {
        guard isShown, let v = view, var p = pair, v.bounds.width > 0 else { return }
        if let side = p.narrow {
            let w = side == .leading ? x : v.bounds.width - x - SplitMetrics.dividerWidth
            p.narrowWidth = SplitMetrics.clamp(Double(w), SplitMetrics.narrowRange, or: p.narrowWidth)
        } else {
            let least = min(SplitMetrics.minHalf, (v.bounds.width - SplitMetrics.dividerWidth) / 2)
            let w = min(max(x, least), v.bounds.width - SplitMetrics.dividerWidth - least)
            p.fraction = SplitMetrics.clamp(Double((w + SplitMetrics.dividerWidth / 2) / v.bounds.width), SplitMetrics.fractionRange, or: p.fraction)
        }
        guard p != pair else { return }
        pair = p
        v.arrange(p)
    }

    func nudge(_ dx: CGFloat) { if let v = view { dragDivider(to: v.leading.frame.width + dx) } }

    func resetWidths() {
        guard var p = pair else { return }
        p.fraction = SplitMetrics.evenFraction
        p.narrowWidth = SplitMetrics.narrowDefault
        pair = p
        view?.arrange(p)
    }

    // MARK: Сеанс

    func snapshot() -> SplitSnapshot? {
        // Номера — по тем же вкладкам, что пишет окно (`BrowserWindowController.snapshot`): без «Настроек».
        guard let wc, let p = pair else { return nil }
        let kept = wc.tabs.filter { !$0.isSettings }
        guard let l = kept.firstIndex(where: { $0.id == p.leading }), let t = kept.firstIndex(where: { $0.id == p.trailing }) else { return nil }
        return SplitSnapshot(leading: l, trailing: t, fraction: (p.fraction * 1000).rounded() / 1000, narrow: p.narrow, narrowWidth: p.narrowWidth.rounded())
    }

    /// Вернуть пару из снимка: `restored` — вкладки снимка по порядку. Негодная запись (нет вкладки, одна и та же) — без пары.
    func restore(_ s: SplitSnapshot?, tabs restored: [BrowserTab]) {
        guard let s, s.leading != s.trailing, restored.indices.contains(s.leading), restored.indices.contains(s.trailing) else { return }
        pair = SplitPair(leading: restored[s.leading].id, trailing: restored[s.trailing].id, fraction: s.fraction, narrow: s.narrow, narrowWidth: s.narrowWidth)
    }

    /// Для отпечатка сеанса (`SessionAutosaver`); пустая строка — пары нет.
    var signature: String {
        snapshot().map { "|½\($0.leading),\($0.trailing),\($0.fraction),\($0.narrow?.rawValue ?? "-"),\($0.narrowWidth)" } ?? ""
    }
}
