// Вид страниц «этого профиля» в панели сайтов: значок с меткой цвета профиля, меню значка, содержимое колонки,
// вопросы «переименовать» и «убрать». Модель — `ProfileSidePages`.
import AppKit
import SwiftUI

@MainActor
enum ProfilePageWords {
    /// Подсказка значка: название и вид страницы.
    static func tip(_ p: MessengerPanel) -> String { String(localized: "\(p.title) — только в этом профиле") }

    /// Команда ⌘K: страница названа и помечена — «этот профиль», чтобы не спутать с общей того же имени.
    static func command(_ p: MessengerPanel) -> String { String(localized: "Панель сайтов: \(p.title) — этот профиль") }

    /// Строка над страницей: чьими куками и путём она ходит.
    static func line(_ ref: ProfileRef) -> String { String(localized: "Куки, прокси и защита профиля «\(ProfileNameMask.name(ref))»") }

    static var full: String { String(localized: "У профиля уже \(ProfileSidePages.limit) страниц в панели. Уберите лишнюю, чтобы добавить новую.") }

    static func removeTitle(_ p: MessengerPanel) -> String { String(localized: "Убрать страницу «\(p.title)» из панели?") }
    static var removeText: String { String(localized: "Вход и данные останутся в профиле: это его куки. Чтобы выйти, выйдите на самом сайте.") }
}

extension SidePanelStrip {
    static func letter(_ title: String) -> String { title.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "•" }

    /// Цвет метки на значке страницы профиля: цвет профиля; у «Личного» цвета нет — серая.
    static func mark(for ref: ProfileRef?) -> NSColor {
        ref.flatMap { WindowIdentity.of($0).color }.map(ProfileColorPalette.color) ?? .secondaryLabelColor
    }

    /// Значок страницы профиля: буква на цвете сайта и малая метка цвета профиля в углу — по ней её отличают от общей.
    static func icon(forOwn p: MessengerPanel, mark: NSColor, size: CGFloat = iconSize) -> NSImage {
        let base = letterIcon(letter(p.title), tint(host: URL(string: p.url)?.host ?? ""), size: size)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            base.draw(in: rect)
            let d = (size * 0.36).rounded(), dot = NSRect(x: rect.maxX - d, y: rect.minY, width: d, height: d)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            mark.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
    }

    /// Меню страницы профиля — на значок полосы и на кнопку «…» в шапке колонки. Пути в сеть и «Всегда на связи»
    /// здесь нет: путь у страницы — профиля, и живёт она, пока открыто его окно.
    static func menu(forOwn p: MessengerPanel, in wc: BrowserWindowController?) -> NSMenu {
        let m = NSMenu(), pages = ProfileSidePages.shared, id = p.id
        m.autoenablesItems = false
        func add(_ title: String, key: String = "", enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let it = ClosureMenuItem(plain: title, action: action)
            if !key.isEmpty { it.identifier = NSUserInterfaceItemIdentifier(key) }
            it.isEnabled = enabled
            m.addItem(it)
        }
        let head = NSMenuItem(title: String(localized: "Только в этом профиле"), action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        let state = pages.state(of: p)
        if state != .working { m.addItem(note(SidePageStateWords.line(state, own: true), key: "side.state")) }
        if state.isSleeping { add(SidePageStateWords.wake, key: "side.wake") { pages.wakeUp(id) } }
        add(String(localized: "Обновить"), enabled: pages.block(p.profileID) == nil) { [weak wc] in
            if let t = pages.tab(id), !t.isHibernated { t.reload() } else if let wc { pages.show(id, in: wc) }
        }
        add(String(localized: "Открыть во вкладке"), enabled: wc != nil) { [weak wc] in
            let u = pages.tab(id).flatMap { $0.isHibernated ? nil : $0.url } ?? URL(string: p.url)
            if let wc, let u { _ = wc.newTab(url: u, select: true, byUser: true) }   // вкладка того же профиля: те же куки и путь
        }
        m.addItem(.separator())
        // Порядок — как у общих страниц: мышью (перетащить значок) и отсюда, с клавиатуры.
        add(String(localized: "Поднять выше"), key: "side.up", enabled: pages.canMove(id, by: -1)) { pages.move(id, by: -1) }
        add(String(localized: "Опустить ниже"), key: "side.down", enabled: pages.canMove(id, by: 1)) { pages.move(id, by: 1) }
        m.addItem(.separator())
        add(String(localized: "Переименовать…")) { [weak wc] in ProfilePageAsk.present(.rename(id), in: wc) }
        add(String(localized: "Убрать из панели…")) { [weak wc] in ProfilePageAsk.present(.remove(id), in: wc) }
        m.addItem(.separator())
        SidePageSiteMenu.ownItems(for: id).forEach(m.addItem)   // вид для телефона — только руками, с предупреждением (KK27)
        return m
    }

    static func popUpMenu(forOwn p: MessengerPanel, in wc: BrowserWindowController?) {
        guard let w = wc?.window, let v = w.contentView else { return }
        menu(forOwn: p, in: wc).popUp(positioning: nil, at: v.convert(w.mouseLocationOutsideOfEventStream, from: nil), in: v)
    }
}

/// Вопросы о странице профиля из окна браузера.
@MainActor
enum ProfilePageAsk {
    enum Question: Equatable { case rename(UUID), remove(UUID) }

