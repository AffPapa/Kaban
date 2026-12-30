// Миниатюры документов для вида «Карточки»: строятся в фоне, по одной на документ и дату его изменения, лежат
// в кэше программы (`Library/Caches/DocThumbs`, вне папки данных — в копию базы и «Выгрузить все» не попадают).
// В сеть отсюда ничего не ходит; исходные файлы только читаются. Запертый Kaban миниатюр не отдаёт.
import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Готовая картинка: её можно передать из фона на главный поток.
struct DocThumbImage: @unchecked Sendable { let cg: CGImage }

/// Чем строится миниатюра документа.
enum DocThumbSource: Equatable, Sendable {
    /// Своя таблица и свой текст — из рабочей копии.
    case sheet(URL), text(URL)
    /// Чужие файлы — из копии исходника: первая страница PDF, сама картинка, остальное — системный просмотр.
    case pdf(URL), picture(URL), system(URL)
    /// Строить не из чего: на карточке крупный значок типа.
    case none

    /// Виды файлов, которые раздел открывает системным просмотром; всё прочее чужое — картинки.
    static let systemExtensions: Set<String> = ["xls", "xlsx", "numbers", "csv", "tsv", "ods", "pages", "docx", "doc", "rtf", "rtfd", "odt", "txt", "md", "pptx", "key"]

    static func of(_ c: DocCard, work: URL, original: URL?) -> DocThumbSource {
        switch c.kind {
        case .sheet: return .sheet(work)
        case .text: return .text(work)
        case .file:
            guard let original else { return .none }
            let ext = c.ext.lowercased()
            return ext == "pdf" ? .pdf(original) : systemExtensions.contains(ext) ? .system(original) : .picture(original)
        }
    }
}

/// Хранилище миниатюр: память (с пределом) → диск → построение в фоне, не больше трёх сразу.
@MainActor
final class DocThumbs {
    static let shared = DocThumbs(store: .shared)

