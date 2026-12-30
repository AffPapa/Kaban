// Сайт в панели: значок сайта, масштаб, «вид для телефона», клавиши и поиск в колонке, разрешения камеры и
// микрофона, пункты меню страницы для вида панели (`SidePageSiteMenu.items`).
import AppKit
import WebKit

@MainActor
enum SidePageSite {
    /// Значок хранится в записи страницы малой картинкой: не больше стольких байт PNG.
    static let iconLimit = 4096

    /// Строка браузера телефона для «Вида для телефона»: Safari на iPhone той же версии, что и системный WebKit.
    /// Ставится только этой странице; что ещё меняется вместе с ней — `SidePageLook.deviceScript`.
    static var phoneUserAgent: String {
        let os = SafariIdentity.version.replacingOccurrences(of: ".", with: "_")
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(os) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(SafariIdentity.version) Mobile/15E148 Safari/604.1"
    }

    /// Известные службы входа: нажатая ссылка на них остаётся в странице панели (вход в профиле был бы входом не туда).
    /// Вход кнопкой и переадресацией остаётся в панели и без списка; список — только для входа обычной ссылкой.
    static let signInHosts: Set<String> = ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
                                           "oauth.telegram.org", "id.vk.com", "oauth.vk.com"]
    static func isSignIn(_ u: URL) -> Bool { u.scheme?.lowercased() == "https" && signInHosts.contains(u.host?.lowercased() ?? "") }

    /// Адрес значка, который для страницы уже запрошен в этом запуске (чтобы не грузить его на каждый переход).
    private static var asked: [UUID: URL] = [:]
    private static var decoded: [UUID: (text: String, image: NSImage)] = [:]

    // MARK: Число непрочитанного по правилу службы (вторая ступень)

    /// Правило службы прислало число. Больше нуля — оно и есть счёт. Ноль значит «правило ничего не нашло»:
    /// счёт берётся из заголовка «(N)». Число, которое страница поставила сама (`setAppBadge`), главнее: после него
    /// скрипт правил молчит.
    static func noteRuleCount(_ n: Int, from tab: BrowserTab) {
        guard let id = tab.ref.workChatID, tab.id == id, WorkChatStore.shared.chat(id)?.isTelegram == false else { return }
        guard !ownBadge.contains(id) else { return }   // сайт в этом документе назвал число сам (хоть ноль): правило молчит
        let n = min(max(n, 0), UnreadTitle.limit)
        if n > 0 { tab.noteBadge(n); return }
        guard tab.sleepCheck == nil, tab.badgeCount != nil else { return }
        tab.badgeCount = nil
        tab.noteUnread()
        tab.notifyOwner()
    }

    /// Страницы, чей нынешний документ поставил число сам (`setAppBadge`). Скрипт правил подключается в конце
    /// документа и раннего вызова не видит — источник помним здесь.
    private static var ownBadge: Set<UUID> = []

    /// Сайт панели сам назвал число (зовёт мост страницы до `noteBadge`).
    static func noteOwnBadge(_ tab: BrowserTab) {
        guard let id = tab.ref.workChatID, tab.id == id, WorkChatStore.shared.chat(id)?.isTelegram == false else { return }
        ownBadge.insert(id)
    }

    /// Открылся новый документ обычного сайта: число прежнего к нему не относится — счёт с заголовка «(N)», пока
    /// новый документ не назовёт своё. Telegram не трогаем: у него число живёт между проверками сна.
    static func newDocument(_ tab: BrowserTab) {
        guard let id = tab.ref.workChatID, tab.id == id, WorkChatStore.shared.chat(id)?.isTelegram == false else { return }
        ownBadge.remove(id)
        guard tab.sleepCheck == nil, tab.badgeCount != nil else { return }
        tab.badgeCount = nil
        tab.noteUnread()
        tab.notifyOwner()
    }

    // MARK: Значок сайта

    /// Страница назвала свой значок (пусто — берём `/favicon.ico`). Грузим его путём самой страницы (тот же прокси
    /// или напрямую, как выбрал человек), без кук, и запоминаем малой картинкой в записи. Значок берём только пока
    /// страница на своём сайте: служба входа, куда она ушла переадресацией, значок страницы не меняет.
    static func noteIcon(_ href: String, from tab: BrowserTab) {
        guard let id = tab.ref.workChatID, tab.id == id, let c = WorkChatStore.shared.chat(id), !c.isTelegram,
              !tab.context.isUnavailable, let page = tab.url, !BrowserTab.leavesSite(from: c.url, to: page) else { return }
        var fallback = URLComponents(url: page, resolvingAgainstBaseURL: false)
        fallback?.path = "/favicon.ico"; fallback?.query = nil; fallback?.fragment = nil
        let named = href.isEmpty || href.count > 2000 ? nil : URL(string: href)
        guard let icon = named.flatMap({ FaviconLoader.allowed($0, page: page) ? $0 : nil }) ?? fallback?.url,
              FaviconLoader.allowed(icon, page: page), asked[id] != icon else { return }
        asked[id] = icon
        FaviconLoader.shared.load(icon, ref: tab.ref, proxy: tab.context.proxy) { img in
            guard let img, asked[id] == icon, let text = small(img), WorkChatStore.shared.chat(id)?.icon != text else { return }
            WorkChatStore.shared.update(id) { $0.icon = text }
            WorkChatsModel.shared.revision += 1
        }
    }

    /// Картинка 32×32 в виде `data:image/png;base64,…`; не уложилась в предел — 16×16; иначе nil.
    static func small(_ img: NSImage) -> String? {
        for side in [32, 16] {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let g = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = g
            g.imageInterpolation = .high
            img.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]), png.count <= iconLimit { return "data:image/png;base64," + png.base64EncodedString() }
        }
        return nil
    }

    /// Значок, который отдал сам сайт; nil — его нет (или запись испорчена).
    static func siteIcon(_ c: WorkChat) -> NSImage? {
        guard let text = c.icon, text.count <= iconLimit * 2, text.hasPrefix("data:image/png;base64,") else { return nil }
        if let hit = decoded[c.id], hit.text == text { return hit.image }
        guard let data = Data(base64Encoded: String(text.dropFirst(22))), data.count <= iconLimit, let img = NSImage(data: data) else { return nil }
        img.size = NSSize(width: 16, height: 16)
        decoded[c.id] = (text, img)
        return img
    }

    /// Тот же значок нужного размера (полоса значков, лист добавления).
    static func siteIcon(_ c: WorkChat, size: CGFloat) -> NSImage? {
        guard let img = siteIcon(c)?.copy() as? NSImage else { return nil }
        img.size = NSSize(width: size, height: size)
        return img
    }

    /// Запасной вид: первая буква названия на цветном квадрате. Цвет — по названию и адресу, один и тот же всегда.
    static func letterIcon(_ c: WorkChat) -> NSImage {
        let letter = c.title.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "•"
        let seed = (c.url?.host ?? c.title).unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        let color = NSColor(calibratedHue: CGFloat(seed % 360) / 360, saturation: 0.55, brightness: 0.72, alpha: 1)
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            color.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.white])
            let s = text.size()
            text.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
            return true
        }
    }

    static func forget(_ id: UUID) { asked[id] = nil; decoded[id] = nil; ownBadge.remove(id) }
}

