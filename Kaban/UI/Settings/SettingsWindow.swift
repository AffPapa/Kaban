import AppKit
import SwiftUI

/// Окно настроек (⌘,): вкладки-значки сверху, как в Safari и Mail. Размер не меняется мышью — высоту задаёт вкладка,
/// поэтому «свернуть» и «развернуть» серые (так советует Apple).
@MainActor
enum SettingsWindow {
    static let width: CGFloat = 720
    /// Выше вкладка не растёт — дальше прокрутка.
    static let maxHeight: CGFloat = 620
    static let lastTabKey = "settings.lastTab"

    private(set) static var window: NSWindow?

    /// Вкладка, на которой настройки закрыли.
    static var savedTab: SettingsTab {
        UserDefaults.standard.string(forKey: lastTabKey).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    static var isVisible: Bool { window?.isVisible == true || KabanLock.shared.holds(window) }

    /// Показать настройки; без `tab` — на последней вкладке. Запертый Kaban покажет их после подтверждения.
    /// Где — решает `SettingsPlace`: вкладка в окне браузера или (запасное) это окно.
    static func show(_ tab: SettingsTab? = nil) {
        guard KabanLock.shared.gate("settings", ask: false, later: { show(tab) }) else { return }
        SettingsPlace.open(tab, row: nil)
    }

    /// Запасное окно настроек (скрытая настройка «отдельным окном», пункт меню ⌥⌘, и случай, когда окон браузера нет).
    static func showWindow(_ tab: SettingsTab? = nil) {
        let w = window ?? makeWindow()
        if let tab { tabs?.select(tab) }
        SettingsLive.shared.changed()   // пока окно было закрыто, значения могли поменять в других местах
        KabanLock.shared.front(w, key: true)
        AppFocus.activate()
    }

    static var tabs: SettingsTabController? { window?.contentViewController as? SettingsTabController }

    private static func makeWindow() -> NSWindow {
        let w = SettingsPanelWindow(contentViewController: SettingsTabController(selected: savedTab))
        w.styleMask = [.titled, .closable]
        w.toolbarStyle = .preference
        w.identifier = NSUserInterfaceItemIdentifier("KabanSettings")
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]   // открывается там, где человек сейчас
        w.center()
        w.setFrameAutosaveName("KabanSettings")
        window = w
        tabs?.fitWindow(animated: false)   // запомнено место; высота — по вкладке
        return w
    }
}

/// ⌘W и ⇧⌘W закрывают настройки, как обычное окно.
final class SettingsPanelWindow: NSWindow {
    @objc func closeTabAction(_ sender: Any?) { performClose(sender) }
    @objc func closeWindowAction(_ sender: Any?) { performClose(sender) }
}

/// Вкладки настроек: заголовок окна — название вкладки, высота окна — по её содержимому.
final class SettingsTabController: NSTabViewController {
    private let first: SettingsTab

    init(selected: SettingsTab) {
        first = selected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
        transitionOptions = []
        canPropagateSelectedChildViewControllerTitle = true
        for tab in SettingsTab.allCases {
            // На вкладке появилась или ушла строка (включили расписание копий) — окно подстраивается. Высоту сообщает сама
            // вкладка: ни `preferredContentSizeDidChange(for:)`, ни наблюдение за `preferredContentSize` не срабатывают.
            let hc = NSHostingController(rootView: SettingsTabView(tab: tab) { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.fitWindow(animated: true) } }
            })
            hc.sizingOptions = .preferredContentSize
            hc.title = tab.title
            let item = NSTabViewItem(viewController: hc)
            item.identifier = tab.rawValue
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: tab.title)
            addTabViewItem(item)
        }
        select(first)
    }

    var selected: SettingsTab { SettingsTab.allCases[max(0, selectedTabViewItemIndex)] }

    func select(_ tab: SettingsTab) {
        selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        guard let item, let name = item.identifier as? String else { return }
        if view.window != nil { UserDefaults.standard.set(name, forKey: SettingsWindow.lastTabKey) }
        view.window?.title = item.label
        fitWindow(animated: true)
    }

    /// Высота окна — по вкладке; верхний край стоит на месте, окно не уходит под нижний край экрана.
    func fitWindow(animated: Bool) {
        guard let w = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex),
              let child = tabViewItems[selectedTabViewItemIndex].viewController else { return }
        child.view.layoutSubtreeIfNeeded()
        let wanted = child.preferredContentSize.height
        guard wanted > 1 else { return }
        let size = NSSize(width: SettingsWindow.width, height: min(wanted, SettingsWindow.maxHeight))
        var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)
        if let vis = w.screen?.visibleFrame, f.minY < vis.minY { f.origin.y = min(vis.minY, vis.maxY - f.height) }
        guard f != w.frame else { return }
        let move = animated && w.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        w.setFrame(f, display: true, animate: move)
    }
}
