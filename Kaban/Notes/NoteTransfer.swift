// Импорт и экспорт заметок: файлы `.md` и `.txt`. Имя файла — из названия заметки, существующие файлы не затираются.
// Программа читает и пишет только то, что человек выбрал сам (окно выбора, перетаскивание) — новых прав песочницы нет.
import AppKit
import UniformTypeIdentifiers

/// Разрешение отдать копию заметки тому, кто принимает перетаскивание. Файл пишется позже и с чужого потока: карточка
/// помнит, когда её взяли, и не отдаёт текст, если с тех пор было запирание, выход, удаление профиля (`revokeAll`),
/// удаление или перенос этой заметки (`revoke`).
final class NoteDragGate: @unchecked Sendable {
    private let lock = NSLock()
    private var clock = 0, all = 0, notes: [NoteID: Int] = [:]

    func now() -> Int { lock.withLock { clock } }
    func revokeAll() { lock.withLock { clock += 1; all = clock; notes = [:] } }
    func revoke(_ id: NoteID) { lock.withLock { clock += 1; notes[id] = clock } }
    func allows(_ id: NoteID, since born: Int) -> Bool { lock.withLock { all <= born && (notes[id] ?? 0) <= born } }
}

@MainActor
enum NoteTransfer {
    // MARK: Имена файлов

    /// Имя файла из названия заметки: без знаков, которые не любит Finder, не длиннее 80 знаков.
    static func fileBase(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t").union(.controlCharacters)
        var s = title.components(separatedBy: bad).joined(separator: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if s.count > 80 { s = String(s.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? String(localized: "Заметка") : s
    }

    /// Свободное имя в папке: «Название.md», затем «Название 2.md», «Название 3.md»…
    static func freeURL(_ base: String, in dir: URL, taken: inout Set<String>) -> URL {
        var n = 1
        while true {
            let name = (n == 1 ? base : "\(base) \(n)") + ".md"
            if !taken.contains(name.lowercased()), !FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
                taken.insert(name.lowercased())
                return dir.appendingPathComponent(name)
            }
            n += 1
        }
    }

    // MARK: Экспорт

    /// Название заметки по её нынешнему тексту (у открытой — из редактора): для имени файла при экспорте.
    static func title(of text: String) -> String { NoteMarkdown.summary(of: String(text.prefix(4096))).title }

    /// Название для окна «Сохранить»: из того же текста, что уйдёт в файл; nil — заметки нет или Kaban заперт.
    static func currentTitle(_ id: NoteID) -> String? { NoteDocuments.shared.current(id).map(title) }

    /// Одна заметка — в выбранный файл (окно сохранения само спросило про замену). Текст — нынешний: если запись в
    /// папку заметок не вышла, на диске лежит старый, и отдавать его нельзя (в нём может быть уже стёртое).
    static func export(_ id: NoteID, to url: URL) throws {
        NoteDocuments.shared.flush(id)
        guard let text = NoteDocuments.shared.current(id) else { throw NoteError.unreadable }
        do { try Data(text.utf8).write(to: url, options: .atomic) } catch { throw NoteError.failed }
    }

    /// Текст заметки, которая не записалась в папку заметок, — в файл, выбранный человеком. Получилось — документ можно отпустить.
    static func exportUnsaved(_ d: NoteDocument, to url: URL) throws {
        do { try Data(d.text.utf8).write(to: url, options: .atomic) } catch { throw NoteError.failed }
        NoteDocuments.shared.exported(d)
    }

    /// Все заметки раздела — новой папкой внутри выбранной. Возвращает папку, число файлов и названия заметок,
    /// которые прочитать не удалось (их в папке нет — человеку об этом говорят, а не поздравляют с выгрузкой).
    static func exportAll(_ scope: NoteScope, into parent: URL, folderName: String) throws -> (folder: URL, count: Int, failed: [String]) {
        let store = NoteStore.shared, fm = FileManager.default
        var dir = parent.appendingPathComponent(folderName, isDirectory: true), n = 2
        while fm.fileExists(atPath: dir.path) { dir = parent.appendingPathComponent("\(folderName) \(n)", isDirectory: true); n += 1 }
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch { throw NoteError.failed }
        var taken: Set<String> = [], count = 0, failed: [String] = []
        for c in store.list(scope) {
            NoteDocuments.shared.flush(c.id)
            guard let text = NoteDocuments.shared.current(c.id) else { failed.append(NoteWords.title(c)); continue }
            let url = freeURL(fileBase(title(of: text)), in: dir, taken: &taken)
            do { try Data(text.utf8).write(to: url, options: .atomic); count += 1 } catch { throw NoteError.failed }
        }
        return (dir, count, failed)
    }

    /// Карточка для перетаскивания в Finder. Файл на диске появляется только когда принимающий его запросил (отпустили
    /// над Finder), лежит в закрытой (0700) временной папке и стирается через `dragKeepSeconds` — когда принимающий
    /// уже скопировал его; отменённое перетаскивание не оставляет ничего. Запертый Kaban карточку не отдаёт.
    static func dragProvider(_ id: NoteID) -> NSItemProvider? {
        guard !NoteStore.shared.isLocked() else { return nil }
        NoteDocuments.shared.flush(id)
        guard let text = NoteDocuments.shared.current(id), NoteStore.shared.card(id) != nil else { return nil }
        let base = fileBase(title(of: text)), name = base + ".md", keep = dragKeepSeconds, gate = dragGate, born = gate.now()
        let p = NSItemProvider()
        p.suggestedName = base
        p.registerFileRepresentation(forTypeIdentifier: markdownType.identifier, fileOptions: [], visibility: .all) { done in
            // Файл просят позже и с чужого потока: Kaban мог запереться, заметку — удалить или перенести.
            guard gate.allows(id, since: born) else { done(nil, false, NoteError.locked); return nil }
            guard let url = writeDrag(text, name: name) else { done(nil, false, NoteError.failed); return nil }
            guard gate.allows(id, since: born) else {   // заперли, пока писали
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                done(nil, false, NoteError.locked)
                return nil
            }
            done(url, false, nil)
            DispatchQueue.global().asyncAfter(deadline: .now() + keep) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            return nil
        }
        return p
    }

    /// Разрешения на отдачу копий (см. `NoteDragGate`).
    nonisolated static let dragGate = NoteDragGate()

    nonisolated(unsafe) static var dragKeepSeconds: TimeInterval = 10
    nonisolated static var markdownType: UTType { UTType(filenameExtension: "md") ?? .plainText }

    /// Файл для перетаскивания: своя папка на каждое перетаскивание, права 0700 на папки и 0600 на файле.
    nonisolated static func writeDrag(_ text: String, name: String) -> URL? {
        let fm = FileManager.default, secret: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        let dir = dragFolder.appendingPathComponent(UUID().uuidString, isDirectory: true), url = dir.appendingPathComponent(name)
        guard (try? fm.createDirectory(at: dragFolder, withIntermediateDirectories: true, attributes: secret)) != nil,
              (try? fm.setAttributes(secret, ofItemAtPath: dragFolder.path)) != nil,
              (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: secret)) != nil,
              fm.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        return url
    }

    /// Файл для перетаскивания сразу (тесты и проверка): тот же, что отдаёт `dragProvider`.
    static func dragFile(_ id: NoteID) -> URL? {
        guard !NoteStore.shared.isLocked() else { return nil }
        NoteDocuments.shared.flush(id)
        guard let text = NoteDocuments.shared.current(id), NoteStore.shared.card(id) != nil else { return nil }
        return writeDrag(text, name: fileBase(title(of: text)) + ".md")
    }

    nonisolated static var dragFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("kaban-notes-drag", isDirectory: true) }

