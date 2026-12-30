import SwiftUI

/// Настройки, «Сайты»: сайты, у которых есть свой профиль.
struct LinkRulesSettingsRows: View {
    @StateObject private var tick = NoticeTick(.kabanLinkRulesChanged)
    @State private var site = ""
    @State private var profile: UUID?

    var body: some View {
        let _ = tick.value
        // Один профиль — выбирать не из чего.
        if BrowserApp.shared.profiles.activeCount > 1 {
            ForEach(LinkRules.shared.all) { r in
                LabeledContent("Ссылки \(r.site)") {
                    HStack {
                        SettingsProfilePick(selected: r.profile) { LinkRules.shared.set(site: r.site, profile: $0) }
                        Button { LinkRules.shared.remove(site: r.site) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.hitBorderless)
                            .help("Убрать правило")
                            .accessibilityLabel("Убрать правило для \(r.site)")
                    }
                }
            }
            // Поле и кнопки — отдельной строкой под названием: в строке с ним (окно 980) выбор профиля и «Добавить»
            // обрезались до «В…» и «Доб…».
            VStack(alignment: .leading, spacing: 6) {
                Text("Сайт со своим профилем")
                adder
                Text("Его ссылки из других приложений откроются там.").settingNote().frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var adder: some View {
        HStack {   // без него форма ставит поле и кнопки столбиком
            TextField("Сайт", text: $site, prompt: Text("vk.com")).onSubmit(add)
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 130)
            SettingsProfilePick(selected: profile) { profile = $0 }.fixedSize()
            Button("Добавить", action: add).disabled(LinkRules.site(from: site) == nil || profile == nil).fixedSize()
            Spacer(minLength: 0)
        }
    }

    private func add() {
        guard let s = LinkRules.site(from: site), let profile else { return }
        LinkRules.shared.set(site: s, profile: profile)
        site = ""
        self.profile = nil
    }
}
