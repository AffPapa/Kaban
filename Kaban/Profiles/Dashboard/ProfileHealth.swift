import Foundation

/// Светофор здоровья профиля: зелёный — всё в порядке, жёлтый — стоит проверить, красный — профиль не сможет работать.
///
/// Сам в сеть не ходит и ничего не проверяет: берёт только то, что уже записано — итог последней проверки прокси
/// (`ProxyRecord.lastStatus`, `lastCheckedAt`, страна, пояс, место) и устройство профиля (`FingerprintConfig`).
/// Правила — чистая функция `evaluate`: её проверяют тесты по каждому случаю.
struct ProfileHealth: Equatable, Sendable {
    enum Level: Int, Comparable, Sendable {
        case ok, warn, bad
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Чем это чинится одной кнопкой (то, что в программе уже есть).
    enum Fix: Hashable, Sendable {
        /// Перепроверить прокси.
        case recheckProxy
        /// Подобрать устройство под прокси (или «как у этого Mac», если прокси нет).
        case fitDevice
        /// Дать свободный рабочий прокси.
        case giveProxy
        /// Согласиться с новой страной прокси.
        case acceptCountry
        /// Записать новый срок оплаты прокси.
        case renewProxy
    }

    enum Issue: Equatable, Sendable {
        // Красные: профиль не сможет работать.
        /// Прокси не отвечает (текст ошибки последней проверки).
        case proxyDown(String)
        /// Профиль ходит только через прокси, а прокси у него нет.
        case proxyMissing
        // Жёлтые: стоит проверить.
        /// Прокси ни разу не проверялся.
        case proxyUnchecked
        /// Прокси работал, но проверялся давно (когда).
        case proxyStale(Date)
        /// Проверка прокси не узнала ни пояс, ни место — сверить устройство не с чем.
        case proxyPlaceUnknown
        /// Часовой пояс устройства не как у прокси.
        case timezoneMismatch(device: String, proxy: String)
        /// Место устройства (широта и долгота) не как у прокси.
        case placeMismatch
        /// Язык устройства необычен для страны прокси.
        case languageMismatch(language: String, country: String)
        /// Прокси нет, а часовой пояс чужой.
        case foreignTimezone(String)
        /// Пока профиль был закрыт, у прокси сменилась страна (названия стран).
        case proxyMoved(from: String, to: String)
        /// Срок оплаты прокси скоро кончится или уже кончился.
        case proxyUnpaid(ProxyDay, over: Bool)
        /// Вход на известном сайте кончается или пропал (`LoginTerms`).
        case login(LoginWarning)

        var level: Level {
            switch self {
            case .proxyDown, .proxyMissing: .bad
            default: .warn
            }
        }
    }

    struct Finding: Equatable, Sendable {
        var issue: Issue
        var fix: Fix?
    }

    var findings: [Finding] = []

    static let ok = ProfileHealth()

    var level: Level { findings.map(\.issue.level).max() ?? .ok }
    var issues: [Issue] { findings.map(\.issue) }
    var fixes: Set<Fix> { Set(findings.compactMap(\.fix)) }
    /// Попадает в список «Требует внимания».
    var needsAttention: Bool { !findings.isEmpty }

    // MARK: Правила

    /// Прокси, который работал, но не проверялся дольше этого срока, — «давно не проверялся».
    static let staleAfter: TimeInterval = 7 * 86400
    /// Место устройства «Вручную» дальше стольких километров от места прокси — не как у прокси.
    static let farKm: Double = 1000