    /// Временные файлы перетаскивания не переживают запуск, выход, запирание и удаление профиля. Карточки, взятые
    /// до этого, копий больше не отдают.
    nonisolated static func cleanDragFiles() {
        dragGate.revokeAll()
        try? FileManager.default.removeItem(at: dragFolder)
    }

    // MARK: Импорт

    struct Report: Equatable {
        var added: [NoteID] = []
        /// Имена файлов, которые не добавлены, и почему.
        var refused: [String] = []
        /// Сколько файлов сверх предела за один раз не взято.
        var skipped = 0
    }

    nonisolated static func isImportable(_ url: URL) -> Bool { ["md", "markdown", "txt", "text"].contains(url.pathExtension.lowercased()) }

    /// Файлов за один импорт (остальные не берутся, человеку сказано) и общий размер прочитанного.
    nonisolated static let importFileLimit = 200
    nonisolated static let importByteLimit = 30_000_000

    /// Что вышло с файлом при чтении (читает фоновый поток, решает главный).
    enum Read: Sendable, Equatable {
        case text(String)
        case notText, tooBig, unreadable, budget
    }

    /// Проба для тестов: звали ли чтение с главного потока.
    nonisolated(unsafe) static var onRead: (@Sendable () -> Void)?

    /// Прочитать файлы: не больше `importFileLimit`, не больше `importByteLimit` байт всего, каждый — не больше
    /// `NoteLimit.fileBytes`. Работает с любого потока: на главном потоке читать и разбирать файлы нельзя.
    nonisolated static func read(_ urls: [URL]) -> [(name: String, base: String, read: Read)] {
        onRead?()
        var total = 0
        return urls.prefix(importFileLimit).map { url in
            let name = url.lastPathComponent, base = url.deletingPathExtension().lastPathComponent
            // Только файл с диска: адрес сети с «.md» на конце здесь читать нельзя — это запрос мимо прокси профиля.
            guard url.isFileURL, isImportable(url) else { return (name, base, .notText) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= NoteLimit.fileBytes else { return (name, base, .tooBig) }
            guard total + size <= importByteLimit else { return (name, base, .budget) }
            guard let data = try? Data(contentsOf: url), let raw = decode(data) else { return (name, base, .unreadable) }
            total += data.count
            return (name, base, .text(raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")))
        }
    }

    /// Добавить файлы заметками раздела. Каждый файл — отдельная заметка; название — первая строка, а если имя
    /// файла говорит другое — имя файла становится заголовком. Читает на главном потоке — для немногих файлов и тестов;
    /// окна зовут `importFilesAsync`.
    static func importFiles(_ urls: [URL], into scope: NoteScope) -> Report {
        commit(read(urls), skipped: max(0, urls.count - importFileLimit), into: scope)
    }

    /// То же, но файлы читаются и разбираются вне главного потока. Пока они читались, профиль могли удалить —
    /// тогда заметки не создаются (иначе запись заново завела бы папку удалённого профиля).
    static func importFilesAsync(_ urls: [URL], into scope: NoteScope) async -> Report {
        let alive = isAlive(scope)
        let loaded = await Task.detached(priority: .userInitiated) { read(urls) }.value
        if alive, !isAlive(scope) { return Report(refused: [String(localized: "Профиль удалён — заметки в него не добавлены")]) }
        return commit(loaded, skipped: max(0, urls.count - importFileLimit), into: scope)
    }

    /// Раздел есть: общий — всегда, раздел профиля — пока профиль существует и не удаляется.
    static func isAlive(_ scope: NoteScope) -> Bool {
        guard let pid = scope.profileID else { return true }
        guard let p = BrowserApp.shared.profiles.profile(pid) else { return false }
        return p.state != .pendingDeletion
    }

    private static func commit(_ files: [(name: String, base: String, read: Read)], skipped: Int, into scope: NoteScope) -> Report {
        var r = Report(skipped: skipped)
        for f in files {
            let name = f.name
            switch f.read {
            case .notText: r.refused.append(String(localized: "«\(name)» — не текст: нужны файлы .md или .txt")); continue
            case .tooBig: r.refused.append(String(localized: "«\(name)» больше \(NoteWords.limitText) — не добавлен")); continue
            case .unreadable: r.refused.append(String(localized: "«\(name)» не удалось прочитать")); continue
            case .budget: r.refused.append(String(localized: "«\(name)» — за один раз можно взять не больше 30 МБ: повторите импорт")); continue
            case .text(let raw):
                var text = raw
                if !sameTitle(f.base, NoteMarkdown.summary(of: String(text.prefix(4096))).title) { text = "# \(f.base)\n\n" + text }
                do { r.added.append(try NoteStore.shared.create(in: scope, text: text)) } catch let e as NoteError {
                    r.refused.append("«\(name)»: " + NoteWords.refusal(e))
                    if e == .tooMany { return r }
                } catch { r.refused.append(String(localized: "«\(name)» не удалось прочитать")) }
            }
        }
        if skipped > 0 { r.refused.append(String(localized: "Взято первые \(importFileLimit) файлов, остальные \(skipped) не добавлены — повторите импорт")) }
        return r
    }

    /// Имя файла и название говорят одно и то же (с поправкой на знаки, убранные из имени, и номер «2», «3»).
    static func sameTitle(_ base: String, _ title: String) -> Bool {
        let want = fileBase(title).lowercased()
        var b = base.lowercased()
        if b == want { return true }
        if let space = b.lastIndex(of: " "), Int(b[b.index(after: space)...]) != nil { b = String(b[..<space]) }
        return b == want
    }

    /// Текст файла: UTF-8, UTF-16 с меткой порядка, иначе — Windows-1251 (старые русские файлы).
    nonisolated static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .windowsCP1251)
    }

    // MARK: Окна выбора (в тестах подменяются)

    static var pickFiles: @MainActor (NSWindow?, @escaping @MainActor ([URL]) -> Void) -> Void = { window, done in
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [UTType(filenameExtension: "md"), UTType(filenameExtension: "markdown"), .plainText].compactMap { $0 }
        p.message = String(localized: "Выберите файлы .md или .txt — каждый станет заметкой")
        p.prompt = String(localized: "Импортировать")
        present(p, in: window) { done(p.urls) }
    }

    static var pickSaveFile: @MainActor (String, NSWindow?, @escaping @MainActor (URL) -> Void) -> Void = { name, window, done in
        let p = NSSavePanel()
        p.nameFieldStringValue = name + ".md"
        p.allowedContentTypes = [UTType(filenameExtension: "md")].compactMap { $0 }
        p.canCreateDirectories = true
        present(p, in: window) { if let u = p.url { done(u) } }
    }

    static var pickFolder: @MainActor (NSWindow?, @escaping @MainActor (URL) -> Void) -> Void = { window, done in
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.message = String(localized: "Куда сохранить заметки: внутри будет создана новая папка")
        p.prompt = String(localized: "Экспортировать")
        present(p, in: window) { if let u = p.url { done(u) } }
    }

    private static func present(_ p: NSSavePanel, in window: NSWindow?, ok: @escaping @MainActor () -> Void) {
        let handler: (NSApplication.ModalResponse) -> Void = { r in MainActor.assumeIsolated { if r == .OK { ok() } } }
        if let window { p.beginSheetModal(for: window, completionHandler: handler) } else { p.begin(completionHandler: handler) }
    }
}
