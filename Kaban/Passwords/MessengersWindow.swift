import AppKit
import SwiftUI
import WebKit

/// Веб-мессенджер в панели профиля (адрес хранится по профилю).
struct MessengerPanel: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var profileID: UUID
    var title: String
    var url: String
    var sortOrder = 0

    static let presets: [(String, String)] = [
        ("Telegram", "https://web.telegram.org/a/"), ("WhatsApp", "https://web.whatsapp.com/"), (String(localized: "ВКонтакте"), "https://vk.com/im"),
        ("Discord", "https://discord.com/app"), ("Slack", "https://app.slack.com/client"), ("Messenger", "https://www.messenger.com/"),
        ("Instagram", "https://www.instagram.com/direct/inbox/"), ("X", "https://x.com/messages"), ("Max", "https://web.max.ru/"),
    ]

    /// Готовые службы панели сайтов (`SidePageAdd`). Отдельного messenger.com больше нет — переписка Facebook живёт
    /// на самом сайте; у Signal и Viber веб-версий нет.
    static let panelServices: [(name: String, address: String)] = [
        ("Telegram", "https://web.telegram.org/a/"), ("WhatsApp", "https://web.whatsapp.com/"), ("Discord", "https://discord.com/app"),
        ("Slack", "https://app.slack.com/client"), ("VK", "https://vk.com/im"), ("Instagram", "https://www.instagram.com/direct/inbox/"),
        ("Gmail", "https://mail.google.com/mail/"), ("Google Chat", "https://chat.google.com/"), ("Facebook", "https://www.facebook.com/messages/"),
    ]

    /// Сайт и начало пути, по которым страница считается мессенджером из списка выше. Пустой путь — весь сайт
    /// (web.telegram.org), иначе только раздел переписки (vk.com/im, а не весь ВКонтакте).
    static let messengerPages: [(host: String, paths: [String])] = [
        ("web.telegram.org", []), ("web.whatsapp.com", []), ("vk.com", ["/im"]), ("discord.com", ["/app", "/channels"]),
        ("app.slack.com", []), ("messenger.com", []), ("instagram.com", ["/direct"]), ("x.com", ["/messages"]), ("web.max.ru", []),
    ]

    /// Сайт из адреса мессенджера, который человек добавил сам («Свой адрес…»).
    static func host(ofPanelURL url: String) -> String? { URL(string: url)?.host.map(SiteHost.bare) }

    /// Страница — веб-мессенджер: из готового списка или с сайта, который человек сам добавил в «Мессенджеры» профиля.
    /// Такую вкладку не усыпляем: уснувший мессенджер перестаёт получать сообщения.
    static func isMessenger(_ url: URL?, ownHosts: Set<String> = []) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let h = url.host.map(SiteHost.bare) else { return false }
        if ownHosts.contains(h) { return true }
        let path = url.path.lowercased()
        return messengerPages.contains { $0.host == h && ($0.paths.isEmpty || $0.paths.contains { path == $0 || path.hasPrefix($0 + "/") }) }
    }
}

@MainActor
enum MessengerStore {
    static func hasAny(_ profileID: UUID?) -> Bool { profileID.map { !all($0).isEmpty } ?? false }

    static func all(_ profileID: UUID) -> [MessengerPanel] { read(profileID) ?? [] }

    /// То же, но отказ базы отличим от пустого списка: nil — прочитать не удалось.
    static func read(_ profileID: UUID) -> [MessengerPanel]? {
        guard let rows = try? BrowserApp.shared.database.db.query("SELECT * FROM messenger_panels WHERE profile_id=? ORDER BY sort_order, title", [profileID]) else { return nil }
        return rows.compactMap { r in
            guard let id = r.uuid("id") else { return nil }
            return MessengerPanel(id: id, profileID: profileID, title: r.string("title"), url: r.string("url"), sortOrder: r.int("sort_order"))
        }
    }

