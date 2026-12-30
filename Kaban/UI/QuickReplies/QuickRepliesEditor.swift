import AppKit
import SwiftUI

/// Окно «Быстрые ответы»: общий список и список профиля. Правка записывается сразу.
@MainActor
enum QuickRepliesEditor {
    private(set) static var window: NSWindow?
    /// Модель открытого окна: возврат удалённого ответа показывает его и там.
    private(set) static weak var model: QuickRepliesModel?

    static func show(profile: UUID?) {
        let known = profile.flatMap { BrowserApp.shared.usableProfile($0)?.id }
        window?.close()
        let m = QuickRepliesModel(profile: known)
        model = m
        let w = makeHostingWindow("Быстрые ответы", size: NSSize(width: 520, height: 460)) { QuickRepliesView(model: m) }
        window = w
        w.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class QuickRepliesModel: ObservableObject {
    let profile: UUID?
    /// Правим список профиля, а не общий.
    @Published var forProfile = false { didSet { if forProfile != oldValue { rows = QuickReplies.list(scope) } } }
    @Published var rows: [QuickReply] { didSet { if rows != oldValue, ownerAlive { QuickReplies.save(rows, profile: scope) } } }
    /// Профиль удалили при открытом окне — его личный список больше не пишется (иначе ответы удалённого профиля вернулись бы в базу).
    var ownerAlive: Bool { scope.map { BrowserApp.shared.usableProfile($0) != nil } ?? true }

    init(profile: UUID?) {
        self.profile = profile
        rows = QuickReplies.list(nil)
    }

    var scope: UUID? { forProfile ? profile : nil }
    var profileName: String { profile.map { BrowserApp.shared.profileName(.persistent($0)) } ?? "" }

    /// Пустой ответ в списке один: второй раз «Добавить» новую пустую строку не заводит.
    func add() {
        guard rows.last.map({ !$0.text.isEmpty }) ?? true, rows.count < QuickReplies.limit else { return }
        rows.append(QuickReply(text: ""))
    }

    /// Правка пишется сразу, поэтому удалённую фразу можно вернуть — в тот список, из которого её убрали.
    func remove(_ id: UUID) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let gone = rows.remove(at: i), from = scope
        guard !gone.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        UndoCenter.offerReporting(String(localized: "Ответ удалён"), actionName: String(localized: "удаление ответа"), in: QuickRepliesEditor.window,
                                  profiles: from.map { [$0] } ?? []) {
            Self.restore(gone, at: i, to: from)
        }
    }

    /// Вернуть удалённый ответ в список `scope`. Список читается из базы заново: редактор, из которого удаляли, мог
    /// закрыться, а ответы — измениться в новом окне; строки старой модели поверх этих правок не пишутся.
    /// Места в списке уже нет — ничего не меняется (лишний ответ молча вытеснил бы последний).
    static func restore(_ gone: QuickReply, at i: Int, to scope: UUID?) -> UndoOutcome {
        var list = QuickReplies.list(scope)
        guard !list.contains(where: { $0.id == gone.id }) else { return .restored }
        guard list.count < QuickReplies.limit else {
            return .failed(String(localized: "Ответ не возвращён: в списке уже \(QuickReplies.limit) ответов — больше не помещается."))
        }
        list.insert(gone, at: min(i, list.count))
        QuickReplies.save(list, profile: scope)
        guard QuickReplies.list(scope).contains(where: { $0.id == gone.id }) else {
            return .failed(String(localized: "Ответ не возвращён: запись не удалась. Проверьте свободное место на диске."))
        }
        if let open = QuickRepliesEditor.model, open.scope == scope { open.reload() }
        return .restored
    }

    /// Показать список из базы заново. Строка, которую добавили и ещё не заполнили, остаётся (в базе пустых нет).
    func reload() {
        let blank = rows.last.flatMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : nil }
        rows = QuickReplies.list(scope) + (blank.map { [$0] } ?? [])
    }

    /// «6 вариантов» — сколько разных текстов получится; nil — вариантов нет.
    static func variantsText(_ text: String) -> String? {
        let n = TextVariants.count(text)
        return n > 1 ? String(localized: "вариантов: \(n)") : nil
    }
}

struct QuickRepliesView: View {
    @ObservedObject var model: QuickRepliesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.profile != nil {
                Picker("Список", selection: $model.forProfile) {
                    Text("Для всех профилей").tag(false)
                    Text("Только «\(model.profileName)»").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if model.rows.isEmpty {
                EmptyPane("Ответов пока нет", "text.bubble", "Добавьте частую фразу — она вставится в поле ввода по ⌃⌘R, из ⌘K или правой кнопкой.") {
                    Button("Добавить ответ") { model.add() }
                }
            } else {
                ScrollView {
                    VStack(spacing: 8) { ForEach($model.rows) { $row in line($row) } }.padding(.vertical, 2)
                }
                Button { model.add() } label: { Label("Добавить ответ", systemImage: "plus") }
            }
            Text(verbatim: String(localized: "{Привет|Здравствуйте} — случайный вариант, {имя} — имя профиля."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 320, alignment: .top)
    }

    private func line(_ row: Binding<QuickReply>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Текст ответа", text: row.text, axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder)
                if row.wrappedValue.text.count > QuickReplies.maxLength {
                    Label("Сохранятся только первые \(QuickReplies.maxLength) знаков", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if let v = QuickRepliesModel.variantsText(row.wrappedValue.text) { Text(verbatim: v).font(.caption).foregroundStyle(.secondary) }
            }
            IconButton("Удалить ответ", "trash") { model.remove(row.wrappedValue.id) }
        }
    }
}
