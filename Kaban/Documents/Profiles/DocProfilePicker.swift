import AppKit
import SwiftUI

/// Окошко «Связать с профилем…»: набрал часть имени — Ввод.
@MainActor
final class DocProfilePickerModel: ObservableObject {
    /// Больше строк не показываем: дальше быстрее дописать имя.
    static let shown = 50

    @Published var text = "" { didSet { if text != oldValue { search() } } }
    @Published private(set) var found: [Profile] = []
    @Published private(set) var total = 0
    @Published private(set) var marked: UUID?
    private let all: [(profile: Profile, key: String)]
    let pick: (UUID) -> Void
    var onClose: () -> Void = {}

    init(_ pick: @escaping (UUID) -> Void) {
        self.pick = pick
        // Недавние — первыми: связывают чаще всего то, с чем работают сейчас.
        all = BrowserApp.shared.profiles.profiles.filter { $0.state == .active }
            .sorted { ($0.lastOpenedAt ?? .distantPast, $1.name) > ($1.lastOpenedAt ?? .distantPast, $0.name) }
            .map { ($0, ProfileSearch.fold($0.name)) }
        search()
    }

    private func search() {
        let words = ProfileSearch.words(text), whole = words.joined(separator: " ")
        var hits = all
        if !words.isEmpty {
            let match = all.filter { p in words.allSatisfy(p.key.contains) }
            // Точное имя — первым: среди полусотни недавних «Магазин 1…50» сам «Магазин» в список не попадал.
            hits = match.filter { $0.key == whole } + match.filter { $0.key != whole && $0.key.hasPrefix(whole) } + match.filter { !$0.key.hasPrefix(whole) }
        }
        total = hits.count
        found = hits.prefix(Self.shown).map(\.profile)
        marked = words.isEmpty ? nil : found.first?.id
    }
    func move(_ step: Int) {
        guard !found.isEmpty else { return }
        guard let i = found.firstIndex(where: { $0.id == marked }) else { marked = (step > 0 ? found.first : found.last)?.id; return }
        marked = found[min(max(i + step, 0), found.count - 1)].id
    }
    func submit() { if let marked { choose(marked) } }
    func choose(_ id: UUID) { onClose(); pick(id) }
}

struct DocProfilePickerView: View {
    @ObservedObject var model: DocProfilePickerModel
    @FocusState private var focused: Bool
    private static let rowHeight: CGFloat = 25

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Имя профиля", text: $model.text)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { model.submit() }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onExitCommand { model.onClose() }
                .padding(10)
            Divider()
            if model.found.isEmpty {
                Text(model.text.isEmpty ? "Профилей пока нет" : "Такого профиля нет").font(.callout).foregroundStyle(.secondary).padding(12)
            } else {
                ScrollViewReader { at in
                    ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach(model.found) { row($0).id($0.id) } }.padding(5) }
                        .onChange(of: model.marked) { _, m in if let m { at.scrollTo(m) } }
                }
                .frame(height: min(240, CGFloat(model.found.count) * Self.rowHeight + 10))
                if model.total > model.found.count {
                    Divider()
                    Text("Показаны не все: допишите имя").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }
        .frame(width: 280)
        .onAppear { focused = true }
    }

    private func row(_ p: Profile) -> some View {
        let on = p.id == model.marked
        return Button { model.choose(p.id) } label: {
            HStack(spacing: 7) {
                Circle().fill(Color(nsColor: ProfileColorPalette.color(p.color))).frame(width: 9, height: 9).accessibilityHidden(true)
                Text(verbatim: p.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).frame(height: Self.rowHeight)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .accessibilityLabel(Text(verbatim: p.name)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

@MainActor
enum DocProfilePicker {
    private static weak var popover: NSPopover?

    static func show(_ c: DocSheetController, rows: ClosedRange<Int>) {
        popover?.close()
        let sheet = c.index
        let m = DocProfilePickerModel { [weak c] id in
            // Пока выбирали, могли перейти на другой лист: связываются строки того, с которого позвали.
            guard let c, c.index == sheet else { return }
            c.link(rows, to: id)
            c.view?.takeFocus()
        }
        guard let v = c.view, v.window != nil else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        p.contentViewController = NSHostingController(rootView: DocProfilePickerView(model: m))
        m.onClose = { [weak p] in p?.close() }
        c.view?.show(CellRef(rows.lowerBound, c.selection.active.column))
        let ref = CellRef(rows.lowerBound, c.selection.active.column), pane = v.pane(for: ref)
        p.show(relativeTo: v.rect(ref), of: pane, preferredEdge: .maxY)
        popover = p
    }
}
