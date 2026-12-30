import AppKit
import SwiftUI

/// Образец массового переименования: текст и номер по порядку — «Магазин 001», «Магазин 002»…
struct ProfileRenamePattern: Equatable {
    /// Текст перед номером; пустой — имя из одного номера.
    var text = ""
    /// Номер первого профиля.
    var start = 1
    /// Наименьшее число знаков в номере: короткий номер дополняется нулями («007»), длинный не обрезается.
    var digits = 3

    static let maxDigits = 6
    static let maxStart = 999_999
    static let maxTextLength = 80

    /// Текст, каким он войдёт в имя: одна строка без управляющих знаков, без пробелов в начале.
    var cleanText: String {
        let one = ProfileStore.oneLine(text)
        return String(one.drop(while: \.isWhitespace).prefix(Self.maxTextLength))
    }

    /// Имя профиля под номером `index` (с нуля). Между текстом и номером — пробел, если текст кончается буквой
    /// или цифрой («Магазин 001»); после своего разделителя пробела нет («shop_001», «Клиент №001»).
    func name(_ index: Int) -> String { Self.name(text: cleanText, number: number(index), digits: digits) }

    func number(_ index: Int) -> Int { min(max(start, 0), Self.maxStart) + index }

    static func name(text: String, number: Int, digits: Int) -> String {
        let width = min(max(digits, 1), maxDigits)
        let raw = String(number)
        let padded = String(repeating: "0", count: max(0, width - raw.count)) + raw
        guard let last = text.last else { return padded }
        return last.isLetter || last.isNumber ? "\(text) \(padded)" : text + padded
    }

    /// Строки предпросмотра: первые `head` профилей и последний — без прохода по всем выделенным.
    struct Preview: Equatable {
        struct Line: Equatable, Identifiable {
            let id: UUID
            let old: String
            let new: String
        }
        var first: [Line] = []
        /// Сколько профилей между первыми строками и последней.
        var skipped = 0
        var last: Line?
    }

    @MainActor
    func preview(_ ids: [UUID], head: Int = 5) -> Preview {
        let store = BrowserApp.shared.profiles
        func line(_ i: Int) -> Preview.Line { .init(id: ids[i], old: store.profile(ids[i])?.name ?? "", new: name(i)) }
        var p = Preview()
        p.first = (0..<min(head, ids.count)).map(line)
        if ids.count > head {
            p.last = line(ids.count - 1)
            p.skipped = ids.count - head - 1
        }
        return p
    }
}

/// Массовое переименование выделенных профилей по образцу — сразу, с общим «Вернуть».
@MainActor
enum ProfileBulkRename {
    /// Последний образец — подставляется в лист в следующий раз (до перезапуска).
    static var lastPattern = ProfileRenamePattern()

    /// Профили, которые можно переименовать, в порядке `ids` (порядок строк таблицы): есть в базе и не удаляются.
    static func targets(_ ids: [UUID]) -> [UUID] {
        let store = BrowserApp.shared.profiles
        var seen = Set<UUID>()
        return ids.filter { id in seen.insert(id).inserted && store.profile(id).map { $0.state != .pendingDeletion } == true }
    }

    /// Переименовать. Номера идут по порядку `ids`; профиль, у которого имя и так такое, считается, но не пишется.
    /// «Вернуть» возвращает прежнее имя только там, где имя всё ещё то, что поставило переименование: поправленное
    /// после этого руками остаётся. Возвращает число переименованных.
    @discardableResult
    static func apply(_ ids: [UUID], pattern: ProfileRenamePattern) -> Int {
        let store = BrowserApp.shared.profiles
        let ids = targets(ids)
        var old: [UUID: String] = [:], new: [UUID: String] = [:]
        var order: [UUID] = []
        for (i, id) in ids.enumerated() {
            guard let p = store.profile(id) else { continue }
            let name = pattern.name(i)
            guard p.name != name else { continue }
            old[id] = p.name; new[id] = name
            order.append(id)
        }
        guard !order.isEmpty, store.update(ids: order, { p in if let n = new[p.id] { p.name = n } }) else { return 0 }
        lastPattern = pattern
        UndoCenter.offerReporting(String(localized: "Переименовано профилей: \(order.count)"), actionName: String(localized: "переименование профилей")) {
            restore(order, old: old, new: new).outcome
        }
        return order.count
    }

