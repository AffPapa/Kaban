import SwiftUI

/// Срок входа на известных сайтах (`CookieSiteGuess.known`): «Вход в Facebook кончится через 3 дня», «Больше нет входа в …».
/// Смотрит куки, только когда закрыли последнее окно профиля (или куки и так прочитаны для карточки): своих хранилищ не
/// заводит, в сеть не ходит. Записывает сайт и срок, значений куки — никогда.
struct LoginTerm: Codable, Equatable, Sendable {
    var site: String
    var until: Date
    /// Самый долгий срок, что у этого входа видели: по нему отличаем вход на месяцы от куки, которую сайт меняет каждый день.
    var span: TimeInterval
    var lost = false
}

enum LoginWarning: Equatable, Sendable {
    case ending(site: String, until: Date)
    case lost(site: String)

    var site: String { switch self { case .ending(let s, _), .lost(let s): s } }

    var text: String {
        switch self {
        case .ending(let site, let until): String(localized: "Вход в \(LoginTerms.name(site)) кончится \(ProfileHealth.ago(until))")
        case .lost(let site): String(localized: "Больше нет входа в \(LoginTerms.name(site))")
        }
    }
}

extension Notification.Name {
    /// Предупреждения о входах профиля изменились.
    static let kabanLoginTermsChanged = Notification.Name("kaban.loginterms.changed")
}

@MainActor
enum LoginTerms {
    static let key = "login.terms"
    nonisolated static let warnBefore: TimeInterval = 3 * 86400
    /// Вход, который никогда не жил дольше недели, сайт обновляет сам — о нём молчим.
    nonisolated static let trustedSpan: TimeInterval = 7 * 86400

    // MARK: Правила

    /// Новые записи по куки, как они сейчас лежат в профиле.
    nonisolated static func updated(_ old: [LoginTerm], items: [CookieItem], now: Date) -> [LoginTerm] {
        let bySite = Dictionary(grouping: items) { CookieSites.site(of: $0.domain) }
        return CookieSiteGuess.known.compactMap { known in
            let was = old.first { $0.site == known.site }
            // Сам вход держат куки, закрытые от скриптов; остальные из списка сайт обновляет когда хочет.
            let names = known.login.contains(where: known.httpOnly.contains) ? known.login.filter(known.httpOnly.contains) : known.login
            var until: Date?
            for name in names {
                let same = bySite[known.site, default: []].filter { $0.name == name && ($0.expires ?? .distantFuture) > now }
                guard !same.isEmpty else {
                    guard var gone = was else { return nil }   // входа и не было
                    gone.lost = true
                    return gone
                }
                if same.contains(where: { $0.expires == nil }) { return nil }   // кука сеанса: срока нет — следить не за чем
                let best = same.compactMap(\.expires).max()!
                until = min(until ?? best, best)
            }
            guard let until else { return nil }
            return LoginTerm(site: known.site, until: until, span: max(was?.span ?? 0, until.timeIntervalSince(now)))
        }
    }

    nonisolated static func warnings(_ terms: [LoginTerm], now: Date) -> [LoginWarning] {
        terms.filter { $0.span >= trustedSpan }.compactMap { t in
            if t.lost || t.until <= now { return .lost(site: t.site) }
            return t.until.timeIntervalSince(now) <= warnBefore ? .ending(site: t.site, until: t.until) : nil
        }
    }

    nonisolated static func name(_ site: String) -> String {
        ["facebook.com": "Facebook", "instagram.com": "Instagram", "x.com": "X", "twitter.com": "Twitter", "linkedin.com": "LinkedIn",
         "tiktok.com": "TikTok", "google.com": "Google", "reddit.com": "Reddit", "github.com": "GitHub", "twitch.tv": "Twitch",
         "pinterest.com": "Pinterest", "steamcommunity.com": "Steam", "amazon.com": "Amazon"][site] ?? site
    }

    // MARK: Записи

    /// Записи всех профилей — одним запросом: светофор спрашивает их на каждую строку таблицы.
    private static var book: [UUID: [LoginTerm]]?
    static var now: () -> Date = { Date() }

