import SwiftUI

/// «Скрывать имя профиля в окне» («Защита», выключено): на созвоне и снимке экрана вместо имени и значка — «Профиль #37»,
/// цвет остаётся. Скрыто там, где имя видно само: плашка, заголовок окна (он же в меню «Окно», Dock и Mission Control),
/// список окон синхронизатора, вопросы сайтов, новая вкладка, уведомления — и во всех меню, где перечислены профили:
/// «Профили» в строке меню, «Новое окно профиля» и «Открыть эту страницу в профиле» в меню окна, «Открыть ссылку
/// в профиле», меню значка в Dock и в строке меню, выбор профиля для ссылки. Подпись пункта — только через `title`.
/// Не скрыто там, куда заходят выбирать профиль по имени или управлять им: пульт (таблицы, листы), настройки, ⌘K.
/// Сторож — `WMaskMenusKK26Tests`: новое меню с именем профиля мимо маски он не пропустит.
@MainActor
enum ProfileNameMask {
    static var isOn: Bool { BrowserApp.shared.settings.hideProfileNames }

    /// Имя владельца окна, как его показывать сейчас.
    static func name(_ ref: ProfileRef) -> String {
        guard isOn, ref.profileID != nil else { return BrowserApp.shared.profileName(ref) }
        let who = WindowIdentity.of(ref)
        return who.number == nil ? who.name : "\(who.name) \(who.numberText)"
    }

    /// То же со значком профиля — для пунктов меню.
    static func title(_ p: Profile) -> String { isOn ? name(.persistent(p.id)) : "\(p.icon) \(p.name)" }

    /// Окна и списки перерисовываются так же, как после переименования профиля.
    static func settingChanged() {
        NotificationCenter.default.post(name: .kabanProfilesChanged, object: nil)
        MessengersWindow.refreshTitles()
    }
}

struct ProfileNameMaskRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingToggle("Скрывать имя профиля в окне", "В окне и его заголовке остаются цвет и номер. Удобно при показе экрана. В пульте и быстром поиске имена видны.", isOn: live.setting(\.hideProfileNames) { _ in ProfileNameMask.settingChanged() })
    }
}
