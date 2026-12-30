// Шаблон профиля: какие настройки и какой прокси получит новый профиль.
import Foundation

/// Какой прокси дать профилю, созданному из шаблона. Конкретный прокси в шаблон не входит:
/// один прокси нельзя давать двум профилям, поэтому шаблон хранит только правило выбора.
enum TemplateProxyPolicy: Equatable, Hashable, Sendable {
    /// Без прокси.
    case none
    /// Любой свободный (ни у кого не стоит) рабочий (проверка прошла) прокси.
    case freeWorking
    /// Свободный рабочий прокси из страны с этим кодом (DE, US…).
    case country(String)

    var title: String {
        switch self {
        case .none: String(localized: "Без прокси")
        case .freeWorking: String(localized: "Свободный рабочий прокси")
        case .country(let code): String(localized: "Свободный рабочий прокси из страны: \(TemplateProxyPolicy.countryName(code))")
        }
    }

    /// Короткое название для списков («🇩🇪 Германия»).
    var shortTitle: String {
        switch self {
        case .none: String(localized: "Без прокси")
        case .freeWorking: String(localized: "Свободный рабочий")
        case .country(let code): "\(TemplateProxyPolicy.flag(code)) \(TemplateProxyPolicy.countryName(code))"
        }
    }

    static func countryName(_ code: String) -> String {
        var r = ProxyRecord(); r.lastCountryCode = code.uppercased()
        let n = r.countryName
        return n.isEmpty ? code.uppercased() : n
    }

    static func flag(_ code: String) -> String {
        var r = ProxyRecord(); r.lastCountryCode = code
        return r.flag
    }

    /// Подходит ли прокси под правило (только свободные и рабочие).
    func accepts(_ px: ProxyRecord, usage: Int) -> Bool {
        guard usage == 0, px.lastStatus == "ok" else { return false }
        switch self {
        case .none: return false
        case .freeWorking: return true
        case .country(let code): return px.lastCountryCode.caseInsensitiveCompare(code) == .orderedSame
        }
    }

    /// Прокси для `count` новых профилей: каждому свой, свободный и рабочий, в порядке списка прокси.
    /// Не хватило — остальным `nil` (без прокси): делить прокси между профилями шаблон не будет.
    static func pick(_ policy: TemplateProxyPolicy, count: Int, proxies: [ProxyRecord], usage: [UUID: Int]) -> [UUID?] {
        guard count > 0 else { return [] }
        guard policy != .none else { return Array(repeating: nil, count: count) }
        let fit = proxies.filter { policy.accepts($0, usage: usage[$0.id] ?? 0) }.map(\.id)
        return (0..<count).map { $0 < fit.count ? fit[$0] : nil }
    }

    /// Правило «как у этого профиля»: прокси со страной → та же страна, без страны → любой свободный, нет прокси → без прокси.
    static func like(_ px: ProxyRecord?) -> TemplateProxyPolicy {
        guard let px else { return .none }
        return px.lastCountryCode.count == 2 ? .country(px.lastCountryCode.uppercased()) : .freeWorking
    }
}

/// Что входит в шаблон. Хранится JSON-ом в profile_templates.settings_json.
/// НЕ входят: хранилище (куки, входы), пароли, конкретный прокси, зерно шума отпечатка.
struct TemplateSettings: Equatable, Sendable {
    var color: ProfileColor = .blue
    var icon = "🐗"
    var groupID: UUID?
    var tags: [String] = []
    var status = ""
    var note = ""
    var startURL = ""
    var sharedBookmarks = false
    /// «Не загружать картинки и видео» (`TrafficSaver`) — новым профилям по этому шаблону.
    var saveTraffic = false
    /// Сайты профиля (`ProfileSites`): откроются при первом запуске и останутся закреплёнными.
    var sites: [String] = []
    var leak = LeakSettings()
    /// Режим и параметры отпечатка; зерно всегда 0 (у каждого нового профиля своё). nil — отпечаток по умолчанию.
    var fingerprint: FingerprintConfig?
    /// Каждому новому профилю — своя модель Mac (из нового зерна). Иначе модель и экран как в шаблоне.
    var newDevice = true
    var proxy: TemplateProxyPolicy = .none
}

extension TemplateSettings: Codable {
    private enum K: String, CodingKey {
        case color, icon, groupID, tags, status, note, startURL, sharedBookmarks, leak, fingerprint, newDevice, proxyMode, proxyCountry, saveTraffic, sites
    }

