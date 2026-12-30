import SwiftUI

/// Поле «Сайты профиля»: адреса через запятую. Общее для карточки, формы нового профиля и шаблона.
struct ProfileSitesField: View {
    @Binding var text: String

    var body: some View {
        let bad = ProfileSites.parse(text).bad
        VStack(alignment: .leading, spacing: 3) {
            TextField("Сайты профиля", text: $text, prompt: Text("например: vk.com, web.telegram.org"), axis: .vertical)
                .lineLimit(1...4)
            if bad.isEmpty {
                Text("Откроются вместе с профилем в первый раз и останутся закреплёнными слева.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Не похоже на адрес: \(bad.joined(separator: ", "))").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// То же поле для одного профиля: записывается, когда правку закончили (Ввод, другое поле, закрытие карточки).
struct ProfileSitesRow: View {
    let profileID: UUID
    @State private var text: String
    @State private var saved: String
    @FocusState private var focused: Bool

    init(profileID: UUID) {
        self.profileID = profileID
        let t = ProfileSites.text(ProfileSites.shared.urls(profileID))
        _text = State(initialValue: t)
        _saved = State(initialValue: t)
    }

    var body: some View {
        ProfileSitesField(text: $text)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, now in
                if now { reload() } else { commit() }   // пока поле не трогали, сайт могли закрепить в окне
            }
            // Профиль ещё создают: «Создать и открыть» нажимают, не выходя из поля, — набор должен быть готов.
            .onChange(of: text) { _, _ in if BrowserApp.shared.profiles.profile(profileID) == nil { commit() } }
            .onDisappear(perform: commit)
    }

    private func reload() {
        guard text == saved else { return }
        saved = ProfileSites.text(ProfileSites.shared.urls(profileID))
        text = saved
    }

    private func commit() {
        guard text != saved else { return }
        saved = text
        ProfileSites.shared.setURLs(profileID, ProfileSites.parse(text).urls)
    }
}
