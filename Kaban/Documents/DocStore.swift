// Документы на диске: у каждого своя папка `Documents/shared/<номер>` — исходник как есть, рабочая копия и сведения.
// Исходный файл человека не меняется: внутрь берётся копия, правится рабочая. Схема базы не меняется; в копию базы
// документы не входят (`BackupWords`). Запертый Kaban документов не отдаёт. В сеть отсюда ничего не ходит.
import AppKit

enum DocLimit {
    static let fileBytes = 100 << 20
    static let count = 2000
    /// Файлов за одно открытие или перетаскивание.
    static let importFiles = 50
    static let title = 120
}

/// Строка списка и она же — сведения на диске (`.meta.json`). Нового поля в старой записи нет — берётся обычное значение.
struct DocCard: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var title: String
    var kind: DocKind
    /// Расширение исходника; пусто — документ создан в Kaban.
    var ext = ""
    var pinned = false
    var modified = Date()
    /// Рабочую копию правили: при выгрузке одного исходника мало.
    var edited = false
    /// Что не перенеслось при открытии и о чём человеку ещё не сказано «Понятно».
    var loss: [String] = []
    /// То же, но навсегда: «Понятно» прячет полосу, а список остаётся. Его называет вопрос перед записью в файл того же
    /// вида и «Что не перенеслось» у названия. В старой записи поля нет — берётся `loss`.
    var fileLoss: [String] = []
    /// В таблице есть строки, связанные с профилями: её предлагает «В таблицу».
    var linked = false

    init(id: UUID, title: String, kind: DocKind, ext: String = "", loss: [String] = [], modified: Date = Date()) {
        (self.id, self.title, self.kind, self.ext, self.loss, self.fileLoss, self.modified) = (id, title, kind, ext, loss, loss, modified)
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        kind = try c.decode(DocKind.self, forKey: .kind)
        ext = (try? c.decode(String.self, forKey: .ext)) ?? ""
        pinned = (try? c.decode(Bool.self, forKey: .pinned)) ?? false
        modified = (try? c.decode(Date.self, forKey: .modified)) ?? .distantPast
        edited = (try? c.decode(Bool.self, forKey: .edited)) ?? false
        loss = (try? c.decode([String].self, forKey: .loss)) ?? []
        fileLoss = (try? c.decode([String].self, forKey: .fileLoss)) ?? loss
        if fileLoss.isEmpty { fileLoss = loss }   // текст, взятый до правки CY09: список жил только в `loss`
        linked = (try? c.decode(Bool.self, forKey: .linked)) ?? false
    }
}

enum DocStoreError: Error, Equatable { case locked, tooMany, failed }

/// Чтение и запись файлов документа. Запись — рядом и переносом на место: сбой посреди записи прежний файл не портит.
enum DocDisk {
    /// Все записи — по одной и по порядку.
    static let queue = DispatchQueue(label: "app.kaban.documents", qos: .userInitiated)
    static var folderRights: [FileAttributeKey: Any] { [.posixPermissions: 0o700] }

    static func replace(_ data: Data, at url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tmp-" + UUID().uuidString)
        do {
            try SecureFile.write(data, to: tmp)
            // До подмены файл должен дойти до диска: иначе после отключения питания на месте копии окажется пустой.
            let h = try FileHandle(forWritingTo: tmp)
            try h.synchronize()
            try h.close()
            guard rename(tmp.path, url.path) == 0 else { throw DocStoreError.failed }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw DocStoreError.failed
        }
    }

    /// Примета файла на диске. Сменилась без нас — рабочую копию записал кто-то другой (вторая копия Kaban).
    struct Stamp: Equatable, Sendable { var node: UInt64, size: Int64, sec: Int, nsec: Int }
    static func stamp(_ url: URL) -> Stamp? {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { return nil }
        return Stamp(node: UInt64(s.st_ino), size: Int64(s.st_size), sec: s.st_mtimespec.tv_sec, nsec: s.st_mtimespec.tv_nsec)
    }
    /// Какой мы видели рабочую копию в последний раз. Читается и меняется только в очереди записи (и до первой записи).
    final class Seen: @unchecked Sendable { var stamp: Stamp? }
    /// Так начинается имя отложенной чужой версии в папке документа.
    static let otherMark = ".other-"

