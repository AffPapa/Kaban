import AppKit

/// Ссылка из другой программы ушла в профиль по правилу (`LinkRules`) — окно говорит об этом строкой и даёт
/// правило поменять: иначе непонятно, почему сайт открылся не там, где человек работал.
@MainActor
enum LinkRuleNotice {
    static let barKey = "link-rule"
    static let shownFor: TimeInterval = 12

    /// Вопрос «в каком профиле». Подменяется в тестах.
    static var ask: @MainActor (_ title: String, _ detail: String, _ marksDirect: Bool, _ done: @escaping @MainActor (UUID?) -> Void) -> Void = {
        ProfilePicker.ask(title: $0, detail: $1, marksDirect: $2, completion: $3)
    }

    /// `fromProxy` — ссылка из места с прокси: в списке профилей видно, какие ходят напрямую.
    static func show(profile id: UUID, urls: [URL], fromProxy: Bool = false) {
        guard let wc = BrowserApp.shared.windows.topWindow(of: id), let rule = urls.lazy.compactMap({ LinkRules.match($0, LinkRules.shared.all) }).first else { return }
        let name = ProfileNameMask.name(wc.ref)
        wc.showInfoBar(InfoBarView(key: barKey, symbol: "arrow.triangle.branch", tint: .secondaryLabelColor,
                                   text: String(localized: "Открыто в «\(name)» по правилу для \(rule.site)"),
                                   actions: [InfoBarAction(title: String(localized: "Изменить")) { change(rule, urls: urls, fromProxy: fromProxy) }]), expireAfter: shownFor)
    }

    /// Выбрали другой профиль — правило меняется, и ссылка открывается в нём. Прежняя вкладка остаётся: закрывать её решает человек.
    private static func change(_ rule: LinkRule, urls: [URL], fromProxy: Bool) {
        ask(String(localized: "В каком профиле открывать ссылки \(rule.site)?"), String(localized: "Ссылки этого сайта из других программ будут открываться в выбранном профиле."), fromProxy) { id in
            guard let id, id != rule.profile else { return }
            LinkRules.shared.set(site: rule.site, profile: id)
            BrowserApp.shared.windows.open(urls: moved(urls, site: rule.site, rules: LinkRules.shared.all), in: .persistent(id))
        }
    }

    /// Ссылки, для которых срабатывает именно правило сайта `site`: у поддомена со своим, более точным правилом
    /// профиль остаётся прежним, и в новый профиль его ссылка не уходит.
    static func moved(_ urls: [URL], site: String, rules: [LinkRule]) -> [URL] {
        urls.filter { LinkRules.match($0, rules)?.site == site }
    }
}
