import AppKit
import SwiftUI

// Правка на месте вместо окна-вопроса с полем (старый `ask()`): новая группа сразу появляется в боковом меню
// с полем названия, группа и тег переименовываются прямо в строке, тег и свой статус вводятся во всплывающем поле
// у строки таблицы — с подсказками из уже существующих значений. Ничего не блокирует программу.

/// Что переименовывается в боковом меню пульта.
enum SidebarRename: Hashable {
    case group(UUID)
    case tag(String)
    /// Свой список профилей.
    case list(UUID)
    /// Строка или группа самого меню (`SidebarLayout.names`): имя строки или `Block.nameKey`.
    case menu(String)
}

// MARK: - Группы

@MainActor
enum ProfileGroupEditing {
    /// Раздел «Группы» бокового меню раскрыт.
    nonisolated static let groupsExpandedKey = "controlCenter.groupsExpanded"

    /// «Новая группа», «Новая группа 2», … — первое свободное название.
    static func defaultName(existing: [String]) -> String {
        let base = String(localized: "Новая группа")
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Создать группу без вопроса (с переносом профилей `ids`) и сразу поставить её название на правку в боковом меню.
    @discardableResult
    static func createAndRename(moving ids: [UUID] = []) -> UUID {
        let store = BrowserApp.shared.profiles
        let g = store.addGroup(defaultName(existing: store.groups().map(\.name)))
        if !ids.isEmpty { ProfilesWindow.model.setGroup(ids, g.id) }   // через модель — с «Вернуть»
        ControlCenter.model.freshGroup = ids.isEmpty ? g.id : nil   // с переносом профилей Esc группу не убирает
        UserDefaults.standard.set(true, forKey: groupsExpandedKey)   // в свёрнутом разделе поля правки не видно
        ControlCenter.model.renaming = .group(g.id)
        return g.id
    }

    /// Применить новое название группы. Пустое — оставить прежнее.
    static func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = BrowserApp.shared.profiles
        guard !n.isEmpty, store.groups().first(where: { $0.id == id })?.name != n else { return }
        store.renameGroup(id, n)
    }
}

// MARK: - Теги

@MainActor
extension ProfileStore {
    /// Переименовать тег у всех профилей. Если тег с таким названием уже есть — два тега сливаются в один.
    /// false — не записалось: в базе всё осталось как было.
    @discardableResult
    func renameTag(_ old: String, to new: String) -> Bool {
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != old, let src = tags().first(where: { $0.name == old }) else { return false }
        let dst = tags().first { $0.id != src.id && $0.name.caseInsensitiveCompare(n) == .orderedSame }
        let done: Void? = try? dbHandle.transaction {
            guard let dst else { try dbHandle.run("UPDATE tags SET name=? WHERE id=?", [n, src.id]); return }
            try dbHandle.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) SELECT profile_id, ? FROM profile_tags WHERE tag_id=?", [dst.id, src.id])
            try dbHandle.run("DELETE FROM profile_tags WHERE tag_id=?", [src.id])
            try dbHandle.run("DELETE FROM tags WHERE id=?", [src.id])
        }
        guard done != nil else { return false }
        notifyChange()
        return true
    }
}

@MainActor
extension ProfilesModel {
    /// Переименовать тег; если открыт раздел этого тега — остаться в нём под новым названием.
    func renameTag(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != old else { return }
        let wasOpen = section == .tag(old)   // до записи: старого названия после неё уже нет, раздел сбросился бы на «Все»
        let rename = ProfileTagRename(old, to: n)
        guard BrowserApp.shared.profiles.renameTag(old, to: n) else { AppFocus.beep(); return }
        let real = BrowserApp.shared.profiles.tags().first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.name ?? n
        if wasOpen { section = .tag(real) }
        tagRenamed(rename, to: real)   // память вида и свои списки — на новое название; «Вернуть»
    }

    /// Всплывающее поле «Новый этап» у строки профиля: подсказки — свои этапы.
    func promptCustomStatus(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        InlinePrompt.show(title: String(localized: "Новый этап"), placeholder: String(localized: "Например: Ждёт проверки"),
                          suggestions: ProfileStages.all.filter { $0.key == nil }.map(\.title), anchor: .row(ids[0])) { [weak self] s in self?.setStatus(ids, s) }
    }
}

// MARK: - Всплывающее поле

/// Маленькое поле во всплывающем окошке у строки таблицы (или у курсора): Ввод — применить, Esc или щелчок мимо — закрыть.
/// Не блокирует программу, в отличие от окна-вопроса.
@MainActor
final class InlinePromptModel: ObservableObject {
    let title: String
    let placeholder: String
    let suggestions: [String]
    @Published var text: String
    private let onCommit: (String) -> Void
    var onClose: () -> Void = {}

    init(title: String, placeholder: String, initial: String, suggestions: [String], onCommit: @escaping (String) -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.text = initial
        self.suggestions = suggestions
        self.onCommit = onCommit
    }

    /// Подсказки под полем: совпадающие по началу — первыми, не больше шести.
    var shown: [String] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? suggestions : suggestions.filter { $0.lowercased().contains(q) && $0.lowercased() != q }
        let starts = list.filter { $0.lowercased().hasPrefix(q) }
        return Array((starts + list.filter { !$0.lowercased().hasPrefix(q) }).prefix(6))
    }

    func commit(_ value: String? = nil) {
        let v = (value ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        onClose()
        if !v.isEmpty { onCommit(v) }
    }
}