    static func encode(_ book: DocBook) throws -> Data {
        let e = JSONEncoder()
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try e.encode(book)
    }

    static func decodeBook(_ data: Data) throws -> DocBook {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try d.decode(DocBook.self, from: data)
    }

    /// Копия текста — в своей обёртке: метка, длина и контрольная сумма. Обрезанный файл система читает с исключением,
    /// которое роняет программу, а пустой выглядел бы пустым документом, и первая правка легла бы поверх настоящего.
    static let textMark = Data("KBTX1\n".utf8)

    @MainActor static func encode(_ text: NSAttributedString) throws -> Data {
        let body = text.length == 0 ? Data()
            : try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        return wrap(body)
    }

    static func wrap(_ body: Data) -> Data {
        var out = textMark
        withUnsafeBytes(of: UInt64(body.count).littleEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: XlsxZip.crc(body).littleEndian) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }

    /// Содержимое обёртки; nil — файл пуст, обрезан или испорчен.
    static func unwrap(_ raw: Data) -> Data? {
        let d = raw.startIndex == 0 ? raw : Data(raw), m = textMark.count
        guard d.count >= m + 12, d.prefix(m) == textMark else { return nil }
        let size = d.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: m, as: UInt64.self)) }
        let sum = d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: m + 8, as: UInt32.self)) }
        let body = Data(d.dropFirst(m + 12))
        return UInt64(body.count) == size && XlsxZip.crc(body) == sum ? body : nil
    }

    @MainActor static func decodeText(_ data: Data) throws -> NSAttributedString {
        guard let body = unwrap(data) else { throw DocStoreError.failed }
        guard !body.isEmpty else { return NSAttributedString() }
        return try NSAttributedString(data: body, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
    }

    /// Текст с картинками из буфера обмена цел: имена и длины частей сходятся с размером. Проверяется до системного
    /// чтения — оно на обрезанных данных бросает исключение, которое Swift не ловит.
    static func isWholeRTFD(_ data: Data) -> Bool {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
            let n = b.count
            var p = 8
            func u32() -> Int? {
                guard p + 4 <= n else { return nil }
                defer { p += 4 }
                return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: p, as: UInt32.self)))
            }
            guard n >= 16, b.prefix(8).elementsEqual([0x72, 0x74, 0x66, 0x64, 0, 0, 0, 0]) else { return false }
            guard u32() != nil, let count = u32(), 1...10_000 ~= count else { return false }
            for _ in 0..<count {
                guard let len = u32(), len <= 4096, p + len <= n else { return false }
                p += len
            }
            var sizes: [Int] = []
            for _ in 0..<count {
                guard let s = u32() else { return false }
                sizes.append(s)
            }
            for s in sizes {
                guard s >= 8, p + s <= n else { return false }
                let start = p
                if u32() == 1 { guard let len = u32(), len + 8 == s else { return false } }
                p = start + s
            }
            return p == n
        }
    }
}

/// Открытый документ: содержимое и запись. Правка → `touch()` модели → через `saveDelay` рабочая копия на диске.
/// Не записалось — правка остаётся в памяти, человек видит полосу «Не сохраняется», запись повторяется сама.
@MainActor
final class DocOpen: ObservableObject, Identifiable {
    static var saveDelay: TimeInterval = 0.8
    static var retryDelay: TimeInterval = 10

    enum Content {
        case loading, broken
        case sheet(DocBookModel), text(DocTextModel), file(URL)
    }

    let id: UUID
    @Published private(set) var content = Content.loading
    @Published private(set) var failed = false
    @Published private(set) var isDirty = false
    /// Документ со страницы убран: записался — уходит из памяти.
    fileprivate var closing = false
    private var edits = 0, saved = 0
    // Одна правка может записываться повторно перед закрытием, пока ответ первой попытки ждёт главный поток.
    private var writeAttempt = 0
    private var writing = false, gone = false
    private var timer: Timer?
    /// Кто ждёт ответа «записалось ли» (⌘S).
    private var waiters: [@MainActor (Bool) -> Void] = []
    private unowned let store: DocStore
    fileprivate let seen = DocDisk.Seen()

    fileprivate init(id: UUID, store: DocStore) { (self.id, self.store) = (id, store) }