    @discardableResult
    static func add(_ profileID: UUID, title: String, url: String) -> MessengerPanel {
        let p = MessengerPanel(profileID: profileID, title: title, url: url, sortOrder: all(profileID).count)
        _ = try? BrowserApp.shared.database.db.run("INSERT INTO messenger_panels(id,profile_id,title,url,sort_order) VALUES(?,?,?,?,?)", [p.id, profileID, title, url, p.sortOrder])
        ProfileSidePages.shared.listChanged(profileID)   // те же страницы стоят в полосе панели сайтов окна профиля
        return p
    }

    /// Сайты мессенджеров, которые человек сам добавил профилю (для «не усыплять вкладку»).
    static func ownHosts(_ profileID: UUID) -> Set<String> {
        Set(all(profileID).compactMap { MessengerPanel.host(ofPanelURL: $0.url) })
    }

    static func remove(_ p: MessengerPanel) {
        _ = try? BrowserApp.shared.database.db.run("DELETE FROM messenger_panels WHERE id=?", [p.id])
        ProfileSidePages.shared.listChanged(p.profileID)
    }

    static func rename(_ p: MessengerPanel, _ title: String) {
        _ = try? BrowserApp.shared.database.db.run("UPDATE messenger_panels SET title=? WHERE id=?", [title, p.id])
        ProfileSidePages.shared.listChanged(p.profileID)
        MessengersWindow.model(profileID: p.profileID)?.reload()
    }
}

/// Окно мессенджеров профиля: слева список, справа открытый мессенджер. Все — в хранилище, прокси и отпечатке профиля;
/// открытые остаются загруженными, пока окно открыто. Закрыли окно — мессенджеры выгружены; сменили прокси —
/// перезапущены с новым; удалили профиль — окно закрыто.
@MainActor
enum MessengersWindow {
    private static var windows: [UUID: NSWindow] = [:]
    private static var models: [UUID: MessengersModel] = [:]
    private static var closeObservers: [UUID: NSObjectProtocol] = [:]

    static func show(profileID: UUID, front: Bool = true) {
        guard BrowserApp.shared.workingProfile(profileID) != nil else { AppFocus.beep(); return }   // удалённый и архивный не открываем
        if let w = windows[profileID], w.isVisible || w.isMiniaturized {
            if w.isMiniaturized { w.deminiaturize(nil) }
            if front { w.makeKeyAndOrderFront(nil) }
            return
        }
        let model = MessengersModel(profileID: profileID)
        let w = makeHostingWindow("Мессенджеры — \(ProfileNameMask.name(.persistent(profileID)))", size: NSSize(width: 1100, height: 760)) { MessengersView(model: model) }
        w.setFrameAutosaveName("Messengers-\(profileID.uuidString)")
        if front { w.makeKeyAndOrderFront(nil) } else { w.orderBack(nil) }
        windows[profileID] = w
        models[profileID] = model
        closeObservers[profileID] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { released(profileID) }
        }
    }

    /// Окно закрыто: остановить и отпустить все представления (иначе мессенджеры работают в фоне и держат хранилище).
    private static func released(_ id: UUID) {
        if let o = closeObservers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(o) }
        models.removeValue(forKey: id)?.tearDown()
        if let w = windows.removeValue(forKey: id) { w.contentViewController = nil }
    }

    /// Профиль уходит из работы или остаётся без прокси: закрыты и окно, и его страницы в панели сайтов.
    static func close(profileID id: UUID) {
        ProfileSidePages.shared.profileClosed(id)
        if let w = windows[id] { w.close() }
        released(id)   // на случай, если окно уже было скрыто и уведомление не придёт
    }

    static func isOpen(profileID id: UUID) -> Bool { windows[id] != nil }
    static func window(profileID id: UUID) -> NSWindow? { windows[id] }

    /// Ворота прокси профиля изменились (`ProxyGate.refresh`): страницы этого окна, ждавшие за воротами, идут дальше.
    static func gateChanged(profileID id: UUID) { models[id]?.gateChanged() }
    static func model(profileID id: UUID) -> MessengersModel? { models[id] }
    static var openModels: [MessengersModel] { Array(models.values) }

    static func refreshTitles() {
        for (id, w) in windows { w.title = title(id) }
    }

    private static func title(_ id: UUID) -> String { String(localized: "Мессенджеры — \(ProfileNameMask.name(.persistent(id)))") }

    /// Перед сменой хранилища профиля: выгрузить мессенджеры со старым прокси.
    static func suspend(profileID id: UUID) {
        ProfileSidePages.shared.suspend(id)
        models[id]?.suspend()
    }

    /// Хранилище пересоздано: открыть мессенджеры заново, уже с новым прокси, и сказать об этом.
    static func resume(profileID id: UUID) {
        ProfileSidePages.shared.resume(id)
        guard let m = models[id] else { return }
        guard BrowserApp.shared.workingProfile(id) != nil else { close(profileID: id); return }
        m.resume()
        if let w = windows[id], w.isVisible { Toast.show("Прокси или защита профиля изменились — мессенджеры перезапущены", in: w) }
    }
}