// MARK: - Вызовы для вида панели

extension WorkChatsModel {
    /// Значок страницы панели: тот, что отдал сам сайт, иначе буква и цвет. nil — страницы нет.
    func iconImage(_ id: UUID) -> NSImage? { store.chat(id).map { SidePageSite.siteIcon($0) ?? SidePageSite.letterIcon($0) } }

    /// У страницы есть значок самого сайта (а не буква).
    func hasSiteIcon(_ id: UUID) -> Bool { store.chat(id).flatMap(SidePageSite.siteIcon) != nil }

    /// Масштаб страницы панели (1 — обычный). Telegram «как на телефоне» мельче `telegramZoomFloor` не бывает:
    /// иначе страница в самой узкой колонке стала бы шире 600 точек и встала бы «как на компьютере».
    func zoom(of id: UUID) -> Double {
        let c = store.chat(id), z = Self.saneZoom(c?.zoom)
        return c?.isTelegram == true && c?.mobile == true ? max(z, SidePageLook.telegramZoomFloor) : z
    }

    /// Масштаб из записи — в пределах шагов масштаба; ноль, отрицательное и не число (испорченная запись) — обычный.
    static func saneZoom(_ z: Double?) -> Double {
        guard let z, z.isFinite, z > 0 else { return 1 }
        let steps = BrowserTab.zoomSteps
        return min(max(z, steps[0]), steps[steps.count - 1])
    }

    /// Поставить масштаб страницы панели: запоминается в записи и сразу виден в открытой странице.
    func setZoom(_ id: UUID, _ zoom: Double) {
        let steps = BrowserTab.zoomSteps
        guard let c = store.chat(id) else { return }
        let floor = c.isTelegram && c.mobile ? SidePageLook.telegramZoomFloor : steps[0]
        let z = min(max(zoom, floor), steps[steps.count - 1])
        if abs((c.zoom ?? 1) - z) > 0.001 {
            store.update(id) { $0.zoom = abs(z - 1) < 0.001 ? nil : z }
            revision += 1
        }
        if let t = tab(id) { applyZoom(t) }
    }

