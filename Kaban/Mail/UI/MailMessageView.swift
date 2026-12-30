// Почта, экран: письмо — правая часть плашки. Полоса «↑ 1/5 ↓» и действия значками, крупная тема, отправитель, найденное, текст.
// HTML показывается в `WKWebView` без скриптов и без сети (`MailLetterPage`); текстовое письмо — родным текстовым полем.
// Главное правило: мимо прокси профиля ящика не уходит ни один запрос. Картинки грузятся только по разрешению человека и
// только через прокси профиля; у ящика «напрямую» — с честной подписью; у ящика без прокси и без согласия — не грузятся вовсе.
import AppKit
import SwiftUI
import WebKit

/// Каким путём пойдут разрешённые картинки письма.
enum MailImageRoute {
    case proxy(ProxyEndpoint)
    /// Ящик с согласием «напрямую»: картинки пойдут с адреса человека.
    case direct
    /// Ни прокси, ни согласия: картинки не грузятся.
    case off

    /// Путь картинок — тот же, что у соединения ящика: решает `MailProxy.route`, своего правила у экрана нет.
    /// Через прокси — картинки через него; напрямую (по согласию) — напрямую; ящику в соединении отказано — картинок нет.
    @MainActor
    static func of(_ box: MailBox?, resolved: (MailBox) -> MailProxy.Resolved) -> MailImageRoute {
        guard let box else { return .off }
        let now = resolved(box)
        switch MailProxy.route(for: box, facts: now.facts) {
        case .viaProxy:
            guard let endpoint = now.endpoint, !endpoint.passwordMissing, !endpoint.isBlackhole else { return .off }
            return .proxy(endpoint)
        case .direct: return .direct
        case .refused: return .off
        }
    }

    var allows: Bool { if case .off = self { false } else { true } }
}

// MARK: - Страница письма

/// Сторож страницы письма: пускает только первую загрузку самой страницы; любой переход отменяет и отдаёт адрес наружу
/// («Открыть в профиле»). Новых окон не создаёт.
final class MailPageGuard: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var started = false
    private(set) var cancelled = 0
    var onLink: (URL) -> Void = { _ in }
    var onLoaded: () -> Void = {}

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isOwnPage = action.request.url?.absoluteString == "about:blank" && action.navigationType == .other && action.targetFrame?.isMainFrame == true
        if !started, isOwnPage {
            started = true
            decisionHandler(.allow)
            return
        }
        cancelled += 1
        decisionHandler(.cancel)
        offer(action)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && response.response.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onLoaded() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        cancelled += 1
        offer(action)
        return nil
    }

    private func offer(_ action: WKNavigationAction) {
        guard action.navigationType == .linkActivated, let url = action.request.url,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        onLink(url)
    }
}

/// Меню правой кнопки в письме: остаётся только «Скопировать». Системные пункты «Искать в…», «Поделиться»,
/// «Открыть ссылку», «Загрузить картинку» уводят текст и адреса письма в системный браузер и другие программы —
/// мимо профиля ящика и его прокси.
@MainActor
enum MailLetterMenu {
    static func keepsOnlyCopy(_ menu: NSMenu) {
        for item in menu.items where !isCopy(item) { menu.removeItem(item) }
    }

    private static func isCopy(_ item: NSMenuItem) -> Bool {
        item.identifier?.rawValue == "WKMenuItemIdentifierCopy" || item.action == #selector(NSText.copy(_:))
    }
}

/// Страница письма с урезанным меню правой кнопки.
final class MailLetterWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        MailLetterMenu.keepsOnlyCopy(menu)
    }
}

