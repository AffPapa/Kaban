// Мягкое напоминание «копию базы давно не делали»: когда показывать. Расписание копий не включает и не меняет (решение владельца).
import Foundation

enum BackupReminder {
    /// Копии нет столько дней — напоминаем; спрятанное напоминание возвращается через столько же.
    static let quietDays = 14

    /// Показывать ли напоминание. Профилей мало — нет (решает `PultScale`: у новичка всё в «Первых шагах»);
    /// копия есть и свежая — нет; спрятали недавно — нет. Копии вообще не было — да.
    static func shows(profiles: Int, lastCopy: Date?, hiddenAt: Date?, now: Date) -> Bool {
        guard PultScale.showsBackupReminder(profiles) else { return false }
        let span = TimeInterval(quietDays) * 86_400
        if let hiddenAt, now.timeIntervalSince(hiddenAt) < span { return false }
        guard let lastCopy else { return true }
        return now.timeIntervalSince(lastCopy) >= span
    }

    /// Слова строки: копий не было / последняя была тогда-то.
    @MainActor static func text(lastCopy: Date?) -> String {
        guard let lastCopy else { return String(localized: "Копии базы нет. Профили, прокси и пароли лежат в одной базе — сделайте копию.") }
        return String(localized: "Копию базы давно не делали: последняя — \(BackupCenter.dateText(lastCopy)).")
    }
}
