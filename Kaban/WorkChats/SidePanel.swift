import AppKit
import Combine
import SwiftUI

/// Колонка панели сайтов справа в окне браузера: одна страница панели — Telegram (⌃⌘M) или сайт — рядом со
/// страницей окна. Не вкладка профиля: в сеансе, истории, поиске вкладок, сценариях и синхронизаторе колонки нет. Какая страница в ней выбрана — `WorkChatsModel.page(in:)`, значки — `SidePanelStrip`.
@MainActor
final class SidePanel: NSView {
    static let usualWidth: CGFloat = 400
    static var minWidth: CGFloat { CGFloat(WorkChat.minWidth) }
    static var maxWidth: CGFloat { CGFloat(WorkChat.maxWidth) }
    /// Столько должно остаться странице окна рядом с колонкой. Не остаётся — колонка ложится поверх страницы.
    static let pageRoom: CGFloat = 440
    /// Поверх страницы колонка оставляет видимым хотя бы такой её край.
    static let pageEdge: CGFloat = 120
    static let widthKey = "workChats.panelWidth", openKey = "workChats.panelOpen"

    /// Ширина страниц, которым свою ещё не задавали (прежняя общая ширина колонки Telegram).
    static var savedWidth: CGFloat {
        get {
            let w = CGFloat(UserDefaults.standard.double(forKey: widthKey))
            return w == 0 ? usualWidth : min(max(w, minWidth), maxWidth)
        }
        set { UserDefaults.standard.set(Double(min(max(newValue, minWidth), maxWidth)), forKey: widthKey) }
    }

    let width: NSLayoutConstraint
    /// Отступ от правого края окна: место полосы значков.
    var trailing: NSLayoutConstraint?
    private(set) var isOver = false
    /// Ширина, пока край тянут мышью: в базу она идёт один раз, когда мышь отпустили.
    private(set) var dragged: CGFloat?
    private weak var controller: BrowserWindowController?
    private var watch: AnyCancellable?
    private var stale = false

