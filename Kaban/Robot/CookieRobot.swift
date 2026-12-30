// Прогон прогрева в одном профиле: набор сайтов, шаги, журнал, остановка. Очередь — `RobotQueue`.
import AppKit
import WebKit

/// Маршрут робота: список сайтов, глубина переходов, паузы на странице.
struct RobotPreset: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var urls: [String]
    var depth = 1            // 0–2 перехода по ссылкам внутри сайта
    var minDwell = 4         // секунд на странице
    var maxDwell = 15
    var builtin = false

    static let builtins: [RobotPreset] = [
        RobotPreset(name: String(localized: "Общий прогрев (мир)"), urls: [
            "https://www.google.com/", "https://www.youtube.com/", "https://en.wikipedia.org/wiki/Special:Random", "https://www.amazon.com/",
            "https://www.reddit.com/", "https://www.bbc.com/news", "https://www.cnn.com/", "https://www.nytimes.com/", "https://www.ebay.com/",
            "https://www.imdb.com/", "https://www.booking.com/", "https://www.weather.com/", "https://www.espn.com/", "https://www.theguardian.com/",
        ], depth: 1, minDwell: 5, maxDwell: 20, builtin: true),
        RobotPreset(name: String(localized: "Прогрев (Россия и СНГ)"), urls: [
            "https://ya.ru/", "https://dzen.ru/", "https://mail.ru/", "https://www.ozon.ru/", "https://www.avito.ru/", "https://www.rbc.ru/",
            "https://lenta.ru/", "https://www.kinopoisk.ru/", "https://www.wildberries.ru/", "https://www.gismeteo.ru/", "https://habr.com/ru/",
        ], depth: 1, minDwell: 5, maxDwell: 20, builtin: true),
        RobotPreset(name: String(localized: "Под рекламные кабинеты (сайты с пикселями)"), urls: [
            "https://www.nytimes.com/", "https://www.walmart.com/", "https://www.target.com/", "https://www.bestbuy.com/", "https://www.etsy.com/",
            "https://www.buzzfeed.com/", "https://www.forbes.com/", "https://www.huffpost.com/", "https://www.wayfair.com/", "https://www.zillow.com/",
        ], depth: 2, minDwell: 6, maxDwell: 25, builtin: true),
    ]
}

/// Почему проход не удался — коротко, для автомата. Текста ошибки, адресов и строк прокси здесь нет.
enum RobotFailKind: String, Sendable {
    case none
    /// Профиль удалён или удаляется.
    case profileGone
    /// У профиля нет прокси, а идти напрямую этому проходу нельзя.
    case noProxy
    /// Прокси не прошёл проверку перед проходом.
    case proxyDead
    /// Прокси профиля сменили или сняли во время прохода.
    case proxyChanged
    /// Сайты подряд не открываются.
    case sites
}

struct RobotLogEntry: Identifiable, Equatable, Sendable {
    var id = UUID()
    var time = Date()
    var url: String
    var title: String
    var note: String
    /// Запись о сайте из набора (не о ссылке внутри сайта): открылся он или нет. У прочих записей — nil.
    var site: Bool?
}

enum RobotState: String, Sendable { case queued, running, paused, finished, stopped, failed
    /// Идёт, на паузе или ждёт места.
    var isActive: Bool { self == .queued || holdsPlace }
    /// Занимает одно из мест очереди (и свой профиль, и прокси): идёт или на паузе.
    var holdsPlace: Bool { self == .running || self == .paused }
    var title: String {
        switch self { case .queued: String(localized: "в очереди"); case .running: String(localized: "идёт"); case .paused: String(localized: "пауза"); case .finished: String(localized: "готово"); case .stopped: String(localized: "остановлен"); case .failed: String(localized: "ошибка") }
    }
}

