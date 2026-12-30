// Быстрое добавление прокси из карточки профиля и сколько профилей пользуются прокси.
import Foundation
import SwiftUI

/// Какие профили пользуются прокси (для столбца «Профили» и выбора в карточке).
@MainActor
enum ProxyUsage {
    /// Профили по прокси. Профили в удалении не считаются — как в `ProxyStore.usage`.
    static func profilesByProxy() -> [UUID: [Profile]] {
        var out: [UUID: [Profile]] = [:]
        for p in BrowserApp.shared.profiles.profiles where p.state != .pendingDeletion {
            if let id = p.proxyID { out[id, default: []].append(p) }
        }
        return out
    }

    /// Профили одного прокси — без обхода всех профилей на каждый вопрос: список «прокси → профили» строится один раз
    /// и живёт, пока профили не изменились (`ProfileStore.version`). Массовая проверка спрашивает это на каждый ответ
    /// прокси: 2500 ответов при 5000 профилей давали 25 млн сравнений.
    static func users(of proxyID: UUID) -> [Profile] {
        let store = BrowserApp.shared.profiles
        if usersCache?.store !== store || usersCache?.version != store.version {
            usersCache = (store, store.version, profilesByProxy())
            usersBuilds &+= 1
        }
        return usersCache?.map[proxyID] ?? []
    }
    private static var usersCache: (store: ProfileStore, version: Int, map: [UUID: [Profile]])?
    /// Сколько раз список строился заново (для тестов).
    static var usersBuilds = 0

    /// Сколько раз прокси занят: профилями, рабочими чатами и частными окнами, которые остались на прежнем прокси
    /// своего профиля. «Свободен» — только когда здесь 0.
    static func counts() -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for p in BrowserApp.shared.profiles.profiles where p.state != .pendingDeletion { if let id = p.proxyID { out[id, default: 0] += 1 } }
        for id in WorkChatStore.shared.chats.compactMap(\.path.proxyID) { out[id, default: 0] += 1 }
        for (id, n) in privateHolds() { out[id, default: 0] += n }
        return out
    }

    /// Прокси, через которые ещё работают частные окна, хотя у профиля, из которого окно открыто, прокси уже другой
    /// (или профиля нет): отдать такой прокси другому профилю — посадить его на один адрес с чужим частным окном.
    /// Пока прокси стоит и у самого профиля, окно отдельно не считается. Окна одного профиля считаются один раз.
    static func privateHolds() -> [UUID: Int] {
        let app = BrowserApp.shared
        var seen = Set<[UUID?]>(), out: [UUID: Int] = [:]
        for (sid, proxy) in app.privateProxies {
            let origin = app.privateOrigins[sid]
            if let o = origin, let p = app.profiles.profile(o), p.state != .pendingDeletion, p.proxyID == proxy { continue }
            if seen.insert([origin, proxy]).inserted { out[proxy, default: 0] += 1 }
        }
        return out
    }

    /// Занятость словами: «свободен», «в профилях: 2», «в «Рабочих чатах»». `n` — из `counts()`.
    static func text(_ id: UUID, _ n: Int) -> String {
        if n == 0 { return String(localized: "свободен") }
        if n == privateHolds()[id] { return String(localized: "в частном окне") }
        let chats = min(n, WorkChatStore.shared.usage(proxy: id))
        if chats == 0 { return String(localized: "в профилях: \(n)") }
        return n == chats ? String(localized: "в Telegram") : String(localized: "в профилях: \(n - chats), в Telegram")
    }

    static func profiles(using id: UUID) -> [Profile] { profilesByProxy()[id] ?? [] }

    /// «Анна, Борис +3»: первые `limit` имён и сколько ещё.
    static func summary(_ names: [String], limit: Int = 2) -> String {
        guard !names.isEmpty else { return "—" }
        let head = names.prefix(limit).joined(separator: ", ")
        return names.count > limit ? "\(head) +\(names.count - limit)" : head
    }
}

