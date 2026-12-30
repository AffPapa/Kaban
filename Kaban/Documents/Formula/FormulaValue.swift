import Foundation

/// Внутренние значения расчёта формул. Снаружи — только `DocValue`.

/// Ошибки, как их пишет Excel. `circle` — наша: в Excel круговая ссылка даёт окно с предупреждением и ноль.
enum FErr: String, Sendable, CaseIterable {
    case null = "#NULL!", div0 = "#DIV/0!", value = "#VALUE!", ref = "#REF!", name = "#NAME?", num = "#NUM!", na = "#N/A"
    case spill = "#SPILL!", calc = "#CALC!", circle = "#CIRC!"
}

/// Прямоугольник ячеек с нуля, границы включительно; `sheet` — номер листа в книге.
struct FRect: Hashable, Sendable {
    var sheet: Int32
    var r1: Int32, c1: Int32, r2: Int32, c2: Int32
    static let maxRow: Int32 = 1_048_575
    static let maxColumn: Int32 = 16_383
    /// Диапазон сумм СУММЕСЛИ и СРЗНАЧЕСЛИ: от своего начала, размером с диапазон условия `like`.
    /// Одно правило и для расчёта, и для зависимостей формулы.
    func stretched(like r: FRect) -> FRect {
        FRect(sheet: sheet, r1: r1, c1: c1, r2: min(FRect.maxRow, r1 + r.r2 - r.r1), c2: min(FRect.maxColumn, c1 + r.c2 - r.c1))
    }
    var rows: Int { Int(r2 - r1) + 1 }
    var columns: Int { Int(c2 - c1) + 1 }
    var isCell: Bool { r1 == r2 && c1 == c2 }
}

/// Готовый прямоугольник значений: массив в фигурных скобках или итог действия над диапазонами.
struct FMatrix: Sendable {
    var rows: Int
    var columns: Int
    var values: [FVal]
    init(rows: Int, columns: Int, values: [FVal]) { self.rows = rows; self.columns = columns; self.values = values }
    subscript(_ r: Int, _ c: Int) -> FVal { values[r * columns + c] }
}

indirect enum FBox: Sendable { case matrix(FMatrix) }

enum FVal: Sendable {
    case empty
    case number(Double)
    case text(String)
    case bool(Bool)
    case error(FErr)
    case range(FRect)
    case array(FBox)

    init(_ v: DocValue) {
        switch v {
        case .empty: self = .empty
        case .number(let n): self = .number(n)
        case .text(let t): self = .text(t)
        case .bool(let b): self = .bool(b)
        case .error(let e): self = .error(FErr(rawValue: e) ?? .value)
        }
    }

    static func matrix(_ m: FMatrix) -> FVal { .array(.matrix(m)) }

    /// Число, если оно конечное; иначе `#NUM!`.
    static func finite(_ n: Double) -> FVal { n.isFinite ? .number(n) : .error(.num) }

    var error: FErr? { if case .error(let e) = self { return e }; return nil }
    var isEmpty: Bool { if case .empty = self { return true }; return false }

    /// Что ложится в ячейку. Ссылка на пустую ячейку показывает ноль, как в Excel.
    var stored: DocValue {
        switch self {
        case .empty: return .number(0)
        case .number(let n): return n.isFinite ? .number(n == 0 ? 0 : n) : .error(FErr.num.rawValue)
        case .text(let t): return .text(t)
        case .bool(let b): return .bool(b)
        case .error(let e): return .error(e.rawValue)
        case .range, .array: return .error(FErr.value.rawValue)
        }
    }
}

/// Сравнение и округление с оглядкой на то, что Excel держит 15 значащих цифр.
enum FMath {
    /// Сложение: почти полный взаимный зачёт даёт ноль (0,5 − 0,4 − 0,1 = 0, а не −2,8E−17).
    static func add(_ a: Double, _ b: Double) -> Double {
        let s = a + b
        if s != 0, abs(s) < abs(a) * 1.5e-15, a != 0, b != 0 { return 0 }
        return s
    }

    /// Равны ли числа в 15 значащих цифрах.
    static func same(_ a: Double, _ b: Double) -> Bool {
        if a == b { return true }
        if abs(a - b) > abs(a) * 1e-14 { return false }
        return digits15(a) == digits15(b)
    }

    /// Число как ключ поиска: равные в 15 значащих цифрах (0,1 + 0,2 и 0,3) дают один ключ — как у знака «=».
    static func key(_ x: Double) -> Double { x == x.rounded() && abs(x) < 1e15 ? x : digits15(x) }

    static func digits15(_ x: Double) -> Double { Double(String(format: "%.14e", x)) ?? x }

    enum Rounding { case half, up, down }

    /// Округление до `places` знаков (меньше нуля — до десятков, сотен). Половинки — от нуля.
    static func round(_ x: Double, _ places: Double, _ mode: Rounding) -> Double {
        let places = places.rounded(.towardZero)
        if x == 0 || places > 300 { return x }
        if places < -300 { return mode == .up ? .infinity : 0 }
        let scale = pow(10, abs(places))
        let y = abs(places >= 0 ? x * scale : x / scale)
        guard y.isFinite, y < 1e15 else { return x }
        let whole = y.rounded(.down), rest = y - whole
        // Округлять нечего: 300 000 000 000 000 остаётся собой, а не получает единицу из-за поправки ниже.
        // 2,675 × 100 = 267,49999999999994: хвост дальше 15-й цифры — погрешность двоичной записи.
        // У больших чисел поправка не должна дорастать до половины разряда, который округляем (восьмая — два шага записи у 10¹⁵).
        let slack = min(max(y * 2e-15, 1e-300), 0.125)
        let r: Double
        if rest == 0 { r = whole } else {
        switch mode {
        case .half: r = rest >= 0.5 - slack ? whole + 1 : whole
        case .up: r = places != 0 && rest <= slack ? whole : (rest == 0 ? whole : whole + 1)
        case .down: r = places != 0 && 1 - rest <= slack ? whole + 1 : whole
        }
        }
        let out = places >= 0 ? r / scale : r * scale
        return x < 0 ? -out : out
    }
}