/// Один проход робота по профилю: невидимое окно с вкладкой этого профиля (его хранилище, прокси и отпечаток).
@MainActor
final class RobotRun: NSObject, ObservableObject, Identifiable, WKNavigationDelegate {
    let id = UUID()
    let profileID: UUID
    let preset: RobotPreset
    /// Проход запустил автомат «Прогрев сам», а не человек и не расписание. Такой проход идёт ТОЛЬКО через прокси профиля.
    let auto: Bool
    /// Проход запустило расписание: итог и «Повторить неудачные» ведёт оно (`RobotScheduler`), а не ручная очередь.
    let bySchedule: Bool
    /// Чем кончился неудачный проход — для автомата (в очередь пишется только этот короткий код, без текста ошибки).
    private(set) var failKind: RobotFailKind = .none
    /// Проход остановила программа (сменили прокси, профиль ушёл в архив, пауза очереди), а не человек кнопкой «Стоп».
    private(set) var stoppedBySystem = false
    /// Прокси, через который идёт проход (проверен перед стартом). Сменился или пропал — проход останавливается.
    private(set) var boundProxyID: UUID?
    /// При постановке в очередь у профиля был прокси. Сняли, пока проход ждал, — напрямую он не пойдёт.
    private let hadProxy: Bool
    /// Итог прохода для автомата: вызывается после `onFinish`.
    var onAutoFinish: ((RobotRun) -> Void)?
    @Published private(set) var state: RobotState = .queued
    @Published private(set) var log: [RobotLogEntry] = []
    /// Сколько сайтов набора пройдено — и открывшихся, и нет (ход прохода). Сколько открылось — `opened`.
    @Published private(set) var visited = 0
    @Published private(set) var cookiesBefore = 0
    @Published private(set) var cookiesAfter = 0
    @Published private(set) var current = ""
    /// Почему робот остановился с ошибкой (прокси не ответил, сайты подряд не открываются).
    @Published private(set) var failReason = ""
    let total: Int
    /// Сколько сайтов подряд не открылось; на третьем робот останавливается.
    private var failStreak = 0
    private var lastLoadError = ""
    static let maxFailStreak = 3
    var onFinish: ((RobotRun) -> Void)?

    private var webView: PageWebView?
    /// Окно страницы робота: за пределами экрана (`WarmWindow`). Читается проверками.
    private(set) var window: WarmWindow?
    private var task: Task<Void, Never>?
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var currentNav: WKNavigation?
    private var loadToken = 0
    private var pageHung = false
    /// Куки после захода на сайт сосчитаны (тогда `cookiesAfter` — измерение, а не пустое место).
    private var cookiesCounted = false
    /// У нынешней загрузки уже показан свой документ (а не остался прежний).
    private var loadShown = false
    private var rng: SeededRandom
    /// Для тестов: 1 — паузы в секундах как есть; меньше — быстрее.
    nonisolated(unsafe) static var timeScale: Double = 1

    init(profileID: UUID, preset: RobotPreset, auto: Bool = false, bySchedule: Bool = false) {
        self.profileID = profileID
        self.preset = preset
        self.auto = auto
        self.bySchedule = bySchedule
        self.total = preset.urls.count
        self.hadProxy = BrowserApp.shared.profiles.profile(profileID)?.proxyID != nil
        self.rng = SeededRandom(seed: UInt32.random(in: 1...UInt32.max))
    }

    var profileName: String { BrowserApp.shared.profileName(.persistent(profileID)) }
    var cookieGain: Int { cookiesAfter - cookiesBefore }
    /// Сколько сайтов набора открылось — по журналу прохода.
    var opened: Int { log.reduce(0) { $0 + ($1.site == true ? 1 : 0) } }
    /// Сайты набора, которые не открылись, — именами, по журналу прохода.
    var missed: [String] { log.filter { $0.site == false }.map { URL(string: $0.url)?.host ?? $0.url } }
    /// «открыто 4 из 6» и, если есть, «не открылись: a.com, b.com» — одна правда для строки очереди, журнала и итогов.
    var sitesText: String { Self.sitesText(opened: opened, total: total, missed: missed) }

