// Экономия трафика профиля: не грузить картинки, видео и счётчики. Вид — `UI/TrafficSaverViews.swift`.
import Foundation
import WebKit

extension Notification.Name {
    /// Экономия трафика у профиля включена или выключена (объект — номер профиля).
    static let kabanTrafficSaverChanged = Notification.Name("kaban.traffic.saver.changed")
}

/// Экономия трафика: «Не загружать картинки и видео» — выключатель на профиль (и в шаблоне) и отдельный для прогрева.
/// Зачем: платный трафик прокси (мобильные и резидентские берут за гигабайты) уходит в основном на картинки и видео.
///
/// Как сделано: правило содержимого WebKit (`WKContentRuleList`, как блокировщик рекламы и `LocalNetGuard`) —
/// запрос картинки или видеофайла просто не уходит в сеть. Запросы не подменяются, страница не правится скриптом.
/// - Режутся только загрузки из сети (http/https) видов «картинка» и «медиа». Картинки, вшитые в саму страницу
///   (data:, blob:), остаются — они трафика не стоят. Сама страница, скрипты, стили и шрифты грузятся как обычно.
/// - Счётчики посещений известных сетей (`counterPatterns`) — исключение: это «картинки» в несколько байт;
///   без них экономия оставляла бы у сетей пустой след. Исключения привязаны к точным именам этих сетей — сайт
///   не может подобрать свой адрес под шаблон. Блокировщик рекламы профиля, если он включён, режет их по-прежнему —
///   это другое правило.
/// - Видео, которое сайт качает скриптом по кускам (YouTube и подобные), правилом не отличить от обычных запросов
///   сайта. Поэтому у профиля с экономией видео не запускается само (нужен щелчок) — как настройка Safari
///   «Автовоспроизведение: никогда». Действует на вкладки, открытые после включения.
///
/// Что видит сайт: картинки не загрузились — так же, как у Safari с расширением-блокировщиком или в режиме экономии
/// данных. Сайт это видит, и для площадок, строго следящих за поведением, посетитель без картинок — примета автомата:
/// поэтому в прогреве экономия по умолчанию выключена (`warmEnabled`), а подписи выключателей говорят об этом прямо.
/// Устройство, прокси и остальная маскировка не меняются.
///
/// Где хранится (без новых столбцов и версий схемы): выключатель профиля и «всегда показывать на сайте» — в таблице
/// настроек сайтов профиля `site_settings` (выключатель — запись с пустым именем сайта, как счётчики куки);
/// удаляются вместе с профилем. Выключатель прогрева — в общих настройках программы (`settings`).
@MainActor
final class TrafficSaver: RuleList {
    static let shared = TrafficSaver()

    // MARK: Правило

    static let identifierPrefix = "kaban-traffic-"
    static let identifier = RuleList.name(identifierPrefix, of: rulesJSON())
    private init() { super.init(prefix: Self.identifierPrefix, identifier: Self.identifier, json: Self.rulesJSON) }

    /// Что не грузим: картинки и видео- и аудиофайлы.
    nonisolated static let blockedTypes = ["image", "media"]

