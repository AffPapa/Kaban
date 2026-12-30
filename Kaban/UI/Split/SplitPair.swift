// Две страницы рядом: какая пара, доли ширины, память о паре.
import Foundation

/// Сторона половины окна.
enum SplitSide: String, Codable, Sendable {
    case leading, trailing
    var other: SplitSide { self == .leading ? .trailing : .leading }
}

/// Две вкладки одного окна рядом. Вкладки названы номерами: порядок и закрепление в полосе половин не касаются.
struct SplitPair: Equatable {
    var leading: UUID
    var trailing: UUID
    /// Доля левой половины, пока ни одна не узкая.
    var fraction = SplitMetrics.evenFraction
    /// Половина узкой колонкой (мессенджер) и её ширина.
    var narrow: SplitSide?
    var narrowWidth = SplitMetrics.narrowDefault

    subscript(side: SplitSide) -> UUID {
        get { side == .leading ? leading : trailing }
        set { if side == .leading { leading = newValue } else { trailing = newValue } }
    }

    func side(of id: UUID) -> SplitSide? { id == leading ? .leading : id == trailing ? .trailing : nil }

    /// Половины поменялись местами: ширина каждой страницы остаётся прежней.
    var swapped: SplitPair {
        SplitPair(leading: trailing, trailing: leading, fraction: 1 - fraction, narrow: narrow?.other, narrowWidth: narrowWidth)
    }
}

/// Размеры двух половин.
enum SplitMetrics {
    static let evenFraction: Double = 0.5
    static let fractionRange: ClosedRange<Double> = 0.2...0.8
    static let narrowRange: ClosedRange<Double> = 320...420
    static let narrowDefault: Double = 360
    /// Уже этого половина не становится, пока окну хватает места.
    static let minHalf: CGFloat = 280
    /// Рядом с узкой колонкой странице остаётся не меньше (в самом узком окне уступает колонка).
    static let minBesideNarrow: CGFloat = 240
    static let headerHeight: CGFloat = 28
    static let dividerWidth: CGFloat = 7

    static func clamp(_ v: Double, _ r: ClosedRange<Double>, or fallback: Double) -> Double {
        v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
    }
}

/// Половины в снимке окна: вкладки названы местами в снимке, потому что номера вкладок при восстановлении новые.
struct SplitSnapshot: Codable, Equatable {
    var leading: Int
    var trailing: Int
    var fraction: Double
    var narrow: SplitSide?
    var narrowWidth: Double

    init(leading: Int, trailing: Int, fraction: Double = SplitMetrics.evenFraction, narrow: SplitSide? = nil, narrowWidth: Double = SplitMetrics.narrowDefault) {
        self.leading = leading; self.trailing = trailing
        self.fraction = SplitMetrics.clamp(fraction, SplitMetrics.fractionRange, or: SplitMetrics.evenFraction)
        self.narrow = narrow
        self.narrowWidth = SplitMetrics.clamp(narrowWidth, SplitMetrics.narrowRange, or: SplitMetrics.narrowDefault)
    }

    /// Непонятные и лишние поля не мешают: без мест вкладок записи нет, остальное — по умолчанию.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(leading: try c.decode(Int.self, forKey: .leading), trailing: try c.decode(Int.self, forKey: .trailing),
                  fraction: (try? c.decode(Double.self, forKey: .fraction)) ?? SplitMetrics.evenFraction,
                  narrow: try? c.decode(SplitSide.self, forKey: .narrow),
                  narrowWidth: (try? c.decode(Double.self, forKey: .narrowWidth)) ?? SplitMetrics.narrowDefault)
    }
}

/// Половины сохранённых окон: одна запись таблицы `settings` (`session.split`) — «номер строки окна → половины».
/// Схему базы не меняет; записи без своей строки окна убираются при каждом сохранении сеанса и при удалении профиля.
@MainActor
enum SplitMemory {
    static let key = "session.split"

    /// Последний разбор: возврат сотни окон спрашивал запись сотню раз и каждый раз разбирал её целиком.
    /// Ключ — сам текст записи: сохранение, очистка и замена базы меняют текст, и разбор повторяется.
    private static var parsed: (text: String, value: [String: SplitSnapshot])?
    /// Сколько раз запись разбиралась (для проверок).
    private(set) static var parseCount = 0

    static func all() -> [String: SplitSnapshot] {
        guard let text = BrowserApp.shared.database.setting(key) else { parsed = nil; return [:] }
        if let parsed, parsed.text == text { return parsed.value }
        guard let raw = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return [:] }
        parseCount += 1
        // Каждая запись читается отдельно: испорченная одна не теряет остальные.
        let value: [String: SplitSnapshot] = raw.compactMapValues { v in
            guard JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? JSONDecoder().decode(SplitSnapshot.self, from: d)
        }
        parsed = (text, value)
        return value
    }

    static func of(window id: String) -> SplitSnapshot? { all()[id] }

    /// Записать половины только что сохранённых окон; из прежних остаются только те, чьи окна ещё в базе (отложенные).
    static func save(_ fresh: [String: SplitSnapshot]) {
        store(alive(all()).merging(fresh) { _, new in new })
    }

    /// Окна удалили вместе с профилем — их записи больше не нужны.
    static func prune() { store(alive(all())) }

    private static func alive(_ d: [String: SplitSnapshot]) -> [String: SplitSnapshot] {
        guard !d.isEmpty, let rows = try? BrowserApp.shared.database.db.query("SELECT id FROM windows") else { return d }
        let ids = Set(rows.map { $0.string("id") })
        return d.filter { ids.contains($0.key) }
    }

    private static func store(_ d: [String: SplitSnapshot]) { BrowserApp.shared.database.setJSON(key, d.isEmpty ? nil : d) }
}
