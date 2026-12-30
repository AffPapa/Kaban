// Число и слово при нём: «1 профиль», «2 профиля», «5 профилей» (по-английски «1 profile», «2 profiles»).
// Зовёт любое место, где перед словом стоит число; образец — `ProfileRow.windowsTitle`.
import Foundation

enum CountWords {
    enum Form: Equatable { case one, few, many }

    /// Язык программы, а не системы.
    static var isRussian: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("ru") ?? true }

    /// Какая форма слова нужна числу. По-русски: 1, 21, 101 — «one»; 2–4, 22–24 — «few»; 0, 5–20, 11–14, 25 — «many».
    /// По-английски только 1 — «one», остальное «many» (формы «few» там нет).
    static func form(_ n: Int, russian: Bool = isRussian) -> Form {
        let n = abs(n)
        if !russian { return n == 1 ? .one : .many }
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return .one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return .few }
        return .many
    }

    /// «1 профиль», «2 профиля», «5 профилей».
    static func profiles(_ n: Int, russian: Bool = isRussian) -> String {
        switch form(n, russian: russian) {
        case .one: String(localized: "\(n) профиль")
        case .few: String(localized: "\(n) профиля")
        case .many: String(localized: "\(n) профилей")
        }
    }

    /// «1 сайт», «2 сайта», «5 сайтов».
    static func sites(_ n: Int, russian: Bool = isRussian) -> String {
        switch form(n, russian: russian) {
        case .one: String(localized: "\(n) сайт")
        case .few: String(localized: "\(n) сайта")
        case .many: String(localized: "\(n) сайтов")
        }
    }

    /// Слово после «из»: «из 1 сайта», «из 2 сайтов», «из 21 сайта». Родительный падеж: «сайта» только при формах 1, 21, 101…
    static func ofSites(_ n: Int, russian: Bool = isRussian) -> String {
        form(n, russian: russian) == .one ? String(localized: "\(n) сайта") : String(localized: "\(n) сайтов")
    }
}