    /// Шаг масштаба: +1 — крупнее, −1 — мельче, 0 — обычный (⌘+ ⌘− ⌘0).
    func stepZoom(_ id: UUID, _ direction: Int) {
        let cur = zoom(of: id), steps = BrowserTab.zoomSteps
        let next = direction == 0 ? 1 : direction > 0 ? steps.first { $0 > cur + 0.001 } ?? cur : steps.last { $0 < cur - 0.001 } ?? cur
        setZoom(id, next)
    }

    /// Масштаб из записи — в страницу (после каждого перехода: общий масштаб «по сайту» у страниц панели не ведётся).
    func applyZoom(_ tab: BrowserTab) {
        guard let id = tab.ref.workChatID, let wv = tab.webViewIfLoaded else { return }
        let z = zoom(of: id)
        if abs(wv.pageZoom - z) > 0.001 { wv.pageZoom = z }
    }

    /// Сайты, которым на этой странице панели запомнено решение о камере или микрофоне.
    func mediaDecisions(_ id: UUID) -> [(host: String, permission: SitePermission, decision: PermissionDecision)] {
        let s = app.siteSettings
        return [SitePermission.camera, .microphone].flatMap { p in
            [PermissionDecision.allow, .deny].flatMap { d in s.hosts(.workChat(id), with: p, d).map { (host: $0, permission: p, decision: d) } }
        }.sorted { ($0.host, $0.permission.rawValue) < ($1.host, $1.permission.rawValue) }
    }

    /// Забрать разрешение назад: решение стирается (сайт спросит снова), а идущая съёмка и запись останавливаются.
    func revokeMedia(_ id: UUID, host: String? = nil) {
        for d in mediaDecisions(id) where host == nil || d.host == host { app.siteSettings.setPermission(.workChat(id), host: d.host, d.permission, .ask) }
        for t in [tab(id)].compactMap({ $0 }) + SidePagePopup.popups(of: id).map(\.tab) {
            guard let wv = t.webViewIfLoaded else { continue }
            if wv.cameraCaptureState != .none { wv.setCameraCaptureState(.none) }
            if wv.microphoneCaptureState != .none { wv.setMicrophoneCaptureState(.none) }
        }
        revision += 1
    }
}

/// Пункты меню страницы панели: масштаб, вид (как на телефоне или как на компьютере), разрешения. Вид панели вставляет их в своё меню значка.
@MainActor
enum SidePageSiteMenu {
    static func items(for id: UUID) -> [NSMenuItem] {
        let model = WorkChatsModel.shared
        guard let c = model.store.chat(id) else { return [] }
        let percent = Int((model.zoom(of: id) * 100).rounded())
        let zoom = NSMenu()
        zoom.addItem(ClosureMenuItem(title: "Увеличить") { model.stepZoom(id, 1) })
        zoom.addItem(ClosureMenuItem(title: "Уменьшить") { model.stepZoom(id, -1) })
        zoom.addItem(ClosureMenuItem(title: "Реальный размер") { model.stepZoom(id, 0) })
        var items = [NSMenuItem.parent(String(localized: "Масштаб") + ": \(percent) %", zoom, symbol: "textformat.size")]
        items.append(lookItem(for: c))
        let decisions = model.mediaDecisions(id)
        if decisions.isEmpty {
            items.append(.header(String(localized: "Камера и микрофон: разрешений нет")))
        } else {
            let media = NSMenu()
            for d in decisions {
                let what = d.decision == .allow ? String(localized: "разрешено") : String(localized: "запрещено")
                media.addItem(.header("\(d.host) — \(d.permission.title): \(what)"))
            }
            media.addItem(.separator())
            media.addItem(ClosureMenuItem(title: "Забрать разрешения") { model.revokeMedia(id) })
            items.append(.parent(String(localized: "Камера и микрофон"), media, symbol: "video"))
        }
        return items
    }
}

// MARK: - Клавиши, когда клавиатура в странице панели

