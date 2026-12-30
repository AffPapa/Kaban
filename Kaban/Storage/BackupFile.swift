// Файл копии базы: зашифровать, прочитать, тексты ошибок.
import Compression
import CryptoKit
import Foundation

/// Что пошло не так с копией базы. В текстах нет ни паролей, ни имён записей Связки ключей, ни содержимого файла.
enum BackupError: Error, Equatable, Sendable {
    /// Файл обрезан, испорчен или собран неверно.
    case damaged
    /// Это вообще не копия базы Kaban.
    case notBackup
    /// Это файл профиля (`.kabanprofile`), а не копия базы.
    case profileFile
    /// Копию сделала более новая версия Kaban.
    case newerVersion
    /// Пароль не подошёл (или зашифрованный файл изменён — различить нельзя).
    case wrongPassword
    /// Файл больше, чем бывает копия базы.
    case tooLarge
    /// Файл не прочитался с диска.
    case unreadable
    /// Связка ключей не отдала список записей: копию с паролями сделать нельзя.
    case keychainUnavailable
    /// Не удалось снять согласованный снимок базы.
    case databaseUnavailable
    /// Не удалось записать файл (нет места, нет прав).
    case writeFailed
    /// Не удалось подготовить замену данных. Данные не тронуты.
    case stageFailed
    /// Владелец Mac не подтвердил действие (Touch ID или пароль этого Mac). Ничего не сделано.
    case notConfirmed

    var text: String {
        switch self {
        case .damaged: String(localized: "Файл копии повреждён. Данные Kaban не тронуты.")
        case .notBackup: String(localized: "Это не копия базы Kaban. Данные Kaban не тронуты.")
        case .profileFile: String(localized: "Это файл профиля, а не копия базы. Добавьте его в пульте: «Добавить профили из файла…».")
        case .newerVersion: String(localized: "Копию сделала более новая версия Kaban. Обновите Kaban и попробуйте снова. Данные не тронуты.")
        case .wrongPassword: String(localized: "Пароль не подошёл или файл повреждён.")
        case .tooLarge: String(localized: "Файл слишком большой для копии базы Kaban.")
        case .unreadable: String(localized: "Файл не удалось прочитать.")
        case .keychainUnavailable: String(localized: "Связка ключей не отвечает — копию с паролями сделать не удалось. Попробуйте ещё раз.")
        case .databaseUnavailable: String(localized: "Не удалось снять копию базы. Попробуйте ещё раз.")
        case .writeFailed: String(localized: "Не удалось записать файл копии. Проверьте свободное место на диске.")
        case .stageFailed: String(localized: "Не удалось подготовить замену данных. Данные Kaban не тронуты.")
        case .notConfirmed: String(localized: "Нет подтверждения Touch ID или паролем этого Mac. Kaban ничего не сделал и не изменил.")
        }
    }
}

/// Копия всей базы Kaban одним файлом (`.kabanbackup`).
///
/// Внутри — «коробка»:
///
///     0   8 байт   метка «KABANBAK»
///     8   1 байт   версия устройства коробки (1)
///     9   3 байта  запас, всегда 0
///     12  4 байта  длина описания, старший байт первым
///     16  …        описание (JSON, `Manifest`)
///     …   …        снимок базы SQLite, сжатый (deflate); длина — `Manifest.dbPackedSize`
///     …   …        записи Связки ключей (JSON «имя → значение»); длина — `Manifest.secretsSize`, без пароля — 0
///
/// Копия с паролем — та же коробка, целиком зашифрованная как файл профиля (`ProfileCipher`, метка «KABANENC»):
/// снаружи не видно даже описания. Копия без пароля — коробка как есть, и записей Связки ключей в ней нет никогда.
enum BackupFile {
    static let magic = Data("KABANBAK".utf8)
    static let format = 1
    static let fileExtension = "kabanbackup"
    static let prefixSize = 16
    /// Больше файл копии не читаем: настоящая копия на 5000 профилей — десятки мегабайт.
    static let maxFileSize = 1 << 30
    /// Больше снимок базы не распаковываем (защита от «бомбы» в сжатых данных): чужой файл в пару мегабайт не должен
    /// занять гигабайты памяти и диска. Настоящая база на 5000 профилей — десятки мегабайт.
    static let maxDatabaseSize = 512 << 20
    static let maxManifestSize = 1 << 20
    static let maxSecretsSize = 256 << 20