    /// Подменяется в тестах: настоящих листов там не показывают.
    static var show: (Question, BrowserWindowController?) -> Void = { present($0, over: $1) }

    static func present(_ q: Question, in wc: BrowserWindowController?) { show(q, wc) }

    private static func present(_ q: Question, over wc: BrowserWindowController?) {
        let pages = ProfileSidePages.shared
        switch q {
        case .rename(let id):
            guard let p = pages.panel(id) else { return }
            let alert = NSAlert(String(localized: "Название страницы"), "", buttons: [String(localized: "Сохранить"), String(localized: "Отмена")])
            let field = NSTextField(string: p.title)
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            field.setAccessibilityLabel(String(localized: "Название"))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.whenConfirmed(in: wc?.window) { pages.rename(id, field.stringValue) }
        case .remove(let id):
            guard let p = pages.panel(id) else { return }
            removeAlert(p).whenConfirmed(in: wc?.window) { pages.remove(id) }
        }
    }

    static func removeAlert(_ p: MessengerPanel) -> NSAlert {
        NSAlert(ProfilePageWords.removeTitle(p), ProfilePageWords.removeText, buttons: [String(localized: "Убрать"), String(localized: "Отмена")])
    }
}

/// Колонка со страницей профиля: шапка, строка «чьи куки и путь», страница или то, почему её нет.
struct ProfilePageColumn: View {
    @ObservedObject var pages: ProfileSidePages
    let panel: MessengerPanel
    let controller: WeakBrowserWindow

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: panel.title).fontWeight(.semibold).lineLimit(1)
                WorkChatNumber(n: pages.unread(panel.id)).opacity(pages.state(of: panel).isStale ? 0.45 : 1)
                Spacer(minLength: 4)
                SidePageNavButtons(tab: pages.tab(panel.id), canReload: pages.block(panel.profileID) == nil) {
                    if let t = pages.tab(panel.id), !t.isHibernated { t.reload() } else if let wc = controller.value { pages.show(panel.id, in: wc) }
                }
                Button { SidePanelStrip.popUpMenu(forOwn: panel, in: controller.value) } label: { Image(systemName: "ellipsis.circle") }
                    .buttonStyle(.hitBorderless).help("Действия со страницей").accessibilityLabel("Действия со страницей")
                Button { controller.value?.closeSideColumnAsked() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless).help("Закрыть колонку").accessibilityLabel("Закрыть колонку")
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: ProfilePageWords.line(.persistent(panel.profileID))).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.callout).padding(.horizontal, 12).frame(height: 26)
            .help("Страница видна только в окнах этого профиля и ходит в сеть так же, как его вкладки")
            if pages.isPhone(panel.id) { SidePagePhoneMark().font(.callout).padding(.horizontal, 12).frame(height: 24) }   // KK27
            if pages.state(of: panel).isSleeping { SidePageStateLine(state: pages.state(of: panel), own: true) { pages.wakeUp(panel.id) } }
            Divider()
            area.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var area: some View {
        let pid = panel.profileID, t = pages.tab(panel.id)
        if pages.isSuspended(pid) {
            ProgressView("Перезапуск с новыми настройками профиля…")
        } else if let t, !t.isHibernated {
            ProfilePageHost(page: t).id(ObjectIdentifier(t))
                .overlay {
                    if t.isLoading, t.progress < 0.5 {
                        ProgressView(String(localized: "Открываем «\(panel.title)»…"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
                    }
                }
        } else if t == nil, let block = pages.block(pid) {
            blocked(block, pid)
        } else if t != nil {
            // Спит: как у общей страницы — перед человеком будим, иначе спокойная заглушка без «Открываем…».
            SidePageAsleep(wake: { pages.wakeUp(panel.id) }) { if pages.isOnScreen(panel.id) { pages.prepare(panel.id) } }
        } else {
            ProgressView(String(localized: "Открываем «\(panel.title)»…")).onAppear { pages.prepare(panel.id) }
        }
    }

    /// Ворота профиля закрыты — как у вкладок его окна: страница не грузится, напрямую тем более.
    @ViewBuilder private func blocked(_ block: ProxyGateBlock, _ pid: UUID) -> some View {
        if block.isWaiting {
            ProgressView("Проверяем прокси…")
        } else {
            ContentUnavailableView {
                switch block {
                case .noProxy: Label("У профиля нет прокси", systemImage: "network.slash")
                case .offline: Label("Нет интернета", systemImage: "wifi.slash")
                default: Label("Прокси профиля не отвечает", systemImage: "exclamationmark.triangle")
                }
            } description: {
                Text("Напрямую эту страницу не пускаем.")
            } actions: {
                if block == .noProxy { Button("Выбрать…") { ProxyGate.shared.chooseAnother(pid) } } else {
                    Button("Проверить ещё раз") { ProxyGate.shared.retry(pid) }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct ProfilePageHost: NSViewRepresentable {
    let page: BrowserTab

    func makeNSView(context: Context) -> MessengerPageView {
        let v = MessengerPageView(page: page)
        ProfileSidePages.shared.pageViews[page.id] = WeakPageView(v)
        return v
    }

    /// Страницу держит только последнее место показа: прежнее, пока его не убрали, назад её не тянет.
    func updateNSView(_ v: MessengerPageView, context: Context) {
        if !page.isHibernated, ProfileSidePages.shared.pageViews[page.id]?.view === v { v.attach() }
    }
}
