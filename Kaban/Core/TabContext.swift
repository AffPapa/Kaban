import Foundation
import WebKit

/// Всё, что нужно, чтобы создать вкладку в нужном профиле.
@MainActor
struct TabContext {
    var ref: ProfileRef
    var store: WKWebsiteDataStore
    var proxy: ProxyEndpoint?
    var leak: LeakSettings
    var fingerprintScript: String?
    var userAgent: String?
    /// Скрипт «вида для телефона» у страницы панели сайтов (`SidePageLook.deviceScript`); у вкладок профиля его нет.
    var deviceScript: String? = nil
    var deniedGeoHosts: [String] = []
    /// Язык страницы из отпечатка профиля («de-DE»); nil — как в системе. Им же идут значки и подсказки поиска.
    var language: String? = nil
    /// Экономия трафика у профиля (`TrafficSaver`): видео не запускается само, пока человек не нажмёт.
    var saveTraffic = false
    /// Профиль удалён или удаляется: вкладка ничего не грузит из сети, хранилище временное и пустое.
    var isUnavailable = false
    /// Ворота прокси закрыты (см. `ProxyGate`): профиль ходит только через прокси, а прокси нет, не проверен или не отвечает.
    /// Такая вкладка тоже ничего не грузит из сети (`isUnavailable == true`), но хранилище, прокси и скрипты у неё настоящие:
    /// ворота откроются — та же вкладка продолжит работу. nil — ворота открыты.
    var gate: ProxyGateBlock? = nil

    var leakGuardActive: Bool { leak.auto ? proxy != nil : true }

    /// Предпросмотр ссылки сильным нажатием грузит страницу в системном окошке — чьи там прокси и маскировка, неизвестно.
    /// Поэтому он есть только у страниц без прокси и без маскировки: вкладка, режим чтения, окно прогрева.
    var allowsLinkPreview: Bool { proxy == nil && fingerprintScript == nil }

    /// Фоновые службы сайтов (Service Worker) выключены: у профиля есть прокси или включена маскировка.
    var serviceWorkersOff: Bool { (!isUnavailable || gate != nil) && ServiceWorkerPolicy.isOff(hasProxy: proxy != nil, maskingOn: fingerprintScript != nil) }

    /// Заглушка для окна удалённого профиля: никакого чужого хранилища и прокси, сеть закрыта во вкладке.
    static func unavailable(_ ref: ProfileRef) -> TabContext {
        TabContext(ref: ref, store: .nonPersistent(), proxy: nil, leak: LeakSettings(), fingerprintScript: nil,
                   userAgent: nil, isUnavailable: true)
    }

    /// Тот же контекст, но за закрытыми воротами прокси: в сеть вкладка не ходит, пока ворота не откроются.
    func gated(_ block: ProxyGateBlock) -> TabContext {
        var c = self
        c.isUnavailable = true
        c.gate = block
        return c
    }
}

enum SafariIdentity {
    /// Версия Safari, соответствующая системному WebKit (для честного «Safari на Mac»).
    static var version: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        switch v.majorVersion {
        case 14: return "17.\(min(v.minorVersion, 6))"
        case 15: return "18.\(min(v.minorVersion, 6))"
        default: return "\(v.majorVersion).\(v.minorVersion)"
        }
    }

    static var applicationName: String { "Version/\(version) Safari/605.1.15" }

    static var userAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) \(applicationName)"
    }

    /// Заголовок Accept-Language как у Safari: «de-DE,de;q=0.9». Пусто — заголовок не ставим (возьмётся системный).
    static func acceptLanguage(_ language: String?) -> String? {
        guard let l = language?.trimmingCharacters(in: .whitespaces), !l.isEmpty else { return nil }
        let base = l.split(separator: "-").first.map(String.init) ?? l
        return base == l ? l : "\(l),\(base);q=0.9"
    }
}

@MainActor
enum WebViewFactory {
    static let internalScheme = "kaban"

    /// Новая конфигурация для вкладки профиля.
    static func configuration(for ctx: TabContext) -> WKWebViewConfiguration {
        let cfg = blank(for: ctx)
        cfg.websiteDataStore = ctx.store
        if ctx.serviceWorkersOff { ServiceWorkerPolicy.purge(ctx.store) }   // службы, поставленные раньше или мимо скрипта защиты
        prepare(cfg, ctx: ctx, isPopup: false)
        cfg.setURLSchemeHandler(InternalPages.shared, forURLScheme: internalScheme)
        cfg.userContentController.add(BridgeRouter.shared, contentWorld: .defaultClient, name: "kaban")
        return cfg
    }

    // MARK: Пул процессов WebKit — один на профиль

