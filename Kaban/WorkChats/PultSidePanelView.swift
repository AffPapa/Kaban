// Панель сайтов в пульте (KK37): полоса значков у правого края и колонка со страницей слева от неё. Как в окне профиля,
// только без профиля: страницы общие (те же, что в окнах профилей), место показа — `WorkChatsModel.pultColumn`
// (`SidePagePult.swift`).
import AppKit
import SwiftUI

/// Где какая часть стоит. Одна функция на раскладку и на тесты: числа — те же, что у окна профиля (`SidePanel.place`).
@MainActor
enum PultSidePlace {
    struct Result: Equatable {
        /// Ширина полосы значков (0 — полосы нет).
        var strip: CGFloat
        /// Ширина колонки; 0 — колонка закрыта.
        var column: CGFloat
        /// Колонка легла поверх раздела (рядом не помещается).
        var over: Bool
        /// Столько остаётся разделу пульта.
        var content: CGFloat
    }

    /// `total` — ширина пульта справа от бокового меню; `own` — ширина страницы колонки.
    static func place(total: CGFloat, strip: Bool, open: Bool, own: CGFloat) -> Result {
        let s = strip ? SidePanelStrip.width : 0
        let room = total - s
        guard open else { return Result(strip: s, column: 0, over: false, content: max(room, 0)) }
        let beside = room - SidePanel.pageRoom
        let over = beside < SidePanel.minWidth
        let most = over ? max(SidePanel.minWidth, room - SidePanel.pageEdge) : beside
        let w = min(max(own, SidePanel.minWidth), most)
        return Result(strip: s, column: w, over: over, content: max(over ? room : room - w, 0))
    }
}

/// Слова панели в пульте.
@MainActor
enum PultSideWords {
    /// Значок кнопки «Панель сайтов» везде (строка окна, «Команды»): свой, чтобы не путать с «Карточкой профиля» (`sidebar.right`).
    static let symbol = "bubble.left.and.bubble.right"
    static var heldLeft: String { String(localized: "Открыт слева — в разделе «Telegram». Нажмите, чтобы перейти.") }
    static var addNote: String { String(localized: "В пульте — общие страницы: у каждой свой вход и свой путь в сеть, они же есть в окнах профилей. Страницы «только этого профиля» живут в окне профиля.") }
    static var button: String { String(localized: "Панель сайтов: показать или скрыть значки справа (⌃⌘S)") }
    static func inColumn(_ c: WorkChat) -> String {
        c.isTelegram ? String(localized: "Telegram открыт справа — в панели сайтов") : String(localized: "«\(c.title)» открыта справа — в панели сайтов")
    }
    /// Подпись переключателя вида у страницы: что выбрано и что будет при смене.
    static func viewTip(_ c: WorkChat) -> String {
        SidePageLook.title(phone: c.mobile) + ". " + (c.isTelegram ? SidePageLook.telegramNote : SidePageLook.siteNote)
    }
}

extension PultScale {
    /// Окно пульта, начиная с которого в строке окна есть кнопка панели сайтов. Уже — кнопки нет, чтобы не теснить поле
    /// поиска и кнопки раздела (в окне 980 поле поиска остаётся целым: `WPultGG1Tests`); пункт «Вид» → «Панель сайтов» и
    /// ⌃⌘S работают при любой ширине. Состав кнопок раздела (`toolbar`) эта кнопка не меняет: она стоит отдельно, справа.
    static let sidePanelButtonFrom: CGFloat = 1160

    static func showsSidePanelButton(width: CGFloat) -> Bool { width >= sidePanelButtonFrom }
}

/// Раздел пульта и панель сайтов справа от него. Раздел — `content`, как был.
struct PultSidePanelView<Content: View>: View {
    @ObservedObject var cc: ControlCenterModel
    var nativeBar: PultBar? = nil
    @ObservedObject private var model = WorkChatsModel.shared
    @ViewBuilder let content: Content
    /// Ширина колонки, пока край тянут мышью: в базу она идёт, когда мышь отпустили.
    @State private var dragged: CGFloat?
    @State private var width: CGFloat = 1200

