import AppKit
import NaturalLanguage
import WebKit

/// Перевод страницы одной вкладки: какой у неё язык, переведена ли она, ход работы.
///
/// Узнали язык → если он не из языков человека, в адресной строке появляется значок. Нажали — страница переводится порциями
/// (сначала то, что на экране), подгружаемое переводится следом. Тексты уходят только системному переводчику на этом Mac.
/// На macOS 14 переводчика нет: ни значка, ни пунктов меню.
@MainActor
final class PageTranslation {
    enum State { case none, offered, working, done }

    // MARK: Где что лежит

    private static let all = NSMapTable<BrowserTab, PageTranslation>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    static func of(_ tab: BrowserTab) -> PageTranslation {
        if let t = all.object(forKey: tab) { return t }
        let t = PageTranslation(tab)
        all.setObject(t, forKey: tab)
        return t
    }

    /// Подмена для тестов: системный переводчик там не вызывается никогда (он умеет показать системное окно).
    static var translatorOverride: (any PageTranslator)?
    /// Для тестов: «как на macOS 14».
    static var supportedOverride: Bool?
    /// Для тестов: языки человека.
    static var languagesOverride: [String]?

    /// Умеет ли эта macOS переводить: от этого зависит, есть ли пункт меню, команда и значок.
    static var isSupported: Bool {
        if let supportedOverride { return supportedOverride }
        if #available(macOS 15.0, *) { return true }
        return false
    }

    private static var system: (any PageTranslator)?
    static var translator: (any PageTranslator)? {
        guard isSupported else { return nil }
        if let translatorOverride { return translatorOverride }
        #if DEBUG
        if TestQuiet.isOn { return nil }
        #endif
        if system == nil, #available(macOS 15.0, *) { system = SystemTranslator() }
        return system
    }

    /// Языки человека по порядку, первый — на него и переводим.
    static var ownLanguages: [String] { (languagesOverride ?? Locale.preferredLanguages).map(languageID) }
    static var target: String { ownLanguages.first ?? "ru" }

    /// «en-US» → «en»; у китайского важно письмо: «zh-Hans».
    static func languageID(_ id: String) -> String {
        let l = Locale.Language(identifier: id)
        guard let code = l.languageCode?.identifier else { return id }
        return code == "zh" ? "zh-" + (l.script?.identifier ?? "Hans") : code
    }

    static func languageName(_ id: String) -> String {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ru").localizedString(forIdentifier: id) ?? id
    }

    /// Язык текста; nil — текста мало или уверенности нет.
    /// Исходный язык переведённой страницы, которую вернули из истории; nil — узнавать по тексту.
    nonisolated static func keptSource(on: Bool, src: String?) -> String? {
        guard on, let src, !src.isEmpty else { return nil }
        return src
    }

    nonisolated static func detect(_ text: String) -> String? {
        guard text.count >= 40 else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let best = r.languageHypotheses(withMaximum: 1).first, best.value > 0.6 else { return nil }
        return best.key.rawValue
    }

    // MARK: Состояние вкладки

    private weak var tab: BrowserTab?
    private(set) var state = State.none { didSet { if state != oldValue { tab?.notifyOwner() } } }
    /// Язык страницы (nil — не определён).
    private(set) var source: String?
    /// Уже переведённое в этой вкладке: одинаковые подписи и возврат к переводу — без повторной работы.
    private var cache: [String: String] = [:]
    /// С какого языка на какой переведено то, что в `cache`: одно слово в разных языках значит разное.
    private var cachePair = ""
    /// Сайт и язык, которые человек переводит: следующие страницы того же сайта переводятся сами, пока не нажато «Показать оригинал».
    private var following: (host: String, source: String)?
    /// Сайты, где человек согласился, что язык перевода можно заметить.
    private static var agreed: Set<String> = []
    /// Согласие своё у каждого профиля и у каждого частного окна.
    static func consentKey(_ ref: ProfileRef, host: String?) -> String { "\(ref)|\(host ?? "")" }
    private var generation = 0
    private var pumping = false
    private var again = false

    private init(_ tab: BrowserTab) { self.tab = tab }

    var isOn: Bool { state == .working || state == .done }
    /// Есть ли что показать в адресной строке. У спящей вкладки страницы нет.
    var visibleState: State { tab?.webViewIfLoaded == nil ? .none : state }

