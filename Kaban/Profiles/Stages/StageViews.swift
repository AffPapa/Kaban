import SwiftUI

/// Этапы в боковом меню пульта: счётчики, переход к профилям этапа, правка.
struct StageSidebarSection: View {
    @ObservedObject var model: ControlCenterModel
    let profiles: ProfilesModel
    let counts: SidebarCounts
    /// nil — человек раздел не сворачивал и не раскрывал: решает `SidebarLayout.stagesOpen`.
    @AppStorage("controlCenter.stagesExpanded") private var chosen: Bool?

    var body: some View {
        let store = BrowserApp.shared.profiles
        let expanded = chosen ?? SidebarLayout.current.stagesOpen
        var selected: UUID? { if model.pane == .profiles, case .stage(let id) = profiles.section { return id }; return nil }
        // Пустые готовые этапы не занимают место; пустой свой — виден: его только что завели.
        let shown = store.stages.filter { (counts.byStage[$0.id] ?? 0) > 0 || $0.key == nil || $0.id == selected }
        if PultScale.showsStages(counts.active, selected: selected != nil), !shown.isEmpty, SidebarLayout.current.shows(.stages, selected: selected != nil) {
            Section(isExpanded: Binding(get: { expanded }, set: { chosen = $0 })) {
                ForEach(shown) { s in
                    Label { Text(s.title).lineLimit(1) } icon: {
                        Image(systemName: "circle.fill").font(.caption).foregroundStyle(Color(nsColor: ProfileColorPalette.color(s.color)))
                    }
                    .badge(counts.byStage[s.id] ?? 0)
                    .tag(ControlSidebarItem.profiles(.stage(s.id)))
                    .dropDestination(for: String.self) { items, _ in profiles.drop(items, on: .stage(s.id)) }
                    .contextMenu {
                        Button(WorkSetActions.openAllTitle) { WorkSet.openAndTile(store.active.filter { store.stageBook.stage($0.status)?.id == s.id }.map(\.id)) }
                        Button("Настроить этапы…") { StageEditor.show() }
                        LaunchStartToggle(item: .profiles(.stage(s.id)))
                    }
                }
            } header: {
                SidebarSectionHeader(item: .stages, count: shown.count, expanded: expanded).contextMenu {
                    Button("Настроить этапы…") { StageEditor.show() }
                    Divider()
                    SidebarHideItems(item: .stages)
                }
            }
        }
    }
}

/// Окно «Этапы»: добавить, переименовать, покрасить, переставить, удалить с переносом профилей.
struct StageEditor: View {
    let store: ProfileStore
    let onClose: () -> Void
    @State private var stages: [ProfileStage]
    @State private var fresh = ""
    @State private var deleting: ProfileStage?
    @State private var problem: String?
    /// Этап, чьё название правили последним: его двигают кнопки «Выше» и «Ниже».
    @State private var current: UUID?
    /// Удалён только что и без вопроса — можно вернуть.
    @State private var removed: ProfileStage?