    static func sitesText(opened: Int, total: Int, missed: [String]) -> String {
        let head = String(localized: "открыто \(opened) из \(total)")
        guard !missed.isEmpty else { return head }
        let shown = missed.prefix(3).joined(separator: ", ") + (missed.count > 3 ? String(localized: " и ещё \(missed.count - 3)") : "")
        return head + ", " + String(localized: "не открылись: \(shown)")
    }

    func start() {
        guard state == .queued else { return }
        state = .running
        started = true
        BrowserApp.shared.profiles.warmStarted(profileID)
        task = Task { @MainActor in await self.run() }
    }

    /// Дошёл ли проход до запуска (`start`): только такой пишется в журнал и снимает отметку «греется».
    private(set) var started = false

    func pause() { if state == .running { state = .paused } }
    func resume() { if state == .paused { state = .running } }

    /// Стоп — сразу: обрываем загрузку и задачу. Причина (если есть) пишется в журнал прохода.
    func stop(reason: String? = nil, bySystem: Bool = false) {
        guard state.isActive else { return }
        if let reason { note("", "", reason) }
        stoppedBySystem = bySystem
        state = .stopped
        task?.cancel()
        webView?.stopLoading()
        resolveLoad(false)
        finish()
    }

    func showWindow() {
        guard let w = window else { return }
        w.reveal(title: String(localized: "Прогрев · \(profileName)"))
    }

    private func note(_ url: String, _ title: String, _ text: String, site: Bool? = nil) {
        log.append(RobotLogEntry(url: Self.logURL(url), title: title, note: text, site: site))
    }