/// Быстрое добавление одного прокси из карточки профиля: тот же разборщик, что в менеджере прокси.
@MainActor
enum ProxyQuickAdd {
    /// Разобрать строку, сохранить прокси и вернуть запись. nil — строка не распознана.
    @discardableResult
    static func add(line: String, defaultProtocol: ProxyProtocol? = nil, label: String = "", check: Bool = false) -> ProxyRecord? {
        guard let parsed = ProxyParser.parse(line, defaultProtocol: defaultProtocol) else { return nil }
        // Такой прокси уже сохранён (те же адрес, порт, логин и пароль) — берём его: вторая запись под новым номером
        // выглядела бы свободной, и два профиля сели бы на одно подключение без предупреждения «прокси занят».
        if let known = BrowserApp.shared.proxies.existing(parsed) { return known }
        // Не сохранился — профилю назначать нечего: номер несуществующего прокси закрыл бы профиль воротами.
        guard let r = BrowserApp.shared.proxies.added(parsed, label: label.trimmingCharacters(in: .whitespaces)) else {
            Toast.show("Прокси не сохранился — у профиля ничего не изменилось", in: Toast.controlCenterWindow, isError: true)
            return nil
        }
        if check { ProxiesWindow.model.check([r.id]) }
        return r
    }

    /// Добавить и сразу выбрать в карточке профиля.
    @discardableResult
    static func addAndSelect(line: String, defaultProtocol: ProxyProtocol? = nil, label: String = "", check: Bool = false,
                             selection: Binding<UUID?>) -> ProxyRecord? {
        guard let r = add(line: line, defaultProtocol: defaultProtocol, label: label, check: check) else { return nil }
        selection.wrappedValue = r.id
        return r
    }
}

/// Всплывающее окно «Добавить прокси» у выбора прокси в карточке профиля.
struct ProxyQuickAddPopover: View {
    @Binding var selection: UUID?
    let done: () -> Void
    @State private var line = ""
    /// nil — «Определить сам».
    @State private var proto: ProxyProtocol?
    @State private var label = ""

    var body: some View {
        let parsed = ProxyParser.parse(line, defaultProtocol: proto)
        VStack(alignment: .leading, spacing: 10) {
            Text("Добавить прокси").font(.headline)
            TextField("1.2.3.4:8000:логин:пароль", text: $line)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit { save() }
            Text("Пример: 1.2.3.4:8000:логин:пароль — подойдёт любой формат").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let p = parsed {
                    Label("\(p.autoType ? String(localized: "тип определится при проверке") : p.proto.title) · \(p.host):\(String(p.port))\(p.username.isEmpty ? "" : " · \(p.username)")", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout)
                } else {
                    Label("Строка не распознана", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                }
            }
            Picker("Если тип не указан", selection: $proto) {
                Text("Определить сам").tag(ProxyProtocol?.none)
                ForEach(ProxyProtocol.allCases, id: \.self) { Text($0.title).tag(ProxyProtocol?.some($0)) }
            }
            TextField("Название (необязательно)", text: $label).textFieldStyle(.roundedBorder)
            Text("Прокси проверится сам сразу после добавления.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Добавить и выбрать") { save() }.keyboardShortcut(.defaultAction).disabled(parsed == nil)
            }
        }
        .padding()
        .frame(width: 380)
    }

    private func save() {
        guard ProxyQuickAdd.addAndSelect(line: line, defaultProtocol: proto, label: label, check: true, selection: $selection) != nil else { return }
        done()
    }
}

/// «Добавить прокси…» из меню «Прокси» профиля: лист в пульте, прокси сразу назначается этим профилям.
@MainActor
enum ProxyAddSheet {
    static func show(for ids: [UUID]) {
        if !ControlCenter.isVisible { ControlCenter.show() }
        guard let host = ControlCenter.window, host.attachedSheet == nil else { return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let chosen = Binding<UUID?>(get: { nil }, set: { id in if let id { ProfilesWindow.model.setProxy(ids, id) } })
        w.contentViewController = NSHostingController(rootView: ProxyQuickAddPopover(selection: chosen) { [weak host, weak w] in
            if let w { host?.endSheet(w) }
        })
        host.beginSheet(w)
    }
}