@MainActor
enum MailLetterPage {
    /// Правила содержимого страницы письма. Без картинок: запрещена любая загрузка, кроме того, что лежит в самой странице
    /// (`data:`, `about:`). С картинками: дополнительно разрешены только картинки по http и https; при показе через прокси
    /// адреса этого Mac и местной сети закрыты (их WebKit открывает мимо прокси).
    static func rules(images: Bool, guardLocal: Bool) -> String {
        var rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            // Запись правил не знает «или»: по правилу на схему.
            ["trigger": ["url-filter": "^data:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^about:"], "action": ["type": "ignore-previous-rules"]],
        ]
        if images {
            rules.append(["trigger": ["url-filter": "^https?://", "resource-type": ["image"]], "action": ["type": "ignore-previous-rules"]])
            if guardLocal {
                rules += LocalNetGuard.hostPatterns.map { ["trigger": ["url-filter": "^[^:]+://([^/]*@)?" + $0 + "[:/]"], "action": ["type": "block"]] }
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static var compiled: [String: WKContentRuleList] = [:]

    /// Готовое правило; nil — собрать не вышло (тогда письмо показывается простым текстом: без правила страницу не открываем).
    static func ruleList(images: Bool, guardLocal: Bool) async -> WKContentRuleList? {
        let json = rules(images: images, guardLocal: guardLocal)
        let name = RuleList.name("kaban-mail-", of: json)
        if let ready = compiled[name] { return ready }
        guard let store = WKContentRuleListStore.default() else { return nil }
        let list: WKContentRuleList? = await withCheckedContinuation { done in
            store.compileContentRuleList(forIdentifier: name, encodedContentRuleList: json) { list, _ in done.resume(returning: list) }
        }
        if let list { compiled[name] = list }
        return list
    }

    /// Общее временное хранилище показа без картинок: сеть закрыта заглушкой прокси и правилом, скрипты выключены —
    /// записать в него нечего. Показ с картинками берёт своё временное хранилище на каждый показ.
    private static let sealed: WKWebsiteDataStore = {
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = [ProxyEndpoint.blackhole.makeConfiguration()]
        return store
    }()

    static func configuration(route: MailImageRoute, showImages: Bool, rules: WKContentRuleList) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        cfg.userContentController.add(rules)
        switch (showImages, route) {
        case (true, .proxy(let endpoint)):
            cfg.websiteDataStore = .nonPersistent()
            cfg.websiteDataStore.proxyConfigurations = [endpoint.makeConfiguration()]   // прокси упал — картинок нет, напрямую не идём
        case (true, .direct):
            cfg.websiteDataStore = .nonPersistent()
        default:
            cfg.websiteDataStore = sealed
        }
        return cfg
    }

    /// Белая страница с системным шрифтом: письма свёрстаны под светлый фон.
    static func styled(_ document: String) -> String {
        let style = "<style>html{background:#fff;color:#111;color-scheme:light}body{font:13px -apple-system,sans-serif;margin:12px 14px;"
            + "overflow-wrap:break-word}img{max-width:100%;height:auto}table{max-width:100%}a{color:#0a58ca}</style>"
        return document.replacingOccurrences(of: "</head>", with: style + "</head>", options: [], range: document.range(of: "</head>"))
    }

    /// Страница письма. Картинки включаются, только когда их разрешил человек И путь для них есть.
    static func make(_ html: SafeHtml, route: MailImageRoute, showImages: Bool, onLink: @escaping (URL) -> Void) async -> (view: WKWebView, guard: MailPageGuard)? {
        let images = showImages && route.allows
        var guardLocal = false
        if case .proxy = route { guardLocal = true }
        return await make(document: styled(html.document(showImages: images)), route: route, showImages: images, guardLocal: guardLocal, onLink: onLink)
    }

    static func make(document: String, route: MailImageRoute, showImages: Bool, guardLocal: Bool, onLink: @escaping (URL) -> Void) async -> (view: WKWebView, guard: MailPageGuard)? {
        guard let rules = await ruleList(images: showImages, guardLocal: guardLocal) else { return nil }
        let view = MailLetterWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration(route: route, showImages: showImages, rules: rules))
        let keeper = MailPageGuard()
        keeper.onLink = onLink
        view.navigationDelegate = keeper
        view.uiDelegate = keeper
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.underPageBackgroundColor = .white
        SitePagesLook.register(view, isPrivate: false)
        view.loadHTMLString(document, baseURL: nil)
        return (view, keeper)
    }
}

/// Готовая страница письма в колонке.
struct MailWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Текстовое письмо — родным текстовым полем: только чтение, ссылки не распознаются (нажатие ничего не откроет).
struct MailTextView: NSViewRepresentable {
    let text: String

