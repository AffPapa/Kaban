import AppKit
import SwiftUI

/// Заметка профиля в строке таблицы: в столбце «Заметка» видна её первая строка, правится она прямо на месте.
/// Остальные строки длинной заметки правка в строке не трогает — они остаются в карточке профиля.
enum ProfileNote {
    /// Длиннее в строке не набирают (длинная заметка — в карточке).
    static let maxInline = 300

    /// Первая непустая строка заметки — то, что показывает столбец. Строки делит любой перевод строки
    /// (`LF`, `CRLF`, одиночный `CR` — такой остаётся в заметке после таблицы CSV).
    static func firstLine(_ note: String) -> String {
        firstLineRange(note).map { String(note[$0]) } ?? ""
    }

    /// Где в заметке её первая непустая строка (без перевода строки после неё).
    private static func firstLineRange(_ note: String) -> Range<String.Index>? {
        var start = note.startIndex
        var i = start
        while i < note.endIndex {
            if note[i].isNewline {
                if start < i { return start..<i }
                start = note.index(after: i)
            }
            i = note.index(after: i)
        }
        return start < i ? start..<i : nil
    }

    /// Заметка с новой первой строкой. Пустой текст убирает первую строку (тогда на виду следующая);
    /// у пустой заметки новый текст становится заметкой целиком. Переводы строк из набранного убираются.
    /// Остальные строки и их разделители остаются как были. Длина: не больше `maxInline`, но строку, которая
    /// уже была длиннее (её записали в карточке), правка в таблице не укорачивает.
    static func replacingFirstLine(_ note: String, with text: String) -> String {
        let found = firstLineRange(note)
        let limit = max(maxInline, found.map { note[$0].count } ?? 0)
        let line = String(String(text.map { $0.isNewline ? " " : $0 }).trimmingCharacters(in: .whitespaces).prefix(limit))
        guard let found else { return line }
        var out = note
        if line.isEmpty {
            let end = found.upperBound < note.endIndex ? note.index(after: found.upperBound) : found.upperBound
            out.removeSubrange(found.lowerBound..<end)
        } else {
            out.replaceSubrange(found, with: line)
        }
        // Заметка не начинается и не кончается пустыми строками.
        while out.first?.isNewline == true { out.removeFirst() }
        while out.last?.isNewline == true { out.removeLast() }
        return out
    }

    /// С чем открывается поле правки: первая строка, как её показывает столбец, — при «Скрывать логины»
    /// логин из строки «Логин: …» скрыт и в поле.
    @MainActor static func editorLine(_ note: String) -> String { firstLine(AccountNote.shown(note)) }

    /// Что записать первой строкой по набранному в поле. Скрытый логин, оставшийся в тексте как был показан,
    /// заменяется настоящим: звёздочки вместо логина в заметку не попадают.
    @MainActor static func typedLine(_ text: String, note: String) -> String {
        let raw = firstLine(note), shown = editorLine(note)
        guard raw != shown, !shown.isEmpty, let r = text.range(of: shown) else { return text }
        return text.replacingCharacters(in: r, with: raw)
    }

    /// Подсказка: заметка целиком и как её поправить.
    static func help(note: String, canEdit: Bool) -> String {
        let how = canEdit ? String(localized: "Щёлкните, чтобы изменить заметку прямо здесь")
                          : String(localized: "Выделите строку и щёлкните по заметке, чтобы изменить её прямо здесь")
        let t = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? how : t + "\n\n" + how
    }
}

/// Какую заметку сейчас правят прямо в строке таблицы (одну на всю таблицу, как название после «+»).
@MainActor
final class ProfileNoteEdit: ObservableObject {
    static let shared = ProfileNoteEdit()
    @Published var id: UUID? { didSet { if id != oldValue { draft = nil } } }
    /// Набранное в поле, пока правка не закончена. Строка ушла с экрана (прокрутка, фильтр) и вернулась — поле
    /// открывается с набранным текстом, а не с прежней заметкой: текст не теряется.
    private(set) var draft: String?

    /// Поле сообщает, что в нём набрано.
    func typed(_ id: UUID, _ text: String) { if self.id == id { draft = text } }

    /// С чем открыть поле правки заметки профиля: с набранным ранее или с первой строкой заметки.
    func fieldText(_ id: UUID, line: String) -> String { self.id == id ? draft ?? line : line }

    /// Сколько ждать после щелчка по заметке, прежде чем начать правку: второй щелчок за это время — двойной,
    /// он открывает профиль, как двойной щелчок по любому месту строки. Как переименование в Finder.
    static var clickDelay: TimeInterval = NSEvent.doubleClickInterval
    /// Что делает двойной щелчок по заметке. Подменяется в тестах (там окна не нужны).
    static var doubleClick: @MainActor (UUID) -> Void = { ProfilesWindow.model.primaryAction([$0]) }