    /// Счётчики посещений и «пиксели» известных сетей: запросы в несколько байт, которые по виду — картинки.
    /// Запись правил Safari: без «|» и «{n}».
    ///
    /// Каждое исключение привязано к настоящему имени сети целиком: до первой «/» в шаблоне — только буквальное имя
    /// (и, где сеть сама раздаёт поддомены, — необязательная приставка из букв, цифр, точек и дефисов перед ним).
    /// «Любого хвоста» в имени нет: сайт не может подобрать свой адрес под шаблон (`mc.yandex.<чужой сайт>`,
    /// `google.<чужой сайт>/pagead/`) и так отличить Kaban с экономией трафика от блокировщика рекламы.
    /// Сторож — `WTrafficSaverN3Tests.testCounterExceptionsMatchOnlyRealNetworkHosts`.
    nonisolated static let counterPatterns: [String] = {
        let exact = "^https?://"
        let sub = exact + "([a-z0-9.-]+\\.)?"       // поддомен той же сети: только знаки имени сайта, без «/», «@», «?»
        let www = exact + "(www\\.)?"
        var list = [
            sub + "facebook\\.com/tr[/?]",
            sub + "google-analytics\\.com/",
            sub + "analytics\\.google\\.com/",
            sub + "doubleclick\\.net/pagead/",
            exact + "stats\\.g\\.doubleclick\\.net/",
            sub + "googleadservices\\.com/pagead/",
            exact + "top[a-z0-9-]*\\.mail\\.ru/counter",
            sub + "yadro\\.ru/hit",
            www + "vk\\.com/rtrg",
            exact + "analytics\\.tiktok\\.com/",
            exact + "bat\\.bing\\.com/",
            exact + "t\\.co/i/adsct",
            exact + "analytics\\.twitter\\.com/i/adsct",
            exact + "px\\.ads\\.linkedin\\.com/",
            exact + "ct\\.pinterest\\.com/",
            exact + "tr\\.snapchat\\.com/",
        ]
        // Счётчик Метрики и «пиксель» рекламы Google живут на именах стран — перечислены поимённо, а не «любой хвост».
        list += yandexCounterZones.map { exact + "mc\\.yandex\\." + $0.replacingOccurrences(of: ".", with: "\\.") + "/" }
        list += googleAdZones.map { www + "google\\." + $0.replacingOccurrences(of: ".", with: "\\.") + "/pagead/" }
        return list
    }()

    /// Имена счётчика Яндекс Метрики: `mc.yandex.<зона>`.
    nonisolated static let yandexCounterZones = ["ru", "com", "by", "kz", "uz", "com.tr"]

    /// Имена Google, с которых приходит «пиксель» рекламы: `www.google.<зона>/pagead/`.
    nonisolated static let googleAdZones = [
        "com", "ru", "by", "kz", "com.ua", "de", "fr", "es", "it", "pl", "nl", "co.uk", "ie", "pt", "se", "ch", "at", "be", "cz",
        "com.tr", "ca", "com.au", "com.br", "com.mx", "co.in", "co.jp", "co.id", "com.vn", "co.th", "ae",
    ]