    /// Здоровье профиля по тому, что уже известно. `proxy` — запись назначенного прокси (nil — прокси нет или он удалён),
    /// `config` — устройство профиля, `macTimezone` — часовой пояс этого Mac (подменяется в тестах).
    /// `moved` и `due` — заметки о прокси (`ProxyNotes`).
    static func evaluate(_ p: Profile, config c: FingerprintConfig?, proxy: ProxyRecord?, now: Date,
                         macTimezone: String = TimeZone.current.identifier,
                         moved: ProxyNotes.Move? = nil, due: ProxyDay? = nil, logins: [LoginWarning] = []) -> ProfileHealth {
        guard p.state == .active else { return .ok }   // архив и удаляемые не светятся: с ними не работают
        var f: [Finding] = []
        let canFit = c?.mode == .protect && p.automation.device
        if let px = proxy {
            if let moved {
                f.append(Finding(issue: .proxyMoved(from: country(moved.from), to: country(moved.to)), fix: .acceptCountry))
            }
            if let due {
                let today = ProxyDay(now)
                if due <= today.adding(days: ProxyNotes.warnDays) { f.append(Finding(issue: .proxyUnpaid(due, over: due < today), fix: .renewProxy)) }
            }
            switch px.lastStatus {
            case "fail":
                f.append(Finding(issue: .proxyDown(px.lastError), fix: .recheckProxy))
            case "ok":
                if let d = px.lastCheckedAt, now.timeIntervalSince(d) > staleAfter {
                    f.append(Finding(issue: .proxyStale(d), fix: .recheckProxy))
                }
                f += device(c, proxy: px, canFit: canFit, macTimezone: macTimezone)
            default:
                f.append(Finding(issue: .proxyUnchecked, fix: .recheckProxy))
            }
        } else if p.proxyOnly {
            f.append(Finding(issue: .proxyMissing, fix: .giveProxy))
        } else if let c, c.isActive, !c.timezone.isEmpty, c.timezone != macTimezone {
            f.append(Finding(issue: .foreignTimezone(c.timezone), fix: canFit ? .fitDevice : nil))
        }
        f += logins.map { Finding(issue: .login($0), fix: nil) }
        return ProfileHealth(findings: f)
    }

    private static func country(_ code: String) -> String { ProxyRecord(lastCountry: code, lastCountryCode: code).countryName }

    /// Устройство против проверенного прокси: пояс, место (страна), язык.
    private static func device(_ c: FingerprintConfig?, proxy px: ProxyRecord, canFit: Bool, macTimezone: String) -> [Finding] {
        guard let c else { return [] }
        var f: [Finding] = []
        if px.lastTimezone.isEmpty, px.lastLat == nil {
            if c.mode == .protect { f.append(Finding(issue: .proxyPlaceUnknown, fix: .recheckProxy)) }
        } else {
            let tz = c.isActive && !c.timezone.isEmpty ? c.timezone : macTimezone
            if !px.lastTimezone.isEmpty, tz != px.lastTimezone {
                f.append(Finding(issue: .timezoneMismatch(device: tz, proxy: px.lastTimezone), fix: canFit ? .fitDevice : nil))
            } else if c.mode == .protect, !DeviceAutomat.conforms(c, to: px) {
                f.append(Finding(issue: .placeMismatch, fix: canFit ? .fitDevice : nil))
            } else if c.mode == .custom, let la = c.geoLat, let lo = c.geoLon, let pla = px.lastLat, let plo = px.lastLon,
                      distanceKm(la, lo, pla, plo) > farKm {
                f.append(Finding(issue: .placeMismatch, fix: nil))
            }
        }
        if c.isActive, !c.language.isEmpty, let expected = FingerprintGenerator.languageFor(country: px.lastCountryCode),
           !c.language.hasPrefix(String(expected.prefix(2))) {
            f.append(Finding(issue: .languageMismatch(language: c.language, country: px.countryName), fix: nil))
        }
        return f
    }

    /// Нужно ли правилам устройство профиля. Его разбор из JSON — самое дорогое в светофоре, а половине случаев он
    /// не нужен: прокси не отвечает или не проверен, профиль без прокси ходит только через прокси, профиль в архиве.
    static func needsConfig(_ p: Profile, proxy: ProxyRecord?) -> Bool {
        guard p.state == .active else { return false }
        if let proxy { return proxy.lastStatus == "ok" }
        return !p.proxyOnly
    }

    /// «3 дня назад» — словами. Один объект на программу: подсказок светофора много.
    static func ago(_ date: Date) -> String {
        agoLock.lock()
        defer { agoLock.unlock() }
        return agoFormatter.localizedString(for: date, relativeTo: Date())
    }

    private static let agoLock = NSLock()
    nonisolated(unsafe) private static let agoFormatter = RelativeDateTimeFormatter()

    /// Расстояние между двумя точками на Земле, км (формула гаверсинусов).
    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0, k = Double.pi / 180
        let dLat = (lat2 - lat1) * k, dLon = (lon2 - lon1) * k
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * k) * cos(lat2 * k) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }
}

// MARK: - Слова

