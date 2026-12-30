import Foundation

/// Слова строки профиля: подсказки и описания для чтения с экрана (рисует строку `ProfileGridCell`).
extension ProfileRow {
    /// «2 окна», «5 окон».
    static func windowsTitle(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        return (2...4).contains(m10) && !(12...14).contains(m100) ? String(localized: "\(n) окна") : String(localized: "\(n) окон")
    }

    /// Непрочитанное для чтения с экрана — настоящее число, а не «99+».
    static func unreadSpoken(_ n: Int) -> String { String(localized: "непрочитанных: \(n)") }

    /// Прокси был назначен и удалён (или так и не назначен), а напрямую профилю нельзя: в таблице — «Нет прокси».
    var proxyWaits: Bool { proxyState == .none && profile.proxyOnly }

    var proxyStateTitle: String {
        switch proxyState {
        case .ok: String(localized: "Прокси работает")
        case .fail: String(localized: "Прокси не отвечает")
        case .unchecked: String(localized: "Прокси ещё не проверен")
        case .none: proxyWaits ? String(localized: "Нет прокси: удалён или не назначен. Напрямую профиль не ходит и не откроется, пока не получит прокси") : String(localized: "Без прокси")
        }
    }

    var proxyHelp: String {
        proxyState == .fail && !proxyError.isEmpty ? proxyStateTitle + ": " + proxyError : proxyStateTitle
    }
}
