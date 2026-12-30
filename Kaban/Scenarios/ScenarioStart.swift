// Начало записи сценария: выбор профиля и окна.
import AppKit
import SwiftUI

/// Где записывать сценарий: в каких открытых окнах можно, и что делать, когда подходящего окна нет.
@MainActor
enum ScenarioStart {
    /// Окна, в которых запись возможна: обычный профиль, не занятый синхронизатором. Последнее активное — первым.
    static var windows: [BrowserWindowController] {
        let app = BrowserApp.shared
        return app.windows.controllers.reversed().filter { wc in
            guard let id = wc.ref.profileID, let p = app.usableProfile(id) else { return false }
            return p.state == .active && wc.syncRole == .none
        }
    }

    /// Куда писать без вопросов: окно, с которым человек сейчас работает, или единственное подходящее.
    /// Впереди частное окно или окно синхронизатора — молча в другое не уходим, спрашиваем.
    static var obvious: BrowserWindowController? {
        let list = windows
        if let key = BrowserApp.shared.windows.keyBrowser { return list.first { $0 === key } }
        return list.count == 1 ? list[0] : nil
    }

    static func name(_ wc: BrowserWindowController?) -> String { wc.map { BrowserApp.shared.profileName($0.ref) } ?? "" }

    /// Профили без подходящего открытого окна: Kaban откроет окно сам.
    static func closedProfiles(_ query: String = "") -> [Profile] {
        let open = Set(windows.compactMap(\.ref.profileID))
        return ScenarioRunColumn.found(BrowserApp.shared.profiles.active, query).filter { !open.contains($0.id) }
    }

    /// Почему в профиле не открыть окно; nil — можно.
    static func refusal(_ id: UUID) -> String? {
        let app = BrowserApp.shared
        guard let p = app.usableProfile(id), p.state == .active else { return String(localized: "профиль удалён или в архиве") }
        return app.registry.canOpen(p.storeUUID) ? nil : String(localized: "с запуска открыто слишком много профилей — перезапустите Kaban")
    }
}

/// Лист «Где записать»: открытые окна и профили, окно которых Kaban откроет сам.
struct ScenarioPlaceSheet: View {
    enum Place: Hashable { case window(ObjectIdentifier), profile(UUID) }

    @ObservedObject var model: ScenarioPaneModel
    @Environment(\.dismiss) private var dismiss
    @State private var place: Place?
    @State private var query = ""
    @State private var problem: String?

    var body: some View {
        let windows = ScenarioStart.windows
        let shown = windows.filter { query.isEmpty || ScenarioStart.name($0).localizedStandardContains(query.trimmingCharacters(in: .whitespaces)) }
        let closed = ScenarioStart.closedProfiles(query)
        VStack(alignment: .leading, spacing: 10) {
            Text("В каком профиле записать?").font(.title3.weight(.semibold))
            Text("Kaban покажет окно этого профиля и начнёт запись. Сделайте в нём всё как обычно.").foregroundStyle(.secondary).wrapped()
            if BrowserApp.shared.profiles.active.count > 8 { TextField("Найти профиль", text: $query).textFieldStyle(.roundedBorder) }
            List(selection: $place) {
                if !shown.isEmpty {
                    Section("Открытые окна") {
                        ForEach(shown, id: \.self) { wc in
                            row(BrowserApp.shared.profiles.profile(wc.ref.profileID ?? UUID())?.icon ?? "", ScenarioStart.name(wc), wc.selectedTab?.displayTitle ?? "")
                                .tag(Place.window(ObjectIdentifier(wc)))
                        }
                    }
                }
                if !closed.isEmpty {
                    Section("Kaban откроет окно сам") {
                        ForEach(closed) { p in row(p.icon, p.name, "").tag(Place.profile(p.id)) }
                    }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: Place.self) { _ in } primaryAction: { go($0.first) }
            .overlay { if shown.isEmpty, closed.isEmpty { Text("Ничего не найдено").foregroundStyle(.secondary) } }
            Text("В частных окнах и в окнах, занятых синхронизатором, запись не ведётся").font(.callout).foregroundStyle(.secondary).wrapped()
            if let problem { Label { Text(verbatim: problem).wrapped() } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
            SheetButtons("Записать", cancel: { dismiss() }) { go(place) }
        }
        .padding(20)
        .frame(width: 440, height: 440)
        .onAppear { place = windows.first.map { .window(ObjectIdentifier($0)) } ?? closed.first.map { .profile($0.id) } }
    }

    private func row(_ icon: String, _ name: String, _ page: String) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: "\(icon) \(name)").lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: page).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func go(_ place: Place?) {
        switch place {
        case .window(let id):
            guard let wc = ScenarioStart.windows.first(where: { ObjectIdentifier($0) == id }) else { problem = String(localized: "Это окно уже закрыто, выберите другое"); return }
            dismiss()
            model.begin(wc)
        case .profile(let id):
            if let why = ScenarioStart.refusal(id) { problem = why; return }
            dismiss()
            model.record(profile: id)
        case nil: problem = String(localized: "Выберите профиль")
        }
    }
}