extension ProfileHealth.Issue {
    /// Причина словами — строка подсказки светофора.
    var text: String {
        switch self {
        case .proxyDown(let error):
            error.isEmpty ? String(localized: "Прокси не отвечает") : String(localized: "Прокси не отвечает: \(error)")
        case .proxyMissing:
            String(localized: "Профиль ходит только через прокси, а прокси у него нет — он не откроется")
        case .proxyUnchecked:
            String(localized: "Прокси ещё не проверен")
        case .proxyStale(let date):
            String(localized: "Прокси давно не проверялся: последний раз \(ProfileHealth.ago(date))")
        case .proxyPlaceUnknown:
            String(localized: "Страну прокси определить не удалось — устройство сверить не с чем")
        case .timezoneMismatch(let device, let proxy):
            String(localized: "Часовой пояс \(device) не как у прокси (\(proxy))")
        case .placeMismatch:
            String(localized: "Место устройства не как у прокси")
        case .languageMismatch(let language, let country):
            String(localized: "Язык \(language) необычен для страны прокси (\(country))")
        case .foreignTimezone(let tz):
            String(localized: "Прокси нет, а часовой пояс чужой: \(tz)")
        case .proxyMoved(let from, let to):
            String(localized: "Прокси сменил страну: \(from) → \(to)")
        case .proxyUnpaid(let day, let over):
            over ? String(localized: "Оплата прокси кончилась \(day.shown)") : String(localized: "Прокси оплачен до \(day.shown)")
        case .login(let warning):
            warning.text
        }
    }
}

extension ProfileHealth.Level {
    /// Что значит цвет — первой строкой подсказки и для чтения с экрана.
    var title: String {
        switch self {
        case .ok: String(localized: "Всё в порядке")
        case .warn: String(localized: "Стоит проверить")
        case .bad: String(localized: "Не сможет работать")
        }
    }
}

extension ProfileHealth {
    /// Подсказка светофора: что значит цвет и причины столбиком.
    var help: String {
        guard !findings.isEmpty else { return level.title }
        return ([level.title + ":"] + issues.map { "• " + $0.text }).joined(separator: "\n")
    }

    /// Одной строкой — для чтения с экрана.
    var spoken: String {
        guard !findings.isEmpty else { return level.title }
        return level.title + ": " + issues.map(\.text).joined(separator: "; ")
    }
}

// MARK: - Счёт по всем профилям

/// Здоровье профилей без лишней работы.
///
/// - Один проход на всех: таблица, число «Требует внимания» в боковом меню, свои списки, точка на плашке окна берут
///   здоровье профиля из одной памяти (`stored`). Она жива, пока профили и прокси не менялись (`ProfileStore.version`,
///   `ProxyStore.version`) и не прошло `recountEvery`: правила для профиля считаются один раз, а не по разу на каждого,
///   кто спросил.
/// - Итог проверки прокси меняет здоровье только профилей этого прокси: остальное посчитанное остаётся
///   (`ProxyStore.checkedOnly`). На 5000 профилей полный пересчёт — 17 мс на каждый итог, частичный — доли миллисекунды.
/// - Устройство профиля разбирается из JSON один раз и помнится, пока строка не сменилась. Разбор идёт заранее и не
///   на главном потоке (`prewarm`): при запуске и когда появляются новые профили. Кого заранее разобрать не успели —
///   разбирается на месте.
@MainActor
final class ProfileHealthBook {
    static let shared = ProfileHealthBook()

    private var configs: [UUID: (json: String, config: FingerprintConfig?)] = [:]
    /// Сколько раз устройство разбиралось из JSON на главном потоке (для тестов: повторный проход по тем же профилям
    /// ничего не разбирает).
    private(set) var decodes = 0
    /// Сколько устройств разобрано заранее, не на главном потоке (для тестов).
    private(set) var warmed = 0
    /// Сколько раз считались правила для профиля из хранилища (для тестов: таблица и счётчик — один проход на двоих).
    private(set) var evaluations = 0
    /// Сколько раз посчитанное пережило итог проверки прокси: забыты только профили этого прокси (для тестов).
    private(set) var partialPasses = 0
    private var observers: [NSObjectProtocol] = []
    /// Число в боковом меню пересчитывается и без смены данных — «давно не проверялся» наступает со временем.
    static let recountEvery: TimeInterval = 600
    /// Часы. Подменяются в тестах.
    var now: () -> Date = { Date() }