    /// Держит меню правой кнопки текста: только «Скопировать».
    final class Keeper: NSObject, NSTextViewDelegate {
        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            MailLetterMenu.keepsOnlyCopy(menu)
            return menu
        }
    }

    func makeCoordinator() -> Keeper { Keeper() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isAutomaticLinkDetectionEnabled = false
            view.delegate = context.coordinator
            view.drawsBackground = false
            view.font = .systemFont(ofSize: NSFont.systemFontSize)
            view.textColor = .labelColor
            view.textContainerInset = NSSize(width: 15, height: 12)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }
}

// MARK: - Модель письма

@MainActor
final class MailMessageModel: ObservableObject {
    enum Content {
        case loading
        case failed(String)
        case text(String)
        case html(SafeHtml)
    }

    /// Прежний общий список «всегда показывать картинки» (на все ящики разом, вне замка): больше не читается, стирается.
    static let oldAlwaysKey = "mail.images.always"

    let model: MailModel
    let header: MailHeader
    @Published private(set) var content = Content.loading
    @Published private(set) var parsed: MailParsed?
    @Published var showsImages = false
    /// Письмо как пришло — для «Сохранить…» и вложений.
    private(set) var raw: Data?

    private let local: Bool
    init(model: MailModel, header: MailHeader) {
        (self.model, self.header) = (model, header)
        local = model.localMessage == header.key
    }

    var box: MailBox? { model.box(header.box) }
    var route: MailImageRoute { MailImageRoute.of(box, resolved: model.deps.resolve) }
    var found: MailFound { parsed.map { $0.found.isEmpty ? header.found : $0.found } ?? header.found }
    var hasExternalImages: Bool { if case .html(let h) = content { h.hadExternalImages } else { false } }

    func load() async {
        model.deps.defaults.removeObject(forKey: Self.oldAlwaysKey)
        do {
            let data: Data
            if local {
                guard let saved = try await model.storage.bodies.read(header.key) else {
                    let hint = String(localized: "На этом Mac нет полного текста письма.")
                    content = .text(header.preview.isEmpty ? hint : header.preview + "\n\n" + hint)
                    return
                }
                data = saved
            } else {
                data = try await model.engine.body(header.key)
            }
            guard !Task.isCancelled, !model.deps.isLocked() else { return }
            raw = data
            // Разбор и чистка — в стороне от главного потока: письмо с вложениями на мегабайты не подвешивает окно.
            let read = await Task.detached(priority: .userInitiated) { Self.read(data) }.value
            guard !Task.isCancelled, !model.deps.isLocked() else { return }
            parsed = read.parsed
            if let safe = read.safe {
                content = .html(safe)
                if !local, route.allows, isAlways { showsImages = true }
            } else {
                content = .text(read.text)
            }
        } catch {
            let hint = (error as? MailError).map { model.engine.hint(for: $0, box: box) } ?? ""
            content = .failed(hint.isEmpty ? MailWords.bodyFailed : hint)
        }
    }

    struct Read: Sendable {
        let parsed: MailParsed
        let safe: SafeHtml?
        let text: String
    }

    /// Разбор письма для показа; главный поток не нужен.
    nonisolated static func read(_ data: Data) -> Read {
        let message = MimeTree.parse(data)
        let p = message.parsed()
        let safe = p.isFallback ? nil : message.safeHtml()
        return Read(parsed: p, safe: safe, text: safe == nil ? message.displayText : "")
    }

    /// Отправитель в списке «всегда» ЭТОГО ящика (список лежит в хранилище ящиков, под замком; запертый Kaban — «нет»).
    var isAlways: Bool { model.storage.boxes.box(header.box)?.imageSenders.contains(header.from.key) ?? false }

    /// «Всегда для этого отправителя» — в этом ящике. Действует только там, где картинкам есть путь.
    func setAlways(_ on: Bool) {
        guard (try? model.storage.boxes.setImageSender(header.from.key, always: on, in: header.box)) != nil else { return }
        if on, route.allows { showsImages = true }
        objectWillChange.send()
    }
}

// MARK: - Вид письма

struct MailMessageColumn: View {
    private struct MessageID: Hashable { let key: MailMessageKey; let local: Bool }
    @ObservedObject var model: MailModel
    let showsBack: Bool

