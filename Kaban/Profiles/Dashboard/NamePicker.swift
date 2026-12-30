import AppKit
import SwiftUI

/// Окошко «Группа» и «Теги» выделенных профилей: набрал часть имени — Ввод; такого нет — «Создать „…“».
/// Зовут меню строки, полоса выделенных и карточка (`ProfilesModel.pickGroup`, `pickTags`).
@MainActor
final class NamePickerModel: ObservableObject {
    enum Kind { case group, tags }

    /// Строка списка.
    enum Choice: Hashable {
        case none               // «Без группы»
        case item(id: String, name: String)   // группа или тег, которые уже есть; двух групп с одним именем не спутать
        case create(String)
    }

    let kind: Kind
    let ids: [UUID]
    @Published var text = "" { didSet { if text != oldValue { rebuild(); marked = text.isEmpty ? nil : choices.first } } }
    /// Строка, которую выберет Ввод. Пока ничего не набрано и стрелку не нажимали — никакая.
    @Published private(set) var marked: Choice?
    @Published private(set) var choices: [Choice] = []
    /// Что стоит у всех выделенных (галочка) и что — у части (черта).
    @Published private(set) var all = Set<String>()
    @Published private(set) var some = Set<String>()
    private let model: ProfilesModel
    var onClose: () -> Void = {}

    init(_ kind: Kind, ids: [UUID], model: ProfilesModel) {
        self.kind = kind
        self.ids = ids
        self.model = model
        count()
        rebuild()
    }

    var title: String { kind == .group ? String(localized: "Группа") : String(localized: "Теги") }
    var placeholder: String { kind == .group ? String(localized: "Найти или создать группу") : String(localized: "Найти или создать тег") }

    private var items: [(id: String, name: String)] {
        let cache = ProfileListCache.shared
        return kind == .group ? cache.groups.map { ($0.id.uuidString, $0.name) } : cache.tags.map { ($0.name, $0.name) }
    }

    private func count() {
        var n: [String: Int] = [:]
        let cache = ProfileListCache.shared, store = BrowserApp.shared.profiles
        for id in ids {
            let has = kind == .tags ? (cache.tagMap[id] ?? []) : [store.profile(id)?.groupID?.uuidString].compactMap { $0 }
            for key in has { n[key, default: 0] += 1 }
        }
        all = Set(n.filter { $0.value == ids.count }.keys)
        some = Set(n.keys).subtracting(all)
    }

    private func rebuild() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines), q = ProfileSearch.fold(typed)
        guard !q.isEmpty else {
            choices = (kind == .group && !(all.isEmpty && some.isEmpty) ? [.none] : []) + items.map { .item(id: $0.id, name: $0.name) }
            return
        }
        let hits = items.map { (item: $0, key: ProfileSearch.fold($0.name)) }.filter { $0.key.contains(q) }
        let same = hits.filter { $0.key == q }, starts = hits.filter { $0.key != q && $0.key.hasPrefix(q) }
        let rest = hits.filter { !$0.key.hasPrefix(q) }
        choices = (same + starts + rest).map { .item(id: $0.item.id, name: $0.item.name) } + (same.isEmpty ? [.create(typed)] : [])
    }

    func move(_ step: Int) {
        guard !choices.isEmpty else { return }
        guard let marked, let i = choices.firstIndex(of: marked) else { self.marked = step > 0 ? choices.first : choices.last; return }
        self.marked = choices[min(max(i + step, 0), choices.count - 1)]
    }

    /// Ввод: выбрать отмеченную строку и закрыть окошко.
    func submit() {
        guard let marked else { return }
        pick(marked)
        onClose()
    }

    /// Щелчок по строке. Группа у профиля одна — окошко закрывается; тегов бывает несколько — остаётся.
    func click(_ c: Choice) {
        pick(c)
        if kind == .group { onClose() }
    }

    private func pick(_ c: Choice) {
        switch (kind, c) {
        case (.group, .none): model.setGroup(ids, nil)
        case (.group, .item(let id, _)): if let g = UUID(uuidString: id) { model.setGroup(ids, g) }
        case (.group, .create(let n)): model.setGroup(ids, BrowserApp.shared.profiles.addGroup(n).id)
        case (.tags, .item(_, let n)): if all.contains(n) { model.removeTagBatch(ids, n) } else { model.addTag(ids, n) }
        case (.tags, .create(let n)): model.addTag(ids, n)
        case (.tags, .none): break
        }
        count()
        text = ""
        rebuild()
    }
}

struct NamePickerView: View {
    @ObservedObject var model: NamePickerModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField(model.placeholder, text: $model.text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { model.submit() }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onExitCommand { model.onClose() }
                .accessibilityLabel(Text(verbatim: model.title))
                .padding(10)
            if !model.choices.isEmpty {
                Divider()
                ScrollViewReader { at in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.choices, id: \.self) { row($0).id($0) }
                        }
                        .padding(5)
                    }
                    .onChange(of: model.marked) { _, m in if let m { at.scrollTo(m) } }
                }
                .frame(height: min(240, CGFloat(model.choices.count) * Self.rowHeight + 10))
            }
        }
        .frame(width: 270)
        .onAppear { focused = true }
    }

    private static let rowHeight: CGFloat = 25

    private func row(_ c: NamePickerModel.Choice) -> some View {
        let on = c == model.marked
        return Button { model.click(c) } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol(c)).frame(width: 14).opacity(symbol(c) == "circle" ? 0 : 1)
                Text(verbatim: title(c)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: Self.rowHeight)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .accessibilityAddTraits(isOn(c) ? .isSelected : [])
    }

    private func isOn(_ c: NamePickerModel.Choice) -> Bool { if case .item(let id, _) = c { model.all.contains(id) } else { false } }

    private func symbol(_ c: NamePickerModel.Choice) -> String {
        switch c {
        case .create: "plus"
        case .none: "circle"
        case .item(let id, _): model.all.contains(id) ? "checkmark" : model.some.contains(id) ? "minus" : "circle"
        }
    }

    private func title(_ c: NamePickerModel.Choice) -> String {
        switch c {
        case .none: String(localized: "Без группы")
        case .item(_, let n): n
        case .create(let n): String(localized: "Создать «\(n)»")
        }
    }
}

extension ProfilesModel {
    /// Окошко у строки таблицы; у кнопки полосы — `anchor: .mouse`.
    func pickGroup(_ ids: [UUID], anchor: InlinePrompt.Anchor? = nil) { pick(.group, ids, anchor) }
    func pickTags(_ ids: [UUID], anchor: InlinePrompt.Anchor? = nil) { pick(.tags, ids, anchor) }

    private func pick(_ kind: NamePickerModel.Kind, _ ids: [UUID], _ anchor: InlinePrompt.Anchor?) {
        guard !ids.isEmpty else { return }
        let m = NamePickerModel(kind, ids: ids, model: self)
        m.onClose = { InlinePrompt.close() }
        InlinePrompt.present(NamePickerView(model: m), anchor: anchor ?? .row(ids[0]))
    }
}
