import Foundation

/// Файлы с куки входа, паролями и секретами: права только у владельца (0600), а не «читают все» (0644).
enum SecureFile {
    static let permissions = 0o600

    /// Записать данные так, чтобы файл ни на миг не был открыт для других пользователей Mac.
    /// Файл создаётся сразу с правами 0600 (или права сужаются до записи, если он уже есть), потом пишется на месте.
    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        } else if !fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: permissions]) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        try data.write(to: url)
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    static func write(_ text: String, to url: URL) throws { try write(Data(text.utf8), to: url) }

    /// Сохранить в место, которое выбрал человек: поверх прежнего файла — заменой (не вышло — прежний цел), новый — сразу с 0600.
    static func save(_ data: Data, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try replace(data, at: url) } else { try write(data, to: url) }
    }

    /// Записать поверх файла, который выбрал человек: сначала целиком рядом, потом заменой. Не вышло — прежний файл
    /// остаётся каким был. Временную папку на том же диске даёт система: в песочнице писать рядом с файлом нельзя.
    static func replace(_ data: Data, at url: URL) throws {
        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: dir) }
        let temp = dir.appendingPathComponent(url.lastPathComponent)
        try write(data, to: temp)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
        try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }
}
