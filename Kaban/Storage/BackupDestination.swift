// Выбранная человеком папка копий по расписанию. Разрешение принадлежит этому Mac и в копию базы не попадает.
import Foundation

@MainActor
final class BackupDestination {
    private static let key = "backup.scheduledFolder"
    private let defaults: UserDefaults?
    private var bookmark: Data?
    private(set) var name: String?
    var managedDirectories: [URL] = []

    // После перемещения тома закладка может указывать на другое место.
    // Внутри данных приложения есть каталоги, которые очищаются при запуске.
    private nonisolated static func allowed(_ url: URL, excluding managedDirectories: [URL]) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        return !managedDirectories.contains { dir in
            path.starts(with: dir.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() })
        }
    }

    var isCustom: Bool { bookmark != nil }

    // Без defaults — изолированная настройка в памяти для проверок.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let defaults, defaults.object(forKey: Self.key) != nil {
            // Испорченная запись тоже означает «не писать во внутреннюю папку».
            let record = defaults.dictionary(forKey: Self.key)
            bookmark = record?["bookmark"] as? Data ?? Data()
            name = record?["name"] as? String
        }
    }

    // Обе операции подменяются в тестах без выдачи системных разрешений.
    var encode: (URL) throws -> Data = {
        try $0.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    struct Access: Sendable {
        let url: URL
        let stale: Bool
        let stop: @MainActor @Sendable () -> Void
    }
    var resolve: @Sendable (Data) throws -> Access = { data in
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.startAccessingSecurityScopedResource() else { throw BackupError.writeFailed }
        return Access(url: url, stale: stale, stop: { url.stopAccessingSecurityScopedResource() })
    }

    private func remember(_ data: Data, url: URL) {
        let label = ProfileStore.oneLine(url.lastPathComponent)
        defaults?.set(["bookmark": data, "name": label] as [String: Any], forKey: Self.key)
        bookmark = data
        name = label
    }

    func select(_ url: URL?) throws {
        guard let url else {
            defaults?.removeObject(forKey: Self.key)
            bookmark = nil
            name = nil
            return
        }
        // Проверить чтение закладки, пока ещё можно без потерь отказаться от нового выбора.
        let data = try encode(url)
        let access = try resolve(data)
        defer { access.stop() }
        guard Self.allowed(access.url, excluding: managedDirectories), try access.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              FileManager.default.isWritableFile(atPath: access.url.path) else { throw BackupError.writeFailed }
        remember(data, url: access.url)
    }

    // Разрешение закладки сетевого тома и проверка каталога могут затянуться. Для расписания
    // получаем доступ вне очереди интерфейса. Папку нельзя сменить до окончания записи.
    func openScheduled() async throws -> Access {
        guard let bookmark else { throw BackupError.writeFailed }
        let operation = resolve, excluded = managedDirectories
        let (access, ok) = try await Task.detached(priority: .utility) {
            let a = try operation(bookmark)
            return (a, Self.valid(a.url, excluding: excluded))
        }.value
        return try checked(access, valid: ok && self.bookmark == bookmark && !Task.isCancelled)
    }

    private nonisolated static func valid(_ url: URL, excluding paths: [URL]) -> Bool {
        allowed(url, excluding: paths) && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Доступ действителен только до stop(). Путь из подписи или из базы не используется даже при ошибке.
    func open() throws -> Access {
        guard let bookmark else { throw BackupError.writeFailed }
        let access = try resolve(bookmark)
        return try checked(access, valid: Self.valid(access.url, excluding: managedDirectories))
    }

    private func checked(_ access: Access, valid: Bool) throws -> Access {
        do {
            guard valid else {
                throw BackupError.writeFailed
            }
            // Закладка устарела, но доступ дала: не вышло пересоздать — копию не срываем, попробуем в другой раз.
            if access.stale, let fresh = try? encode(access.url) { remember(fresh, url: access.url) }
            return access
        } catch {
            access.stop()
            throw error
        }
    }
}
