// «Что дальше» на «Главной» у новичка (1–5 профилей): три действия под блоками вместо пустоты (U9)
import SwiftUI

/// Строка «Что дальше» внизу «Главной». Стоит, пока профилей от одного до пяти и «Первые шаги» уже не показываются:
/// те ведут человека сами, вторая подсказка рядом была бы повтором.
struct HomeNext: View {
    @ObservedObject var model: ProfilesModel
    let profiles: Int

    enum Step: String, CaseIterable, Identifiable {
        case profile, proxy, parts
        var id: String { rawValue }

        var title: String {
            switch self {
            case .profile: HomeAction.profile.title
            case .proxy: HomeAction.proxy.title
            case .parts: String(localized: "Что показывать…")
            }
        }

        var symbol: String {
            switch self {
            case .profile: HomeAction.profile.symbol
            case .proxy: HomeAction.proxy.symbol
            case .parts: "sidebar.left"
            }
        }

        var help: String {
            switch self {
            case .profile: String(localized: "Ещё один профиль: отдельные куки, вкладки и пароли")
            case .proxy: String(localized: "Свой адрес в сети для профиля")
            case .parts: String(localized: "Выбрать, какие разделы видны в левом меню и на «Главной»")
            }
        }

        @MainActor func run() {
            switch self {
            case .profile: HomeAction.profile.run()
            case .proxy: HomeAction.proxy.run()
            case .parts: UseWizard.show()
            }
        }
    }

    /// Показывать ли строку: профилей 1–5 и «Первых шагов» на странице нет.
    static func shows(profiles: Int, firstSteps: Bool) -> Bool { (1...5).contains(profiles) && !firstSteps }

    var body: some View {
        let _ = model.tick
        if Self.shows(profiles: profiles, firstSteps: FirstSteps.current(profiles: profiles) != nil) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Что дальше").font(.headline).accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    ForEach(Step.allCases) { s in
                        Button { s.run() } label: {
                            Label { Text(verbatim: s.title).lineLimit(1) } icon: { Image(systemName: s.symbol) }
                        }
                        .controlSize(.large)
                        .help(s.help)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