    private func run(_ script: String, _ args: [String: Any] = [:]) async throws -> Any? {
        guard let wv = tab?.webViewIfLoaded else { throw CancellationError() }
        return try await wv.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .defaultClient)
    }

    // MARK: События вкладки

    /// Открылась другая страница: всё про прежнюю забыто.
    func pageCommitted() {
        generation += 1
        source = nil
        if let f = following, f.host != tab?.host { following = nil; cache = [:] }
        state = .none
    }

    /// Страница загрузилась: узнаём язык. Страницы-приложения дорисовывают текст позже — для них ещё две попытки.
    func pageFinished() {
        guard Self.translator != nil, isRealPage else { return }
        let g = generation
        Task { @MainActor [weak self] in
            for pause in [0.0, 2, 5] {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
                guard let self, self.generation == g, self.state == .none else { return }
                if await self.look(g) { return }
            }
        }
    }

    private var isRealPage: Bool {
        // Только вкладки окон: страницам прогрева и панели мессенджеров значок показать негде.
        guard let tab, tab.owner is BrowserWindowController, tab.lastError == nil, !tab.context.isUnavailable else { return false }
        return ["http", "https", "file"].contains(tab.url?.scheme?.lowercased() ?? "")
    }

    /// true — с языком всё ясно, больше не спрашивать.
    private func look(_ g: Int) async -> Bool {
        guard let d = try? await run(TranslateScript.sample) as? [String: Any], let text = d["text"] as? String else { return false }
        // Вернулись «Назад» на страницу, которая осталась переведённой: её текст уже на другом языке, исходный
        // язык помнит сама страница.
        let on = d["on"] as? Bool == true
        let kept = Self.keptSource(on: on, src: d["src"] as? String)
        let detected = kept == nil ? await Task.detached { Self.detect(text) }.value : nil
        guard generation == g, state == .none, let found = kept ?? detected else { return false }
        source = found
        if on { state = .working; pump(); return true }
        let own = Self.ownLanguages
        guard !own.contains(Self.languageID(found)), let translator = Self.translator else { return true }
        let status = await translator.status(from: found, to: Self.target)
        guard generation == g, state == .none, status != .unsupported else { return true }
        state = .offered
        if status == .installed, let f = following, f.source == found, f.host == tab?.host { await begin() }
        return true
    }

    /// Страница показала новый текст (подгрузка, новое сообщение).
    func pageHasMore() {
        guard isOn else { return }
        pump()
    }

    // MARK: Команды

    /// «Перевести страницу» / «Показать оригинал».
    func toggle(in wc: BrowserWindowController?) {
        Task { @MainActor in
            if isOn { await showOriginal() } else { await translate(in: wc) }
        }
    }

    func showOriginal() async {
        generation += 1   // порция, которую переводят сейчас, на страницу уже не попадёт
        following = nil
        _ = try? await run(TranslateScript.stop)
        state = source == nil ? .none : .offered
    }

    func translate(in wc: BrowserWindowController?) async {
        guard let translator = Self.translator, let tab, isRealPage, !isOn else { return }
        let window = wc?.window, g = generation
        if source == nil { _ = await look(g) }
        guard generation == g, !isOn else { return }
        guard let source else { Toast.show("Не удалось понять, на каком языке страница: текста мало", in: window); return }
        let to = Self.target
        if Self.languageID(source) == to { Toast.show("Страница уже на вашем языке: \(Self.languageName(to))", in: window); return }

        // Маскировка: профиль «говорит» на одном языке, а текст страницы станет на другом — сайт может это заметить.
        let key = Self.consentKey(tab.ref, host: tab.host)
        if let shown = tab.context.language, Self.languageID(shown) != to, !Self.agreed.contains(key) {
            offer(wc, symbol: "eye.trianglebadge.exclamationmark",
                  String(localized: "Сайт сможет заметить, что страницу переводят на \(Self.languageName(to)): у профиля другой язык."),
                  button: String(localized: "Всё равно перевести")) { [weak self, weak wc] in
                Self.agreed.insert(key)
                self?.toggle(in: wc)
            }
            return
        }
        let status = await translator.status(from: source, to: to)
        guard generation == g, !isOn else { return }
        switch status {
        case .installed: await begin()
        case .unsupported:
            Toast.show("macOS не умеет переводить с этого языка: \(Self.languageName(source))", in: window)
        case .needsDownload:
            offer(wc, symbol: "arrow.down.circle",
                  String(localized: "Для перевода macOS нужно один раз скачать язык: \(Self.languageName(source))."),
                  button: String(localized: "Скачать язык…")) { [weak self, weak wc] in
                Task { @MainActor in
                    // Полоска осталась от прежней страницы, а вкладка уже на другой: к ней кнопка не относится.
                    guard let self, self.generation == g else { return }
                    await self.download(from: source, to: to, in: wc)
                }
            }
        }
    }

    private func offer(_ wc: BrowserWindowController?, symbol: String, _ text: String, button: String, _ handler: @escaping @MainActor () -> Void) {
        wc?.showInfoBar(InfoBarView(key: "translate", symbol: symbol, tint: .controlAccentColor, text: text,
                                    actions: [InfoBarAction(title: button, primary: true, handler: handler)], tab: tab))
    }

    private func download(from: String, to: String, in wc: BrowserWindowController?) async {
        guard let translator = Self.translator else { return }
        let g = generation
        try? await translator.download(from: from, to: to, in: wc?.window)   // отказ в системном окне — не ошибка
        guard generation == g, !isOn else { return }
        let ready = await translator.status(from: from, to: to) == .installed
        guard generation == g, !isOn else { return }   // пока спрашивали, страница сменилась
        if ready { await begin() }
        else { Toast.show("Язык не скачан — страница осталась как есть", in: wc?.window) }
    }

    // MARK: Работа

    private func begin() async {
        guard let source, !isOn else { return }
        let g = generation
        state = .working
        following = tab?.host.map { ($0, source) }
        guard (try? await run(TranslateScript.start, ["src": source])) as? Bool == true else {
            if generation == g { state = .offered }
            return
        }
        guard generation == g else { return }
        pump()
    }

    private func pump() {
        if pumping { again = true; return }
        pumping = true
        let g = generation
        Task { @MainActor [weak self] in
            await self?.work(g)
            guard let self else { return }
            self.pumping = false
            // Пока шла работа, пришёл новый текст или открылась другая страница, которую тоже переводят.
            if self.again, self.isOn { self.again = false; self.pump() }
            self.again = false
        }
    }

    private func work(_ g: Int) async {
        guard let source, let translator = Self.translator else { return }
        let to = Self.target
        var first = true
        let pair = "\(source)>\(to)"
        if cachePair != pair { cache = [:]; cachePair = pair }
        do {
            while generation == g, isOn {
                // Первая порция маленькая: верх страницы переводится почти сразу.
                let raw = try await run(TranslateScript.next, ["count": first ? 15 : 60, "chars": first ? 1500 : 5000]) as? [[Any]] ?? []
                first = false
                guard generation == g else { return }
                let batch = raw.compactMap { r in (r.first as? Int).flatMap { id in (r.last as? String).map { (id, $0) } } }
                if batch.isEmpty { state = .done; return }
                state = .working
                var seen: Set<String> = []
                let fresh = batch.map(\.1).filter { cache[$0] == nil && seen.insert($0).inserted }
                if !fresh.isEmpty {
                    let window = tab.flatMap { $0.owner?.tabWindow($0) }
                    let out = try await translator.translate(fresh, from: source, to: to, in: window)
                    guard generation == g else { return }
                    if cache.count > 20_000 { cache = [:] }
                    for (a, b) in zip(fresh, out) { cache[a] = b }
                }
                _ = try await run(TranslateScript.apply, ["pairs": batch.map { [$0.0, cache[$0.1] ?? $0.1] as [Any] }])
            }
        } catch {
            guard generation == g, tab?.webViewIfLoaded != nil else { return }
            // Наполовину переведённую страницу не оставляем.
            await showOriginal()
            Toast.show("Перевести страницу не вышло — показан оригинал", in: tab.flatMap { $0.owner?.tabWindow($0) }, isError: true)
        }
    }
}