    var body: some View {
        let own = dragged ?? model.pultPage.map(model.width(of:)) ?? SidePanel.savedWidth
        let p = PultSidePlace.place(total: width, strip: PultSidePanel.isShown, open: model.pultOpen, own: own)
        HStack(spacing: 0) {
            ZStack(alignment: .trailing) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if p.over { column(p.column).shadow(color: .black.opacity(0.18), radius: 8, x: -2) }
            }
            if p.column > 0, !p.over { column(p.column) }
            if p.strip > 0 { PultStripHost().frame(width: p.strip) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: p.strip + (p.over ? 0 : p.column), initial: true) { _, reserved in PultSidePanel.occupiedWidth = reserved }
        .onChange(of: [PultScale.showsSidePanelButton(width: width), PultScale.showsGear(pane: cc.pane, table: cc.showsFullTable, width: Double(width))], initial: true) { _, show in
            nativeBar?.showPanel(show[0], gear: show[1])
        }
        .toolbar {
            // Одна группа во всех разделах, в одном порядке: «Панель сайтов», затем «Настройки» (UK1).
            let panel = PultScale.showsSidePanelButton(width: width)
            let gear = PultScale.showsGear(pane: cc.pane, table: cc.showsFullTable, width: Double(width))
            if nativeBar == nil && (panel || gear) {
                ToolbarItemGroup {
                    if panel {
                        Button { PultSidePanel.toggleStrip() } label: { Label("Панель сайтов", systemImage: PultSideWords.symbol) }
                            .help(PultSideWords.button).accessibilityLabel("Панель сайтов")
                    }
                    if gear { PultSettingsButton() }
                }
            }
        }
    }

    private func column(_ w: CGFloat) -> some View {
        PultSideColumn(model: model)
            .frame(width: w)
            .overlay(alignment: .leading) {
                PultSideEdge(width: { w }, moved: { dragged = $0 }, ended: { shown in
                    dragged = nil
                    guard let shown else { return }
                    if let id = model.pultPage { model.setWidth(id, shown) } else { SidePanel.savedWidth = shown }
                })
                .frame(width: 6)
            }
    }
}

/// Левый край колонки: тянется мышью. `width` — ширина сейчас; `moved` — новая ширина на ходу; `ended` — мышь отпустили.
private struct PultSideEdge: NSViewRepresentable {
    let width: () -> CGFloat
    let moved: (CGFloat) -> Void
    let ended: (CGFloat?) -> Void

    func makeNSView(context: Context) -> Edge { Edge() }
    func updateNSView(_ v: Edge, context: Context) { (v.width, v.moved, v.ended) = (width, moved, ended) }

    final class Edge: NSView {
        var width: () -> CGFloat = { 0 }
        var moved: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat?) -> Void = { _ in }
        private var start: (x: CGFloat, w: CGFloat)?
        private var last: CGFloat?

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = (event.locationInWindow.x, width()); last = nil }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let w = min(max(start.w + start.x - event.locationInWindow.x, SidePanel.minWidth), SidePanel.maxWidth)
            last = w
            moved(w)
        }
        override func mouseUp(with event: NSEvent) { start = nil; ended(last); last = nil }
    }
}

/// Полоса значков в пульте: та же, что в окне профиля, только без окна (`SidePanelStrip(controller: nil)`).
struct PultStripHost: NSViewRepresentable {
    func makeNSView(context: Context) -> SidePanelStrip { SidePanelStrip(controller: nil) }
    func updateNSView(_ v: SidePanelStrip, context: Context) {}
}

extension SidePanelStrip {
    /// Нажали значок или «+» на полосе пульта.
    func pressedInPult(_ cell: SidePageCell) {
        let model = WorkChatsModel.shared
        if let page = cell.page {
            model.togglePultPage(page.id)
            reload()
        } else if let menu = Self.plusMenu(in: nil, canAdd: cell.isEnabled) {
            Self.popUp(menu, cell)
        } else if cell.isEnabled {
            SidePageAsk.present(.add(nil), in: nil)
        } else {
            Toast.show(verbatim: SidePanelWords.full, in: ControlCenter.window)
        }
    }
}

/// Вид страницы в шапке колонки: «Как на телефоне» или «Как на компьютере». Смена обновляет страницу (вход остаётся) —
/// это сказано в подсказке и в самом меню.
struct PultViewMenu: View {
    @ObservedObject var model: WorkChatsModel
    let chat: WorkChat