@MainActor
enum InlinePrompt {
    enum Anchor {
        /// Строка таблицы профилей с этим профилем (если её не видно — у курсора).
        case row(UUID)
        /// У курсора мыши в переднем окне.
        case mouse
    }

    private(set) static var popover: NSPopover?
    /// Открытое поле (для тестов и для повторного вызова — старое закрывается).
    private(set) static var current: InlinePromptModel?

    static func show(title: String, placeholder: String, initial: String = "", suggestions: [String] = [],
                     anchor: Anchor = .mouse, onCommit: @escaping (String) -> Void) {
        close()
        let m = InlinePromptModel(title: title, placeholder: placeholder, initial: initial, suggestions: suggestions, onCommit: onCommit)
        m.onClose = { close() }
        current = m
        place(InlinePromptView(model: m), anchor)
    }

    /// Своё содержимое в таком же окошке (`NamePickerView`).
    static func present(_ content: some View, anchor: Anchor) {
        close()
        place(content, anchor)
    }

    private static func place(_ content: some View, _ anchor: Anchor) {
        guard let (view, rect) = anchorRect(anchor) else { return }   // окна нет (тесты без пульта) — модель есть, поля нет
        let p = NSPopover()
        p.behavior = .transient
        p.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        p.contentViewController = NSHostingController(rootView: content)
        p.delegate = closeWatcher
        p.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        popover = p
    }

    /// Щелчок мимо закрывает окошко само — тогда забыть и его, и поле (иначе ссылки висели бы до следующего вызова).
    private static let closeWatcher = InlinePromptCloseWatcher()
    fileprivate static func closedByItself(_ p: NSPopover) {
        guard popover === p else { return }
        popover = nil
        current = nil
    }

    static func close() {
        let p = popover
        popover = nil
        current = nil
        p?.close()
    }

    private static func anchorRect(_ a: Anchor) -> (NSView, NSRect)? {
        if case .row(let id) = a, let cc = ControlCenter.window, cc.isVisible, let content = cc.contentView,
           let table = profilesTable(in: content),
           let index = ProfilesWindow.model.rows.firstIndex(where: { $0.id == id }), index < table.numberOfRows {
            // Лучше всего — к самой строке (настоящий вид на экране).
            if let rowView = table.rowView(atRow: index, makeIfNecessary: false), rowView.window != nil, !rowView.visibleRect.isEmpty {
                return (rowView, NSRect(x: 24, y: 0, width: 40, height: rowView.bounds.height))
            }
            let r = table.rect(ofRow: index)
            if table.visibleRect.intersects(r) {
                // Привязка к окну, а не к таблице: у таблицы SwiftUI своя система координат, и всплывающее окно уезжало.
                let rowInContent = content.convert(r, from: table)
                let tableInContent = content.convert(table.visibleRect, from: table)
                return (content, NSRect(x: max(rowInContent.minX, tableInContent.minX) + 24, y: rowInContent.minY, width: 40, height: rowInContent.height))
            }
        }
        let w = NSApp.keyWindow ?? ControlCenter.window
        guard let w, w.isVisible, let content = w.contentView else { return nil }
        let p = w.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = content.convert(p, from: nil)
        return (content, NSRect(x: local.x - 1, y: local.y - 1, width: 2, height: 2))
    }

    /// Таблица профилей в пульте: из всех таблиц окна (боковое меню — тоже таблица) — та, где больше всего столбцов.
    /// Спрятанные не в счёт: таблица «Главной» под другим разделом остаётся в окне невидимой (`HomeStage`).
    static func profilesTable(in view: NSView) -> NSTableView? {
        var all: [NSTableView] = []
        func walk(_ v: NSView) {
            if v.isHidden { return }
            if let t = v as? NSTableView { all.append(t) }
            v.subviews.forEach(walk)
        }
        walk(view)
        return all.filter { $0.tableColumns.count >= 3 }.max { $0.tableColumns.count < $1.tableColumns.count }
    }
}

struct InlinePromptView: View {
    @ObservedObject var model: InlinePromptModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(model.placeholder, text: $model.text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { model.commit() }
                .onExitCommand { InlinePrompt.close() }
                .accessibilityLabel(Text(model.title))
            let shown = model.shown
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.self) { s in
                        Button { model.commit(s) } label: {
                            // Отступ — внутри подписи: строка нажимается во всю свою высоту, а не только по тексту.
                            Label(s, systemImage: "tag").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 260)
        .onAppear { focused = true }
    }
}

// MARK: - Название в боковом меню

/// Поле названия прямо в строке бокового меню: Ввод или уход из поля — сохранить, Esc — оставить как было
/// (только что созданная пустая группа при Esc исчезает).
struct SidebarRenameField: View {
    let initial: String
    let commit: (String) -> Void
    @State private var text = ""
    @State private var done = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: focused) { _, f in if !f { finish(save: true) } }
            .onAppear {
                text = initial
                DispatchQueue.main.async { focused = true }
            }
            .accessibilityLabel(Text("Название"))
    }

    private func finish(save: Bool) {
        guard !done else { return }
        done = true
        if save { commit(text) }
        ControlCenter.model.finishRename(cancelled: !save)
    }
}

@MainActor
private final class InlinePromptCloseWatcher: NSObject, NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard let p = notification.object as? NSPopover else { return }
        InlinePrompt.closedByItself(p)
    }
}