/// ⌘+ ⌘− ⌘0, ⌘R, ⌘F, ⌘[ и ⌘] действуют на страницу панели (или её окно входа), если клавиатура в ней, а не на
/// вкладку окна. Ловится до главного меню; всё остальное идёт своим путём.
@MainActor
enum SidePageKeys {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { handle(e) } ? nil : e }
    }

    /// Страница панели (или окно входа), в которой сейчас клавиатура окна; клавиатура в её полоске поиска — тоже она.
    static func focused(in window: NSWindow?) -> BrowserTab? {
        var v = window?.firstResponder as? NSView
        while let cur = v {
            if let t = (cur as? KabanWebView)?.tab ?? (cur as? SidePageFind)?.tab {
                // Общая страница панели (и её окно входа) либо страница «только этого профиля» в колонке окна.
                return t.isPanelPage && !t.isClosed && (t.ref.workChatID != nil || ProfileSidePages.shared.tab(t.id) === t) ? t : nil
            }
            v = cur.superview
        }
        return nil
    }

    /// true — клавиша принята страницей панели.
    static func handle(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        // ⌘W в окне входа закрывает его (вкладок у такого окна нет).
        if flags == .command, e.characters?.lowercased() == "w", let p = SidePagePopup.all.first(where: { $0.window === e.window }) { p.close(); return true }
        guard flags == .command || flags == [.command, .shift], let tab = focused(in: e.window) else { return false }
        let id = tab.ref.workChatID
        // С русской раскладкой буква под ⌘ приходит латинской в `characters`.
        let keys = [e.characters, e.charactersIgnoringModifiers].compactMap { $0?.lowercased() }
        func pressed(_ k: String) -> Bool { keys.contains(k) }
        let zoom: Int? = pressed("+") || pressed("=") ? 1 : flags != .command ? nil : pressed("-") ? -1 : pressed("0") ? 0 : nil
        if let zoom { step(tab, id, zoom) }
        else if flags == .command, pressed("r") { tab.reload() }
        else if flags == .command, pressed("f") { SidePageFind.show(for: tab) }
        else if flags == .command, pressed("[") { tab.goBack() }
        else if flags == .command, pressed("]") { tab.goForward() }
        else { return false }
        return true
    }

    private static func step(_ tab: BrowserTab, _ id: UUID?, _ direction: Int) {
        if let id, tab.id == id { WorkChatsModel.shared.stepZoom(id, direction); return }
        // Окно входа и страница профиля: масштаб только этой страницы, не запоминается (вкладку окна не трогает).
        guard let wv = tab.webViewIfLoaded else { return }
        wv.pageZoom = direction == 0 ? 1 : min(max(wv.pageZoom + 0.1 * Double(direction), 0.5), 3)
    }
}

/// Поиск в странице панели (⌘F): узкая полоска поверх страницы. Esc или «Готово» — убрать.
@MainActor
final class SidePageFind: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    let status = NSTextField.label("", .systemFont(ofSize: 11), .secondaryLabelColor)
    private(set) weak var tab: BrowserTab?

    static func bar(for tab: BrowserTab) -> SidePageFind? { tab.webViewIfLoaded?.superview?.subviews.compactMap { $0 as? SidePageFind }.first }

    static func show(for tab: BrowserTab) {
        guard let wv = tab.webViewIfLoaded, let host = wv.superview else { return }
        let bar = bar(for: tab) ?? {
            let b = SidePageFind(tab: tab)
            host.addSubview(b)
            NSLayoutConstraint.activate([b.topAnchor.constraint(equalTo: host.topAnchor), b.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                         b.trailingAnchor.constraint(equalTo: host.trailingAnchor), b.heightAnchor.constraint(equalToConstant: 34)])
            return b
        }()
        bar.window?.makeFirstResponder(bar.field)
    }

    private init(tab: BrowserTab) {
        self.tab = tab
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        field.placeholderString = String(localized: "Найти на странице")
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(next)
        // Стрелки — значки без рамки: область нажатия шире рисунка (`HitAreaButton`), иначе в них трудно попасть.
        func arrow(_ symbol: String, _ label: String, _ action: Selector) -> HitAreaButton {
            let b = HitAreaButton()
            b.image = .symbol(symbol, label)
            b.target = self
            b.action = action
            b.isBordered = false
            b.hitOutset = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
            return b
        }
        let prev = arrow("chevron.left", String(localized: "Назад"), #selector(previous))
        let more = arrow("chevron.right", String(localized: "Далее"), #selector(next))
        let done = NSButton(title: String(localized: "Готово"), target: self, action: #selector(hide))
        let row = NSStackView(views: [field, status, prev, more, done])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func next() { find(backwards: false) }
    @objc func previous() { find(backwards: true) }

    @objc func hide() {
        let wv = tab?.webViewIfLoaded
        wv?.evaluateJavaScript("window.getSelection().removeAllRanges()", completionHandler: nil)
        let w = window
        removeFromSuperview()
        if let wv { w?.makeFirstResponder(wv) }
    }

    func find(backwards: Bool) {
        guard let wv = tab?.webViewIfLoaded, !field.stringValue.isEmpty else { status.stringValue = ""; return }
        let cfg = WKFindConfiguration()
        cfg.backwards = backwards
        cfg.caseSensitive = false
        cfg.wraps = true
        wv.find(field.stringValue, configuration: cfg) { [weak self] r in
            MainActor.assumeIsolated { self?.status.stringValue = r.matchFound ? "" : String(localized: "Не найдено") }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { hide(); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) { find(backwards: NSEvent.modifierFlags.contains(.shift)); return true }
        return false
    }
}