    init(controller: BrowserWindowController) {
        self.controller = controller
        let host = NSHostingView(rootView: SidePanelView(model: .shared, controller: WeakBrowserWindow(controller)))
        host.sizingOptions = []   // размер задаёт окно, а не содержимое
        width = host.widthAnchor.constraint(equalToConstant: Self.savedWidth)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        let edge = SidePanelEdge()
        edge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        addSubview(edge)
        NSLayoutConstraint.activate([
            width, host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.widthAnchor.constraint(equalToConstant: 6),
            edge.topAnchor.constraint(equalTo: topAnchor), edge.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        // В колонке выбрали другую страницу или ей сменили ширину — колонка встаёт по ширине этой страницы.
        watch = WorkChatsModel.shared.objectWillChange.merge(with: ProfileSidePages.shared.objectWillChange).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.stale else { return }
                self.stale = true
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.stale = false
                        self?.controller?.layoutSidePanel()
                    }
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Ширина страницы, выбранной в колонке (пока тянут край — та, что под мышью).
    var ownWidth: CGFloat {
        if let dragged { return dragged }
        if let w = controller.flatMap(NotesPlace.shared.width(in:)) { return w }   // заметки: своя ширина, от 320
        if let id = controller.flatMap(ProfileSidePages.shared.page(in:)) { return ProfileSidePages.shared.width(of: id) }
        return controller.flatMap(WorkChatsModel.shared.page(in:)).map(WorkChatsModel.shared.width(of:)) ?? Self.savedWidth
    }

    /// Рядом со страницей окна или поверх неё. `room` — ширина окна без списка вкладок слева и без полосы значков.
    /// Возвращает место, которое колонка отнимает у страницы.
    func place(room: CGFloat, synced: Bool) -> CGFloat {
        let beside = room - Self.pageRoom
        isOver = synced || beside < Self.minWidth
        let most = isOver ? max(Self.minWidth, room - Self.pageEdge) : beside
        let w = min(ownWidth, most)
        if width.constant != w { width.constant = w }
        return isOver ? 0 : w
    }

    /// Край тянут мышью: колонка меняется сразу, запись — в `dragEnded`.
    func drag(to w: CGFloat) {
        let low = controller.map(NotesPlace.shared.isShown(in:)) == true ? NotesPlace.minWidth : Self.minWidth
        // Край не тянется шире, чем страница колонки допускает (Telegram «как на телефоне» — одна колонка).
        let most = controller.flatMap { wc in ProfileSidePages.shared.page(in: wc) == nil ? WorkChatsModel.shared.page(in: wc) : nil }.map(WorkChatsModel.shared.maxWidth(of:)) ?? Self.maxWidth
        dragged = min(max(w, low), most)
        controller?.layoutSidePanel()
    }

    /// Мышь отпустили: ширина записывается странице колонки (один раз — запись сохраняет весь список).
    func dragEnded() {
        guard let w = dragged else { return }
        let shown = width.constant   // в узком окне колонка уже, чем просили: запоминаем то, что человек видел
        dragged = nil
        if let c = controller, NotesPlace.shared.setWidth(min(w, shown), in: c) { c.layoutSidePanel(); return }
        if let id = controller.flatMap(ProfileSidePages.shared.page(in:)) { ProfileSidePages.shared.setWidth(id, min(w, shown)) } else
        if let id = controller.flatMap(WorkChatsModel.shared.page(in:)) { WorkChatsModel.shared.setWidth(id, min(w, shown)) } else { Self.savedWidth = min(w, shown) }
        controller?.layoutSidePanel()
    }

    /// После запуска колонка возвращается в переднее окно, если была открыта при выходе: со страницей, что была в
    /// ней последней, а если её уже нет — с Telegram.
    static func restoreAfterLaunch() {
        let store = WorkChatStore.shared
        guard UserDefaults.standard.bool(forKey: openKey), !store.chats.isEmpty, let wc = BrowserApp.shared.windows.frontmost, wc.sidePanel == nil else { return }
        let last = UserDefaults.standard.string(forKey: WorkChatsModel.panelPageKey).flatMap(UUID.init(uuidString:)).flatMap(store.chat)
        if let last, !last.isTelegram { WorkChatsModel.shared.present(last.id, in: wc) } else if !store.telegrams.isEmpty { wc.toggleTelegram(nil) }
    }
}

/// Прежнее имя колонки: его знает `SidePageOwner.swift` (ширина страницы без своей ширины).
typealias TelegramPanel = SidePanel

/// Левый край: тянется мышью.
private final class SidePanelEdge: NSView {
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard let panel = superview as? SidePanel else { return }
        panel.drag(to: panel.convert(panel.bounds, to: nil).maxX - event.locationInWindow.x)
    }
    override func mouseUp(with event: NSEvent) { (superview as? SidePanel)?.dragEnded() }
}

struct WeakBrowserWindow {
    weak var value: BrowserWindowController?
    init(_ v: BrowserWindowController) { value = v }
}

extension BrowserWindowController {
    /// В колонке окна сейчас Telegram.
    var showsTelegramBeside: Bool {
        sidePanel != nil && WorkChatsModel.shared.page(in: self).flatMap(WorkChatStore.shared.chat)?.isTelegram == true
    }

    /// ⌃⌘M и пункт меню «Telegram сбоку»: показать Telegram в колонке или убрать. В колонке стоит сайт — на его месте Telegram.
    @objc func toggleTelegram(_ sender: Any?) {
        let model = WorkChatsModel.shared
        let own = ProfileSidePages.shared
        if sidePanel != nil, showsTelegramBeside || (model.page(in: self) == nil && own.page(in: self) == nil && !NotesPlace.shared.isShown(in: self)) { closeSideColumnAsked(); return }
        if own.page(in: self) != nil, !own.close(in: self) { return }   // в странице профиля звонок: остаётся она
        openSideColumn()
        model.openColumn(in: self)
        sideStrip?.reload()   // отметка на значке — сразу, а не на следующем витке
    }