    var body: some View {
        if let header = model.header(model.opened) {
            MailMessageView(message: MailMessageModel(model: model, header: header), showsBack: showsBack).id(MessageID(key: header.key, local: model.localMessage == header.key))
        } else {
            ContentUnavailableView {
                Label(model.selection.count > 1 ? MailWords.selected(model.selection.count) : MailWords.pickMessage, systemImage: "envelope.open")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MailMessageView: View {
    @StateObject private var message: MailMessageModel
    let showsBack: Bool
    @State private var page: WKWebView?
    @State private var keeper: MailPageGuard?
    @State private var pageFailed = false

    init(message: @autoclosure @escaping () -> MailMessageModel, showsBack: Bool) {
        _message = StateObject(wrappedValue: message())
        self.showsBack = showsBack
    }

    private var model: MailModel { message.model }
    private var header: MailHeader { message.header }
    private var profile: String? { model.profileName(message.box?.profileID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
            Divider()
            head
            if !message.found.isEmpty { foundStrip }
            if message.hasExternalImages { imagesStrip }
            Divider().padding(.horizontal, Self.inset)
            body(of: message.content).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await message.load() }
        .task(id: PageKey(ready: message.parsed != nil, images: message.showsImages)) { await build() }
    }

    /// Поля письма внутри плашки.
    static let inset: CGFloat = 20

    private struct PageKey: Hashable { let ready: Bool; let images: Bool }

    private func build() async {
        guard case .html(let html) = message.content else { return }
        let made = await MailLetterPage.make(html, route: message.route, showImages: message.showsImages) { url in
            MainActor.assumeIsolated { model.openLink(url, box: header.box) }
        }
        page = made?.view
        keeper = made?.guard
        pageFailed = made == nil
    }

    // MARK: Верхняя полоса: «↑ 1/5 ↓» и действия значками

    private var isImportant: Bool { model.header(header.key)?.isImportant ?? header.isImportant }
    private var isRead: Bool { model.header(header.key)?.isRead ?? header.isRead }

    private func icon(_ symbol: String, _ words: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(tint).frame(width: 26, height: 26) }
            .buttonStyle(.hitBorderless).help(words).accessibilityLabel(words)
    }

    private var bar: some View {
        HStack(spacing: 4) {
            if showsBack {
                Button { model.opened = nil } label: { Label(MailWords.back, systemImage: "chevron.backward") }
                    .buttonStyle(.hitBorderless).help(MailWords.backHelp)
            }
            if let at = model.openedIndex {
                icon("chevron.up", MailWords.previous) { model.step(-1) }.disabled(at == 0)
                Text(verbatim: "\(at + 1) / \(model.rows.count)\(model.hasMore ? "+" : "")").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize().accessibilityLabel(MailWords.place(at + 1, of: model.rows.count))
                icon("chevron.down", MailWords.next) { model.step(1) }.disabled(at + 1 >= model.rows.count)
            }
            Spacer(minLength: 8)
            if let code = message.found.code {
                icon(model.copied == header.key ? "checkmark" : "number.square", MailWords.copyCode(code), tint: .accentColor) {
                    model.copyCode(header.found.code == nil ? header.with(code) : header)
                }
            }
            if let link = message.found.link {
                icon("link", profile.map(MailWords.openInProfile) ?? MailWords.openInProfileAsk, tint: .accentColor) { model.openLink(link, box: header.box) }
            }
            icon(isImportant ? "star.fill" : "star", isImportant ? MailWords.unmarkImportant : MailWords.markImportant, tint: isImportant ? .yellow : .primary) {
                Task { await model.setImportant(!isImportant, [header.key]) }
            }
            if let attachments = message.parsed?.attachments, !attachments.isEmpty, let raw = message.raw {
                Menu {
                    ForEach(attachments) { a in
                        Button(MailWords.attachment(a.name, size: a.size)) { MailSave.askAndSaveAttachment(a, eml: raw) }.disabled(!a.canSave)
                    }
                } label: { Label("\(attachments.count)", systemImage: "paperclip") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help(MailWords.attachmentsCount(attachments.count)).accessibilityLabel(MailWords.attachmentsCount(attachments.count))
            }
            icon("square.and.arrow.down", MailWords.saveHelp) { MailSave.askAndSave(model, header) }
            Menu {
                Button(isRead ? MailWords.markUnread : MailWords.markRead) { Task { await model.setRead(!isRead, [header.key]) } }
                Toggle(MailWords.senderAlwaysImportant(header.from.shown), isOn: Binding(get: { model.isSenderPinned(header) }, set: { model.pinSender(header, $0) }))
                Divider()
                Button(MailWords.saveAsk) { MailSave.askAndSave(model, header) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(MailWords.moreActions).accessibilityLabel(MailWords.moreActions)
        }
        .padding(.horizontal, 12).frame(height: 44)
    }

    // MARK: Шапка: крупная тема, кружок с буквой отправителя, имя, ящик и дата

    private var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: header.subject.isEmpty ? MailWords.noSubject : header.subject).font(.system(size: 21, weight: .bold)).lineLimit(2)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Text(verbatim: String(header.from.shown.prefix(1)).uppercased()).font(.headline).foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34).background(Color.accentColor.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: header.from.shown).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                        if !header.from.name.isEmpty {
                            Text(verbatim: header.from.address).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .textSelection(.enabled)
                    Text(verbatim: (message.box?.address ?? MailWords.unknownBox) + " · " + (profile.map(MailWords.profile) ?? MailWords.noProfile)
                         + " · " + MailWords.fullDate(header.date) + (header.folder == .spam ? " · " + MailWords.inSpam : ""))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Self.inset).padding(.top, 16).padding(.bottom, 12)
    }

    // MARK: Найденное

    private var foundStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let code = message.found.code {
                MailCodeBadge(code: code, copiedOutside: model.copied == header.key) {
                    model.copyCode(header.found.code == nil ? header.with(code) : header)
                }
            }
            if let link = message.found.link {
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundStyle(Color.accentColor).frame(width: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: MailWords.confirmAddress).lineLimit(1)
                        Text(verbatim: link.host ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    // Тот же вид, что у «Скопировать» на плашке кода: главное действие своей плашки.
                    Button(profile.map(MailWords.openInProfile) ?? MailWords.openInProfileAsk) { model.openLink(link, box: header.box) }
                        .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, Self.inset).padding(.bottom, 10)
    }

    // MARK: Картинки

    private var imagesStrip: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "photo").foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: imagesWords).font(.callout).foregroundStyle(.secondary).summaryLineText().frame(maxWidth: .infinity, alignment: .leading)
                if message.route.allows {
                    HStack(spacing: 12) {
                        if message.showsImages {
                            Button(MailWords.hideImages) { message.showsImages = false }.buttonStyle(.hitLink)
                        } else {
                            Button(MailWords.showImages) { message.showsImages = true }.buttonStyle(.hitLink)
                        }
                        Toggle(MailWords.imagesAlways, isOn: Binding(get: { message.isAlways }, set: { message.setAlways($0) }))
                            .toggleStyle(.checkbox).controlSize(.small).fixedSize()
                    }
                    .font(.callout)
                }
            }
        }
        .padding(.horizontal, Self.inset).padding(.bottom, 10)
    }

    private var imagesWords: String {
        switch message.route {
        case .off: MailWords.imagesOff
        case .proxy: message.showsImages ? MailWords.imagesShownProxy : MailWords.imagesHiddenProxy
        case .direct: message.showsImages ? MailWords.imagesShownDirect : MailWords.imagesHiddenDirect
        }
    }

    // MARK: Текст

    @ViewBuilder private func body(of content: MailMessageModel.Content) -> some View {
        switch content {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed(let why):
            ContentUnavailableView { Label(MailWords.bodyFailedTitle, systemImage: "exclamationmark.triangle") } description: { Text(verbatim: why) }
        case .text(let text):
            MailTextView(text: text)
        case .html(let html):
            if let page {
                MailWebView(view: page).id(ObjectIdentifier(page))
            } else if pageFailed {
                MailTextView(text: MailHtmlSafe.text(fromHTML: html.html))   // страница не собралась — простым текстом
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }
}

private extension MailHeader {
    /// Код нашёлся только в полном тексте письма: для копирования подставляем его в заголовок.
    func with(_ code: String) -> MailHeader {
        var h = self
        h.found.code = code
        return h
    }
}
