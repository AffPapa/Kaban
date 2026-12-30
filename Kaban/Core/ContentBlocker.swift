import Foundation
import WebKit

/// Блокировщик рекламы и трекеров на WKContentRuleList (формат правил Safari).
/// Встроенный базовый список + исключения для сайтов (по профилю).
@MainActor
final class ContentBlocker: RuleList {
    var ruleCount: Int { Self.domains.count + Self.urlPatterns.count + Self.cssRules.count }

    static let identifierPrefix = "kaban-base-"
    /// Версия способа записи правил: менять, если меняется `rulesJSON()` при тех же списках.
    static let formatVersion = 1
    /// Имя готовых правил в кэше WebKit: в нём отпечаток самих списков — сменились списки, сменилось имя,
    /// и правила скомпилируются заново; не сменились — берутся готовые, без компиляции при каждом запуске.
    static let identifier = RuleList.name("\(identifierPrefix)v\(formatVersion)-", of: (domains + ["|"] + urlPatterns + ["|"] + cssRules).joined(separator: "\n"))
    init() { super.init(prefix: Self.identifierPrefix, identifier: Self.identifier, json: Self.rulesJSON) }

    /// Известные домены рекламы и аналитики (сжатый базовый набор; полный список подключается позже).
    static let domains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com", "googletagmanager.com",
        "adservice.google.com", "adnxs.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com", "scorecardresearch.com",
        "quantserve.com", "hotjar.com", "mc.yandex.ru", "an.yandex.ru", "yandexadexchange.net", "adfox.ru", "adriver.ru",
        "top-fwz1.mail.ru", "facebook.net", "connect.facebook.net", "ads-twitter.com", "static.ads-twitter.com", "amazon-adsystem.com",
        "moatads.com", "pubmatic.com", "rubiconproject.com", "openx.net", "casalemedia.com", "smartadserver.com", "advertising.com",
        "bidswitch.net", "mathtag.com", "rlcdn.com", "demdex.net", "everesttech.net", "bluekai.com", "krxd.net", "adform.net",
        "teads.tv", "sharethrough.com", "media.net", "zedo.com", "yieldmo.com", "tiqcdn.com", "segment.io", "mixpanel.com",
        "fullstory.com", "clarity.ms", "newrelic.com", "nr-data.net", "branch.io", "appsflyer.com", "adjust.com",
    ]

    static let urlPatterns = ["/ads?/", "/adserver", "/pagead/", "/prebid", "/beacon\\.js", "/pixel\\.gif", "[?&]utm_source=.*&ad_"]

    static let cssRules = [".adsbygoogle", "ins.adsbygoogle", "[id^='google_ads_']", "[id^='div-gpt-ad']", ".ad-banner", ".advertisement", "[data-ad-slot]"]

    static func rulesJSON() -> String {
        var rules: [[String: Any]] = []
        for d in domains {
            let esc = NSRegularExpression.escapedPattern(for: d)
            rules.append(["trigger": ["url-filter": "^[^:]+://([^/]+\\.)?\(esc)[:/]", "load-type": ["third-party"]], "action": ["type": "block"]])
        }
        for p in urlPatterns {
            rules.append(["trigger": ["url-filter": p, "load-type": ["third-party"],
                                      "resource-type": ["script", "image", "raw", "fetch", "ping"]], "action": ["type": "block"]])
        }
        rules.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": cssRules.joined(separator: ", ")]])
        let data = try! JSONSerialization.data(withJSONObject: rules)
        return String(data: data, encoding: .utf8)!
    }
}