    /// Значок полосы: открыть страницу в колонке; нажали значок открытой — колонка закрывается.
    func toggleSidePage(_ id: UUID) {
        let model = WorkChatsModel.shared
        let own = ProfileSidePages.shared
        if sidePanel != nil, model.page(in: self) == id, model.place(id) === self { closeSideColumnAsked() } else if own.page(in: self) == nil || own.close(in: self) {
            model.present(id, in: self)
        }
        sideStrip?.reload()
    }

    /// Человек закрывает колонку. Звонок или видео на весь экран в ней — остаётся (человеку сказано).
    func closeSideColumnAsked() {
        if ProfileSidePages.shared.close(in: self), WorkChatsModel.shared.close(in: self) { closeSidePanel() }
    }

    /// Поставить колонку в окно; какую страницу в ней показать, решает `WorkChatsModel.show(_:in:)`.
    func openSideColumn() {
        guard sidePanel == nil else { return }
        let v = SidePanel(controller: self)
        root.addSubview(v, positioned: .below, relativeTo: sideStrip)
        let trailing = v.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        v.trailing = trailing
        NSLayoutConstraint.activate([trailing, v.topAnchor.constraint(equalTo: stack.topAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        sidePanel = v
        layoutSidePanel()
        UserDefaults.standard.set(true, forKey: SidePanel.openKey)
        refreshToolbar()
    }

    /// Страница уходит из окна раньше колонки: вместе с окном она бы закрылась.
    func closeSidePanel() {
        guard let v = sidePanel else { return }
        WorkChatsModel.shared.leave(self)
        ProfileSidePages.shared.leave(self)
        NotesPlace.shared.leave(self)
        v.removeFromSuperview()
        sidePanel = nil
        layoutSidePanel()
        if !BrowserApp.shared.isTerminating, !BrowserApp.shared.windows.controllers.contains(where: { $0.sidePanel != nil }) {
            UserDefaults.standard.set(false, forKey: SidePanel.openKey)
        }
        refreshToolbar()
    }

    /// Окно сменило ширину, раскладку вкладок, вошло в синхронизатор или вышло из него; в колонке другая страница.
    /// В синхронизаторе размер страницы не меняем (нажатия должны совпадать): полосы значков там нет, колонка — поверх.
    func layoutSidePanel() {
        let synced = syncRole != .none
        let strip = placeSideStrip(shown: !synced)
        let tabsList = tabsListWidth
        let taken = sidePanel?.place(room: (window?.frame.width ?? 0) - tabsList - strip, synced: synced) ?? 0
        if let t = sidePanel?.trailing, t.constant != -strip { t.constant = -strip }
        if stackTrailing?.constant != -(taken + strip) { stackTrailing?.constant = -(taken + strip) }
    }
}

/// Содержимое колонки: шапка, строка «чья страница и каким путём ходит», страница.
struct SidePanelView: View {
    @ObservedObject var model: WorkChatsModel
    @ObservedObject private var own = ProfileSidePages.shared
    @ObservedObject private var notes = NotesPlace.shared
    let controller: WeakBrowserWindow

    var body: some View {
        Group {
            // Заметки (значок над полосой): не страница — ни сети, ни входа.
            if let s = controller.value.flatMap(notes.state(in:)) { NotesColumn(state: s, controller: controller) } else
            // Страница этого профиля: своя шапка и своя строка о пути — куки, прокси и защита профиля.
            if let p = controller.value.flatMap(own.page(in:)).flatMap(own.panel) { ProfilePageColumn(pages: own, panel: p, controller: controller) } else { shared }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
    }

    /// Общая страница панели (Telegram или сайт) либо пустая колонка.
    private var shared: some View {
        let store = WorkChatStore.shared, wc = controller.value
        let c = wc.flatMap(model.page(in:)).flatMap(store.chat)
        let ask: (WorkChatDialog) -> Void = { SidePageAsk.present($0, in: controller.value) }
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                title(c, among: store.chats)
                if let c { WorkChatNumber(n: model.shownUnread(c)).opacity(model.state(of: c).isStale ? 0.45 : 1) }   // у спящей число — прежнее, не свежее
                Spacer(minLength: 4)
                if let c {
                    // Назад и вперёд — только у страницы, которая стоит в этой колонке (а не «открыта в другом окне»).
                    SidePageNavButtons(tab: model.place(c.id) === wc ? model.tab(c.id) : nil, canReload: model.block(c) == nil) {
                        SidePanelStrip.reload(c.id, in: controller.value)
                    }
                    Button { SidePanelStrip.popUpMenu(for: c, in: controller.value) } label: { Image(systemName: "ellipsis.circle") }
                        .buttonStyle(.hitBorderless).help("Действия со страницей").accessibilityLabel("Действия со страницей")
                }
                Button { controller.value?.closeSideColumnAsked() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless).help(SidePanelWords.close(c)).accessibilityLabel(SidePanelWords.close(c))
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
            if let c {
                SidePageKindLine(model: model, chat: c, ask: ask)
                    .font(.callout).padding(.horizontal, 12).frame(height: 26)
                if c.viewPending { SidePageViewNotice(model: model, id: c.id) }
                if wc?.ref.isPrivate == true { SidePagePrivateMark().font(.callout).padding(.horizontal, 12).frame(height: 24) }
                if model.state(of: c).isSleeping { SidePageStateLine(state: model.state(of: c)) { model.wakeUp(c.id) } }
                Divider()
                WorkChatPageArea(model: model, chat: c, host: controller.value, ask: ask)
            } else {
                Divider()
                empty(store)
            }
        }
    }

    /// Название страницы. В окне без полосы значков (синхронизатор, полоса скрыта) — оно же меню выбора страницы.
    @ViewBuilder private func title(_ c: WorkChat?, among pages: [WorkChat]) -> some View {
        if let c, pages.count > 1, controller.value?.sideStrip == nil {
            Menu {
                ForEach(pages) { x in
                    Button { if let wc = controller.value { model.show(x.id, in: wc) } } label: { Text(verbatim: UnreadCenter.tabText(model.shownUnread(x)).map { "\(x.title) · \($0)" } ?? x.title) }
                }
            } label: { Text(verbatim: c.title).fontWeight(.semibold) }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Страница панели: \(c.title)")
        } else {
            Text(verbatim: c?.title ?? String(localized: "Панель сайтов")).fontWeight(.semibold).lineLimit(1)
        }
    }

    /// В колонке ничего не выбрано: страниц ещё нет вовсе или выбранную удалили.
    @ViewBuilder private func empty(_ store: WorkChatStore) -> some View {
        if store.chats.isEmpty {
            ContentUnavailableView {
                Label("Telegram — прямо в Kaban", systemImage: ControlPane.workChats.systemImage)
            } description: {
                Text("А ещё другой мессенджер или любой сайт: у каждой страницы панели свой вход и свой путь в сеть.")
            } actions: {
                Button("Открыть Telegram") {
                    model.addFirst()
                    if let wc = controller.value { model.openColumn(in: wc) }
                }
                .buttonStyle(.borderedProminent)
                Button("Добавить страницу…") { SidePageAsk.present(.add(nil), in: controller.value) }.buttonStyle(.hitLink)
            }
        } else {
            ContentUnavailableView {
                Label("Выберите страницу", systemImage: "sidebar.right")
            } description: {
                Text(controller.value?.sideStrip == nil ? LocalizedStringKey("Полоса значков — в меню «Вид» → «Панель сайтов»; страницы есть и в быстром поиске ⌘K.") : LocalizedStringKey("Нажмите значок на полосе справа."))
            } actions: {
                Button("Добавить страницу…") { SidePageAsk.present(.add(nil), in: controller.value) }.disabled(!store.canAddPage)
            }
        }
    }
}