    /// Зачем сделана копия.
    enum Reason: String, Codable, Sendable {
        /// Кнопкой «Сделать копию сейчас».
        case manual
        /// Сама, по расписанию.
        case schedule
        /// Сама, перед заменой данных из другой копии.
        case beforeRestore
    }

    /// Сколько чего в базе копии — для показа человеку.
    struct Counts: Codable, Equatable, Sendable {
        var profiles = 0
        var proxies = 0
        var logins = 0
        var groups = 0
        var tags = 0
        var templates = 0
    }

    struct Manifest: Codable, Equatable, Sendable {
        var format = BackupFile.format
        /// Секунды с 1970.
        var createdAt: Double
        var appVersion: String
        var build: String
        /// Версия схемы базы в копии (`PRAGMA user_version`).
        var schema: Int
        var reason: Reason
        /// В копии есть записи Связки ключей (значит, она зашифрована паролем).
        var hasSecrets: Bool
        /// Сколько записей Связки ключей вошло и сколько прочитать не удалось (они в копию не попали).
        var secretCount = 0
        var unreadableSecrets = 0
        var counts = Counts()
        var dbSize = 0
        var dbPackedSize = 0
        var dbSHA256 = ""
        var secretsSize = 0

        var date: Date { Date(timeIntervalSince1970: createdAt) }
    }

    /// Разобранная коробка.
    struct Contents: Sendable {
        var manifest: Manifest
        /// Снимок базы SQLite (распакованный).
        var database: Data
        /// Записи Связки ключей; nil — копия без них.
        var secrets: [String: String]?
    }

    static func isBox(_ data: Data) -> Bool { data.starts(with: magic) }

    // MARK: Сборка

    /// Собрать коробку. Размеры и контрольную сумму в описании проставляет сама.
    static func pack(manifest: Manifest, database: Data, secrets: [String: String]?) throws -> Data {
        guard !database.isEmpty, database.count <= maxDatabaseSize else { throw BackupError.tooLarge }
        var m = manifest
        guard let packed = try? (database as NSData).compressed(using: .zlib) as Data else { throw BackupError.databaseUnavailable }
        var secretBytes = Data()
        if let secrets {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let d = try? encoder.encode(secrets) else { throw BackupError.databaseUnavailable }
            secretBytes = d
        }
        m.format = format
        m.hasSecrets = secrets != nil
        m.secretCount = secrets?.count ?? 0
        m.dbSize = database.count
        m.dbPackedSize = packed.count
        m.dbSHA256 = sha256(database)
        m.secretsSize = secretBytes.count
        guard let head = try? JSONEncoder().encode(m), head.count <= maxManifestSize else { throw BackupError.databaseUnavailable }
        var out = magic
        out.append(contentsOf: [UInt8(format), 0, 0, 0])
        out.append(contentsOf: withUnsafeBytes(of: UInt32(head.count).bigEndian) { Array($0) })
        out.append(head)
        out.append(packed)
        out.append(secretBytes)
        guard out.count <= maxFileSize else { throw BackupError.tooLarge }
        return out
    }

    // MARK: Разбор

