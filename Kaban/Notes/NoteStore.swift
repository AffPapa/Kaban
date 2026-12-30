// Заметки на диске: файлы `.md` в папке данных Kaban. Общие — `Notes/shared`, заметки профиля —
// `Notes/profiles/<идентификатор профиля>` (не имя: переименование профиля ничего не двигает, имя не попадает в путь).
// В файле — только текст заметки, чистый Markdown. Цвет, закрепление, ярлыки и архив — рядом, в `.meta.json` своей папки.
// Схема базы не меняется; в копию базы заметки не входят (`BackupWords`). Запертый Kaban заметок не отдаёт.
import Foundation

/// Чья заметка: общая (видна во всех окнах) или одного профиля (видна только в его окнах).
enum NoteScope: Hashable, Sendable {
    case shared
    case profile(UUID)

    var profileID: UUID? { if case .profile(let id) = self { return id }; return nil }
}

struct NoteID: Hashable, Sendable {
    var scope: NoteScope
    var id: UUID
}

/// Цвет-метка карточки.
enum NoteColor: Int, CaseIterable, Sendable, Codable {
    case red = 1, orange, yellow, green, blue, purple
}

/// Карточка списка: всё, что видно без открытия заметки.
struct NoteCard: Identifiable, Equatable, Sendable {
    let id: NoteID
    var title: String
    var preview: String
    var modified: Date
    var pinned = false
    var color: NoteColor?
    /// Ярлыки — по ним заметку находят в разделе пульта «Заметки».
    var labels: [String] = []
    /// В архиве: из списков и ⌘K убрана, файл на месте.
    var archived = false
}

enum NoteLimit {
    /// Ярлыков у одной заметки и знаков в одном ярлыке.
    static let labels = 20, labelLength = 40
    /// Знаков в одной заметке (около 100 страниц текста).
    static let characters = 200_000
    /// Заметок в одном разделе (общих или одного профиля).
    static let count = 2000
    /// Файл больше этого при импорте не читается вовсе.
    static let fileBytes = 1_000_000
}

enum NoteError: Error, Equatable {
    case tooLong, tooMany, locked, unreadable, failed
}

@MainActor
final class NoteStore: ObservableObject {
    static let shared = NoteStore()

    /// Корень заметок. В тестах — временная папка.
    var root = AppPaths.support.appendingPathComponent("Notes", isDirectory: true)
    /// Заперт ли Kaban: тогда заметок нет ни в списке, ни в ⌘K, ни для чтения.
    var isLocked: @MainActor () -> Bool = { KabanLock.shared.isLocked }

    /// Растёт на каждое изменение списка: по нему перерисовываются карточки.
    @Published private(set) var revision = 0

    private struct Meta: Codable, Equatable {
        var pin: Bool?
        var color: NoteColor?
        var labels: [String]?
        var archived: Bool?
        var isEmpty: Bool { pin != true && color == nil && (labels ?? []).isEmpty && archived != true }
    }

    private var cards: [NoteScope: [UUID: NoteCard]] = [:]
    private var sorted: [NoteScope: [NoteCard]] = [:]
    private var meta: [NoteScope: [String: Meta]] = [:]
    private let fm = FileManager.default

    func resetForTests(root: URL) {
        self.root = root
        cards = [:]; sorted = [:]; meta = [:]
        revision += 1
    }

    // MARK: Пути