@MainActor
final class MessengersModel: ObservableObject {
    let profileID: UUID
    @Published var panels: [MessengerPanel] = []
    @Published var selected: UUID?
    /// Номер поколения представлений: растёт при перезапуске, чтобы SwiftUI поставил новые.
    @Published private(set) var generation = 0
    /// Идёт смена прокси: старые представления выгружены, новые ещё не созданы.
    @Published private(set) var isSuspended = false
    /// Мессенджеры, у которых страница задала вопрос и ждёт ответа (отметка в списке слева).
    @Published var asking: Set<UUID> = []
    /// Страница мессенджера — та же `BrowserTab`, что у вкладки окна: выбор файла, загрузки, вопросы страницы,
    /// камера и микрофон, новые окна работают теми же обработчиками. Хозяин страниц — эта модель (`MessengerPages.swift`).
    var pages: [UUID: BrowserTab] = [:]
    var pageViews: [UUID: WeakPageView] = [:]
    init(profileID: UUID) { self.profileID = profileID; reload(); selected = panels.first?.id }

    func reload() { panels = MessengerStore.all(profileID) }

    /// nil — профиль удалён или идёт смена прокси: ничего не создаём, в чужом профиле тем более.
    func page(for p: MessengerPanel) -> BrowserTab? {
        if let t = pages[p.id] { return t }
        // Страница открыта в панели сайтов окна профиля: вторую живую копию не заводим (служба сочла бы её вторым окном).
        guard !isSuspended, ProfileSidePages.shared.tab(p.id) == nil, BrowserApp.shared.availableContext(.persistent(profileID)) != nil else { return nil }
        // Тот же контекст, что у вкладки окна профиля: прокси не проверен или не отвечает — страница ждёт за воротами
        // («Проверяем прокси…», «Прокси не работает»), а не грузится через прокси, о котором ничего не известно.
        let ctx = BrowserApp.shared.makeContext(.persistent(profileID))
        guard !ctx.isUnavailable || ctx.gate != nil else { return nil }
        let t = BrowserTab(context: ctx)
        t.isPanelPage = true
        t.owner = self
        pages[p.id] = t
        if let u = URL(string: p.url) { t.load(u) }
        return t
    }

    func webView(for p: MessengerPanel) -> WKWebView? { page(for: p)?.webView }

    /// Ворота прокси профиля изменились: страницы за воротами получают новое состояние или открываются.
    func gateChanged() {
        let gated = pages.values.filter { $0.context.gate != nil }
        guard !gated.isEmpty, !isSuspended else { return }
        let ctx = BrowserApp.shared.makeContext(.persistent(profileID))
        if ctx.gate != nil { gated.forEach { $0.closeGate(ctx) }; return }
        guard !ctx.isUnavailable else { return }
        var rebuilt = true
        for t in gated { rebuilt = t.liftGate(ctx) && rebuilt }
        if !rebuilt { dropViews() }   // хранилище профиля успели сменить — страницы создаются заново
    }