    /// Возврат: что вернулось, что нет и почему (те же слова, что у остальных массовых правок).
    static func restore(_ order: [UUID], old: [UUID: String], new: [UUID: String]) -> ProfileBulkRestoreReport {
        let store = BrowserApp.shared.profiles
        var report = ProfileBulkRestoreReport(total: order.count)
        var back: [UUID] = []
        for id in order {
            guard let p = store.profile(id), p.state != .pendingDeletion else { report.missed[.deleted, default: 0] += 1; continue }
            if p.name == new[id] { back.append(id) } else if p.name != old[id] { report.missed[.changedSince, default: 0] += 1 }
        }
        guard !back.isEmpty else { return report }
        if store.update(ids: back, { p in if let n = old[p.id] { p.name = n } }) { report.touched = back.count } else { report.missed[.notSaved, default: 0] += back.count }
        return report
    }

    /// Лист «Переименовать профили» на пульте.
    static func show(_ ids: [UUID]) {
        let ids = targets(ids)
        guard let host = ControlCenter.window, host.attachedSheet == nil, !ids.isEmpty else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        // Лист держит свой вид, вид — замыкание закрытия: сам лист в нём слабо, иначе закрытый лист не уходит из памяти.
        sheet.contentViewController = NSHostingController(rootView: ProfileBulkRenameSheet(ids: ids, pattern: lastPattern) { [weak host, weak sheet] in if let sheet { host?.endSheet(sheet) } })
        host.beginSheet(sheet)
    }
}

/// Лист массового переименования: образец, предпросмотр первых строк и последней, «Переименовать».
struct ProfileBulkRenameSheet: View {
    let ids: [UUID]
    @State var pattern: ProfileRenamePattern
    let close: () -> Void
    @FocusState private var textFocused: Bool

    static func title(_ count: Int) -> String { String(localized: "Переименовать профили: \(count)") }

    var body: some View {
        let preview = pattern.preview(ids)
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.title(ids.count)).sheetTitle().padding([.horizontal, .top], 20)
            Text("Имена по образцу: текст и номер по порядку строк таблицы.").font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.top, 2)
            Form {
                TextField("Текст", text: $pattern.text, prompt: Text("Магазин"))
                    .focused($textFocused)
                    .onSubmit(rename)
                // Число и стрелки — у правого края строки, как остальные значения листа.
                LabeledContent("Начать с номера") {
                    HStack(spacing: 6) {
                        TextField("Начать с номера", value: $pattern.start, format: .number.grouping(.never))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
                        Stepper("Начать с номера", value: $pattern.start, in: 0...ProfileRenamePattern.maxStart).labelsHidden()
                    }
                }
                LabeledContent("Знаков в номере") {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(pattern.digits)").monospacedDigit()
                        Stepper("Знаков в номере", value: $pattern.digits, in: 1...ProfileRenamePattern.maxDigits).labelsHidden()
                    }
                }
                Section {
                    ForEach(preview.first) { line(_: $0) }
                    if preview.skipped > 0 {
                        Text("… и ещё \(preview.skipped)").foregroundStyle(.secondary)
                    }
                    if let last = preview.last { line(last) }
                } header: {
                    Text("Что получится")
                } footer: {
                    Text("После переименования появится «Вернуть». Имена, которые вы потом поправите руками, возврат не тронет.")
                        .font(.caption)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Отмена", action: close).keyboardShortcut(.cancelAction)
                Button("Переименовать", action: rename).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460)
        .onAppear { DispatchQueue.main.async { textFocused = true } }
    }

    private func line(_ l: ProfileRenamePattern.Preview.Line) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: l.old).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(verbatim: l.new).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func rename() {
        close()
        ProfileBulkRename.apply(ids, pattern: pattern)
    }
}