    /// Посчитанное для нынешнего состояния профилей и прокси.
    private struct Pass {
        var profilesStore: ObjectIdentifier
        var profiles: Int
        var proxiesStore: ObjectIdentifier
        var proxies: Int
        var at: Date
        /// Часовой пояс этого Mac: читается один раз на проход, а не на каждый профиль.
        var macTimezone: String
        /// Прокси, о которых есть заметки (`ProxyNotes`), — остальных о них не спрашиваем.
        var noted: Set<UUID>
        var byID: [UUID: ProfileHealth] = [:]
        var attention: Int?
        /// У каких профилей из `byID` какой прокси: итог проверки прокси забывает только их.
        var users: [UUID: [UUID]] = [:]
        /// Профили, забытые после итога проверки и уже вычтенные из `attention`: число досчитывается по ним.
        var recheck = Set<UUID>()
    }
    private var pass: Pass?

    private init() {
        let nc = NotificationCenter.default
        // Новые и изменённые профили: устройство разбирается заранее, не на главном потоке.
        observers.append(nc.addObserver(forName: .kabanProfilesChanged, object: nil, queue: .main) { [weak self] note in
            let ids = note.userInfo?[ProfileStore.changedIDsKey] as? Set<UUID>
            MainActor.assumeIsolated { self?.prewarm(ids) }
        })
        // Mac сменил часовой пояс — «пояс не как у этого Mac» считается заново.
        observers.append(nc.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pass = nil }
        })
    }

    // MARK: Устройство профиля

    /// Устройство профиля (разбор JSON помнится по профилю).
    func config(_ p: Profile) -> FingerprintConfig? {
        if let c = configs[p.id], c.json == p.fingerprintJSON { return c.config }
        let c = FingerprintConfig.decode(p.fingerprintJSON)
        decodes += 1
        configs[p.id] = (p.fingerprintJSON, c)
        return c
    }

    /// Меньше стольких устройств заранее не разбираем: на месте это быстрее, чем уйти с главного потока и вернуться.
    static let prewarmFrom = 24
    private var warming = false
    private var warmAgain = false

    /// Разобрать устройства профилей заранее, не на главном потоке. `ids` — какие профили менялись (nil — любые).
    /// Зовётся при запуске программы и на «профили изменились»; на главном потоке — только сбор строк и приём итога.
    func prewarm(_ ids: Set<UUID>? = nil) {
        if let ids, ids.count < Self.prewarmFrom { return }
        guard !warming else { warmAgain = true; return }
        let store = BrowserApp.shared.profiles, proxies = BrowserApp.shared.proxies
        var todo: [(id: UUID, json: String)] = []
        // Только устройства, которые нужны правилам светофора (`needsConfig`): у профиля с неотвечающим или
        // непроверенным прокси устройство не разбирается и памяти не занимает; прокси ответит — разберётся на месте.
        func take(_ p: Profile) {
            guard ProfileHealth.needsConfig(p, proxy: proxies.proxy(p.proxyID)), configs[p.id]?.json != p.fingerprintJSON else { return }
            todo.append((p.id, p.fingerprintJSON))
        }
        if let ids { for id in ids { if let p = store.profile(id) { take(p) } } } else { store.profiles.forEach(take) }
        guard todo.count >= Self.prewarmFrom else { return }
        warming = true
        let work = todo
        Task.detached(priority: .userInitiated) {
            let done = work.map { (id: $0.id, json: $0.json, config: FingerprintConfig.decode($0.json)) }
            await MainActor.run { ProfileHealthBook.shared.absorb(done) }
        }
    }

    private func absorb(_ done: [(id: UUID, json: String, config: FingerprintConfig?)]) {
        for d in done where configs[d.id]?.json != d.json {
            // Пока разбирали, устройство профиля могло смениться — тогда итог уже не про него.
            guard BrowserApp.shared.profiles.profile(d.id)?.fingerprintJSON == d.json else { continue }
            configs[d.id] = (d.json, d.config)
            warmed += 1
        }
        warming = false
        if warmAgain { warmAgain = false; prewarm() }
    }

    /// Идёт ли разбор заранее (тесты ждут его конца).
    var isWarming: Bool { warming }

    /// Забыть разобранные устройства (для тестов разбора заранее).
    func forgetConfigs() { configs = [:]; pass = nil }

    // MARK: Здоровье

    /// Здоровье по готовым записям профиля и прокси — без общей памяти (записи могут быть не из хранилища).
    func health(_ p: Profile, proxy: ProxyRecord?, now: Date) -> ProfileHealth {
        guard p.state == .active else { return .ok }
        return ProfileHealth.evaluate(p, config: ProfileHealth.needsConfig(p, proxy: proxy) ? config(p) : nil, proxy: proxy, now: now)
    }

    /// Проход по нынешнему состоянию хранилищ: прежний годится, пока профили и прокси те же и не вышел срок.
    private func open(_ now: Date) {
        let app = BrowserApp.shared
        let ps = ObjectIdentifier(app.profiles), xs = ObjectIdentifier(app.proxies)
        if let m = pass, m.profilesStore == ps, m.profiles == app.profiles.version, m.proxiesStore == xs,
           now >= m.at, now.timeIntervalSince(m.at) < Self.recountEvery {
            if m.proxies == app.proxies.version { return }
            // С прошлого раза были только итоги проверки: забыть профили этих прокси, остальное годится.
            if let checked = app.proxies.checkedOnly(since: m.proxies) { forget(usersOf: checked, proxies: app.proxies.version); return }
        }
        pass = Pass(profilesStore: ps, profiles: app.profiles.version, proxiesStore: xs, proxies: app.proxies.version,
                    at: now, macTimezone: TimeZone.current.identifier, noted: ProxyNotes.noted())
        if configs.count > app.profiles.profiles.count * 2 + 64 {   // удалённые профили не копятся
            let alive = Set(app.profiles.profiles.map(\.id))
            configs = configs.filter { alive.contains($0.key) }
        }
    }

    /// Итог проверки пришёл по этим прокси: посчитанное для их профилей забыть, число «Требует внимания» поправить.
    private func forget(usersOf checked: Set<UUID>, proxies version: Int) {
        guard var m = pass else { return }
        pass = nil   // словари правятся на месте, без копии на 5000 записей
        m.proxies = version
        for x in checked {
            for id in m.users.removeValue(forKey: x) ?? [] {
                guard let old = m.byID.removeValue(forKey: id) else { continue }
                // Из числа профиль вычитается один раз, даже если до нового счёта его прокси проверят дважды.
                if m.attention != nil, m.recheck.insert(id).inserted, old.needsAttention { m.attention? -= 1 }
            }
        }
        pass = m
        partialPasses += 1
    }

    /// Здоровье профиля из хранилища (`p` и `proxy` — нынешние записи хранилищ). Считается один раз на проход:
    /// таблица, счётчик бокового меню, свои списки и плашка окна получают одно и то же, не пересчитывая.
    func stored(_ p: Profile, proxy: ProxyRecord?, now: Date) -> ProfileHealth {
        guard p.state == .active else { return .ok }
        open(now)
        if let h = pass?.byID[p.id] { return h }
        let noted = proxy.flatMap { pass?.noted.contains($0.id) == true ? $0.id : nil }
        let h = ProfileHealth.evaluate(p, config: ProfileHealth.needsConfig(p, proxy: proxy) ? config(p) : nil, proxy: proxy, now: now,
                                       macTimezone: pass?.macTimezone ?? TimeZone.current.identifier,
                                       moved: noted.flatMap { ProxyNotes.pendingMove($0, profile: p.id) }, due: noted.flatMap(ProxyNotes.due),
                                       logins: LoginTerms.warnings(of: p.id, now: now))
        evaluations += 1
        pass?.byID[p.id] = h
        if let x = proxy?.id { pass?.users[x, default: []].append(p.id) }
        return h
    }

    /// Здоровье профиля по его номеру (для действий над строкой, условия фильтра, плашки окна).
    func health(of id: UUID) -> ProfileHealth {
        let app = BrowserApp.shared
        guard let p = app.profiles.profile(id) else { return .ok }
        return stored(p, proxy: app.proxies.proxy(p.proxyID), now: now())
    }

    /// Сколько обычных (не в архиве) профилей требуют внимания.
    var attentionCount: Int {
        let t = now()
        open(t)
        let app = BrowserApp.shared
        if var n = pass?.attention {
            // После итога проверки досчитать только профили проверенных прокси.
            guard let again = pass?.recheck, !again.isEmpty else { return n }
            pass?.recheck = []
            for id in again {
                guard let p = app.profiles.profile(id), p.state == .active else { continue }
                if stored(p, proxy: app.proxies.proxy(p.proxyID), now: t).needsAttention { n += 1 }
            }
            pass?.attention = n
            return n
        }
        var n = 0
        for p in app.profiles.profiles where p.state == .active {
            if stored(p, proxy: app.proxies.proxy(p.proxyID), now: t).needsAttention { n += 1 }
        }
        pass?.attention = n
        return n
    }

    /// Забыть посчитанное (тесты подменяют часы).
    func invalidate() { pass = nil }
}