    /// Страницу открыли в панели сайтов окна профиля: здесь она закрывается (живая копия одна).
    func release(_ id: UUID) {
        guard let t = pages.removeValue(forKey: id) else { return }
        t.close()
        pageViews[id] = nil
        asking.remove(id)
        generation += 1
    }

    /// «Показать здесь»: страница уходит из панели окна и открывается в этом окне.
    func takeBack(_ id: UUID) {
        // Со звонком и набранным текстом страница колонки не закрывается молча; уходит и выбор её в колонке.
        ProfileSidePages.shared.handOver(id, near: MessengersWindow.window(profileID: profileID)) { [weak self] in self?.generation += 1 }
    }

    /// Сколько мессенджеров сейчас загружено (для проверок).
    var liveViewCount: Int { pages.count }

    func remove(_ p: MessengerPanel) {
        MessengerStore.remove(p)
        pages.removeValue(forKey: p.id)?.close()
        pageViews[p.id] = nil
        asking.remove(p.id)
        reload()
        if selected == p.id { selected = panels.first?.id }
    }

    func suspend() {
        isSuspended = true
        dropViews()
    }

    func resume() {
        isSuspended = false
        generation += 1
    }

    func tearDown() { suspend() }

    private func dropViews() {
        pages.values.forEach { $0.close() }   // вопросы страниц сняты с ответом «нет», WKWebView отпущены
        pages.removeAll()
        pageViews.removeAll()
        asking.removeAll()
        generation += 1
    }
}

struct MessengersView: View {
    @ObservedObject var model: MessengersModel

    var body: some View {
        NavigationSplitView {
            List(model.panels, selection: $model.selected) { p in
                Label(p.title, systemImage: "bubble.left.and.bubble.right").tag(p.id)
                    .badge(model.asking.contains(p.id) ? Text(verbatim: "?") : nil)
                    .contextMenu { Button("Убрать", role: .destructive) { model.remove(p) } }
            }
            .safeAreaInset(edge: .bottom) {
                Menu { 
                    ForEach(MessengerPanel.presets, id: \.0) { t, u in Button(t) { add(t, u) } }
                    Divider()
                    Button("Свой адрес…") {
                        InlinePrompt.show(title: String(localized: "Адрес веб-мессенджера"), placeholder: "web.example.com") { u in
                            add(URL(string: u)?.host ?? u, u.contains("://") ? u : "https://" + u)
                        }
                    }
                } label: { Label("Добавить", systemImage: "plus") }.padding(8)
            }
            .frame(minWidth: 170)
        } detail: {
            if let id = model.selected, let p = model.panels.first(where: { $0.id == id }) {
                if let t = model.page(for: p) {
                    MessengerPageHost(model: model, panelID: p.id, page: t).id("\(p.id)-\(model.generation)")
                } else if ProfileSidePages.shared.tab(p.id) != nil {
                    ContentUnavailableView {
                        Label("Страница открыта в панели окна профиля", systemImage: "sidebar.right")
                    } actions: {
                        Button("Показать здесь") { model.takeBack(p.id) }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView("Перезапуск с новыми настройками профиля…")
                }
            } else {
                ContentUnavailableView("Нет мессенджеров", systemImage: "bubble.left.and.bubble.right", description: Text("Добавьте Telegram, WhatsApp и другие — они откроются в этом профиле, с его прокси и входами."))
            }
        }
    }

    private func add(_ title: String, _ url: String) {
        let p = MessengerStore.add(model.profileID, title: title, url: url)
        model.reload()
        model.selected = p.id
    }
}