    fileprivate func show(_ c: Content) {
        guard !gone else { return }
        content = c
        switch c {
        case .sheet(let m): m.onChange = { [weak self] in self?.edited() }
        case .text(let m): m.onChange = { [weak self] in self?.edited() }
        case .loading, .broken, .file: break
        }
    }

    private func edited() {
        guard !gone else { return }
        edits += 1
        if !isDirty { isDirty = true }
        schedule(failed ? min(Self.retryDelay, Self.saveDelay) : pause)
    }

    /// Пауза в наборе, после которой рабочая копия пишется. Длинный текст кодируется на главном потоке заметное время
    /// (миллион знаков — около 80 мс, замер W9), поэтому пишется реже: набор не спотыкается после каждой остановки.
    /// Уход в другую программу, закрытие, запирание и выход пишут сразу, как и раньше.
    private var pause: TimeInterval {
        if case .text(let m) = content, m.storage.length > Self.longText { return Self.saveDelay * 3 }
        return Self.saveDelay
    }
    static let longText = 500_000

    private func schedule(_ delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.flush() } }
    }

    /// Что уйдёт на диск. Таблица кодируется уже в очереди записи: на главном потоке большая таблица держала бы окно.
    private enum Payload: Sendable {
        case book(DocBook), ready(Data)
        /// `aside` — версия, которую с прошлого раза записала вторая копия Kaban: она не затирается, а откладывается
        /// рядом и станет отдельным документом. Отложить не вышло — поверх не пишем.
        func write(to url: URL, _ seen: DocDisk.Seen) -> (ok: Bool, aside: URL?) {
            do {
                let data = switch self { case .book(let b): try DocDisk.encode(b); case .ready(let d): d }
                var aside: URL?
                if let known = seen.stamp, let now = DocDisk.stamp(url), now != known, (try? Data(contentsOf: url)) != data {
                    let keep = url.deletingLastPathComponent().appendingPathComponent(DocDisk.otherMark + UUID().uuidString)
                    try FileManager.default.copyItem(at: url, to: keep)
                    aside = keep
                }
                try DocDisk.replace(data, at: url)
                seen.stamp = DocDisk.stamp(url)
                return (true, aside)
            } catch { return (false, nil) }
        }
    }

    /// Дописать начатую правку ячейки: перед выходом, запиранием, закрытием пульта, удалением. По таймеру и при уходе
    /// в другую программу не зовётся — человек ещё набирает.
    fileprivate func finishEditing() { if case .sheet(let m) = content { m.finishEditing() } }

    /// Записать, если есть что. `wait` — дождаться (выход, удаление, выгрузка).
    func flush(wait: Bool = false) {
        timer?.invalidate()
        timer = nil
        guard isDirty, !gone, wait || !writing else { return }   // идущая запись закончится и сама возьмётся за остаток
        writeAttempt += 1
        let attempt = writeAttempt
        let payload: Payload, gen = edits, url = store.workFile(id, kind: kind)
        switch content {
        case .sheet(let m): payload = .book(m.book)
        case .text(let m):
            guard let d = try? DocDisk.encode(m.storage) else { finish(gen, (false, nil)); return }
            payload = .ready(d)
        case .loading, .broken, .file: return
        }
        let seen = seen
        if wait { finish(gen, DocDisk.queue.sync { payload.write(to: url, seen) }); return }
        writing = true
        DocDisk.queue.async {
            let done = payload.write(to: url, seen)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.writing = false
                    if attempt == self.writeAttempt {
                        self.finish(gen, done)
                    } else {
                        // Более поздняя синхронная попытка уже ответила. Чужую версию всё равно оставляем.
                        if let other = done.aside { self.store.keepOther(self.id, other) }
                        if self.canGo { self.store.reap(self) }
                    }
                }
            }
        }
    }

    private func finish(_ gen: Int, _ done: (ok: Bool, aside: URL?)) {
        if let other = done.aside { store.keepOther(id, other) }
        guard !gone else { return }
        var ok = done.ok
        // Сведения — часть записи: без отметки «правили» на диске «Выгрузить все» после запуска отдало бы один исходник.
        if ok, gen > saved, !store.wrote(id, linked: linked) { ok = false }
        let wasFailed = failed
        // Сбой и его конец видит и список раздела: документ уже могли убрать с экрана, а полоса смотрит на хранилище.
        defer { if failed != wasFailed { store.failureChanged() } }
        if ok {
            if gen > saved { saved = gen }
            failed = false
            isDirty = edits > saved
            if isDirty { schedule(Self.saveDelay) } else { answer(true); store.reap(self) }
        } else if gen > saved {
            failed = true
            schedule(Self.retryDelay)
            answer(false)
        }
    }

    /// ⌘S: дописать начатую правку и записать сейчас, не дожидаясь таймера. `done(true)` — на диске то же, что на экране.
    func saveNow(_ done: @escaping @MainActor (Bool) -> Void) {
        finishEditing()
        guard isDirty, !gone else { done(!failed); return }
        waiters.append(done)
        flush()
    }
    private func answer(_ ok: Bool) {
        let all = waiters
        waiters = []
        all.forEach { $0(ok) }
    }

    private var linked: Bool { if case .sheet(let m) = content { m.book.isLinked } else { false } }
    /// Таблица или текст на экране: есть что сохранять. Повреждённая копия, просмотр файла и чтение — нет.
    var isEditable: Bool { switch content { case .sheet, .text: true; case .loading, .broken, .file: false } }
    var isBroken: Bool { if case .broken = content { true } else { false } }
    private var kind: DocKind { if case .text = content { .text } else { .sheet } }
    /// Пока файл читается, документ не отпускается: иначе «Назад» и «Открыть» запустили бы второе такое же чтение.
    fileprivate var canGo: Bool { if case .loading = content { false } else { closing && !isDirty && !writing } }

    /// Документ удалён: на диск больше ничего не пишется.
    fileprivate func discard() {
        timer?.invalidate()
        (timer, gone, isDirty, waiters) = (nil, true, false, [])
    }
}