    /// Обычное место кэша: его система не включает в копии и может очистить сама.
    static var defaultFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("DocThumbs", isDirectory: true)
    }
    /// Память под картинки: около 120 миниатюр; остальные читаются с диска заново.
    static let memoryBytes = 64 << 20

    private unowned let store: DocStore
    private(set) var folder: URL
    private let memory = NSCache<NSString, Box>()
    /// Какой ключ у документа лежит в памяти: чтобы убрать его при удалении.
    private var keys: [UUID: String] = [:]
    /// Для каких ключей предпросмотра нет: второй раз не строим.
    private var blank: Set<String> = []
    private let gate = DocThumbGate(slots: 3)
    /// Что строится прямо сейчас: одна миниатюра — одно построение, сколько бы раз её ни попросили.
    private var loading: [String: Task<DocThumbDisk.Loaded, Never>] = [:]
    /// Номер «жизни» хранилища: меняется, когда проверки подставляют другую папку.
    private var round = 0
    private var watch: NSObjectProtocol?
    private var swept = false
    /// Сколько миниатюр построено заново (не взято из памяти и с диска) — для проверок и замеров.
    private(set) var built = 0
    /// Чем строить (в проверках подменяется).
    var render: @Sendable (DocThumbSource) async -> DocThumbImage? = { await DocThumbRender.image($0) }

    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }

    init(store: DocStore, folder: URL = DocThumbs.defaultFolder) {
        (self.store, self.folder) = (store, folder)
        memory.totalCostLimit = Self.memoryBytes
        // Заперли — картинок в памяти не остаётся; отперли — прочтутся с диска.
        watch = NotificationCenter.watch(.kabanLockChanged) { [weak self] in self?.dropMemory() }
    }

    func resetForTests(folder: URL) {
        dropMemory()
        (self.folder, swept, built) = (folder, false, 0)
        loading = [:]
        round += 1
    }

    func dropMemory() {
        memory.removeAllObjects()
        keys = [:]
        blank = []
    }

    /// Ключ миниатюры: документ и дата его изменения. Правка документа меняет дату — миниатюра строится заново.
    static func key(_ c: DocCard) -> String { "\(c.id.uuidString)-\(Int64((c.modified.timeIntervalSince1970 * 1000).rounded()))" }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".png") }

    /// Миниатюра из памяти, без ожидания. Запертый Kaban не отдаёт ничего.
    func cached(_ c: DocCard) -> CGImage? {
        guard !store.isLocked() else { return nil }
        return memory.object(forKey: Self.key(c) as NSString)?.image
    }

    /// Миниатюра документа: из памяти, с диска или построенная заново. nil — предпросмотра нет или Kaban заперт.
    func image(for c: DocCard) async -> CGImage? {
        let key = Self.key(c)
        guard !store.isLocked(), store.card(c.id) != nil else { return nil }
        if let hit = memory.object(forKey: key as NSString) { return hit.image }
        if blank.contains(key) { return nil }
        let done: DocThumbDisk.Loaded
        if let same = loading[key] {
            // Эту же миниатюру уже строят (карточка ушла с экрана и вернулась): второй раз не строим, ждём ту же.
            done = await same.value
        } else {
            await gate.enter()
            // Пока ждали очереди, карточка могла уехать с экрана, а Kaban — запереться.
            guard !Task.isCancelled, !store.isLocked() else { await gate.leave(); return nil }
            // За время ожидания ту же миниатюру мог построить или начать строить другой запрос.
            if let hit = memory.object(forKey: key as NSString) { await gate.leave(); return hit.image }
            if blank.contains(key) { await gate.leave(); return nil }
            if let same = loading[key] {
                await gate.leave()
                done = await same.value
            } else {
                let source = DocThumbSource.of(c, work: store.workFile(c.id, kind: c.kind), original: store.original(c))
                let (file, render, id, round) = (file(key), render, c.id.uuidString, round)
                let task = Task.detached(priority: .utility) { await DocThumbDisk.load(file, id: id, source: source, render: render) }
                loading[key] = task
                done = await task.value
                await gate.leave()
                // Проверки сменили папку, пока шло построение: к новому счёту и новой папке оно не относится.
                guard round == self.round else { return nil }
                loading[key] = nil
                if done.built { built += 1 }
            }
        }
        // Документ за это время могли удалить, а Kaban — запереть: картинку не отдаём и в памяти не держим.
        guard !store.isLocked(), store.card(c.id) != nil else { forget(c.id); return nil }
        guard let image = done.image?.cg else { blank.insert(key); return nil }
        memory.setObject(Box(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
        keys[c.id] = key
        return image
    }

    /// Документ удалён: его миниатюры нет ни в памяти, ни на диске.
    func forget(_ id: UUID) {
        if let k = keys.removeValue(forKey: id) { memory.removeObject(forKey: k as NSString) }
        blank = blank.filter { !$0.hasPrefix(id.uuidString) }
        let (dir, name) = (folder, id.uuidString)
        DocThumbDisk.queue.async { DocThumbDisk.remove(in: dir) { $0.hasPrefix(name) } }
    }

    /// Уборка при первом показе карточек: с диска уходят миниатюры удалённых документов и прежних правок.
    func sweepOnce() {
        guard !swept, !store.isLocked() else { return }
        swept = true
        let live = Set(store.list().map { Self.key($0) }), dir = folder
        DocThumbDisk.queue.async { DocThumbDisk.remove(in: dir) { !live.contains(($0 as NSString).deletingPathExtension) } }
    }
}

/// Очередь на построение: не больше `slots` сразу; первым идёт тот, кто попросил последним (он сейчас на экране).
actor DocThumbGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(slots: Int) { free = slots }

    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if let next = waiting.popLast() { next.resume() } else { free += 1 }
    }
}

/// Файлы кэша. Всё здесь — вне главного потока.
enum DocThumbDisk {
    /// Удаления — по одному и по порядку.
    static let queue = DispatchQueue(label: "app.kaban.documents.thumbs", qos: .utility)

    struct Loaded: Sendable { var image: DocThumbImage?; var built = false }

    /// С диска, а нет — построить и положить. Пустой файл значит «предпросмотра у этой версии нет».
    static func load(_ file: URL, id: String, source: DocThumbSource, render: @Sendable (DocThumbSource) async -> DocThumbImage?) async -> Loaded {
        if let data = try? Data(contentsOf: file) {
            if data.isEmpty { return Loaded() }
            if let image = decode(data) { return Loaded(image: DocThumbImage(cg: image)) }
        }
        let image = await render(source)
        let fm = FileManager.default, dir = file.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: DocDisk.folderRights)
        // Миниатюры прежних правок этого документа больше не нужны.
        remove(in: dir) { $0.hasPrefix(id) && $0 != file.lastPathComponent }
        try? SecureFile.write(image.flatMap { encode($0.cg) } ?? Data(), to: file)
        return Loaded(image: image, built: true)
    }

    static func remove(in dir: URL, where gone: (String) -> Bool) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where gone(name) { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
    }

    static func encode(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, nil)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: true] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
