import Foundation

/// Даты Excel: число дней, 1 — это 01.01.1900. В счёт входит несуществующее 29.02.1900 (день 60), как в Excel.
enum FDates {
    static let last = 2_958_465.0   // 31.12.9999

    /// Дней от 01.01.1970 до даты григорианского календаря; месяц и день могут быть любыми.
    private static func civil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y0 = year + (month - 1 >= 0 ? (month - 1) / 12 : -((12 - month) / 12)), m = ((month - 1) % 12 + 12) % 12 + 1
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468 + day - 1
    }

    /// DATE: лишние месяцы и дни переносятся. nil — вне 1900–9999.
    static func serial(_ year: Double, _ month: Double, _ day: Double) -> Double? {
        guard abs(year) < 10_000, abs(month) < 200_000, abs(day) < 4_000_000 else { return nil }
        var y = Int(year.rounded(.down))
        if y < 0 { return nil }
        if y < 1900 { y += 1900 }
        let m = Int(month.rounded(.down)), d = Int(day.rounded(.down))
        // До марта 1900 счёт Excel на день отстаёт; дни отсчитываются от первого числа месяца по его же счёту.
        let first = civil(y, m, 1) + 25_569
        let start = first <= 60 ? first - 1 : first
        let n = Double(start + d - 1)
        return n >= 0 && n <= last ? n : nil
    }

    struct Parts { var year = 1900, month = 1, day = 0, hour = 0, minute = 0, second = 0 }

    static func parts(_ serial: Double) -> Parts? {
        guard serial >= 0, serial < last + 1 else { return nil }
        var whole = Int(serial.rounded(.down))
        var seconds = Int(((serial - Double(whole)) * 86_400).rounded())
        if seconds >= 86_400 { seconds = 0; whole += 1 }
        var p = Parts(hour: seconds / 3600, minute: seconds / 60 % 60, second: seconds % 60)
        if whole == 0 { return p }
        if whole == 60 { p.month = 2; p.day = 29; return p }
        let z = (whole < 60 ? whole + 1 : whole) - 25_569 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097, doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        p.day = doy - (153 * mp + 2) / 5 + 1
        p.month = mp < 10 ? mp + 3 : mp - 9
        p.year = yoe + era * 400 + (p.month <= 2 ? 1 : 0)
        return p
    }

    static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        if year == 1900, month == 2 { return 29 }
        return civil(year, month + 1, 1) - civil(year, month, 1)
    }

    /// Местное время как число Excel.
    static func serial(_ date: Date, _ zone: TimeZone) -> Double {
        (date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86_400 + 25_569
    }

    /// 1 — воскресенье … 7 — суббота. 01.01.1900 в Excel — воскресенье.
    static func weekday(_ serial: Double) -> Int { ((Int(serial.rounded(.down)) - 1) % 7 + 7) % 7 + 1 }

    /// «15.01.2024», «2024-01-15», «1/15/2024» (по-английски сначала месяц), с временем или без; «14:30».
    static func parse(_ s: String, russian: Bool) -> Double? {
        let halves = s.split(whereSeparator: { $0 == " " || $0 == "T" })
        guard halves.count == 1 || halves.count == 2 else { return nil }
        if halves.count == 1, s.contains(":") { return time(halves[0]) }
        guard let day = date(halves[0], russian) else { return nil }
        if halves.count == 1 { return day }
        guard let t = time(halves[1]) else { return nil }
        return day + t
    }

    private static func date(_ s: Substring, _ russian: Bool) -> Double? {
        guard let mark = s.first(where: { !$0.isNumber }), mark == "." || mark == "-" || mark == "/" else { return nil }
        let bits = s.split(separator: mark, omittingEmptySubsequences: false)
        guard bits.count == 3, bits.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.utf8.allSatisfy(FLexer.isDigit) }) else { return nil }
        let n = bits.compactMap { Int($0) }
        var y: Int, m: Int, d: Int
        if bits[0].count == 4 { (y, m, d) = (n[0], n[1], n[2]) }
        else if mark == "/" && !russian { (m, d, y) = (n[0], n[1], n[2]) }
        else { (d, m, y) = (n[0], n[1], n[2]) }
        if y < 100, bits[0].count != 4 { y += y < 30 ? 2000 : 1900 }
        guard y >= 1900, y <= 9999, (1...12).contains(m), d >= 1, d <= daysInMonth(y, m) else { return nil }
        return serial(Double(y), Double(m), Double(d))
    }

    private static func time(_ s: Substring) -> Double? {
        let bits = s.split(separator: ":", omittingEmptySubsequences: false)
        guard bits.count == 2 || bits.count == 3, bits.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.utf8.allSatisfy(FLexer.isDigit) }) else { return nil }
        let n = bits.compactMap { Double($0) }
        guard n[1] < 60, n.count == 2 || n[2] < 60 else { return nil }
        return (n[0] * 3600 + n[1] * 60 + (n.count == 3 ? n[2] : 0)) / 86_400
    }
}