    /// Разобрать коробку: метка, версия, длины, контрольная сумма базы. Любое расхождение — `damaged`, без падений.
    static func unpack(_ data: Data) throws -> Contents {
        guard data.count >= prefixSize, isBox(data) else { throw BackupError.notBackup }
        let head = Data(data.prefix(prefixSize))   // свои индексы с нуля, даже если пришёл срез
        guard head[8] == UInt8(format) else { throw head[8] > UInt8(format) ? BackupError.newerVersion : BackupError.damaged }
        guard head[9] == 0, head[10] == 0, head[11] == 0 else { throw BackupError.damaged }
        let manifestSize = Int(head[12..<16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard manifestSize > 0, manifestSize <= maxManifestSize, data.count >= prefixSize + manifestSize else { throw BackupError.damaged }
        let body = data.dropFirst(prefixSize)
        let manifestBytes = Data(body.prefix(manifestSize))
        guard let m = try? JSONDecoder().decode(Manifest.self, from: manifestBytes) else {
            // Описание не разобралось: либо файл испорчен, либо новая версия пишет его иначе.
            throw newerFormat(manifestBytes) ? BackupError.newerVersion : BackupError.damaged
        }
        guard m.format == format else { throw m.format > format ? BackupError.newerVersion : BackupError.damaged }
        guard m.dbSize > 0, m.dbSize <= maxDatabaseSize, m.dbPackedSize > 0, m.secretsSize >= 0, m.secretsSize <= maxSecretsSize,
              m.dbPackedSize <= maxFileSize else { throw BackupError.damaged }
        let rest = body.dropFirst(manifestSize)
        guard rest.count == m.dbPackedSize + m.secretsSize else { throw BackupError.damaged }
        guard m.hasSecrets || m.secretsSize == 0 else { throw BackupError.damaged }
        let database = try inflate(rest.prefix(m.dbPackedSize), size: m.dbSize)   // срез без копии
        guard sha256(database) == m.dbSHA256 else { throw BackupError.damaged }
        var secrets: [String: String]?
        if m.hasSecrets {
            guard let items = try? JSONDecoder().decode([String: String].self, from: Data(rest.dropFirst(m.dbPackedSize))) else {
                throw BackupError.damaged
            }
            secrets = items
        }
        return Contents(manifest: m, database: database, secrets: secrets)
    }

    /// Описание не разобралось, но номер устройства в нём больше нашего — файл новее, а не испорчен.
    private static func newerFormat(_ manifest: Data) -> Bool {
        struct Probe: Decodable { var format: Int }
        return ((try? JSONDecoder().decode(Probe.self, from: manifest))?.format ?? 0) > format
    }

    /// Прочитать файл копии с пределом размера: чужой файл в гигабайты не должен занять всю память.
    static func read(_ url: URL, limit: Int = maxFileSize) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > limit { throw BackupError.tooLarge }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw BackupError.unreadable }
        defer { try? handle.close() }
        // Читаем не больше предела плюс один байт: сведениям о размере можно не верить.
        guard let data = try? handle.read(upToCount: limit + 1) else { throw BackupError.unreadable }
        guard data.count <= limit else { throw BackupError.tooLarge }
        return data
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Контрольная сумма файла на диске, по частям (файл целиком в память не читается). nil — файл не прочитался.
    static func sha256(file url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            // Конец файла — nil или пустые данные.
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Распаковать ровно `size` байт. Данные, которые распаковываются в большее, — отказ: память под «бомбу» не выделяется.
    static func inflate(_ packed: Data, size: Int) throws -> Data {
        guard size > 0, size <= maxDatabaseSize, !packed.isEmpty else { throw BackupError.damaged }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw BackupError.damaged
        }
        defer { compression_stream_destroy(stream) }
        let chunk = 1 << 18
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var out = Data()
        out.reserveCapacity(min(size, 64 << 20))
        try packed.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw BackupError.damaged }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.pointee.dst_size
                guard out.count + produced <= size else { throw BackupError.damaged }
                if produced > 0 { out.append(buffer, count: produced) }
                if status == COMPRESSION_STATUS_END { break }
                // Движения нет, а конца тоже нет — данные обрезаны.
                guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.pointee.src_size > 0 else { throw BackupError.damaged }
            }
            guard stream.pointee.src_size == 0 else { throw BackupError.damaged }
        }
        guard out.count == size else { throw BackupError.damaged }
        return out
    }
}
