// Область ⌘K и поиск после короткой паузы. Один сеанс на окно, без индекса на диске.
import Foundation

enum QuickOpenFilter: Hashable, Sendable {
    case all
    case profile(UUID)
    case group(UUID)

    @MainActor static func choices(_ scope: QuickOpenScope) -> [Self] {
        guard scope.isControlCenter || scope.dataProfileID != nil else { return [] }
        let id = scope.dataProfileID ?? CurrentProfile.id
        var choices: [Self] = [.all]
        let profile = BrowserApp.shared.profiles.profile(id)
        if profile?.state == .active { choices.append(.profile(id)) }
        var group = profile?.groupID
        if scope.isControlCenter, case .profiles(.group(let selected)) = ControlCenter.model.sidebarSelection {
            group = selected
        }
        if let group, ProfileListCache.shared.groupsByID[group] != nil { choices.append(.group(group)) }
        return choices
    }

    @MainActor var name: String {
        switch self {
        case .all: String(localized: "Все результаты")
        case .profile(let id): String(localized: "Профиль: \(ProfileNameMask.name(.persistent(id)))")
        case .group(let id): String(localized: "Группа: \(ProfileListCache.shared.groupsByID[id]?.name ?? "")")
        }
    }

    /// Пустое множество — доступных профилей нет. Только nil означает отсутствие фильтра.
    @MainActor var profiles: Set<UUID>? {
        let store = BrowserApp.shared.profiles
        switch self {
        case .all: return nil
        case .profile(let id): return store.profile(id)?.state == .active ? [id] : []
        case .group(let id):
            guard ProfileListCache.shared.groupsByID[id] != nil else { return [] }
            return Set(store.active.lazy.filter { $0.groupID == id }.map(\.id))
        }
    }

    /// В пульте — ящики раздела «Почта». Окно браузера — ящики профиля, расширение до группы только по выбору.
    @MainActor func mailProfiles(in scope: QuickOpenScope) -> Set<UUID>? {
        if scope.isControlCenter { return profiles }
        guard let id = scope.dataProfileID, let owner = BrowserApp.shared.profiles.profile(id),
              owner.state == .active else { return [] }
        switch self {
        case .all: return [id]
        case .profile(let target): return target == id ? [id] : []
        case .group(let target): return owner.groupID == target ? profiles : []
        }
    }

    @MainActor func linkedProfiles(in scope: QuickOpenScope) -> Set<UUID>? {
        if case .group = self { return mailProfiles(in: scope) }
        return profiles
    }

    static func allows(_ owner: UUID?, in profiles: Set<UUID>?) -> Bool {
        guard let profiles else { return true }
        return owner.map(profiles.contains) ?? false
    }
}

@MainActor
final class QuickOpenLocal {
    private let scope: QuickOpenScope
    let choices: [QuickOpenFilter]
    private let documents = DocContentSearch()
    private var work: Task<Void, Never>?
    private let source: QuickOpenIndex
    private let docs: [UUID: QuickOpenItem]
    private(set) var index: QuickOpenIndex
    private(set) var filter = QuickOpenFilter.all

    init(scope: QuickOpenScope, source: QuickOpenIndex) {
        self.scope = scope
        choices = QuickOpenFilter.choices(scope)
        self.source = source
        index = source
        var docs: [UUID: QuickOpenItem] = [:]
        for item in source.items where item.id.hasPrefix("doc:") {
            if let id = UUID(uuidString: String(item.id.dropFirst(4))) { docs[id] = item }
        }
        self.docs = docs
    }

    func select(_ choice: QuickOpenFilter) {
        guard choice != filter, choices.contains(choice) else { return }
        filter = choice
        if let profiles = choice.linkedProfiles(in: scope) {
            // Не расширяем область истории, закладок и заметок при выборе группы.
            index = QuickOpenIndex(items: source.items.filter { QuickOpenFilter.allows($0.ownerID, in: profiles) })
        } else { index = source }
    }

    func cancel() {
        work?.cancel()
        work = nil
    }

    func search(_ model: QuickOpenModel) {
        cancel()
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !choices.isEmpty, KabanLock.shared.isOpen, query.count <= 512,
              !AddressParser.isDataAddress(query), ProxyPasteAssign.recognize(query)?.sure != true else { return }
        let terms = QuickOpenText.distinct(QuickOpenText.terms(query))
        let words = terms.compactMap { if case .text(let text) = $0 { return text }; return nil }
        guard terms.count == words.count, query.isEmpty || !words.isEmpty else { return }
        let seen = Set(model.flat.map(\.id))
        let room = QuickOpenGroup.materials.limit(emptyQuery: query.isEmpty) - model.flat.filter { $0.group == .materials }.count
        let scanDocuments = !docs.isEmpty && room > 0 && (!words.isEmpty || filter != .all)
        let scope = model.scope
        // Крутилка — только когда поиск действительно пойдёт: есть документы для просмотра или ящики для запроса.
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let hasMail = MailIndex.quickSearchable(tokens) && MailStorage.shared.boxes.boxes.contains {
            QuickOpenFilter.allows($0.profileID, in: filter.mailProfiles(in: scope))
        }
        guard scanDocuments || hasMail else { return }
        model.searching = true
        work = Task { [weak self, weak model] in
            defer { if !Task.isCancelled { model?.searching = false } }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard let self, !Task.isCancelled, KabanLock.shared.isOpen else { return }
            let profiles = filter.linkedProfiles(in: scope)
            let files = scanDocuments ? DocContentSearch.sources(linkedOnly: profiles != nil).filter {
                !seen.contains("doc:" + $0.card.id.uuidString)
            } : []
            let scanner = self.documents
            async let matches = scanner.find(files, words: words, profiles: profiles, limit: room)
            let allowed = filter.mailProfiles(in: scope)
            let mail = MailStorage.shared
            let boxes = Set(mail.boxes.boxes.filter { QuickOpenFilter.allows($0.profileID, in: allowed) }.map(\.id))
            if !boxes.isEmpty, MailIndex.quickSearchable(tokens) {
                let limit = QuickOpenGroup.messages.limit(emptyQuery: query.isEmpty)
                let rows = try? await mail.index.quickHeaders(words: tokens, boxes: boxes, limit: limit)
                guard !Task.isCancelled, KabanLock.shared.isOpen else { return }
                let current = filter.mailProfiles(in: scope)
                let items = (rows ?? []).compactMap { row -> QuickOpenItem? in
                    let key = row.key
                    guard let box = mail.boxes.box(key.box), QuickOpenFilter.allows(box.profileID, in: current) else { return nil }
                    let id = "mail:\(key.box):\(key.folder.rawValue):\(key.uidValidity):\(key.uid)"
                    return QuickOpenItem(id: id, group: .messages, symbol: "envelope",
                                         title: row.subject.isEmpty ? MailWords.noSubject : row.subject,
                                         subtitle: row.from.shown + " · " + box.address,
                                         badge: row.date.formatted(date: .numeric, time: .omitted),
                                         action: .message(key, self.filter, box.profileID))
                }
                model?.appendLocal(items, to: .messages)
            }
            let hits = await matches
            guard !Task.isCancelled, KabanLock.shared.isOpen, profiles == filter.linkedProfiles(in: scope) else { return }
            let items = hits.compactMap { hit -> QuickOpenItem? in
                guard var item = self.docs[hit.id], DocStore.shared.card(hit.id) != nil else { return nil }
                if !hit.hint.isEmpty { item.subtitle = hit.hint + " · " + item.subtitle }
                return item
            }
            model?.appendLocal(items, to: .materials)
        }
    }
}
