import SwiftUI

/// Профиль, с которым человек сейчас работает: выделенный в таблице, иначе тот, чьё окно было впереди последним,
/// иначе обычный. На нём открываются «Пароли», его же предлагает кнопка пустого раздела.
@MainActor
enum CurrentProfile {
    static var id: UUID { selected ?? BrowserApp.shared.windows.lastActiveProfileID.flatMap(active) ?? BrowserApp.shared.defaultProfile.id }

    /// Единственный выделенный в таблице профиль.
    static var selected: UUID? {
        let s = ProfilesWindow.model.selection
        return s.count == 1 ? s.first.flatMap(active) : nil
    }

    private static func active(_ id: UUID) -> UUID? { BrowserApp.shared.profiles.profile(id)?.state == .active ? id : nil }
}

/// Кнопка пустого раздела, где данные появляются от работы в профиле: загрузки, входящие, история, закладки.
struct OpenProfileButton: View {
    /// Чей раздел; nil — профиль, с которым работают.
    var profile: UUID?

    var body: some View {
        // Профиль в архиве не открывают — кнопки нет.
        if profile.map({ BrowserApp.shared.profiles.profile($0)?.state == .active }) ?? true {
            Button("Открыть профиль") { Self.open(profile) }.buttonStyle(.borderedProminent)
        }
    }

    static func open(_ profile: UUID?) { ProfilesWindow.model.goToWindow(profile ?? CurrentProfile.id) }
}
