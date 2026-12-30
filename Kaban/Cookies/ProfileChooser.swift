import AppKit
import SwiftUI

/// Заметный выбор профиля вверху разделов данных (куки, пароли, закладки и история): значок на цвете профиля, имя.
/// По щелчку — всплывающий список с поиском (удобно, когда профилей много).
struct ProfileChooser: View {
    /// Выбранный профиль; nil — ещё не выбран.
    let selected: UUID?
    /// Строка под именем (например «Куки: 12»).
    var detail: String = ""
    /// Раздел умеет показать все профили сразу: первая строка списка — «Все профили».
    var onAll: (() -> Void)?
    let onSelect: (UUID) -> Void
    @State private var open = false

    var body: some View {
        let app = BrowserApp.shared
        let p = selected.flatMap { app.profiles.profile($0) }.flatMap { $0.state == .active ? $0 : nil }
        Button { open.toggle() } label: {
            HStack(spacing: 10) {
                if let p {
                    ProfileIconTile(icon: p.icon, color: p.color, side: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.headline).lineLimit(1)
                        Text(detail.isEmpty ? String(localized: "Профиль") : detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else if onAll != nil {
                    Image(systemName: "person.2").font(.title3).foregroundStyle(.secondary).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Все профили").font(.headline)
                        Text("Выберите профиль или ищите").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.title2).foregroundStyle(.secondary)
                    Text("Выберите профиль").font(.headline)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Сменить профиль")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ProfileChooserList(selected: p?.id, onAll: onAll.map { all in { open = false; all() } }) { id in open = false; onSelect(id) }
        }
    }
}

/// Список профилей с поиском для всплывающего выбора.
struct ProfileChooserList: View {
    let selected: UUID?
    var excluded: UUID? = nil
    var onAll: (() -> Void)?
    let onSelect: (UUID) -> Void
    @State private var query = ""

    var body: some View {
        let app = BrowserApp.shared
        let groups = Dictionary(uniqueKeysWithValues: app.profiles.groups().map { ($0.id, $0.name) })
        let q = query.lowercased()
        let list = app.profiles.active.filter { $0.id != excluded && (q.isEmpty || "\($0.name) \($0.status) \($0.groupID.flatMap { groups[$0] } ?? "")".lowercased().contains(q)) }
        VStack(spacing: 0) {
            TextField("Найти профиль", text: $query).textFieldStyle(.roundedBorder).padding(8)
            Divider()
            if let onAll, q.isEmpty {
                Button(action: onAll) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.2").foregroundStyle(.secondary).frame(width: 20)
                        Text("Все профили")
                        Spacer()
                        if selected == nil { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                }
                .buttonStyle(.hitPlain)
                Divider()
            }
            if list.isEmpty {
                Text(app.profiles.active.isEmpty ? String(localized: "Профилей нет") : String(localized: "Ничего не найдено"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(list) { p in
                            Button { onSelect(p.id) } label: {
                                HStack(spacing: 8) {
                                    ProfileIconTile(icon: p.icon, color: p.color)
                                    Text(p.name).lineLimit(1)
                                    Spacer()
                                    if let g = p.groupID.flatMap({ groups[$0] }) { Text(g).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    if p.id == selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(width: 300, height: min(420, CGFloat(max(list.count, 3)) * 30 + (onAll == nil ? 60 : 92)))
    }
}