    static func terms(_ id: UUID) -> [LoginTerm] {
        if book == nil {
            let rows = (try? BrowserApp.shared.database.db.query("SELECT profile_id,value FROM site_settings WHERE host='' AND key=?", [key])) ?? []
            book = Dictionary(rows.compactMap { r in
                guard let id = UUID(uuidString: r.string("profile_id")),
                      let list = try? JSONDecoder().decode([LoginTerm].self, from: Data(r.string("value").utf8)) else { return nil }
                return (id, list)
            }, uniquingKeysWith: { a, _ in a })
        }
        return book?[id] ?? []
    }

    static func warnings(of id: UUID, now: Date) -> [LoginWarning] { warnings(terms(id), now: now) }

    /// Куки профиля прочитаны целиком — запомнить сроки. «Личный» — обычный браузер, за его входами не следим.
    static func note(_ items: [CookieItem], profileID id: UUID) {
        let app = BrowserApp.shared
        guard id != app.database.personalProfileID, let p = app.profiles.profile(id), !app.registry.isLate(p.storeUUID) else { return }
        save(updated(terms(id), items: items, now: now()), id)
    }

    /// Крестик в карточке: об этом входе больше не напоминать (войдут снова — слежение начнётся заново).
    static func forget(_ site: String, profileID id: UUID) { save(terms(id).filter { $0.site != site }, id) }

    private static func save(_ new: [LoginTerm], _ id: UUID) {
        let old = terms(id)
        guard new != old else { return }
        book?[id] = new
        let json = new.isEmpty ? nil : (try? JSONEncoder().encode(new)).flatMap { String(data: $0, encoding: .utf8) }
        BrowserApp.shared.siteSettings.set(.persistent(id), host: nil, key: key, json)
        guard warnings(old, now: now()) != warnings(new, now: now()) else { return }
        ProfileHealthBook.shared.invalidate()
        ProfilesWindow.model.invalidateRows()
        ProfilesWindow.model.tick += 1
        ControlCenter.model.objectWillChange.send()   // число «Требует внимания» в боковом меню
        NotificationCenter.default.post(name: .kabanLoginTermsChanged, object: nil)
    }

    // MARK: Закрыли окно

    /// Под автотестами само не читает: чтение держало бы хранилище, пока другой тест проверяет, что его отпустили.
    static var armed = !KabanLock.isUnderChecks
    private static var queue: [UUID] = []
    private static var reading = false

    static func windowClosed(_ ref: ProfileRef) {
        guard armed, case .persistent(let id) = ref, !BrowserApp.shared.isTerminating else { return }
        // Следующим витком: при смене прокси и удалении хранилище к тому времени уже отпущено — такое не трогаем.
        DispatchQueue.main.async {
            guard !queue.contains(id) else { return }
            queue.append(id)
            if !reading { Task { await readAll() } }
        }
    }

    /// По одному: «Закрыть все окна профилей» закрывает и сотню.
    private static func readAll() async {
        reading = true
        while !queue.isEmpty { await read(queue.removeFirst()) }
        reading = false
    }

    static func read(_ id: UUID) async {
        guard !BrowserApp.shared.windows.controllers.contains(where: { $0.ref.profileID == id }) else { return }
        await CookieStats.refreshIfLive(id)
    }
}

/// Строки карточки профиля о входах. Всё в порядке — строк нет.
struct LoginTermsCardLine: View {
    let profileID: UUID
    @StateObject private var tick = NoticeTick(.kabanLoginTermsChanged)

    var body: some View {
        let _ = tick.value
        ForEach(LoginTerms.warnings(of: profileID, now: LoginTerms.now()), id: \.site) { w in
            HStack(spacing: 4) {
                Label { Text(verbatim: w.text).lineLimit(2) } icon: { Image(systemName: "person.crop.circle.badge.exclamationmark") }
                    .font(.caption).foregroundStyle(.orange)
                Button { LoginTerms.forget(w.site, profileID: profileID) } label: { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.hitBorderless).help("Больше не напоминать об этом входе").accessibilityLabel(Text("Больше не напоминать об этом входе"))
            }
        }
    }
}