    /// Читаем бережно: чего нет в JSON (старый шаблон, чужая правка) — берём по умолчанию, а не теряем весь шаблон.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        color = (try? c.decodeIfPresent(ProfileColor.self, forKey: .color)) ?? .blue
        icon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? "🐗"
        groupID = (try? c.decodeIfPresent(UUID.self, forKey: .groupID)) ?? nil
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        startURL = (try? c.decodeIfPresent(String.self, forKey: .startURL)) ?? ""
        sharedBookmarks = (try? c.decodeIfPresent(Bool.self, forKey: .sharedBookmarks)) ?? false
        saveTraffic = (try? c.decodeIfPresent(Bool.self, forKey: .saveTraffic)) ?? false
        sites = ProfileSites.parse(((try? c.decodeIfPresent([String].self, forKey: .sites)) ?? []).joined(separator: " ")).urls
        leak = (try? c.decodeIfPresent(LeakSettings.self, forKey: .leak)) ?? LeakSettings()
        fingerprint = (try? c.decodeIfPresent(FingerprintConfig.self, forKey: .fingerprint)) ?? nil
        fingerprint?.seed = 0
        newDevice = (try? c.decodeIfPresent(Bool.self, forKey: .newDevice)) ?? true
        let mode = (try? c.decodeIfPresent(String.self, forKey: .proxyMode)) ?? "none"
        let country = ((try? c.decodeIfPresent(String.self, forKey: .proxyCountry)) ?? "").uppercased()
        switch mode {
        case "free": proxy = .freeWorking
        case "country": proxy = country.count == 2 ? .country(country) : .freeWorking
        case "none": proxy = .none
        default: proxy = .freeWorking   // незнакомое правило — прокси нужен, а не «напрямую»
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(color, forKey: .color)
        try c.encode(icon, forKey: .icon)
        try c.encodeIfPresent(groupID, forKey: .groupID)
        try c.encode(tags, forKey: .tags)
        try c.encode(status, forKey: .status)
        try c.encode(note, forKey: .note)
        try c.encode(startURL, forKey: .startURL)
        try c.encode(sharedBookmarks, forKey: .sharedBookmarks)
        if saveTraffic { try c.encode(true, forKey: .saveTraffic) }   // выключено — ключа нет: старые шаблоны не меняются
        if !sites.isEmpty { try c.encode(sites, forKey: .sites) }
        try c.encode(leak, forKey: .leak)
        var fp = fingerprint
        fp?.seed = 0
        try c.encodeIfPresent(fp, forKey: .fingerprint)
        try c.encode(newDevice, forKey: .newDevice)
        switch proxy {
        case .none: try c.encode("none", forKey: .proxyMode)
        case .freeWorking: try c.encode("free", forKey: .proxyMode)
        case .country(let code):
            try c.encode("country", forKey: .proxyMode)
            try c.encode(code, forKey: .proxyCountry)
        }
    }

    var json: String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func decode(_ json: String) -> TemplateSettings {
        (try? JSONDecoder().decode(TemplateSettings.self, from: Data(json.utf8))) ?? TemplateSettings()
    }
}

struct ProfileTemplate: Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var settings = TemplateSettings()
    var isDefault = false
    var sortOrder = 0
    var createdAt = Date()
}

/// Чистая логика шаблонов: снять шаблон с профиля и собрать по шаблону новый профиль.
enum ProfileTemplateLogic {
    /// Снять настройки с профиля. Прокси — правилом «как у этого профиля»; куки и пароли не берутся.
    /// Часовой пояс и место пришли от прокси профиля — их не переносим: новому профилю их даст его прокси.
    static func capture(_ p: Profile, tags: [String], proxy: ProxyRecord?) -> TemplateSettings {
        var s = TemplateSettings()
        s.color = p.color
        s.icon = p.icon
        s.groupID = p.groupID
        s.tags = tags
        s.status = p.ownStage   // «Прогрев», поставленный самим прогревом, временный: копии и шаблону он не достаётся
        s.note = LegacyAccountsMigration.noteWithoutBlocks(p.note)   // аккаунты профиля в шаблон и чистую копию не идут
        s.startURL = p.startURL
        s.sharedBookmarks = p.sharedBookmarks
        s.leak = p.leak
        var fp = FingerprintConfig.decode(p.fingerprintJSON) ?? { var c = FingerprintConfig(); c.mode = .real; return c }()
        fp.seed = 0
        if p.proxyID != nil {
            fp.timezone = ""
            fp.geoLat = nil
            fp.geoLon = nil
        }
        s.fingerprint = fp
        s.newDevice = fp.mode == .protect
        // Прокси удалён, а напрямую профилю нельзя — новому нужен любой свободный, а не «без прокси».
        s.proxy = p.proxyOnly && proxy == nil ? .freeWorking : TemplateProxyPolicy.like(proxy)
        return s
    }

    /// Модель Mac, которую редактор шаблона показывает, пока отпечаток в шаблоне не трогали.
    static var shownDevice: FingerprintConfig { FingerprintGenerator.make(seed: 1) }

    /// Отпечаток нового профиля по шаблону: новое зерно всегда, при `newDevice` — и новая модель Mac.
    static func fingerprintJSON(_ s: TemplateSettings, seed: UInt32, proxy: ProxyRecord?) -> String {
        // Отпечаток в шаблоне не трогали: при «своя модель каждому» — случайный, иначе та модель, что показана в редакторе.
        guard var c = s.fingerprint ?? (s.newDevice ? nil : shownDevice) else { return FingerprintGenerator.make(seed: seed, proxy: proxy).json }
        c.seed = seed
        if c.isActive, s.newDevice {
            let m = FingerprintGenerator.make(seed: seed)
            c.apply(model: MacModel.find(m.modelID) ?? MacModel.table[0])
        }
        if let proxy, proxy.lastStatus == "ok" { FingerprintGenerator.fit(&c, to: proxy, language: false) }
        return c.json
    }

    /// Новый профиль по шаблону (не сохраняется): своё хранилище, свой UUID, свой отпечаток.
    /// `closed` — прокси профилю нужен, а его нет (свободного не нашлось, выбранный удалили): напрямую такой профиль не ходит.
    static func makeProfile(name: String, settings s: TemplateSettings, proxy: ProxyRecord?, closed: Bool = false, sortOrder: Int,
                            seed: UInt32 = FingerprintGenerator.randomSeed()) -> Profile {
        var p = Profile(name: name)
        p.color = s.color
        p.icon = s.icon.isEmpty ? "🐗" : s.icon
        p.groupID = s.groupID
        p.status = ProfileStages.display(s.status)   // этап переименовали после сохранения шаблона — пишется нынешнее название
        p.note = s.note
        p.startURL = s.startURL
        p.sharedBookmarks = s.sharedBookmarks
        p.leak = s.leak
        p.proxyID = proxy?.id
        if closed { p.netMode = .proxy }
        p.sortOrder = sortOrder
        p.fingerprintJSON = fingerprintJSON(s, seed: seed, proxy: proxy)
        return p
    }
}
