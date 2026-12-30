// Окно «Свой текст в каждое окно».
import AppKit
import SwiftUI

/// Что набрано в окне «Свой текст в каждое окно». Живёт только в памяти: тексты на диск не пишутся.
@MainActor
final class SyncTextModel: ObservableObject {
    static let shared = SyncTextModel()

    @Published var mode: SyncText.Mode = .list { didSet { clearResults() } }
    @Published var list = "" { didSet { clearResults() } }
    @Published var template = "" { didSet { clearResults() } }
    @Published var seed = UInt64.random(in: .min ... .max) { didSet { clearResults() } }
    /// Почему не вставили.
    @Published var problem: String?
    /// Показать у окон итог последней вставки (правка текста его убирает).
    @Published private(set) var showsResults = false

    var text: String { mode == .list ? list : template }

    func texts(for names: [String]) -> [String?] { SyncText.assign(mode, text: text, names: names, seed: seed) }

    /// Что на самом деле ушло в каждое окно при последней вставке. Окно закрыли или сменили главное — строки
    /// раскладываются по окнам заново, и отметка «вставлено» у чужого текста была бы неправдой.
    private(set) var sent: [ObjectIdentifier: String] = [:]

    /// Показывать ли итог у строки: только если в это окно уходил именно этот текст.
    func showsResult(for id: ObjectIdentifier, text: String?) -> Bool { showsResults && text != nil && sent[id] == text }

    private func clearResults() { showsResults = false; problem = nil }

    func insert(session: SyncSession) async {
        let windows = session.allWindows
        let texts = texts(for: windows.map { BrowserApp.shared.profileName($0.ref) })
        var map: [ObjectIdentifier: String] = [:]
        for (w, t) in zip(windows, texts) { if let t { map[ObjectIdentifier(w)] = t } }
        sent = map
        showsResults = true
        problem = await session.insert(map)
        if problem != nil { showsResults = false }
    }
}

/// Окно «Свой текст в каждое окно» — открывается с маленькой панели и закрывается вместе с ней.
@MainActor
enum SyncTextPanel {
    private(set) static var panel: NSPanel?

    static func show() {
        let p = panel ?? FloatingPanel.make(String(localized: "Свой текст в каждое окно"), SyncTextView(session: .shared, model: .shared),
                                            size: NSSize(width: 420, height: 460), style: [.closable, .resizable], name: "KabanSyncText", corner: nil)
        p.contentMinSize = NSSize(width: 380, height: 380)
        panel = p
        KabanLock.shared.front(p, key: true)   // в панели тексты для профилей: запертый Kaban её не показывает
    }

    static func hide() { panel?.orderOut(nil) }
}

struct SyncTextView: View {
    @ObservedObject var session: SyncSession
    @ObservedObject var model: SyncTextModel

    private struct Row: Identifiable {
        let id: ObjectIdentifier
        let number: Int
        let name: String
        let text: String?
    }

    private var rows: [Row] {
        let windows = session.allWindows
        let names = windows.map { BrowserApp.shared.profileName($0.ref) }
        let texts = model.texts(for: names)
        return windows.indices.map { Row(id: ObjectIdentifier(windows[$0]), number: $0 + 1, name: ProfileNameMask.name(windows[$0].ref), text: texts[$0]) }
    }

    var body: some View {
        let rows = rows
        let ready = rows.filter { $0.text != nil }.count
        VStack(alignment: .leading, spacing: 10) {
            Picker("Откуда текст", selection: $model.mode) {
                ForEach(SyncText.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(model.mode == .list ? "Строка на окно: первая — главному, дальше по порядку."
                                     : "Один текст на все окна. Варианты — {привет|здравствуйте}: каждому окну достанется свой.")
                .note()
            TextEditor(text: model.mode == .list ? $model.list : $model.template)
                .font(.body)
                .frame(minHeight: 80, maxHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                .accessibilityLabel(Text("Текст для вставки"))
            if model.mode == .template {
                HStack {
                    Button("Имя профиля") { model.template += SyncText.Field.name.token }
                        .help("Добавить в конец текста: у каждого окна подставится имя его профиля")
                    Button("Номер") { model.template += SyncText.Field.number.token }
                        .help("Добавить в конец текста: у каждого окна подставится его номер")
                    Spacer()
                    Button("Другие варианты") { model.seed = .random(in: .min ... .max) }
                        .disabled(!model.template.contains("|"))
                }
                .controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) { ForEach(rows) { row($0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80)
            notes(rows)
            HStack {
                Text("Вставится в поле, где стоит курсор главного окна.")
                    .note()
                Spacer()
                if session.progress != nil {
                    Button("Прервать") { session.cancelPending() }
                } else {
                    Button("Вставить во все") { Task { await model.insert(session: session) } }
                        .disabled(ready == 0 || session.isPaused)
                }
            }
        }
        .padding(12)
        .frame(minWidth: 380, minHeight: 380)
    }

    private func row(_ r: Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(r.number)").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
            Text(verbatim: r.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(width: 90, alignment: .leading)
            if let t = r.text {
                Text(verbatim: t).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("ничего не вставим").foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.showsResult(for: r.id, text: r.text) { result(session.typed[r.id]) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func result(_ o: SyncTypeOutcome?) -> some View {
        if let o {
            if o == .done {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel(Text(o.title))
            } else {
                Text(o.title).font(.caption).foregroundStyle(.orange)
            }
        } else if session.progress != nil {
            ProgressView().controlSize(.mini)
        } else {
            Text(SyncTypeOutcome.stopped.title).font(.caption).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func notes(_ rows: [Row]) -> some View {
        let extra = model.mode == .list ? SyncText.lines(model.list).count - rows.count : 0
        let same = SyncText.repeats(rows.map(\.text))
        if let p = model.problem {
            Text(p).note(.orange)
        } else if model.showsResults, session.progress == nil {
            Text("Правки этого поля в главном окне остальные не повторяют, пока оно не опустеет: у каждого окна свой текст.")
                .note()
        } else if extra > 0 {
            Text("Лишних строк: \(extra) — окон меньше.").font(.caption).foregroundStyle(.orange)
        } else if same > 0 {
            Text("Повторяющихся текстов: \(same)").font(.caption).foregroundStyle(.secondary)
        }
    }
}