@MainActor
final class DocStore: ObservableObject {
    static let shared = DocStore()

    /// Корень раздела. В тестах — временная папка.
    private(set) var root = AppPaths.support.appendingPathComponent("Documents", isDirectory: true)
    var isLocked: @MainActor () -> Bool = { KabanLock.shared.isLocked }
    var formats = DocFormats()
    /// Сколько удалённый документ ждёт «Вернуть».
    static var undoSeconds: TimeInterval = 120

    @Published private(set) var revision = 0
    private var cards: [UUID: DocCard]?
    private var sorted: [DocCard]?
    private var opened: [UUID: DocOpen] = [:]
    private var watch: [NSObjectProtocol] = []
    private var trashTurn: [UUID: Int] = [:]
    private let fm = FileManager.default

    init() {
        // Выход ждёт записи; запирание и уход в фон — нет: программа живёт дальше, и запись закончится сама.
        watch = [NotificationCenter.watch(NSApplication.willTerminateNotification) { [weak self] in self?.flushAll(wait: true, finishing: true); self?.cleanLeftovers() }]
        watch.append(NotificationCenter.watch(.kabanLockChanged) { [weak self] in
            self?.flushAll(finishing: true)
            self?.changed()
        })
        watch.append(NotificationCenter.watch(NSApplication.didResignActiveNotification) { [weak self] in self?.flushAll() })
        watch.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] n in
            let window = (n.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { if let w = ControlCenter.window, ObjectIdentifier(w) == window { self?.flushAll(finishing: true) } }
        })
    }

    func resetForTests(root: URL) {
        opened.values.forEach { $0.discard() }
        (self.root, cards, sorted, opened, formats) = (root, nil, nil, [:], DocFormats())
        revision += 1
    }

    // MARK: Пути

    var shelf: URL { root.appendingPathComponent("shared", isDirectory: true) }
    private var trash: URL { root.appendingPathComponent(".trash", isDirectory: true) }
    var incoming: URL { root.appendingPathComponent(".incoming", isDirectory: true) }
    func folder(_ id: UUID) -> URL { shelf.appendingPathComponent(id.uuidString, isDirectory: true) }
    static func workName(_ kind: DocKind) -> String { kind == .text ? "work.rtfdata" : "work.book" }
    func workFile(_ id: UUID, kind: DocKind) -> URL { folder(id).appendingPathComponent(Self.workName(kind)) }
    func original(_ card: DocCard) -> URL? { card.ext.isEmpty ? nil : folder(card.id).appendingPathComponent("original." + card.ext) }

    // MARK: Список

    /// Закреплённые, затем свежие.
    func list() -> [DocCard] {
        guard !isLocked() else { return [] }
        if let sorted { return sorted }
        let all = (cards ?? sync()).values.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.modified != $1.modified ? $0.modified > $1.modified : $0.id.uuidString < $1.id.uuidString
        }
        sorted = all
        return all
    }

    func card(_ id: UUID) -> DocCard? { isLocked() ? nil : (cards ?? sync())[id] }

    @discardableResult
    private func sync() -> [UUID: DocCard] {
        var out: [UUID: DocCard] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: shelf.path)) ?? [] {
            guard let id = UUID(uuidString: name), let c = read(id) else { continue }
            out[id] = c
        }
        cards = out
        return out
    }

    /// Сведения документа. Файл сведений пропал или испорчен — документ всё равно в списке: видно по остальным файлам.
    private func read(_ id: UUID) -> DocCard? {
        let dir = folder(id)
        if let d = try? Data(contentsOf: dir.appendingPathComponent(".meta.json")), let c = try? JSONDecoder().decode(DocCard.self, from: d), c.id == id { return c }
        let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let ext = files.first { $0.hasPrefix("original.") }.map { ($0 as NSString).pathExtension } ?? ""
        let kind: DocKind? = files.contains(Self.workName(.sheet)) ? .sheet : files.contains(Self.workName(.text)) ? .text : ext.isEmpty ? nil : .file
        guard let kind else { return nil }
        let date = (try? fm.attributesOfItem(atPath: dir.path))?[.modificationDate] as? Date
        var c = DocCard(id: id, title: String(localized: "Без названия"), kind: kind, ext: ext, modified: date ?? .distantPast)
        c.edited = kind != .file   // правили или нет, уже не узнать: при выгрузке отдаём и рабочую копию, и исходник
        return c
    }

    private func put(_ c: DocCard) throws {
        guard let data = try? JSONEncoder().encode(c) else { throw DocStoreError.failed }
        try DocDisk.replace(data, at: folder(c.id).appendingPathComponent(".meta.json"))
        remember(c)
    }

    private func remember(_ c: DocCard) {
        if cards == nil { sync() }
        cards?[c.id] = c
        changed()
    }

    private func changed() { sorted = nil; revision += 1 }

    // MARK: Создать, назвать, закрепить

    func create(_ kind: DocKind) throws -> UUID {
        let id = UUID(), dir = try stage(id)
        do {
            let data = try kind == .text ? DocDisk.encode(NSAttributedString()) : DocDisk.encode(DocBook(sheets: [DocSheet(name: String(localized: "Лист 1"))]))
            try DocDisk.replace(data, at: dir.appendingPathComponent(Self.workName(kind)))
        } catch { try? fm.removeItem(at: dir); throw DocStoreError.failed }
        try shelve(DocCard(id: id, title: freeTitle(kind == .text ? String(localized: "Текст") : String(localized: "Таблица")), kind: kind), from: dir)
        return id
    }

    /// «Таблица», «Таблица 2», «Таблица 3»…
    func freeTitle(_ base: String) -> String {
        let taken = Set(list().map(\.title))
        var n = 1, t = base
        while taken.contains(t) { n += 1; t = "\(base) \(n)" }
        return t
    }

    /// Папка, где документ собирается, пока он не готов целиком: недоделанное в список не попадает.
    func stage(_ id: UUID) throws -> URL {
        guard !isLocked() else { throw DocStoreError.locked }
        guard (cards ?? sync()).count < DocLimit.count else { throw DocStoreError.tooMany }
        let dir = incoming.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            for d in [root, shelf, incoming, dir] { try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: DocDisk.folderRights) }
        } catch { throw DocStoreError.failed }
        return dir
    }

    func shelve(_ c: DocCard, from dir: URL) throws {
        do {
            try DocDisk.replace(JSONEncoder().encode(c), at: dir.appendingPathComponent(".meta.json"))
            try fm.moveItem(at: dir, to: folder(c.id))
        } catch {
            try? fm.removeItem(at: dir)
            throw DocStoreError.failed
        }
        remember(c)
    }

    private func change(_ id: UUID, _ edit: (inout DocCard) -> Void) -> Bool {
        guard var c = card(id) else { return false }
        let was = c
        edit(&c)
        return c == was || (try? put(c)) != nil
    }

    /// Пустое название не берётся: остаётся прежнее.
    @discardableResult
    func rename(_ id: UUID, _ title: String) -> Bool {
        let t = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && change(id) { $0.title = String(t.prefix(DocLimit.title)) }
    }

    @discardableResult
    func setPinned(_ id: UUID, _ on: Bool) -> Bool { change(id) { $0.pinned = on } }

    /// «Дублировать»: такой же документ рядом, с названием «… — копия». Исходник и рабочая копия переносятся как есть.
    func duplicate(_ id: UUID) throws -> UUID {
        guard card(id) != nil else { throw DocStoreError.locked }
        let d = opened[id]
        d?.finishEditing()
        d?.flush(wait: true)
        // Сведения берутся после записи: она только что могла отметить «правили» и «есть строки профилей».
        guard d?.isDirty != true, let c = card(id) else { throw DocStoreError.failed }
        let new = UUID(), dir = try stage(new), from = folder(id)
        do {
            for name in try fm.contentsOfDirectory(atPath: from.path) where name != ".meta.json" && !name.hasPrefix(".tmp-") && !name.hasPrefix(DocDisk.otherMark) {
                try fm.copyItem(at: from.appendingPathComponent(name), to: dir.appendingPathComponent(name))
            }
        } catch { try? fm.removeItem(at: dir); throw DocStoreError.failed }
        let title = freeTitle(String(String(localized: "\(c.title) — копия").prefix(DocLimit.title)))
        var copy = DocCard(id: new, title: title, kind: c.kind, ext: c.ext, loss: c.loss)
        (copy.fileLoss, copy.edited, copy.linked) = (c.fileLoss, c.edited, c.linked)
        try shelve(copy, from: dir)
        return new
    }

    /// Человек прочитал, что не перенеслось: полоса прячется, а сам список остаётся в `fileLoss`.
    func lossSeen(_ id: UUID) { _ = change(id) { if $0.fileLoss.isEmpty { $0.fileLoss = $0.loss }; $0.loss = [] } }

    /// false — сведения не записались: правка считается несохранённой и запись повторится.
    fileprivate func wrote(_ id: UUID, linked: Bool) -> Bool {
        guard var c = (cards ?? sync())[id] else { return true }
        (c.modified, c.edited, c.linked) = (Date(), true, linked)
        if (try? put(c)) != nil { return true }
        remember(c)
        return false
    }

    /// Чем сказать, что рядом появилась версия из другой копии Kaban (в проверках подменяется).
    static var announceOther: @MainActor (_ title: String, _ kept: DocCard) -> Void = { title, kept in
        Toast.show(verbatim: String(localized: "«\(title)» изменили в другой копии Kaban. Та версия сохранена рядом: «\(kept.title)»."), in: ControlCenter.window, isError: true)
    }

    /// Рабочую копию успела переписать вторая копия Kaban: её версия становится отдельным документом, а не пропадает.
    /// Замок и предел числа документов здесь не мешают: это спасение чужой правки, а не новое действие человека.
    fileprivate func keepOther(_ id: UUID, _ file: URL) {
        guard let c = (cards ?? sync())[id] else { return }
        let new = UUID(), dir = incoming.appendingPathComponent(new.uuidString, isDirectory: true)
        do {
            for d in [incoming, dir] { try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: DocDisk.folderRights) }
            try fm.moveItem(at: file, to: dir.appendingPathComponent(Self.workName(c.kind)))
            if let o = original(c) { try fm.copyItem(at: o, to: dir.appendingPathComponent(o.lastPathComponent)) }
            let title = String(String(localized: "\(c.title) — версия из другой копии Kaban").prefix(DocLimit.title))
            var copy = DocCard(id: new, title: title, kind: c.kind, ext: c.ext, loss: c.loss)
            (copy.fileLoss, copy.edited, copy.linked) = (c.fileLoss, true, c.linked)
            try shelve(copy, from: dir)
            Self.announceOther(c.title, copy)
        } catch { try? fm.removeItem(at: dir) }   // отложенный файл остаётся в папке документа
    }

    // MARK: Открыть и закрыть

    func existing(_ id: UUID) -> DocOpen? { opened[id] }

    /// Не записались и ждут: их показывает полоса раздела и вопрос при выходе.
    var unsaved: [DocOpen] { opened.values.filter { $0.isDirty && $0.failed } }

    func open(_ id: UUID) -> DocOpen? {
        guard let c = card(id) else { return nil }
        if let d = opened[id] { d.closing = false; return d }
        let d = DocOpen(id: id, store: self), work = workFile(id, kind: c.kind)
        d.seen.stamp = DocDisk.stamp(work)
        opened[id] = d
        switch c.kind {
        case .file: d.show(original(c).map { .file($0) } ?? .broken)
        case .text: d.show((try? DocDisk.decodeText(Data(contentsOf: work))).map { .text(DocTextModel($0)) } ?? .broken)
        case .sheet:
            Task { @MainActor in
                let book = await Task.detached(priority: .userInitiated) { try? DocDisk.decodeBook(Data(contentsOf: work)) }.value
                d.show(book.map { .sheet(DocBookModel($0)) } ?? .broken)
                if d.closing { self.reap(d) }
            }
        }
        return d
    }

    /// Документ убран с экрана: дописывается и уходит из памяти. Не записался — остаётся с правками.
    func close(_ d: DocOpen) {
        d.finishEditing()
        d.closing = true
        d.flush()
        reap(d)
    }

    fileprivate func failureChanged() { revision += 1 }

    fileprivate func reap(_ d: DocOpen) {
        if d.canGo, opened[d.id] === d { opened[d.id] = nil }
        revision += 1
    }

    /// Выход при незаписанных правках: сначала ещё одна попытка, не вышло — вопрос. Mac выключается — не спрашиваем.
    func confirmsQuit(systemGoesDown: Bool = UnsentTextGuard.isSystemGoingDown, ask: (String) -> Bool = { text in
        KabanLock.shared.ask(NSAlert(String(localized: "Документы не сохранены"), text, buttons: [String(localized: "Не выходить"), String(localized: "Выйти")])) == .alertSecondButtonReturn
    }) -> Bool {
        flushAll(wait: true, finishing: true)
        guard !unsaved.isEmpty, !systemGoesDown else { return true }
        return ask(String(localized: "Диск заполнен или недоступен. Если выйти сейчас, последние правки в документах пропадут (документов: \(unsaved.count))."))
    }

    func flushAll(wait: Bool = false, finishing: Bool = false) {
        for d in opened.values {
            if finishing { d.finishEditing() }
            d.flush(wait: wait)
        }
    }

    // MARK: Удаление

    /// Документ уходит в скрытую папку и ждёт там «Вернуть». Не дописался — не удаляется: возвращать было бы нечего.
    @discardableResult
    func delete(_ id: UUID) throws -> DocCard {
        guard let c = card(id) else { throw DocStoreError.locked }
        let d = opened[id]
        d?.finishEditing()
        d?.flush(wait: true)
        guard d?.isDirty != true else { throw DocStoreError.failed }
        let away = trash.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: trash, withIntermediateDirectories: true, attributes: DocDisk.folderRights)
            try? fm.removeItem(at: away)
            try fm.moveItem(at: folder(id), to: away)
        } catch { throw DocStoreError.failed }
        d?.discard()
        opened[id] = nil
        cards?[id] = nil
        changed()
        trashTurn[id, default: 0] += 1
        let turn = trashTurn[id]
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + Self.undoSeconds + 5) { [weak self] in
            // Удалили, вернули и удалили снова: срок «Вернуть» считается от последнего удаления.
            guard self?.trashTurn[id] == turn else { return }
            self?.trashTurn[id] = nil
            try? FileManager.default.removeItem(at: away)
        }
        return c
    }

    @discardableResult
    func restore(_ c: DocCard) -> Bool {
        guard (try? fm.moveItem(at: trash.appendingPathComponent(c.id.uuidString, isDirectory: true), to: folder(c.id))) != nil else { return false }
        // Удаление само дописало последнюю правку, и сведения на диске свежее отданных «Вернуть»: по старым документ
        // считался бы неправленым, и «Выгрузить все» отдало бы один исходник.
        remember(read(c.id) ?? c)
        return true
    }

    /// Удалённое и недособранное не переживают ни выхода, ни запуска (после сбоя).
    func cleanLeftovers() { for d in [trash, incoming] { try? fm.removeItem(at: d) } }
}
