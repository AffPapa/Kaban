import SwiftUI

/// Строка «сделано само» про устройство: текст и одна кнопка («Вернуть», «Включить Авто», «Подобрать», «Включить», «Как у этого Mac», «Проверить прокси»).
/// Одна и та же в шапке карточки профиля и на вкладке «Защита». Кнопка правит черновик карточки —
/// в базу он уходит обычным путём (у открытого профиля — после перезапуска окна).
struct DeviceAutoLineView: View {
    /// Профиль, как его показывает карточка (черновик).
    let profile: Profile
    /// Мелко, для шапки карточки.
    var compact = false
    /// Новое значение маскировки (`fingerprintJSON`) после нажатия кнопки.
    let apply: (String) -> Void

    var body: some View {
        let db = BrowserApp.shared.database.db
        let line = DeviceAutomat.line(for: profile, db: db)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: Self.icon(line.tone)).foregroundStyle(Self.color(line.tone)).accessibilityHidden(true)
            Text(line.text).font(compact ? .caption : .callout)
                .foregroundStyle(compact ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action = line.action {
                Button(action.title) {
                    if action.isImmediate { DeviceAutomat.performNow(action, profileID: profile.id, proxyID: profile.proxyID, in: BrowserApp.shared.profiles) }
                    else if let json = DeviceAutomat.perform(action, on: profile, db: db) { apply(json) }
                }
                .buttonStyle(.hitLink(vertical: 5))   // строки карточки идут плотно: по 5 точек вверх и вниз
                .font(compact ? .caption : .callout)
                .help(action.help)
            }
        }
        .help(String(localized: "Kaban сам ставит часовой пояс и место по последней проверке прокси. Модель Mac, экран и язык он не меняет."))
        .accessibilityElement(children: .contain)
    }

    static func icon(_ tone: DeviceAutomat.LineTone) -> String {
        switch tone { case .ok: "desktopcomputer"; case .warn: "exclamationmark.triangle"; case .neutral: "desktopcomputer" }
    }

    static func color(_ tone: DeviceAutomat.LineTone) -> Color {
        switch tone { case .ok: .green; case .warn: .orange; case .neutral: .secondary }
    }
}
