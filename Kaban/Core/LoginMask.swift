import SwiftUI

/// «Скрывать логины» (настройки, «Защита»; по умолчанию выключено). Когда включено, имя входа в столбце
/// «Аккаунты», в его подсказке и в быстром поиске ⌘K показывается как «a•••@mail.com»: при показе экрана
/// (созвон, запись, сосед за плечом) логины не читаются. Сайт остаётся виден, поиск по логину работает.
/// В «Паролях» профиля логины показываются полностью — туда заходят за ними.
enum LoginMask {
    static let dots = "•••"

    /// Имя входа со скрытой серединой: «anna@mail.com» → «a•••@mail.com», «shop_brand» → «s•••».
    static func login(_ name: String) -> String {
        guard let first = name.first else { return name }
        if let at = name.lastIndex(of: "@"), at != name.startIndex { return "\(first)\(dots)\(name[at...])" }
        return "\(first)\(dots)"
    }

    /// Готовая строка аккаунтов со скрытыми логинами. Понимает всё, что собирает `ProfileAccounts`:
    /// «сайт · логин», «сайт · логин +2», только «сайт», несколько строк столбиком (подсказка ячейки).
    static func masked(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let dot = line.range(of: " · ") else { return String(line) }   // только сайт или «и ещё 3»
            var name = line[dot.upperBound...]
            var more = ""
            if let plus = name.range(of: " +", options: .backwards), !name[plus.upperBound...].isEmpty,
               name[plus.upperBound...].allSatisfy(\.isNumber) {
                more = String(name[plus.lowerBound...])
                name = name[..<plus.lowerBound]
            }
            return line[..<dot.upperBound] + login(String(name)) + more
        }.joined(separator: "\n")
    }

    @MainActor static var isOn: Bool { BrowserApp.shared.settings.hideLogins }

    /// Строка аккаунтов, как её показывать сейчас: со скрытыми логинами, если выключатель включён.
    @MainActor static func shown(_ text: String) -> String { isOn ? masked(text) : text }

    /// Выключатель переключили: таблица профилей и быстрый поиск перерисовывают аккаунты.
    @MainActor static func settingChanged() {
        NotificationCenter.default.post(name: .kabanPasswordsChanged, object: nil)
    }
}

/// Настройки, «Защита»: выключатель «Скрывать логины».
struct HideLoginsSettingsRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingToggle("Скрывать логины", "В таблице профилей и быстром поиске вместо логина — «a•••@mail.com». Удобно при показе экрана.", isOn: live.setting(\.hideLogins) { _ in LoginMask.settingChanged() })
    }
}