    private var pending: (id: UUID, work: DispatchWorkItem)?

    /// Щелчок по заметке выделенной строки: правка начнётся после паузы двойного щелчка; второй щелчок — открыть профиль.
    func clicked(_ id: UUID) {
        if let p = pending {
            p.work.cancel()
            pending = nil
            if p.id == id { Self.doubleClick(id); return }
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pending?.id == id else { return }
                self.pending = nil
                self.id = id
            }
        }
        pending = (id, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.clickDelay, execute: work)
    }

    /// Записать набранное (первая строка заметки) и выйти из правки. База запись не приняла — правка остаётся
    /// открытой с набранным текстом: его можно записать ещё раз (Ввод) или бросить (Esc).
    func commit(_ id: UUID, _ text: String) {
        if ProfilesWindow.model.saveNoteLine(id, text) == .failed {
            if self.id == id { draft = text }
            Toast.show("Заметка не записана: база не приняла запись. Текст остался в поле — нажмите Ввод ещё раз.", in: Toast.controlCenterWindow)
            return
        }
        if self.id == id { self.id = nil }
    }

    /// Выделение сменилось, пока щелчок ждал паузы двойного щелчка: правка заметки прежнего профиля уже не нужна —
    /// иначе её поле появилось бы позже и забрало ввод (и сбросило бы правку, открытую у другого профиля).
    func selectionMoved(_ selection: Set<UUID>) {
        guard let p = pending, selection != [p.id] else { return }
        p.work.cancel()
        pending = nil
    }

    func cancel() {
        pending?.work.cancel()
        pending = nil
        id = nil
    }
}

@MainActor
extension ProfilesModel {
    /// «Заметка…» из меню строки: строка выделяется, и заметка правится прямо в ней.
    func editNote(_ id: UUID) {
        guard let p = BrowserApp.shared.profiles.profile(id), p.state != .pendingDeletion else { return }
        if selection != [id] { selection = [id] }
        ProfileNoteEdit.shared.id = id
    }

    /// Чем кончилась запись заметки из строки таблицы.
    enum NoteSave { case saved, same, failed }

    /// Записать первую строку заметки профиля. Сделано сразу; «Заметка изменена · Вернуть» и ⌘Z возвращают прежнюю
    /// заметку целиком. Плашка — и для одного профиля: столбец «Заметка» может быть скрыт, и правку в строке не видно.
    /// Возвращает true, если заметка поменялась.
    @discardableResult
    func setNoteLine(_ id: UUID, _ text: String) -> Bool { saveNoteLine(id, text) == .saved }

    /// То же, с честным итогом: записано, менять было нечего или база запись не приняла.
    /// Текст, с которым поле открылось (в том числе со скрытым логином), — «менять нечего»: заметка не трогается
    /// совсем, длинная первая строка не обрезается.
    func saveNoteLine(_ id: UUID, _ text: String) -> NoteSave {
        let store = BrowserApp.shared.profiles
        guard let p = store.profile(id), p.state != .pendingDeletion else { return .same }
        guard text != ProfileNote.editorLine(p.note) else { return .same }
        let note = ProfileNote.replacingFirstLine(p.note, with: ProfileNote.typedLine(text, note: p.note))
        guard note != p.note else { return .same }
        let name = p.name
        bulkEdit([id], fields: .note, actionName: String(localized: "изменение заметки"),
                 message: { _ in
                     note.isEmpty ? String(localized: "Заметка убрана: «\(name)»") : String(localized: "Заметка изменена: «\(name)»")
                 }, toast: true) {
            store.update(id) { $0.note = note }
        }
        return store.profile(id)?.note == note ? .saved : .failed
    }
}

/// Поле правки заметки в строке (в столбце «Заметка», а когда он скрыт — рядом с названием профиля).
struct ProfileNoteEditField: View {
    let id: UUID
    let line: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Заметка", text: $text, prompt: Text("Заметка"))
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .focused($focused)
            .onAppear {
                text = ProfileNoteEdit.shared.fieldText(id, line: line)
                DispatchQueue.main.async { focused = true }
            }
            .onChange(of: text) { _, now in ProfileNoteEdit.shared.typed(id, now) }
            .onSubmit { ProfileNoteEdit.shared.commit(id, text) }
            .onExitCommand { ProfileNoteEdit.shared.cancel() }
            .onChange(of: focused) { was, now in if was && !now, ProfileNoteEdit.shared.id == id { ProfileNoteEdit.shared.commit(id, text) } }
            .accessibilityLabel(Text("Заметка профиля"))
    }
}