// MARK: - Меню, быстрый поиск, адресная строка

extension BrowserWindowController {
    @objc func translatePage(_ sender: Any?) { if let t = selectedTab { PageTranslation.of(t).toggle(in: self) } }
}

extension PageTranslation {
    static func title(on: Bool) -> String { on ? String(localized: "Показать оригинал") : String(localized: "Перевести страницу") }

    /// Пункт меню «Вид»; nil — эта macOS переводить не умеет.
    static var menuItem: NSMenuItem? {
        isSupported ? MainMenuBuilder.item("Перевести страницу", #selector(BrowserWindowController.translatePage(_:))) : nil
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        guard isSupported else { return [] }
        return [QuickOpenCommand("translate", String(localized: "Перевести страницу или показать оригинал"), symbol,
                                 ["перевод", "перевести", "оригинал", "translate", "translation"], in: .browser) {
            $0.send(#selector(BrowserWindowController.translatePage(_:)))
        }]
    }

    static let symbol = NSImage(systemSymbolName: "translate", accessibilityDescription: nil) == nil ? "character.bubble" : "translate"
}

@MainActor
final class TranslateBadgeButton: HitAreaButton {
    weak var bar: AddressBar?
    @objc func clicked() { bar?.controller?.translatePage(self) }
}

extension AddressBar {
    /// Значок перевода; создаётся при первой надобности.
    var translateButton: TranslateBadgeButton? { trailingIcons.arrangedSubviews.compactMap { $0 as? TranslateBadgeButton }.first }
    /// Виден ли значок (для проверок).
    var translateBadgeVisible: Bool { translateButton.map { !$0.isHidden } ?? false }

    func refreshTranslation(for tab: BrowserTab) {
        let t = PageTranslation.of(tab), state = t.visibleState
        guard state != .none, tab.lastError == nil else {
            if let b = translateButton, !b.isHidden { b.isHidden = true }
            return
        }
        let b = translateButton ?? makeTranslateButton()
        let label = PageTranslation.title(on: t.isOn)
        b.contentTintColor = t.isOn ? .controlAccentColor : AddressBarStyle.iconTint
        b.toolTip = t.isOn ? label : t.source.map { "\(label): \(PageTranslation.languageName($0)) → \(PageTranslation.languageName(PageTranslation.target))" } ?? label
        b.setAccessibilityLabel(label)
        if b.isHidden { b.isHidden = false }
    }

    private func makeTranslateButton() -> TranslateBadgeButton {
        let b = TranslateBadgeButton()
        b.bar = self
        b.image = .symbol(PageTranslation.symbol, nil, AddressBarStyle.shieldSymbol)
        Self.dressTrailing(b, b, #selector(TranslateBadgeButton.clicked))
        trailingIcons.insertArrangedSubview(b, at: 0)
        return b
    }
}
