// Локальные версии текста и таблицы. Хранятся внутри документа, вместе с ним уходят в корзину.
// Очередь записи запоминает прежние байты только при наступлении срока. Запись рабочего файла важнее истории.
import Foundation

enum DocRecoveryDisk {
    /// Ни папки, ни сами файлы истории не должны уводить чтение или уборку по символической ссылке.
    static func type(_ url: URL) throws -> FileAttributeType? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw DocStoreError.failed
        }
        switch info.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR): return .typeDirectory
        case mode_t(S_IFREG): return .typeRegular
        default: throw DocStoreError.failed
        }
    }

    static func directory(_ url: URL, create: Bool = false) throws -> Bool {
        if try type(url) == nil {
            guard create else { return false }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: DocDisk.folderRights)
        }
        guard try type(url) == .typeDirectory else { throw DocStoreError.failed }
        return true
    }
}

struct DocVersion: Identifiable, Equatable, Sendable {
    static let folder = ".versions"
    static let interval: TimeInterval = 300
    static let countLimit = 20
    static let byteLimit = 64 << 20
    let id: String
    let date: Date
    let size: Int64
    private let checksum: UInt32

    static func list(in dir: URL) throws -> [Self] {
        let versions = dir.appendingPathComponent(folder, isDirectory: true)
        guard try DocRecoveryDisk.directory(dir), try DocRecoveryDisk.directory(versions) else { return [] }
        var result: [Self] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: versions.path) {
            let parts = name.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, let stamp = Int64(parts[0]), let sum = UInt32(parts[1]) else { continue }
            let url = versions.appendingPathComponent(name)
            guard try DocRecoveryDisk.type(url) == .typeRegular, let size = DocDisk.stamp(url)?.size else { throw DocStoreError.failed }
            result.append(Self(id: name, date: Date(timeIntervalSince1970: Double(stamp) / 1000), size: size, checksum: sum))
        }
        return result.sorted { $0.date > $1.date }
    }

    /// Пропуски между записями переживают повторное открытие и перезапуск. Внутри интервала диск не опрашивается.
    static func previous(_ file: URL, replacing data: Data, seen: DocDisk.Seen, now: Date) throws -> Data? {
        guard now >= seen.nextVersion || seen.nextVersion.timeIntervalSince(now) > interval else { return nil }
        let all = try list(in: file.deletingLastPathComponent())
        if let last = all.first(where: { $0.date <= now }), now.timeIntervalSince(last.date) < interval {
            seen.nextVersion = last.date.addingTimeInterval(interval)
            return nil
        }
        guard try DocRecoveryDisk.type(file) == .typeRegular, let size = DocDisk.stamp(file)?.size,
              size <= byteLimit else { throw DocStoreError.failed }
        let old = try Data(contentsOf: file)
        guard old != data else { return nil }
        return old
    }

    /// Лишь после успешной замены рабочей копии. Старые версии убираем последними.
    static func record(_ data: Data, in dir: URL, now: Date) throws {
        guard data.count <= byteLimit, try DocRecoveryDisk.directory(dir) else { throw DocStoreError.failed }
        let versions = dir.appendingPathComponent(folder, isDirectory: true)
        _ = try DocRecoveryDisk.directory(versions, create: true)
        let name = "\(Int64(now.timeIntervalSince1970 * 1000))-\(XlsxZip.crc(data))"
        try DocDisk.replace(data, at: versions.appendingPathComponent(name))
        var bytes = Int64(data.count)
        for (index, item) in try list(in: dir).filter({ $0.id != name }).enumerated() {
            bytes += item.size
            if index + 1 >= countLimit || bytes > byteLimit {
                try FileManager.default.removeItem(at: versions.appendingPathComponent(item.id))
            }
        }
    }

    /// Имя берётся заново из проверенного списка. Версия могла уйти за предел числа или места.
    func contents(in dir: URL, kind: DocKind) throws -> (data: Data, linked: Bool) {
        guard try Self.list(in: dir).contains(self), size <= Self.byteLimit else { throw DocFileError.damaged }
        let data = try Data(contentsOf: dir.appendingPathComponent(Self.folder).appendingPathComponent(id))
        guard data.count == size, XlsxZip.crc(data) == checksum else { throw DocFileError.damaged }
        switch kind {
        case .sheet:
            guard let book = try? DocDisk.decodeBook(data), !book.sheets.isEmpty else { throw DocFileError.damaged }
            return (data, book.isLinked)
        case .text:
            guard let body = DocDisk.unwrap(data), body.isEmpty || DocDisk.isWholeRTFD(body) else { throw DocFileError.damaged }
            return (data, false)
        case .file: throw DocFileError.unsupported
        }
    }
}

extension DocStore {
    func versions(_ id: UUID) throws -> [DocVersion] {
        guard !isLocked() else { throw DocStoreError.locked }
        guard let c = card(id), c.kind != .file else { return [] }
        return try DocVersion.list(in: folder(id))
    }

    /// Рабочая копия, несохранённые правки и история исходного документа остаются на месте.
    func copyVersion(_ version: DocVersion, of id: UUID) async throws -> UUID {
        guard let source = card(id) else { throw DocStoreError.locked }
        let from = folder(id)
        let snapshot = try await Task.detached(priority: .userInitiated) {
            try version.contents(in: from, kind: source.kind)
        }.value
        try Task.checkCancellation()
        guard let c = card(id), c.kind == source.kind, folder(id) == from else { throw DocStoreError.locked }
        let new = UUID(), dir = try stage(new)
        do {
            let work = dir.appendingPathComponent(Self.workName(c.kind))
            let original = self.original(c)
            let copiedOriginal = try await Task.detached(priority: .userInitiated) {
                try DocDisk.replace(snapshot.data, at: work)
                if let original {
                    guard original.deletingLastPathComponent().standardizedFileURL.path == from.standardizedFileURL.path else { throw DocStoreError.failed }
                    guard let type = try DocRecoveryDisk.type(original) else { return false }
                    guard type == .typeRegular || (c.ext == "rtfd" && type == .typeDirectory) else { throw DocStoreError.failed }
                    try FileManager.default.copyItem(at: original, to: dir.appendingPathComponent(original.lastPathComponent))
                }
                return true
            }.value
            try Task.checkCancellation()
            guard let current = card(id), folder(id) == from else { throw DocStoreError.locked }
            guard list().count < DocLimit.count else { throw DocStoreError.tooMany }
            let title = freeTitle(String(localized: "\(String(current.title.prefix(DocLimit.title - 16))) — копия"))
            var copy = DocCard(id: new, title: title, kind: current.kind, ext: copiedOriginal ? current.ext : "", loss: current.loss)
            (copy.fileLoss, copy.edited, copy.linked) = (current.fileLoss, true, snapshot.linked)
            if !copiedOriginal { copy.loss.append(String(localized: "Исходный файл не найден. Восстановлена только рабочая версия.")) }
            try shelve(copy, from: dir)
            return new
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }
}