    /// Адрес для журнала прохода и базы (а с ней и её копии): сайт и путь. Запрос, якорь, логин с паролем и куски пути,
    /// похожие на ключ, сюда не идут; адрес входа по одноразовой ссылке остаётся одним именем сайта.
    nonisolated static func logURL(_ s: String) -> String {
        guard !s.isEmpty else { return "" }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return String(s.prefix { $0 != "?" && $0 != "#" }) }
        let head = (c.scheme ?? "https") + "://" + host + (c.port.map { ":\($0)" } ?? "")
        var bare = c
        bare.query = nil; bare.fragment = nil; bare.user = nil; bare.password = nil
        if let u = bare.url, SensitiveURL.reason(u) == .login { return head + "/…" }
        let path = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map { seg -> String in
            let key = seg.count >= 20 && seg.contains(where: \.isNumber) && seg.contains(where: \.isLetter)
                && seg.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_=.~".contains($0)) }
            let hex = seg.count >= 32 && seg.allSatisfy { $0.isHexDigit || $0 == "-" }
            return key || hex ? "…" : String(seg)
        }.joined(separator: "/")
        return head + path
    }

    /// Сайты набора, которые проход откроет, и те, что не откроет вовсе: одноразовую ссылку входа (ключ в запросе или
    /// после #, ответ OAuth, /magic-link/…) открыли бы все профили подряд. Правило — `SensitiveURL`, как у синхронизатора.
    nonisolated static func split(_ urls: [String]) -> (go: [URL], secret: [URL]) {
        let all = urls.compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        return (all.filter { SensitiveURL.reason($0) != .login }, all.filter { SensitiveURL.reason($0) == .login })
    }

    /// Что этот проход автомата принёс в профиль (куки, которых до него не было, и сайты прохода) — по этому списку
    /// «Стереть прогрев» стирает только своё. У ручных проходов и расписания список не ведётся.
    private(set) var brought = WarmBrought(cookies: [], hosts: [])
    private var cookieKeysBefore: Set<String>?

    private func cookieCount() async -> Int {
        guard let s = webView?.configuration.websiteDataStore else { return 0 }
        let all = await s.httpCookieStore.allCookies()
        if auto {
            if let before = cookieKeysBefore {
                brought.cookies = all.filter { !before.contains(WarmBrought.key($0)) }.map(WarmBrought.mark).sorted()
            } else {
                cookieKeysBefore = Set(all.map(WarmBrought.key))
            }
        }
        return all.count
    }

    /// nil — профиль удалён: работать в чужом профиле нельзя.
    private func makeWebView() -> PageWebView? {
        guard let ctx = BrowserApp.shared.availableContext(.persistent(profileID)) else { return nil }
        // Вкладка прохода обязана получить именно проверенный прокси; иначе (прокси сняли, пока шла проверка) — не идём.
        if let pid = boundProxyID, ctx.proxy?.proxyID != pid || ctx.store.proxyConfigurations.isEmpty {
            failProxyChanged()
            return nil
        }
        if boundProxyID == nil, ctx.proxy != nil || auto {   // прокси назначили после проверки «без прокси» — непроверенным не идём
            failProxyChanged()
            return nil
        }
        let cfg = WebViewFactory.configuration(for: ctx)
        cfg.mediaTypesRequiringUserActionForPlayback = .all   // без звука
        TrafficSaver.shared.installForWarm(on: cfg.userContentController, profileID: profileID)   // прогрев без картинок и видео
        let wv = PageWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: cfg)
        SitePagesLook.register(wv, isPrivate: false)
        wv.customUserAgent = nil
        wv.allowsLinkPreview = false   // прогрев ссылки не «подсматривает»: системное окошко предпросмотра ходит мимо прокси
        wv.navigationDelegate = self
        // Окно вне экрана: страницу человеку не видно, но она считает себя видимой (таймеры и прокрутка работают
        // как у человека) — как это устроено и почему, см. `WarmWindow`.
        let w = WarmWindow.make(page: wv)
        w.orderFrontRegardless()
        window = w
        return wv
    }

    /// Прокси профиля (если есть) — проверить до запуска: мёртвый прокси = 15 сайтов впустую и пустой журнал.
    /// Без прокси проход идёт с адреса этого Mac — это разрешено только ручному запуску и только профилю,
    /// у которого прямой выход не запрещён. Автомат без прокси не ходит никогда.
    private func checkProxy() async -> Bool {
        let app = BrowserApp.shared
        guard let profile = app.workingProfile(profileID) else {
            fail(app.usableProfile(profileID) == nil ? String(localized: "Профиль удалён — прогрев отменён")
                                                     : String(localized: "Профиль в архиве — прогрев отменён"), kind: .profileGone)
            return false
        }
        guard let pid = profile.proxyID else {
            if !hadProxy, Self.directAllowed(profile, auto: auto) { return true }
            fail(String(localized: "У профиля нет прокси — прогрев не запущен"), kind: .noProxy)
            return false
        }
        note("", "", String(localized: "Проверка прокси…"))
        let slept = MacSleep.shared.count
        var r = await app.proxies.check(pid)
        guard !Task.isCancelled, state != .stopped else { return false }
        if r?.lastStatus != "ok", MacSleep.shared.count != slept {   // проверку сорвал сон Mac
            guard await waitWhilePaused() else { return false }
            r = await app.proxies.check(pid)
            guard !Task.isCancelled, state != .stopped else { return false }
        }
        guard let r, r.lastStatus == "ok" else {
            let why = r?.lastError.isEmpty == false ? r!.lastError : String(localized: "не ответил")
            fail(String(localized: "Прокси не отвечает: \(why)"), kind: .proxyDead)
            return false
        }
        // За время проверки прокси у профиля могли сменить или снять — идём только через тот, что проверили.
        guard app.profiles.profile(profileID)?.proxyID == pid else {
            failProxyChanged()
            return false
        }
        boundProxyID = pid
        note("", "", String(localized: "Прокси работает: \(r.lastIP)\(r.countryName.isEmpty ? "" : ", \(r.countryName)")"))
        return true
    }

    /// Можно ли проходу идти без прокси (с адреса этого Mac): только ручному запуску и только когда прямой выход
    /// у профиля не запрещён. Профиль «только через прокси», у которого прокси удалили, не прогревается.
    nonisolated static func directAllowed(_ profile: Profile, auto: Bool) -> Bool {
        profile.proxyID == nil && !auto && !profile.proxyOnly
    }

    /// Проход по-прежнему идёт через свой проверенный прокси: у профиля тот же прокси и хранилище вкладки его держит.
    /// Проход «напрямую» продолжается, пока профилю можно напрямую: назначили прокси или запретили прямой выход — стоп.
    private func proxyStillBound() -> Bool {
        guard let p = BrowserApp.shared.workingProfile(profileID) else { return false }
        guard let pid = boundProxyID else { return Self.directAllowed(p, auto: auto) }
        guard p.proxyID == pid else { return false }
        guard let store = webView?.configuration.websiteDataStore else { return true }
        return !store.proxyConfigurations.isEmpty
    }

    private func failProxyChanged() { fail(String(localized: "Прокси профиля изменился — прогрев остановлен"), kind: .proxyChanged) }

    private func fail(_ reason: String, kind: RobotFailKind) {
        failReason = reason
        failKind = kind
        note("", "", reason)
        state = .failed
        task?.cancel()
        webView?.stopLoading()
        resolveLoad(false)
    }

    private func run() async {
        guard state != .stopped else { return }   // остановили раньше, чем задача началась: «Стоп» уже всё закончил
        guard BrowserApp.shared.usableProfile(profileID) != nil else { fail(String(localized: "Профиль удалён — прогрев отменён"), kind: .profileGone); finish(); return }
        guard await waitWhilePaused() else { return }
        guard await checkProxy() else { if state == .failed { finish() }; return }
        // Проход остановили, пока он стартовал: страницу не создаём — иначе она (и хранилище профиля) жила бы,
        // пока проход не уберут из списка запусков.
        guard !Task.isCancelled, state != .stopped else { return }
        guard let wv = makeWebView() else {
            if state != .failed { fail(String(localized: "Профиль удалён — прогрев отменён"), kind: .profileGone) }
            finish(); return
        }
        webView = wv
        cookiesBefore = await cookieCount()
        let listed = Self.split(preset.urls)
        for u in listed.secret { note(u.absoluteString, "", String(localized: "пропущен: в адресе одноразовая ссылка входа"), site: false) }
        var urls = listed.go
        urls.shuffle(using: &rng)
        for url in urls {
            if Task.isCancelled || state == .stopped { return }
            await visit(url, depth: preset.depth, site: true)
            if state == .failed { finish(); return }
            if Task.isCancelled || state == .stopped { return }
            visited += 1
        }
        // Пауза на последнем сайте: проход кончается, только когда его продолжат.
        guard await waitWhilePaused() else { if state == .failed { finish() }; return }
        let cookies = await cookieCount()
        guard state.holdsPlace else { return }   // «Стоп» уже всё закончил
        cookiesAfter = cookies
        cookiesCounted = true
        // Ни один сайт набора не открылся (короткий набор кончается раньше трёх неудач подряд): это не «прогрет».
        if opened == 0, !preset.urls.isEmpty {
            fail(String(localized: "Ни один сайт не открылся — профиль не прогрет"), kind: .sites)
            finish()
            return
        }
        state = .finished
        note("", "", String(localized: "Готово: \(sitesText); куки было \(cookiesBefore), стало \(cookiesAfter)"))
        finish()
    }

    /// `site` — это сайт из набора, а не ссылка внутри него: только такие заходы идут в счёт «открыто N из M».
    private func visit(_ url: URL, depth: Int, site: Bool = false) async {
        guard await waitWhilePaused() else { return }
        guard proxyStillBound() else { failProxyChanged(); return }
        current = url.absoluteString
        let slept = MacSleep.shared.count
        var ok = await load(url)
        guard !Task.isCancelled, state != .stopped else { return }
        if !ok, MacSleep.shared.count != slept {   // загрузку сорвал сон Mac, а не сайт — открываем ещё раз
            guard await waitWhilePaused() else { return }
            guard proxyStillBound() else { failProxyChanged(); return }
            ok = await load(url)
            guard !Task.isCancelled, state != .stopped else { return }
        }
        let title = webView?.title ?? ""
        if !ok {
            let why = lastLoadError.isEmpty ? "" : ": \(lastLoadError)"
            note(url.absoluteString, title, String(localized: "не открылась\(why)"), site: site ? false : nil)
            failStreak += 1
            if failStreak >= Self.maxFailStreak {
                let hasProxy = BrowserApp.shared.profiles.profile(profileID)?.proxyID != nil
                fail(hasProxy ? String(localized: "Прокси не отвечает: \(Self.maxFailStreak) сайта подряд не открылись\(why)")
                              : String(localized: "\(Self.maxFailStreak) сайта подряд не открылись\(why) — проверьте интернет"), kind: .sites)
            }
            return
        }
        failStreak = 0
        // «Паузу» нажали, пока страница грузилась: на паузе робот ничего на странице не нажимает (баннер куки — тоже).
        guard await waitWhilePaused() else { return }
        if auto {
            for h in [url.host, webView?.url?.host].compactMap({ $0 }) where brought.hosts?.contains(h) != true { brought.hosts?.append(h) }
        }
        let consent = await dismissConsent()
        note(webView?.url?.absoluteString ?? url.absoluteString, title, consent ? String(localized: "открыта · баннер куки: только необходимые") : String(localized: "открыта"),
             site: site ? true : nil)
        await dwell()
        if state.holdsPlace { cookiesAfter = await cookieCount(); cookiesCounted = true }
        if depth > 0, let next = await pickLink() { await visit(next, depth: depth - 1) }
    }

    private func waitWhilePaused() async -> Bool {
        while state == .paused || (state == .running && MacSleep.shared.holds) { try? await Task.sleep(for: .milliseconds(500)) }
        return state == .running && !Task.isCancelled
    }

    private func load(_ url: URL) async -> Bool {
        guard let wv = webView else { return false }
        resolveLoad(false)
        lastLoadError = ""
        pageHung = false
        loadShown = false
        loadToken += 1
        let token = loadToken
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            loadContinuation = c
            currentNav = wv.load(URLRequest(url: url, timeoutInterval: 25))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(30 * max(RobotRun.timeScale, 0.2) * 1e9))
                guard let self, self.loadToken == token else { return }
                // долгая страница: если что-то уже показано — считаем открытой. «Показано» — её собственный документ:
                // адрес и название прежней страницы (новая так и не началась) открытой её не делают.
                self.resolveLoad(self.loadShown && self.webView?.url != nil && self.webView?.title?.isEmpty == false)
            }
        }
    }

    private func resolveLoad(_ ok: Bool) {
        if let c = loadContinuation { loadContinuation = nil; c.resume(returning: ok) }
    }

    /// Пауза на странице с плавной прокруткой, как у человека.
    private func dwell() async {
        let lo = max(0, preset.minDwell), hi = max(lo, preset.maxDwell)
        let seconds = Double(lo) + Double((rng.next() as UInt32) % UInt32(hi - lo + 1))
        let steps = max(1, Int(seconds / 1.5))
        for _ in 0..<steps {
            guard await waitWhilePaused() else { return }
            let dy = 200 + Int((rng.next() as UInt32) % 500)
            _ = await ask("window.scrollBy({top:\(dy),behavior:'smooth'})")
            try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * RobotRun.timeScale * 1e9))
        }
    }

    /// Баннер согласия: «только необходимые» / «отклонить» (простая эвристика по тексту кнопок).
    private func dismissConsent() async -> Bool {
        await ask("return " + ConsentScript.robotSource) as? Bool ?? false
    }

    /// Вопрос странице. Зависшая страница больше ничего не получает: проход идёт к следующему сайту.
    private func ask(_ js: String) async -> Any? {
        guard let wv = webView, !pageHung else { return nil }
        let a = await PageCall.ask(wv, js)
        if a.hung { pageHung = true; note(wv.url?.absoluteString ?? "", "", String(localized: "страница зависла")) }
        return a.value
    }

    /// Случайная ссылка внутри того же сайта (без выхода, удаления, оплаты). Что ссылка делает, видно не только по адресу:
    /// «Выйти» под адресом /session/end — тоже выход, поэтому сверяются и адрес, и видимая подпись, и название.
    static let linkPickSource = #"""
    (function(){const h=location.hostname.replace(/^www\./,'');
    const bad=/log-?out|log-?off|sign-?out|sign-?off|session\/(end|destroy|close|delete|terminate)|\/exit\b|deactivat|delete|remove|unsubscribe|checkout|cart|pay|выход|выйти|удалить|оплат|отписа/i;
    const said=/(^|[^a-zа-яё])(log ?out|log ?off|sign ?out|sign ?off|end session|выйти|выход|завершить сеанс|удалить|delete|remove|deactivate|отписаться|unsubscribe|оплатить|купить|pay|buy|checkout)([^a-zа-яё]|$)/i;
    const name=(e)=>[e.innerText,e.getAttribute('aria-label'),e.title,(e.querySelector('img[alt]')||{}).alt].filter(Boolean).join(' ');
    const a=[...document.querySelectorAll('a[href]')].filter(e=>{try{const x=new URL(e.href);return /^https?:$/.test(x.protocol)&&(x.hostname.replace(/^www\./,'')===h||x.hostname.endsWith('.'+h))&&!bad.test(e.href)&&!said.test(name(e))&&!e.hasAttribute('download')&&x.href.split('#')[0]!==location.href.split('#')[0];}catch(err){return false}}).map(e=>e.href);
    return a.length?a[Math.floor(Math.random()*Math.min(a.length,60))]:'';})()
    """#

    private func pickLink() async -> URL? {
        guard let s = await ask("return " + Self.linkPickSource) as? String, !s.isEmpty else { return nil }
        return URL(string: s)
    }

    private func finish() {
        // Куки после прохода не считали (остановлен до первого сайта) — «стало» равно «было». Сосчитанный ноль — это ноль:
        // сайт мог стереть куки сам.
        if !cookiesCounted { cookiesAfter = cookiesBefore }
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        window?.dismantle()
        window = nil
        webView?.letGoOutsideTask()
        webView = nil
        // Проход, который так и ждал в очереди, в журнал не пишется и чужую отметку «греется» не снимает: «Остановить все»
        // на тысячах ждущих — ни одной записи в базу, а идущий проход того же профиля остаётся отмеченным.
        if started {
            save()
            BrowserApp.shared.profiles.warmEnded(profileID, done: state == .finished)
        }
        onFinish?(self)
        onFinish = nil
        onAutoFinish?(self)
        onAutoFinish = nil
    }

    private func save() {
        let text = log.map { "\($0.time.formatted(date: .omitted, time: .standard))  \($0.note)  \($0.url)" }.joined(separator: "\n")
        _ = try? BrowserApp.shared.database.db.run(
            "INSERT OR REPLACE INTO robot_runs(id,profile_id,preset_name,status,visited,cookies_before,cookies_after,log,started_at,finished_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
            [id, profileID, preset.name, state.rawValue, visited, cookiesBefore, cookiesAfter, text, log.first?.time ?? Date(), Date()])
    }

    // MARK: WKNavigationDelegate
    private func isMine(_ n: WKNavigation?) -> Bool { n == nil || currentNav == nil || n === currentNav }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { if isMine(navigation) { loadShown = true } }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if isMine(navigation) { resolveLoad(true) } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(navigation, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(navigation, error) }
    private func failed(_ n: WKNavigation?, _ e: Error) {
        if (e as NSError).code == NSURLErrorCancelled { return }   // отмена прошлой загрузки — не наша ошибка
        if isMine(n) { lastLoadError = ProxyChecker.humanize(e); resolveLoad(false) }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = action.request.url, ["http", "https", "about", "data", "blob"].contains(u.scheme ?? "") else { return .cancel }
        return .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.canShowMIMEType { return .allow }
        // Робот ничего не скачивает. Отказ главному документу — это «сайт не открылся», сразу, а не через полминуты ожидания.
        if response.isForMainFrame, loadContinuation != nil {
            lastLoadError = String(localized: "это файл, а не страница")
            resolveLoad(false)
        }
        return .cancel
    }
}