    init(store: ProfileStore, deleting: ProfileStage? = nil, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        _stages = State(initialValue: store.stages)
        _deleting = State(initialValue: deleting)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Этапы").font(.headline)
            List {
                ForEach(stages) { s in
                    StageEditorRow(stage: s, rename: { rename(s, $0) }, paint: { store.setStageColor(s.id, $0); refresh() }, delete: { ask(s) },
                                   focused: { current = s.id })
                        .listRowBackground(current == s.id ? RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)).padding(.horizontal, 6) : nil)
                }
                .onMove { from, to in
                    guard let i = from.first else { return }
                    store.moveStage(stages[i].id, to: to > i ? to - 1 : to)
                    refresh()
                }
            }
            .frame(minHeight: 220)
            if let s = deleting { StageDeleteBar(stage: s, others: stages.filter { $0.id != s.id }, count: store.profileIDs(inStage: s.id).count,
                                                 onDelete: { store.deleteStage(s.id, moveTo: $0); deleting = nil; refresh() }, onCancel: { deleting = nil }) }
            if let s = removed {
                HStack(spacing: 6) {
                    Text("Этап «\(s.title)» удалён").foregroundStyle(.secondary).lineLimit(1)
                    Button("Вернуть") { store.restoreStage(s); removed = nil; refresh() }.buttonStyle(.hitLink)
                }
                .font(.callout)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                TextField("Новый этап", text: $fresh, prompt: Text("Новый этап")).labelsHidden().onSubmit(add)
                Button("Добавить", action: add).disabled(fresh.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                ControlGroup {
                    moveButton("Выше", "chevron.up", -1, .upArrow)
                    moveButton("Ниже", "chevron.down", 1, .downArrow)
                }
                .fixedSize()
                Spacer()
                Button("Готово", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 420, height: 440)
    }

    private func refresh() { stages = store.stages }

    /// Порядок с клавиатуры (⌥⌘↑ и ⌥⌘↓) — то же, что перетаскивание строки.
    private func moveButton(_ title: LocalizedStringKey, _ image: String, _ step: Int, _ key: KeyEquivalent) -> some View {
        let at = stages.firstIndex { $0.id == current }
        return Button { if let at { store.moveStage(stages[at].id, to: at + step); refresh() } } label: { Label(title, systemImage: image).labelStyle(.iconOnly) }
            .keyboardShortcut(key, modifiers: [.command, .option])
            .disabled(at.map { !stages.indices.contains($0 + step) } ?? true)
            .help("Щёлкните по этапу и передвиньте его (⌥⌘↑, ⌥⌘↓) или перетащите строку мышью")
    }

    private func add() {
        let known = Set(stages.map(\.id))
        guard let id = store.addStage(fresh, color: .teal) else { return }
        problem = known.contains(id) ? String(localized: "Такой этап уже есть") : nil
        fresh = ""
        refresh()
    }

    private func rename(_ s: ProfileStage, _ name: String) {
        problem = store.renameStage(s.id, to: name) ? nil : String(localized: "Такой этап уже есть")
        refresh()
    }

    /// Профилей на этапе нет — удаляем сразу; есть — спрашиваем, куда их перенести.
    private func ask(_ s: ProfileStage) {
        problem = nil
        removed = nil
        guard store.profileIDs(inStage: s.id).isEmpty else { deleting = s; return }
        store.deleteStage(s.id, moveTo: nil)
        removed = s
        refresh()
    }

    @MainActor static func show() {
        guard let host = ControlCenter.window else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        // Лист держит свой вид, вид — замыкание закрытия: сам лист в нём слабо, иначе закрытый лист не уходит из памяти.
        sheet.contentViewController = NSHostingController(rootView: StageEditor(store: BrowserApp.shared.profiles) { [weak host, weak sheet] in if let sheet { host?.endSheet(sheet) } })
        host.beginSheet(sheet)
    }
}

private struct StageEditorRow: View {
    let stage: ProfileStage
    let rename: (String) -> Void
    let paint: (ProfileColor) -> Void
    let delete: () -> Void
    let focused: () -> Void
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack {
            Menu {
                ForEach(ProfileColor.allCases, id: \.self) { c in Button(c.title) { paint(c) } }
            } label: {
                // Готовая цветная картинка: значок в подписи меню система красит цветом текста.
                if let dot = ProfileStatusMenu.dot(ProfileColorPalette.color(stage.color)) { Image(nsImage: dot).renderingMode(.original) }
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text("Цвет этапа"))
            TextField("Название этапа", text: $name).labelsHidden().textFieldStyle(.plain).focused($editing)
                .onSubmit(commit)
                .onChange(of: editing) { _, now in if now { focused() } else { commit() } }
            Button(action: delete) { Image(systemName: "trash") }
                .buttonStyle(.hitBorderless)
                .help("Удалить этап")
                .accessibilityLabel(Text("Удалить этап"))
        }
        .onAppear { name = stage.title }
        .onChange(of: stage.title) { _, t in name = t }
    }

    private func commit() {
        guard name != stage.title else { return }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = stage.title } else { rename(name) }
    }
}

/// «Куда перенести профили?» — при удалении этапа, на котором они стоят.
struct StageDeleteBar: View {
    let stage: ProfileStage
    let others: [ProfileStage]
    let count: Int
    let onDelete: (UUID?) -> Void
    let onCancel: () -> Void
    @State private var target: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("На этапе «\(stage.title)» профилей: \(count). Куда их перенести?").fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Куда перенести", selection: $target) {
                    Text("Без этапа").tag(UUID?.none)
                    ForEach(others) { Text($0.title).tag(Optional($0.id)) }
                }
                .labelsHidden()
                Button("Отмена", action: onCancel)
                Button("Удалить", role: .destructive) { onDelete(target) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
    }
}