    func folder(_ scope: NoteScope) -> URL {
        switch scope {
        case .shared: root.appendingPathComponent("shared", isDirectory: true)
        case .profile(let id): root.appendingPathComponent("profiles", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
        }
    }

    func file(_ id: NoteID) -> URL { folder(id.scope).appendingPathComponent(id.id.uuidString + ".md") }
    private func metaFile(_ scope: NoteScope) -> URL { folder(scope).appendingPathComponent(".meta.json") }

    private func modified(_ url: URL) -> Date? { (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    // MARK: Список

    /// Карточки раздела: закреплённые, затем по изменению (свежие выше).
    func list(_ scope: NoteScope) -> [NoteCard] {
        guard !isLocked() else { return [] }
        if cards[scope] == nil { sync(scope) }
        if let s = sorted[scope] { return s }
        let s = (cards[scope] ?? [:]).values.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.id.id.uuidString < $1.id.id.uuidString
        }
        sorted[scope] = s
        return s
    }

    func card(_ id: NoteID) -> NoteCard? {
        guard !isLocked() else { return nil }
        if cards[id.scope] == nil { sync(id.scope) }
        return cards[id.scope]?[id.id]
    }

    /// Сколько заметок в папке — без чтения файлов и независимо от замка (вопрос при удалении профиля).
    func count(_ scope: NoteScope) -> Int { names(scope).count }

    private func names(_ scope: NoteScope) -> [UUID] { listing(scope) ?? [] }

    /// Заметки папки. nil — папка есть, но прочитать её не вышло (права, диск): это не «заметок нет», и решать по
    /// такому ответу об удалении нельзя. Папки нет вовсе — пустой список.
    func listing(_ scope: NoteScope) -> [UUID]? {
        do {
            return try fm.contentsOfDirectory(atPath: folder(scope).path).compactMap { $0.hasSuffix(".md") ? UUID(uuidString: String($0.dropLast(3))) : nil }
        } catch { return Self.isMissing(error) ? [] : nil }
    }

    /// Ошибка «такого файла или папки нет» — в отличие от «не дали прочитать или удалить».
    nonisolated static func isMissing(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain { return e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError }
        return e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT)
    }

    /// Свести список с папкой: читаются только файлы, которых ещё не видели или которые изменились. Зовут при показе
    /// колонки — так правка файла снаружи (другая копия Kaban) видна без перезапуска.
    func sync(_ scope: NoteScope) {
        guard !isLocked() else { return }
        loadMeta(scope)
        let old = cards[scope] ?? [:], m = meta[scope] ?? [:]
        var fresh: [UUID: NoteCard] = [:]
        for id in names(scope) {
            let nid = NoteID(scope: scope, id: id), url = file(nid)
            guard let date = modified(url) else { continue }
            var c: NoteCard
            if let had = old[id], had.modified == date { c = had } else {
                let s = NoteMarkdown.summary(of: Self.head(of: url))
                c = NoteCard(id: nid, title: s.title, preview: s.preview, modified: date)
            }
            c.pinned = m[id.uuidString]?.pin == true
            c.color = m[id.uuidString]?.color
            c.labels = m[id.uuidString]?.labels ?? []
            c.archived = m[id.uuidString]?.archived == true
            fresh[id] = c
        }
        if fresh != old || cards[scope] == nil {
            cards[scope] = fresh
            sorted[scope] = nil
            revision += 1
        }
    }

    /// Начало файла — для названия и выдержки: большая заметка целиком ради карточки не читается.
    nonisolated private static func head(of url: URL, bytes: Int = 4096) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: bytes)) ?? Data()
        var s = String(decoding: data, as: UTF8.self)
        while s.unicodeScalars.last == "\u{FFFD}" { s.unicodeScalars.removeLast() }   // буква, разрезанная пополам
        return s
    }

    /// Пустой список означает отсутствие файла. Повреждённый или недоступный файл не заменяем пустым.
    @discardableResult
    private func loadMeta(_ scope: NoteScope) -> Bool {
        if meta[scope] != nil { return true }
        do {
            let data = try Data(contentsOf: metaFile(scope))
            meta[scope] = try JSONDecoder().decode([String: Meta].self, from: data)
        } catch {
            guard Self.isMissing(error) else { return false }
            meta[scope] = [:]
        }
        return true
    }

    @discardableResult
    private func saveMeta(_ scope: NoteScope) -> Bool {
        let m = (meta[scope] ?? [:]).filter { !$0.value.isEmpty }
        let url = metaFile(scope)
        do {
            if m.isEmpty {
                // Не удалять каталог с чужими файлами, даже если он назван как файл меток.
                if unlink(url.path) != 0 && errno != ENOENT { return false }
            } else {
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys]
                try fm.createDirectory(at: folder(scope), withIntermediateDirectories: true)
                try enc.encode(m).write(to: url, options: .atomic)
            }
            meta[scope] = m
            return true
        } catch { return false }
    }

    /// До успешной записи карточка не меняется. Не оставляем неудачную правку для следующей записи.
    private func changeMeta(_ id: NoteID, _ change: (inout Meta) -> Void) -> Bool {
        let key = id.id.uuidString
        guard loadMeta(id.scope) else { return false }
        let old = meta[id.scope]?[key]
        change(&meta[id.scope, default: [:]][key, default: Meta()])
        if saveMeta(id.scope) { return true }
        meta[id.scope]?[key] = old
        return false
    }

    private func put(_ c: NoteCard) {
        if cards[c.id.scope] == nil { sync(c.id.scope) }
        cards[c.id.scope, default: [:]][c.id.id] = c
        sorted[c.id.scope] = nil
        revision += 1
    }

    /// Перечитать карточку одной заметки с диска: файл изменили мимо программы, а время изменения могло и совпасть.
    func refresh(_ id: NoteID) {
        guard var c = card(id), let date = modified(file(id)) else { return }
        let s = NoteMarkdown.summary(of: Self.head(of: file(id)))
        (c.title, c.preview, c.modified) = (s.title, s.preview, date)
        put(c)
    }

    // MARK: Чтение и запись

    func text(_ id: NoteID) -> String? {
        guard !isLocked(), let data = try? Data(contentsOf: file(id)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Что вышло при записи: время файла и, если на диске нашёлся чужой текст, — заметка, в которую он сохранён.
    struct Saved: Equatable {
        var date: Date
        var kept: NoteID?
    }

    /// Записать текст: во временный файл и переносом на место (падение посреди записи не портит заметку).
    /// `known` — что мы читали или писали в прошлый раз. Если файл с тех пор изменил кто-то другой (вторая копия
    /// Kaban, правка файла руками), его текст не затирается, а сохраняется отдельной заметкой рядом. Сверяется сам
    /// текст файла, а не время изменения: время у чужой правки может совпасть. Файл есть, но не читается — поверх
    /// не пишем: что в нём, неизвестно.
    @discardableResult
    func save(_ id: NoteID, _ text: String, known: (date: Date, text: String)? = nil) throws -> Saved {
        guard text.utf16.count <= NoteLimit.characters else { throw NoteError.tooLong }
        let url = file(id)
        var kept: NoteID?
        if let known, fm.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url) else { throw NoteError.failed }
            let disk = String(decoding: data, as: UTF8.self)
            if disk != text, disk != known.text { kept = try write(new: disk, in: id.scope, limit: false) }   // чужой текст не сохранился — поверх не пишем
        }
        try write(text, to: url)
        let date = modified(url) ?? Date()
        // Запертый Kaban дописывает несохранённое, но списка не трогает: после отпирания он сверится с папкой заново.
        if isLocked() { cards[id.scope] = nil; sorted[id.scope] = nil; return Saved(date: date, kept: kept) }
        let s = NoteMarkdown.summary(of: String(text.prefix(4096)))
        var c = card(id) ?? NoteCard(id: id, title: "", preview: "", modified: date)
        (c.title, c.preview, c.modified) = (s.title, s.preview, date)
        put(c)
        return Saved(date: date, kept: kept)
    }

    private func write(_ text: String, to url: URL) throws {
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch { throw NoteError.failed }
    }

    private func write(new text: String, in scope: NoteScope, limit: Bool) throws -> NoteID {
        if limit, text.utf16.count > NoteLimit.characters { throw NoteError.tooLong }
        if limit, count(scope) >= NoteLimit.count { throw NoteError.tooMany }
        let id = NoteID(scope: scope, id: UUID())
        try write(text, to: file(id))
        if isLocked() { cards[scope] = nil; sorted[scope] = nil; return id }
        let s = NoteMarkdown.summary(of: String(text.prefix(4096)))
        put(NoteCard(id: id, title: s.title, preview: s.preview, modified: modified(file(id)) ?? Date()))
        return id
    }

    /// Новая заметка. Отказ — словами: `NoteWords.refusal`.
    func create(in scope: NoteScope, text: String = "") throws -> NoteID {
        guard !isLocked() else { throw NoteError.locked }
        return try write(new: text, in: scope, limit: true)
    }

    // MARK: Метки

    @discardableResult
    func setPinned(_ id: NoteID, _ on: Bool) -> Bool {
        guard var c = card(id) else { return false }
        guard c.pinned != on else { return true }
        guard changeMeta(id, { $0.pin = on ? true : nil }) else { return false }
        c.pinned = on
        put(c)
        return true
    }

    @discardableResult
    func setColor(_ id: NoteID, _ color: NoteColor?) -> Bool {
        guard var c = card(id) else { return false }
        guard c.color != color else { return true }
        guard changeMeta(id, { $0.color = color }) else { return false }
        c.color = color
        put(c)
        return true
    }

    /// Ярлык как он хранится: без переносов и краевых пробелов, не длиннее предела; пустой — nil.
    nonisolated static func cleanLabel(_ raw: String) -> String? {
        let t = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(NoteLimit.labelLength))
    }

    /// Ярлыки заметки целиком. Повторы (без учёта регистра) и пустые убираются, лишние сверх предела не берутся.
    @discardableResult
    func setLabels(_ id: NoteID, _ labels: [String]) -> Bool {
        var seen: Set<String> = [], clean: [String] = []
        for l in labels.compactMap(Self.cleanLabel) where clean.count < NoteLimit.labels && seen.insert(l.lowercased()).inserted { clean.append(l) }
        guard var c = card(id) else { return false }
        guard c.labels != clean else { return true }
        guard changeMeta(id, { $0.labels = clean.isEmpty ? nil : clean }) else { return false }
        c.labels = clean
        put(c)
        return true
    }

    /// Все ярлыки раздела по алфавиту — для выбора «Все ярлыки».
    func labels(in scope: NoteScope) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for c in list(scope) { for l in c.labels where seen.insert(l.lowercased()).inserted { out.append(l) } }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// В архив и обратно. Архивная заметка не закреплена наверху: её там не видно.
    @discardableResult
    func setArchived(_ id: NoteID, _ on: Bool) -> Bool {
        guard var c = card(id) else { return false }
        guard c.archived != on else { return true }
        guard changeMeta(id, { $0.archived = on ? true : nil }) else { return false }
        c.archived = on
        put(c)
        return true
    }

    // MARK: Удаление и перенос

    /// Удалённая заметка — чтобы «Вернуть» положило её на место.
    struct Removed {
        let id: NoteID
        let text: String
        let pinned: Bool
        let color: NoteColor?
        var labels: [String] = []
        var archived = false
    }

    /// nil — удалять нечего (заметки нет, Kaban заперт) или файл не удалился: тогда карточка остаётся в списке.
    @discardableResult
    func delete(_ id: NoteID) -> Removed? {
        NoteDocuments.shared.flush(id)   // «Вернуть» отдаст и то, что набрали секунду назад
        // Не записалось (диск, папка) — «Вернуть» отдаёт набранное, а не старое с диска.
        let unsaved = NoteDocuments.shared.existing(id).flatMap { $0.isDirty ? $0.text : nil }
        guard let c = card(id), let text = unsaved ?? text(id) else { return nil }
        // Файл не удалился (права, диск) — заметка остаётся как была: карточка, метки и открытый текст на месте.
        do { try fm.removeItem(at: file(id)) } catch { if !Self.isMissing(error) { return nil } }
        NoteTransfer.dragGate.revoke(id)   // карточку тащили в Finder — копии удалённой заметки не будет
        NoteDocuments.shared.drop(id)
        // Файла уже нет, поэтому итог записи меток ничего не решает: не записалось — на диске остаётся строка без файла
        // (номер заметки не повторяется, «Вернуть» пишет те же метки), а следующая запись меток раздела её уберёт.
        if meta[id.scope]?[id.id.uuidString] != nil {
            meta[id.scope]?[id.id.uuidString] = nil
            saveMeta(id.scope)
        }
        cards[id.scope]?[id.id] = nil
        sorted[id.scope] = nil
        revision += 1
        return Removed(id: id, text: text, pinned: c.pinned, color: c.color, labels: c.labels, archived: c.archived)
    }

    enum RestoreResult { case complete, textOnly, failed }

    /// Все свойства одной записью. Если текст уже вернулся, повтор записи поверх него предлагать нельзя.
    func restore(_ r: Removed) -> RestoreResult {
        if let pid = r.id.scope.profileID, BrowserApp.shared.profiles.profile(pid) == nil { return .failed }
        guard (try? save(r.id, r.text)) != nil else { return .failed }
        let m = Meta(pin: r.pinned ? true : nil, color: r.color, labels: r.labels.isEmpty ? nil : r.labels, archived: r.archived ? true : nil)
        if m.isEmpty { return .complete }
        guard var c = card(r.id), changeMeta(r.id, { $0 = m }) else { return .textOnly }
        (c.pinned, c.color, c.labels, c.archived) = (r.pinned, r.color, r.labels, r.archived)
        put(c)
        return .complete
    }

    /// Перенести заметку в другой раздел (из общих в заметки профиля и обратно). Имя файла и метки те же.
    /// Порядок: метки пишутся на новом месте → переносится файл → метки стираются на старом. Не записались метки —
    /// переноса нет вовсе; не перенёсся файл — запись меток на новом месте откатывается. Так цвет, ярлыки, закрепление
    /// и архив не теряются ни на каком шаге; худшее, что остаётся, — лишняя строка меток без файла на старом месте.
    @discardableResult
    func move(_ id: NoteID, to scope: NoteScope, limit: Bool = true) throws -> NoteID {
        guard id.scope != scope else { return id }
        guard !isLocked() else { throw NoteError.locked }
        if limit, count(scope) >= NoteLimit.count { throw NoteError.tooMany }
        NoteDocuments.shared.flush(id)
        if NoteDocuments.shared.existing(id)?.isDirty == true { throw NoteError.failed }   // набранное не записалось — не терять
        let c = card(id), to = NoteID(scope: scope, id: id.id), key = id.id.uuidString
        guard loadMeta(id.scope), loadMeta(scope) else { throw NoteError.failed }
        // `stale` — строка меток, оставшаяся на новом месте от прежней заметки с тем же номером: к этой она не относится.
        let m = meta[id.scope]?[key], stale = meta[scope]?[key]
        if m != stale {
            meta[scope, default: [:]][key] = m
            guard saveMeta(scope) else { meta[scope]?[key] = stale; throw NoteError.failed }
        }
        do {
            try fm.createDirectory(at: folder(scope), withIntermediateDirectories: true)
            try fm.moveItem(at: file(id), to: file(to))
        } catch {
            if m != stale { meta[scope]?[key] = stale; saveMeta(scope) }
            throw NoteError.failed
        }
        NoteDocuments.shared.drop(id)
        NoteTransfer.dragGate.revoke(id)
        // Не стёрлось на диске — в памяти строки уже нет, и следующая запись меток раздела уберёт её.
        if m != nil { meta[id.scope]?[key] = nil; saveMeta(id.scope) }
        cards[id.scope]?[id.id] = nil
        sorted[id.scope] = nil
        // Название и выдержка — из самого перенесённого файла: карточка могла устареть (файл правили мимо этого окна),
        // и старый текст заметки профиля не должен всплыть в общих.
        if let c {
            let s = NoteMarkdown.summary(of: Self.head(of: file(to)))
            put(NoteCard(id: to, title: s.title, preview: s.preview, modified: modified(file(to)) ?? c.modified, pinned: c.pinned, color: c.color, labels: c.labels, archived: c.archived))
        } else { sync(scope) }
        revision += 1
        return to
    }

    /// Профиль удалён навсегда: его заметки удаляются вместе с ним (как куки, история и пароли — без корзины).
    /// false — папка заметок не удалилась (права, диск): файлы ещё лежат, удаление профиля на этом шаге повторяют.
    @discardableResult
    func forget(profile id: UUID) -> Bool {
        let scope = NoteScope.profile(id)
        NoteDocuments.shared.dropAll(in: scope)
        var gone = true
        do { try fm.removeItem(at: folder(scope)) } catch { gone = Self.isMissing(error) }
        NoteTransfer.cleanDragFiles()   // копии карточек удалённого профиля во временной папке
        cards[scope] = nil; sorted[scope] = nil; meta[scope] = nil
        revision += 1
        return gone
    }

    /// Перед удалением профиля человек выбрал «Оставить заметки»: они становятся общими. Возвращает, сколько перенесено,
    /// и какие остались в папке профиля (не перенеслись: диск, права, замок) — такой профиль удалять нельзя.
    /// `unread` — папку профиля не удалось прочитать (до переноса или после): что в ней осталось, неизвестно, и
    /// удалять профиль тоже нельзя.
    @discardableResult
    func keepAsShared(profile id: UUID) -> (moved: Int, left: [NoteID], unread: Bool) {
        let scope = NoteScope.profile(id)
        guard let before = listing(scope) else { return (0, [], true) }
        var n = 0
        for note in before where (try? move(NoteID(scope: scope, id: note), to: .shared, limit: false)) != nil { n += 1 }
        guard let after = listing(scope) else { return (n, [], true) }
        return (n, after.map { NoteID(scope: scope, id: $0) }, false)
    }

    // MARK: Поиск по тексту

    /// Заметки раздела, в чьём тексте есть запрос. Файлы читаются не на главном потоке; название и выдержку список
    /// сверяет сам и сразу.
    func search(_ query: String, in scope: NoteScope) async -> Set<UUID> {
        guard !isLocked() else { return [] }
        let files = names(scope).map { ($0, file(NoteID(scope: scope, id: $0))) }
        let work = Task.detached(priority: .userInitiated) {
            var hit: Set<UUID> = []
            for (id, url) in files {
                if Task.isCancelled { break }
                guard let data = try? Data(contentsOf: url) else { continue }
                if String(decoding: data, as: UTF8.self).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil { hit.insert(id) }
            }
            return hit
        }
        // Отдельная задача сама не узнаёт, что запрос уже сменился, — отмену передаём.
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}