    nonisolated static func rulesJSON() -> String {
        var rules: [[String: Any]] = [
            ["trigger": ["url-filter": "^https?://", "resource-type": blockedTypes], "action": ["type": "block"]],
        ]
        for p in counterPatterns {
            rules.append(["trigger": ["url-filter": p, "resource-type": ["image"]], "action": ["type": "ignore-previous-rules"]])
        }
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    // MARK: Выключатель профиля

    /// Запись выключателя профиля в `site_settings`: пустое имя сайта.
    static let profileKey = "traffic.save"
    /// «Всегда показывать картинки на этом сайте» — запись сайта в `site_settings`.
    static let siteKey = "traffic.show"

    /// Включена ли экономия у профиля. У частного окна — нет (своих настроек у него нет).
    func isOn(_ ref: ProfileRef) -> Bool {
        guard case .persistent = ref else { return false }
        return BrowserApp.shared.siteSettings.value(ref, host: nil, key: Self.profileKey) == "1"
    }

    func isOn(_ profileID: UUID) -> Bool { isOn(.persistent(profileID)) }

    /// Включить или выключить экономию у профиля. Открытые вкладки получают или теряют правило сразу
    /// (уже загруженное не трогается и не перезагружается); «видео не запускается само» — у новых вкладок.
    func setOn(_ profileID: UUID, _ on: Bool) {
        let ref = ProfileRef.persistent(profileID)
        guard isOn(ref) != on else { return }
        BrowserApp.shared.siteSettings.set(ref, host: nil, key: Self.profileKey, on ? "1" : nil)
        if on { prepare() }
        reapply(ref)
        NotificationCenter.default.post(name: .kabanTrafficSaverChanged, object: profileID)
    }

    /// Только что созданным профилям (пачка по шаблону, до 5000): одна запись в базу на всех, окон у них ещё нет.
    func enableForNew(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let store = BrowserApp.shared.siteSettings
        try? BrowserApp.shared.database.db.transaction {
            for id in ids { store.set(.persistent(id), host: nil, key: Self.profileKey, "1") }
        }
        prepare()
    }

    /// Правила вкладок профиля — заново (и значок в адресной строке).
    func reapply(_ ref: ProfileRef) {
        for wc in BrowserApp.shared.windows.controllers where wc.ref == ref {
            for tab in wc.tabs { tab.resetBlockerState(); tab.applyBlocker(host: tab.host) }
            wc.selectedTab?.notifyOwner()
        }
    }

    // MARK: Исключения: сайт и страница

    func showsAlways(_ ref: ProfileRef, host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return BrowserApp.shared.siteSettings.value(ref, host: host, key: Self.siteKey) == "1"
    }

    func setShowsAlways(_ ref: ProfileRef, host: String, _ show: Bool) {
        BrowserApp.shared.siteSettings.set(ref, host: host, key: Self.siteKey, show ? "1" : nil)
    }

    /// «Показать на этой странице»: вкладка → сайт, на котором картинки показаны, пока вкладка с него не ушла.
    /// Ушла (во вкладке зафиксирована страница другого сайта) — запись стирается (`tabCommitted`): вернувшись на тот же
    /// сайт, человек снова под экономией, как и обещано словами пункта меню.
    private var shownOnce: [UUID: String] = [:]

    /// Во вкладке зафиксирована страница сайта `host` (зовёт `BrowserTab` из `didCommit`).
    func tabCommitted(_ tab: BrowserTab, host: String?) {
        guard let shown = shownOnce[tab.id], shown != SiteSettingsStore.normalizedHost(host) else { return }
        shownOnce[tab.id] = nil
    }

    func isShownOnce(_ tab: BrowserTab, host: String?) -> Bool {
        guard let h = shownOnce[tab.id] else { return false }
        return h == SiteSettingsStore.normalizedHost(host)
    }

    func setShownOnce(_ tab: BrowserTab, _ show: Bool) {
        if shownOnce.count > 500 { shownOnce.removeAll() }   // закрытые вкладки не копим
        shownOnce[tab.id] = show ? SiteSettingsStore.normalizedHost(tab.host) : nil
    }

    /// Экономия у профиля включена, а правило не собралось: картинки и видео грузятся как обычно. Об этом говорят значок
    /// в адресной строке и строка под выключателем — человек не должен думать, что экономит.
    var isBroken: Bool { isSettled && compiled == nil }

    /// Режутся ли картинки и видео на этом сайте в этой вкладке.
    func blocks(_ tab: BrowserTab, host: String?) -> Bool {
        isOn(tab.ref) && !showsAlways(tab.ref, host: host) && !isShownOnce(tab, host: host)
    }

    /// Правило для вкладки перед загрузкой страницы сайта `host`. nil — экономия выключена, сайт или страница
    /// в исключениях, правило ещё не готово. Зовёт `BrowserTab.applyBlocker`.
    func rules(for tab: BrowserTab, host: String?) -> WKContentRuleList? {
        blocks(tab, host: host) ? compiled : nil
    }

    // MARK: Прогрев

    static let warmKey = "warmNoMedia"

    /// «Прогревать без картинок и видео». По умолчанию ВЫКЛЮЧЕНО: прогрев
    /// должен выглядеть как обычный посетитель, а сайт видит, что картинки не загружались. Включает человек сам —
    /// ради трафика прокси; подпись выключателя говорит о цене прямо. Значение по умолчанию — `warmDefault`.
    static let warmDefault = false
    var warmEnabled: Bool {
        get { BrowserApp.shared.database.setting(Self.warmKey).map { $0 == "1" } ?? Self.warmDefault }
        set { BrowserApp.shared.database.setSetting(Self.warmKey, newValue ? "1" : "0"); if newValue { prepare() } }
    }

    /// Нужна ли экономия проходу прогрева этого профиля: общий выключатель прогрева или выключатель самого профиля.
    func appliesToWarm(_ profileID: UUID) -> Bool { warmEnabled || isOn(profileID) }

    /// Поставить правило странице прогрева. Правило ещё не готово — встанет, как только соберётся.
    func installForWarm(on ucc: WKUserContentController, profileID: UUID) {
        if appliesToWarm(profileID) { install(on: ucc) }
    }
}
