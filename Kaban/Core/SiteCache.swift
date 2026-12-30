import AppKit
import WebKit

/// «Очистить кэш, входы не трогать»: первая помощь, когда сайт сломался. Уходят картинки, скрипты и фоновые службы сайта;
/// куки, localStorage и IndexedDB — там живёт вход — не трогаются.
@MainActor
enum SiteCache {
    /// Только то, что сайт скачает заново. Хранилище Cache API и фоновая служба стираются вместе: служба без своих
    /// файлов показывала бы пустую страницу.
    static let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache,
                                     WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeServiceWorkerRegistrations]

    static var siteTitle: String { String(localized: "Очистить кэш сайта, входы не трогать") }
    static var profileTitle: String { String(localized: "Очистить кэш профиля, входы не трогать") }

    /// `host` = nil — весь профиль.
    static func clear(host: String?, store: WKWebsiteDataStore) async {
        guard let host else { await store.removeData(ofTypes: types, modifiedSince: .distantPast); return }
        let records = await store.dataRecords(ofTypes: types).filter { SiteData.matches($0.displayName, SiteSettingsStore.normalizedHost(host)) }
        await store.removeData(ofTypes: types, for: records)
    }

    /// Чем стирается кэш. В проверках — с управляемой задержкой.
    static var clearing: @MainActor (String?, WKWebsiteDataStore) async -> Void = { await clear(host: $0, store: $1) }

    /// Очистить и загрузить открытую страницу заново, мимо кэша.
    static func run(_ tab: BrowserTab, wholeProfile: Bool) async {
        guard !tab.context.isUnavailable, wholeProfile || tab.host != nil else { AppFocus.beep(); return }
        let window = tab.owner?.tabWindow(tab), name = SiteSettingsStore.normalizedHost(tab.host)
        let page = tab.webViewIfLoaded, was = tab.url
        await clearing(wholeProfile ? nil : tab.host, tab.context.store)
        guard !tab.isClosed else { return }
        // Пока шла очистка, во вкладке открыли другую страницу (или вкладка уснула): её не перезагружаем — она
        // открыта уже после начала очистки, а перезагрузка сбросила бы её состояние.
        let same = page != nil && tab.webViewIfLoaded === page && tab.url == was
        // Набранный и не отправленный текст перезагрузка стёрла бы: такую страницу человек обновит сам.
        if same, tab.canHoldText, await !tab.hasUnsentText() { tab.reload(fromOrigin: true) }
        if wholeProfile { Toast.show("Кэш профиля очищен. Входы на месте", in: window) } else { Toast.show("Кэш сайта \(name) очищен. Входы на месте", in: window) }
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        let words = ["кэш", "очистить", "сайт сломался", "не грузится", "cache", "clear", "broken"]
        return [QuickOpenCommand("clearSiteCache", siteTitle, "arrow.clockwise.circle", words, in: .browser) { c in
                    if let t = c.origin?.selectedTab { Task { await run(t, wholeProfile: false) } } },
                QuickOpenCommand("clearProfileCache", profileTitle, "arrow.clockwise.circle", words + ["профиль", "profile"], in: .persistentWindow, namesProfile: true) { c in
                    if let t = c.origin?.selectedTab { Task { await run(t, wholeProfile: true) } } }]
    }
}
