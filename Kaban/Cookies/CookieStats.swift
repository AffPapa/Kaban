import SwiftUI

/// «1 284 куки с 37 сайтов» в карточке профиля.
///
/// Посчитать куки закрытого профиля можно, только заведя его хранилище WebKit, а их запас на запуск ограничен
/// (`StoreBudget`): выбор строки в таблице не должен его тратить. Поэтому числа запоминаются там, где куки и так
/// читаются или пишутся (раздел «Куки», загрузка куки, список аккаунтов), а карточка показывает запомненное.
/// У профиля с уже заведённым хранилищем (открыт, идёт прогрев) числа обновляются при показе карточки.
/// Хранятся в настройках сайтов профиля под пустым именем сайта — удаляются вместе с профилем; значений куки там нет.
@MainActor
enum CookieStats {
    struct Value: Equatable {
        var cookies: Int
        var sites: Int
        var at: Date
    }

    static let key = "cookies.stats"

    static func value(_ profileID: UUID) -> Value? {
        guard let raw = BrowserApp.shared.siteSettings.value(.persistent(profileID), host: nil, key: key) else { return nil }
        let f = raw.split(separator: "|").compactMap { Double($0) }
        // Числа из базы (или из возвращённой копии) могут быть любыми: `Int` от бесконечности роняет программу.
        guard f.count == 3, let c = Int(exactly: f[0].rounded()), let s = Int(exactly: f[1].rounded()), f[2].isFinite else { return nil }
        return Value(cookies: c, sites: s, at: Date(timeIntervalSince1970: f[2]))
    }

    /// Запомнить по списку куки, как он сейчас лежит в профиле.
    static func remember(_ items: [CookieItem], profileID: UUID, now: Date = Date()) {
        guard BrowserApp.shared.profiles.profile(profileID) != nil else { return }
        LoginTerms.note(items, profileID: profileID)
        let sites = Set(items.map { CookieSites.site(of: $0.domain) }).count
        let new = Value(cookies: items.count, sites: sites, at: now)
        let old = value(profileID)
        guard old?.cookies != new.cookies || old?.sites != new.sites else { return }
        BrowserApp.shared.siteSettings.set(.persistent(profileID), host: nil, key: key,
                                           "\(new.cookies)|\(new.sites)|\(Int(now.timeIntervalSince1970))")
        NotificationCenter.default.post(name: .kabanCookieStatsChanged, object: profileID)
    }

    /// Пересчитать по хранилищу профиля — только если оно уже заведено: карточка сама хранилищ не заводит.
    static func refreshIfLive(_ profileID: UUID) async {
        let app = BrowserApp.shared
        // Хранилище берётся прямо из реестра: через `makeContext` пересчёт после закрытия окна запускал бы сетевую
        // проверку прокси у профиля «только через прокси» и заново выдавал ему допуск.
        guard let p = app.profiles.profile(profileID), p.state != .pendingDeletion, let store = app.registry.liveStore(p.storeUUID) else { return }
        remember(CookieWorkbench.sorted(await store.httpCookieStore.allCookies()), profileID: profileID)
    }

    /// «1 284 куки с 37 сайтов»; «Куки нет».
    static func line(cookies: Int, sites: Int) -> String {
        guard cookies > 0 else { return String(localized: "Куки нет") }
        let count = cookies.formatted(.number)
        let russian = Bundle.main.preferredLocalizations.first?.hasPrefix("ru") ?? true
        let one = russian ? (sites % 10 == 1 && sites % 100 != 11) : sites == 1
        return one ? String(localized: "\(count) куки с \(sites) сайта") : String(localized: "\(count) куки с \(sites) сайтов")
    }
}

extension Notification.Name {
    /// Запомненное число куки профиля изменилось (`object` — номер профиля).
    static let kabanCookieStatsChanged = Notification.Name("kaban.cookiestats.changed")
}

/// Строка карточки профиля: «1 284 куки с 37 сайтов» и щелчок — в раздел «Куки» этого профиля.
struct CookieStatsCardLine: View {
    let profileID: UUID
    @StateObject private var tick = NoticeTick(.kabanCookieStatsChanged)

    var body: some View {
        let _ = tick.value
        // Пересчёт при показе — через `NoticeTick`: `.task` у ещё пустой строки не срабатывает, и строка не появлялась.
        let _ = tick.onShow(profileID) { await CookieStats.refreshIfLive(profileID) }
        Group {
            if let v = CookieStats.value(profileID) {
                Button { CookiesWindow.show(profile: .persistent(profileID)) } label: {
                    Label(CookieStats.line(cookies: v.cookies, sites: v.sites), systemImage: "tray.full")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .buttonStyle(.hitPlain(vertical: 5))   // строки карточки идут плотно: по 5 точек вверх и вниз
                .help(String(localized: "Посчитано \(CookieSummary.dateText(v.at)). Открыть куки профиля"))
            }
        }
    }
}