    var body: some View {
        Menu {
            Button { model.setMobile(chat.id, true) } label: { Label(SidePageLook.phone, systemImage: chat.mobile ? "checkmark" : "iphone") }
            Button { model.setMobile(chat.id, false) } label: { Label(SidePageLook.desktop, systemImage: chat.mobile ? "desktopcomputer" : "checkmark") }
            Divider()
            Text(verbatim: chat.isTelegram ? SidePageLook.telegramNote : SidePageLook.siteNote)
        } label: {
            Image(systemName: chat.mobile ? "iphone" : "desktopcomputer")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(PultSideWords.viewTip(chat))
        .accessibilityLabel(SidePageLook.title(phone: chat.mobile))
    }
}

/// Колонка со страницей: шапка, строка «чья страница и каким путём ходит», страница. Заметок и страниц профиля здесь нет.
struct PultSideColumn: View {
    @ObservedObject var model: WorkChatsModel

    var body: some View {
        let store = WorkChatStore.shared
        let c = model.pultPage.flatMap(store.chat)
        let ask: (WorkChatDialog) -> Void = { SidePageAsk.present($0, in: nil) }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                title(c, among: store.chats)
                if let c { WorkChatNumber(n: model.shownUnread(c)).opacity(model.state(of: c).isStale ? 0.45 : 1) }
                Spacer(minLength: 4)
                if let c {
                    SidePageNavButtons(tab: model.pultHolds(c.id) ? model.tab(c.id) : nil, canReload: model.block(c) == nil) {
                        SidePanelStrip.reload(c.id, in: nil)
                    }
                    PultViewMenu(model: model, chat: c)
                    Button { SidePanelStrip.popUpMenu(for: c, in: nil) } label: { Image(systemName: "ellipsis.circle") }
                        .buttonStyle(.hitBorderless).help("Действия со страницей").accessibilityLabel("Действия со страницей")
                }
                Button { model.closePultColumn() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless).help("Закрыть колонку").accessibilityLabel("Закрыть колонку")
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
            if let c {
                SidePageKindLine(model: model, chat: c, ask: ask).font(.callout).padding(.horizontal, 12).frame(height: 26)
                if c.viewPending { SidePageViewNotice(model: model, id: c.id) }
                if model.state(of: c).isSleeping { SidePageStateLine(state: model.state(of: c)) { model.wakeUp(c.id) } }
                Divider()
                WorkChatPageArea(model: model, chat: c, host: nil, pult: true, ask: ask)
            } else {
                Divider()
                empty(store).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
    }

    /// Название страницы. Без полосы значков страницу выбирают здесь же.
    @ViewBuilder private func title(_ c: WorkChat?, among pages: [WorkChat]) -> some View {
        if let c, pages.count > 1, !PultSidePanel.isShown {
            Menu {
                ForEach(pages) { x in
                    Button { model.showInPultColumn(x.id) } label: { Text(verbatim: UnreadCenter.tabText(model.shownUnread(x)).map { "\(x.title) · \($0)" } ?? x.title) }
                }
            } label: { Text(verbatim: c.title).fontWeight(.semibold) }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Страница панели: \(c.title)")
        } else {
            Text(verbatim: c?.title ?? String(localized: "Панель сайтов")).fontWeight(.semibold).lineLimit(1)
        }
    }

    /// Ничего не выбрано: страниц ещё нет или выбранную удалили.
    @ViewBuilder private func empty(_ store: WorkChatStore) -> some View {
        if store.chats.isEmpty {
            ContentUnavailableView {
                Label("Сайты и мессенджеры — рядом с пультом", systemImage: "sidebar.squares.right")
            } description: {
                Text("Telegram, другой мессенджер или любой сайт: страница откроется колонкой справа, у каждой свой вход и свой путь в сеть.")
            } actions: {
                Button("Добавить сайт…") { SidePageAsk.present(.add(nil), in: nil) }.buttonStyle(.borderedProminent)
                Button("Открыть Telegram") {
                    model.addFirst()
                    if let id = store.telegrams.first?.id { model.showInPultColumn(id) }
                }
                .buttonStyle(.hitLink)
            }
        } else {
            ContentUnavailableView {
                Label("Выберите страницу", systemImage: "sidebar.squares.right")
            } description: {
                Text(PultSidePanel.isShown ? LocalizedStringKey("Нажмите значок на полосе справа.") : LocalizedStringKey("Полоса значков — в меню «Вид» → «Панель сайтов» (⌃⌘S); страницы есть и в быстром поиске ⌘K."))
            } actions: {
                Button("Добавить сайт…") { SidePageAsk.present(.add(nil), in: nil) }.disabled(!store.canAddPage)
            }
        }
    }
}