    /// Пул процессов профиля и хранилище, для которого он заведён. Оба записаны слабо: пул живёт, пока жив хоть один
    /// WKWebView профиля, и уходит вместе с последним.
    private struct ProfilePool {
        weak var store: WKWebsiteDataStore?
        weak var pool: NSObject?
    }
    private static var profilePools: [ProfileRef: ProfilePool] = [:]

    /// Пустая конфигурация с пулом процессов своего профиля.
    /// Зачем: у каждой новой `WKWebViewConfiguration` свой пул, и WebKit на каждый пул заново перечитывает шрифты Mac
    /// и поднимает служебные процессы — ~25 мс главного потока на вкладку (замер на macOS 27.2: с общим пулом ~3 мс).
    /// Заголовки SDK называют `WKProcessPool` устаревшим («несколько пулов больше ни на что не влияют»), но замер
    /// показывает обратное. Свойство `processPool` открытое; читаем и ставим его по имени, потому что прямое обращение
    /// к устаревшему свойству даёт предупреждение компилятора.
    /// Пул общий только внутри одного профиля и только для того же самого хранилища: у разных профилей, частных окон
    /// и окон удалённого профиля пулы всегда разные. Куки, хранилище и прокси от пула не зависят — они у `WKWebsiteDataStore`.
    private static func blank(for ctx: TabContext) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        if ctx.isUnavailable, ctx.gate == nil { return cfg }
        // Свойство устаревшее: если Apple его уберёт, обращение по имени бросило бы исключение Objective-C и программа
        // падала бы на каждой вкладке. Поэтому сначала спрашиваем, есть ли оно; нет — у вкладки свой пул.
        guard cfg.responds(to: NSSelectorFromString("processPool")), cfg.responds(to: NSSelectorFromString("setProcessPool:")) else { return cfg }
        if let known = profilePools[ctx.ref], known.store === ctx.store, let pool = known.pool {
            cfg.setValue(pool, forKey: "processPool")
        } else {
            profilePools = profilePools.filter { $0.value.pool != nil && $0.value.store != nil }
            profilePools[ctx.ref] = ProfilePool(store: ctx.store, pool: processPool(of: cfg))
        }
        return cfg
    }

    /// Пул процессов конфигурации (для проверок изоляции профилей). nil — свойства нет или в нём не пул.
    static func processPool(of cfg: WKWebViewConfiguration) -> NSObject? {
        guard cfg.responds(to: NSSelectorFromString("processPool")) else { return nil }
        // Имя класса — строкой: сам `WKProcessPool` помечен устаревшим, прямое упоминание даёт предупреждение компилятора.
        guard let pool = cfg.value(forKey: "processPool") as? NSObject, let cls = NSClassFromString("WKProcessPool"), pool.isKind(of: cls) else { return nil }
        return pool
    }

    /// Применяется и к собственной конфигурации, и к той, что WebKit передаёт во всплывающее окно
    /// (её нельзя подменять — иначе ломаются window.opener и вход через окна).
    static func prepare(_ cfg: WKWebViewConfiguration, ctx: TabContext, isPopup: Bool) {
        if isPopup { return }   // у всплывающего окна контроллер скриптов и хранилище унаследованы от родителя
        cfg.applicationNameForUserAgent = SafariIdentity.applicationName
        cfg.preferences.isFraudulentWebsiteWarningEnabled = true
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        cfg.defaultWebpagePreferences.preferredContentMode = .desktop
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        // AirPlay: видео качает приставка со своего домашнего адреса, а поиск приставок трогает местную сеть — мимо прокси.
        cfg.allowsAirPlayForMediaPlayback = ctx.proxy == nil
        cfg.upgradeKnownHostsToHTTPS = true
        cfg.mediaTypesRequiringUserActionForPlayback = ctx.saveTraffic ? .all : []

        let ucc = cfg.userContentController
        ucc.removeAllUserScripts()
        if LocalNetGuard.applies(to: ctx) { LocalNetGuard.shared.install(on: ucc) }   // сайт не ходит на адреса этого Mac мимо прокси
        // Отпечаток и защита от утечек — один скрипт: общая маскировка подмен, перенос в воркеры и фреймы.
        // Место из отпечатка получают только сайты, которым человек разрешил геопозицию.
        // Уведомления сайтов работают во всех профилях (и в «Личном», и в частном окне); в окне удалённого профиля — нет.
        let options = ShieldOptions(serviceWorkersOff: ctx.serviceWorkersOff,
                                    geoAllowedHosts: ctx.fingerprintScript == nil ? [] : BrowserApp.shared.siteSettings.hosts(ctx.ref, with: .location, .allow),
                                    notifications: ctx.isUnavailable && ctx.gate == nil ? nil : SiteNotifications.scriptLists(ctx.ref))
        // Метки вкладки — свои у каждого контроллера скриптов; списки сайтов — только ответчику в мире приложения.
        let tokens = ShieldTokens.of(ucc)
        if let shield = ShieldScript.compose(leak: ctx.leakGuardActive ? ctx.leak : nil, fingerprintScript: ctx.fingerprintScript, options: options, tokens: tokens) {
            ucc.addUserScript(WKUserScript(source: ShieldAnswerScript.source(tokens: tokens, options: options), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
            ucc.addUserScript(WKUserScript(source: shield, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        // Вложенные кадры называются сами: «Напечатать из буфера» проверяет поле под курсором и внутри кадра.
        ucc.addUserScript(WKUserScript(source: PageTyper.frameScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        // «Вид для телефона» страницы панели — после скрипта защиты: его подмены устройства главнее (и только пока строка
        // браузера у страницы — телефона: во вкладке, получившей эти скрипты по наследству, он ничего не делает).
        if let device = ctx.deviceScript { ucc.addUserScript(WKUserScript(source: device, injectionTime: .atDocumentStart, forMainFrameOnly: false)) }
        if ctx.ref.workChatID != nil {   // рабочий чат: только уведомления и число — ни входов и паролей, ни синхронизатора, ни сценариев
            ucc.addUserScript(WKUserScript(source: PageBridgeScript.chatBadgeListener(tokens), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            ucc.addUserScript(WKUserScript(source: PageBridgeScript.chatBadgeSource(tokens), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            ucc.addUserScript(WKUserScript(source: PageBridgeScript.chatSource(tokens), injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
            // Сайт в панели (не Telegram): ещё адрес значка сайта и число непрочитанного по правилу службы — только они.
            if ctx.ref.workChatID.flatMap(WorkChatStore.shared.chat)?.isTelegram == false {
                ucc.addUserScript(WKUserScript(source: PageBridgeScript.siteSource(tokens), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            }
            // Где человек печатал (редактируемые блоки и вложенные кадры): без этого сон и вопросы «набран текст» у страницы
            // панели не видят редактор, из которого ушёл курсор. Текст скрипт не читает — только «есть / нет».
            ucc.addUserScript(WKUserScript(source: BrowserTab.draftTrackerScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
            return
        }
        ucc.addUserScript(WKUserScript(source: PageBridgeScript.source(tokens), injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient))
        // Где человек печатал (редактируемые блоки и вложенные кадры) — для «набран текст, который жалко потерять».
        ucc.addUserScript(WKUserScript(source: BrowserTab.draftTrackerScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        ucc.addUserScript(WKUserScript(source: SyncScript.source + "\n;try{window.webkit.messageHandlers.kaban.postMessage({type:'sync',ev:'ready'})}catch(e){}", injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        if let consent = ConsentScript.userScript { ucc.addUserScript(consent) }   // «Закрывать окна согласия на куки»
        if !ctx.deniedGeoHosts.isEmpty {
            ucc.addUserScript(WKUserScript(source: GeoDenyScript.source(hosts: ctx.deniedGeoHosts), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
    }
}

/// «Геопозиция: Запретить» — у WKWebView на macOS нет публичного вопроса о геопозиции,
/// поэтому для запрещённых сайтов подменяем navigator.geolocation ответом «доступ запрещён».
enum GeoDenyScript {
    static func source(hosts: [String]) -> String {
        let list = (try? String(data: JSONEncoder().encode(hosts), encoding: .utf8)) ?? "[]"
        // Сверка имени — без единого вызова функций, доступных странице (`some`, `endsWith`, `indexOf`…): только чтение
        // букв по номеру и сравнение. Иначе страница, заранее подменившая такую функцию в окне вложенной страницы,
        // получила бы весь список сайтов, где человек запретил геопозицию.
        return """
        (function(){var d=\(list);var h=location.hostname;var hit=false;
        for(var i=0;i<d.length&&!hit;i++){var x=d[i],n=x.length,m=h.length;if(typeof x!=='string'||n<1||n>m)continue;
          var ok=(n===m||h[m-n-1]==='.');for(var k=0;ok&&k<n;k++)ok=h[m-n+k]===x[k];hit=ok;}
        d=null;if(!hit)return;
        var g=navigator.geolocation;if(!g)return;var e={code:1,message:'User denied Geolocation',PERMISSION_DENIED:1,POSITION_UNAVAILABLE:2,TIMEOUT:3};
        var f=function(ok,err){if(typeof err==='function')setTimeout(function(){err(e)},0);return 0};
        try{Object.defineProperty(g,'getCurrentPosition',{value:f});Object.defineProperty(g,'watchPosition',{value:f});}catch(_){}
        if(navigator.permissions&&navigator.permissions.query){var q=navigator.permissions.query.bind(navigator.permissions);
        navigator.permissions.query=function(p){if(p&&p.name==='geolocation')return Promise.resolve({state:'denied',onchange:null,addEventListener:function(){},removeEventListener:function(){}});return q(p)};}
        })();
        """
    }

}
