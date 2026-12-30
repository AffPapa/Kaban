// Профиль: имя, цвет, состояние, настройки защиты. Хранит `ProfileStore`.
import Foundation

enum ProfileState: String, Codable, Sendable { case active, archived, pendingDeletion }

enum ProfileColor: String, CaseIterable, Codable, Sendable {
    case blue, green, orange, red, purple, pink, teal, gray, yellow, brown
    var title: String {
        switch self {
        case .blue: String(localized: "Синий"); case .green: String(localized: "Зелёный"); case .orange: String(localized: "Оранжевый"); case .red: String(localized: "Красный")
        case .purple: String(localized: "Фиолетовый"); case .pink: String(localized: "Розовый"); case .teal: String(localized: "Бирюзовый"); case .gray: String(localized: "Серый")
        case .yellow: String(localized: "Жёлтый"); case .brown: String(localized: "Коричневый")
        }
    }
}

/// Защита от утечек мимо прокси (план 5.4). Включается сама, когда у профиля есть прокси.
struct LeakSettings: Codable, Equatable, Sendable {
    var stripDNSPrefetch = true
    var blockWebTransport = true
    var blockWebAuthn = true
    var blockWebRTC = true
    var auto = true   // включать только когда есть прокси
}

/// Режим сети профиля (столбец `profiles.net_mode`, Р6 п. 3.5).
/// `proxy` — только через прокси: без рабочего прокси профиль в сеть не ходит (и не открывается).
/// `direct` — прямой выход разрешён: владелец сам выбрал «Без прокси» или создал профиль без прокси.
enum ProfileNetMode: String, Codable, Sendable { case proxy, direct }

/// Что автоматам разрешено делать с этим профилем самим (столбец `profiles.auto_off` — биты ВЫКЛЮЧЕННЫХ автоматов).
/// По умолчанию разрешено всё: 0 в базе. Отдельного вида в интерфейсе нет — это запас «этот профиль не трогать».
struct ProfileAutomation: Equatable, Codable, Sendable {
    /// «Маскировка сама»: подстройка пояса, места и языка под прокси.
    var device = true
    /// «Прогрев сам».
    var warm = true
    /// «Обслуживание само» (то, что относится к одному профилю).
    var upkeep = true

    static let all = ProfileAutomation()

    /// Число для базы и файла профиля: бит 1 — маскировка выключена, 2 — прогрев, 4 — обслуживание. Чужие биты не читаются.
    var offMask: Int { (device ? 0 : 1) | (warm ? 0 : 2) | (upkeep ? 0 : 4) }

    init() {}
    init(offMask: Int) {
        device = offMask & 1 == 0
        warm = offMask & 2 == 0
        upkeep = offMask & 4 == 0
    }
}

struct Profile: Identifiable, Equatable, Sendable {
    var id: UUID
    var storeUUID: UUID
    var name: String
    var color: ProfileColor = .blue
    var icon: String = "🐗"
    var groupID: UUID?
    /// Этап профиля — строкой (название из `ProfileStages`), как в версии 1.0.
    var status: String = ""
    /// Этап «Прогрев» поставил сам Kaban (снимет его сам же, когда прогрев кончится). Сменили этап руками — false.
    var stageAuto = false
    var state: ProfileState = .active
    var deletionStep: Int = 0
    /// Назначили прокси (любым путём) — профиль становится «только через прокси». Обратно — только явной записью
    /// `netMode = .direct` ПОСЛЕ снятия прокси. То же правило держит база (триггеры `profiles_net_mode_*`).
    var proxyID: UUID? { didSet { if proxyID != nil { netMode = .proxy } } }
    /// Режим сети. У профиля с прокси всегда `.proxy`; у профиля без прокси `.proxy` значит «прокси сняли не руками
    /// владельца (удалили) — прямой выход запрещён».
    var netMode: ProfileNetMode = .direct { didSet { if proxyID != nil, netMode != .proxy { netMode = .proxy } } }
    /// Прямой выход запрещён: есть прокси или режим «только через прокси».
    var proxyOnly: Bool { proxyID != nil || netMode == .proxy }
    /// Что автоматам разрешено делать с профилем самим.
    var automation = ProfileAutomation.all
    var fingerprintJSON: String = ""
    var leak = LeakSettings()
    var startURL: String = ""
    var note: String = ""
    var sharedBookmarks = false
    var sortOrder = 0
    var createdAt = Date()
    var lastOpenedAt: Date?
    /// Закреплён наверху таблицы профилей.
    var pinned = false

    init(name: String, id: UUID = UUID(), storeUUID: UUID = UUID()) {
        self.id = id
        self.storeUUID = storeUUID
        self.name = name
    }
}

/// Готовые значения статуса профиля. В базе статус — строка (как раньше): пишется название на языке интерфейса,
/// узнаётся по русскому и английскому названию и по ключу. Любая другая строка — «свой» статус.
enum ProfileStatusPreset: String, CaseIterable, Identifiable, Sendable {
    case new, warming, working, banned, paused
    var id: String { rawValue }

    var title: String {
        switch self {
        case .new: String(localized: "Новый")
        case .warming: String(localized: "Прогрев")
        case .working: String(localized: "Рабочий")
        case .banned: String(localized: "Бан")
        case .paused: String(localized: "Пауза")
        }
    }

    /// Названия, по которым узнаём значение (в том числе старые записи «прогрев», «рабочий», «бан»).
    var aliases: [String] {
        switch self {
        case .new: ["новый", "new"]
        case .warming: ["прогрев", "прогреваю", "warming", "warm up", "warm-up"]
        case .working: ["рабочий", "работает", "working", "active"]
        case .banned: ["бан", "забанен", "banned", "ban"]
        case .paused: ["пауза", "paused", "pause"]
        }
    }

    /// Цвет плашки (имя цвета палитры профилей).
    var color: ProfileColor {
        switch self {
        case .new: .blue
        case .warming: .orange
        case .working: .green
        case .banned: .red
        case .paused: .gray
        }
    }

    /// Готовое значение по строке из базы; `nil` — пусто или свой этап.
    static func match(_ status: String) -> ProfileStatusPreset? { ProfileStages.book.stage(status)?.key }

    /// Что показать в таблице: нынешнее название этапа (его могли переименовать) или текст как есть.
    static func display(_ status: String) -> String { ProfileStages.display(status) }
}

/// Частные (приватные) окна: временное хранилище, ничего не пишется.
enum ProfileRef: Hashable, Sendable {
    case persistent(UUID)
    case privateSession(UUID)
    /// Рабочий чат в пульте (`WorkChat`), а не профиль: в истории, паролях, прогреве и счётчиках его нет.
    case workChat(UUID)

    var profileID: UUID? { if case .persistent(let id) = self { return id }; return nil }
    var isPrivate: Bool { if case .privateSession = self { return true }; return false }
    var workChatID: UUID? { if case .workChat(let id) = self { return id }; return nil }
}
