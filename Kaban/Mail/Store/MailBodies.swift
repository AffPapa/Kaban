// Почта, хранилище (ML3): тела писем файлами `Mail/<номер ящика>/<папка>/<поколение>-<номер письма>.eml` — как пришли.
// Папки с правами 0700, файлы 0600, запись «рядом и переносом». Отдельно не шифруются (как заметки и документы).
import Foundation

/// Файл в папке ящика — для уборки.
struct MailBodyFile: Sendable, Hashable {
    /// Имя относительно папки ящика: `<папка>/<имя файла>`.
    var name: String
    var modified: Date
    var size: Int64
}

/// Тела писем на диске. Актор: диск — вне главного потока.
/// - Запертый Kaban: всё, кроме функций с приставкой `sync`, бросает `MailError(.locked)`.
/// - Функции `sync…` — вход для синхронизации и уборки: замок не спрашивают.
/// Заполняет: ML4 (через `MailSyncDoor`). Читает: ML5 (показ письма, сохранение, «занято на диске»), ML2 разбирает отданные байты.
actor MailBodies {
    nonisolated let paths: MailPaths
    private let isLocked: MailLockCheck
    private let fm = FileManager.default

    init(paths: MailPaths = .standard, isLocked: @escaping MailLockCheck = MailLock.kaban) {
        (self.paths, self.isLocked) = (paths, isLocked)
    }

    private func gate() async throws {
        if await isLocked() { throw MailError(.locked) }
    }

    // MARK: Для экрана

    /// Байты письма как пришли; `nil` — тело ещё не загружено.
    func read(_ key: MailMessageKey) async throws -> Data? {
        try await gate()
        return syncRead(key)
    }

    func has(_ key: MailMessageKey) async throws -> Bool {
        try await gate()
        return syncHas(key)
    }

    /// Стереть тела писем.
    func delete(_ keys: [MailMessageKey]) async throws {
        try await gate()
        syncDelete(keys)
    }

    /// Сколько байт занимают тела ящика.
    func size(box: UUID) async throws -> Int64 {
        try await gate()
        return syncFiles(box: box).reduce(0) { $0 + $1.size }
    }

    /// То же по всем ящикам сразу.
    func sizes() async throws -> [UUID: Int64] {
        try await gate()
        var out: [UUID: Int64] = [:]
        for box in syncBoxFolders() { out[box] = syncFiles(box: box).reduce(0) { $0 + $1.size } }
        return out
    }

    // MARK: Вход для синхронизации и уборки (замок не спрашивается)

    /// Записать тело: рядом и переносом — сбой посреди записи прежний файл не портит.
    func syncWrite(_ data: Data, for key: MailMessageKey) throws {
        try MailPaths.ensureFolder(paths.folder(key.box, key.folder))
        do { try DocDisk.replace(data, at: paths.bodyFile(key)) } catch {
            throw MailError(.other, detail: "mail body is not written")
        }
    }

    func syncRead(_ key: MailMessageKey) -> Data? { try? Data(contentsOf: paths.bodyFile(key)) }

    func syncHas(_ key: MailMessageKey) -> Bool { fm.fileExists(atPath: paths.bodyFile(key).path) }

    func syncDelete(_ keys: [MailMessageKey]) {
        for k in keys { try? fm.removeItem(at: paths.bodyFile(k)) }
    }

    /// Стереть папку ящика целиком.
    func syncDropBox(_ box: UUID) {
        try? fm.removeItem(at: paths.boxFolder(box))
    }

    /// Смена поколения папки: стереть тела всех поколений, кроме названного.
    func syncDropFolder(box: UUID, folder: MailFolder, keeping uidValidity: UInt32) {
        let dir = paths.folder(box, folder)
        let keep = "\(uidValidity)-"
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".eml") && !name.hasPrefix(keep) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Стереть файл по имени относительно папки ящика (уборка).
    func syncRemove(box: UUID, name: String) {
        guard !name.contains("..") else { return }
        try? fm.removeItem(at: paths.boxFolder(box).appendingPathComponent(name))
    }

    /// Папки ящиков на диске (имя папки — номер ящика; всё остальное в корне не трогаем).
    func syncBoxFolders() -> [UUID] {
        ((try? fm.contentsOfDirectory(atPath: paths.root.path)) ?? []).compactMap { name in
            var isDir: ObjCBool = false
            guard let id = UUID(uuidString: name), fm.fileExists(atPath: paths.root.appendingPathComponent(name).path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return id
        }
    }

    /// Все файлы ящика (тела и недописанные временные).
    func syncFiles(box: UUID) -> [MailBodyFile] {
        var out: [MailBodyFile] = []
        for folder in MailFolder.allCases {
            let dir = paths.folder(box, folder)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard let a = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path), a[.type] as? FileAttributeType == .typeRegular else { continue }
                out.append(MailBodyFile(name: folder.rawValue + "/" + name, modified: a[.modificationDate] as? Date ?? .distantPast, size: (a[.size] as? NSNumber)?.int64Value ?? 0))
            }
        }
        return out
    }
}
