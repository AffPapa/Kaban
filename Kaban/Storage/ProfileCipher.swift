import CommonCrypto
import CryptoKit
import Foundation

/// Зашифрованный файл профиля (`.kabanprofile` с паролем). Только системные средства: ключ из пароля —
/// PBKDF2-HMAC-SHA256 (CommonCrypto), данные — AES-256-GCM (CryptoKit).
///
/// Устройство файла, версия 1 (всё, что до шифротекста, — «заголовок», 44 байта):
///
///     0   8 байт   метка «KABANENC»
///     8   1 байт   версия формата (1)
///     9   1 байт   способ получения ключа (1 = PBKDF2-HMAC-SHA256)
///     10  1 байт   шифр (1 = AES-256-GCM)
///     11  1 байт   запас, всегда 0
///     12  4 байта  число повторов PBKDF2, старший байт первым
///     16  16 байт  соль (случайная)
///     32  12 байт  одноразовый номер (случайный, свой у каждого файла)
///     44  …        шифротекст и в конце 16 байт проверки целостности
///
/// Заголовок целиком входит в проверку целостности (дополнительные данные AES-GCM): подмена соли, числа повторов
/// или номера версии ломает расшифровку так же, как подмена самих данных. Внутри — прежний JSON файла профиля.
enum ProfileCipher {
    static let magic = Data("KABANENC".utf8)
    static let version: UInt8 = 1
    static let kdfPBKDF2SHA256: UInt8 = 1
    static let cipherAESGCM: UInt8 = 1
    /// Столько повторов пишем в новые файлы (совет OWASP для PBKDF2-HMAC-SHA256). Это число можно поднимать:
    /// на чтение старых файлов оно не влияет — там свой нижний предел, `minIterations`.
    static let iterations: UInt32 = 600_000
    /// Меньше при чтении не принимаем. Не поднимать: файлы, уже записанные с 600 000 повторов, перестанут открываться.
    static let minIterations: UInt32 = 600_000
    /// Больше при чтении не принимаем: чужой файл с «четырьмя миллиардами повторов» не должен повесить программу.
    static let maxIterations: UInt32 = 10_000_000
    static let saltSize = 16
    static let tagSize = 16
    static let headerSize = 44
    /// Короче пароль не принимаем: в файле куки входа, а короткий пароль подбирается перебором.
    static let minPasswordLength = 8
    /// Короче — предупреждаем (не запрещаем): такой пароль подбирается перебором на видеокарте.
    static let strongPasswordLength = 12

    enum Failure: Error, Equatable {
        /// Заголовок или длина не сходятся — файл повреждён.
        case damaged
        /// Файл записан более новой версией программы (другой номер формата, способа ключа или шифра).
        case newerVersion
        /// Проверка целостности не сошлась: пароль не тот или данные изменены. Различить эти случаи нельзя.
        case wrongPassword
        /// Системная криптография отказала (на практике не случается).
        case system
    }

    /// Параметры из заголовка: по ним из пароля получается тот же ключ.
    struct Params: Hashable, Sendable {
        var salt: Data
        var iterations: UInt32
    }

    /// Ключ, полученный из пароля. Пароль в нём не хранится. Одна пачка файлов шифруется одним ключом:
    /// соль у пачки общая, одноразовый номер — свой у каждого файла.
    struct Key: Sendable {
        let params: Params
        fileprivate let key: SymmetricKey
    }

    static func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) }

    /// Пароль подходит для нового файла: не короче `minPasswordLength` знаков.
    static func acceptable(_ password: String) -> Bool { password.count >= minPasswordLength }

    /// Пароль принимается, но подбирается перебором: короче `strongPasswordLength` знаков или из одних цифр
    /// (все пароли из 8 цифр перебираются за часы). Лист пароля об этом предупреждает, сохранить не мешает.
    static func isWeak(_ password: String) -> Bool {
        password.count < strongPasswordLength || password.allSatisfy(\.isNumber)
    }

    /// Новый ключ для экспорта: случайная соль, число повторов по умолчанию. Занимает доли секунды — звать не с главного потока.
    /// `iterations` подменяется в тестах: файл с другим числом повторов должен читаться.
    static func makeKey(password: String, iterations: UInt32 = ProfileCipher.iterations) throws -> Key {
        var salt = Data(count: saltSize)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, saltSize, $0.baseAddress!) }
        guard status == errSecSuccess else { throw Failure.system }
        return try key(password: password, params: Params(salt: salt, iterations: iterations))
    }

    /// Ключ для чтения файла с такими параметрами.
    static func key(password: String, params: Params) throws -> Key {
        guard params.salt.count == saltSize, (minIterations...maxIterations).contains(params.iterations) else { throw Failure.damaged }
        guard !password.isEmpty else { throw Failure.wrongPassword }
        // Одинаковый на вид пароль, набранный на разных клавиатурах, должен давать один и тот же ключ.
        var pass = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        defer {
            // Копии пароля и ключа, которыми распоряжаемся мы, затираем сразу.
            pass.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            derived.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        let status = pass.withUnsafeBufferPointer { p in
            params.salt.withUnsafeBytes { s in
                p.withMemoryRebound(to: CChar.self) { chars in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars.baseAddress, chars.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, s.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), params.iterations, &derived, derived.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.system }
        return Key(params: params, key: SymmetricKey(data: derived))
    }

    /// Зашифровать содержимое файла профиля. Каждый вызов даёт другие байты: одноразовый номер случайный.
    static func seal(_ plain: Data, with key: Key) throws -> Data {
        let nonce = AES.GCM.Nonce()
        var header = magic
        header.append(contentsOf: [version, kdfPBKDF2SHA256, cipherAESGCM, 0])
        header.append(contentsOf: withUnsafeBytes(of: key.params.iterations.bigEndian) { Array($0) })
        header.append(key.params.salt)
        header.append(contentsOf: nonce)
        guard header.count == headerSize, let box = try? AES.GCM.seal(plain, using: key.key, nonce: nonce, authenticating: header) else {
            throw Failure.system
        }
        return header + box.ciphertext + box.tag
    }

    /// Параметры ключа из заголовка. Ошибка — файл повреждён или записан более новой версией.
    static func params(of data: Data) throws -> Params {
        guard data.starts(with: magic), data.count >= headerSize + tagSize else { throw Failure.damaged }
        return try params(header: header(of: data))
    }

    /// Заголовок отдельной копией в 44 байта: свои индексы с нуля, даже если пришёл срез. Сам файл не копируется.
    private static func header(of data: Data) -> Data { Data(data.prefix(headerSize)) }

    private static func params(header d: Data) throws -> Params {
        guard d.count == headerSize, d.starts(with: magic) else { throw Failure.damaged }
        guard d[8] == version, d[9] == kdfPBKDF2SHA256, d[10] == cipherAESGCM else { throw Failure.newerVersion }
        guard d[11] == 0 else { throw Failure.damaged }
        let iterations = d[12..<16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard (minIterations...maxIterations).contains(iterations) else { throw Failure.damaged }
        return Params(salt: Data(d[16..<32]), iterations: iterations)
    }

    /// Расшифровать готовым ключом (параметры ключа должны совпадать с заголовком файла).
    static func open(_ data: Data, with key: Key) throws -> Data {
        guard data.starts(with: magic), data.count >= headerSize + tagSize else { throw Failure.damaged }
        let head = header(of: data)
        guard try params(header: head) == key.params else { throw Failure.wrongPassword }
        let body = data.dropFirst(headerSize)   // срез без копии: большой файл не удваивается в памяти
        guard let nonce = try? AES.GCM.Nonce(data: head[32..<44]),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: body.dropLast(tagSize), tag: body.suffix(tagSize)) else {
            throw Failure.damaged
        }
        guard let plain = try? AES.GCM.open(box, using: key.key, authenticating: head) else { throw Failure.wrongPassword }
        return plain
    }

    /// Расшифровать паролем. Занимает доли секунды — звать не с главного потока.
    static func open(_ data: Data, password: String) throws -> Data {
        try open(data, with: key(password: password, params: params(of: data)))
    }
}

/// Ключи одного захода импорта: пароль спрашиваем один раз на пачку файлов, а не на каждый файл.
/// Сам пароль здесь живёт только до конца захода — нужен, чтобы попробовать его на файле с другой солью.
/// Получение ключа из пароля идёт здесь же, не на главном потоке.
actor ProfileKeyRing {
    private var keys: [ProfileCipher.Params: ProfileCipher.Key] = [:]
    private var lastPassword: String?
    /// Ключ из последнего введённого пароля, который файл не открыл (см. `fitsSibling`).
    private var lastFailed: ProfileCipher.Key?

    /// Что вышло у `openKnown`.
    enum Known: Sendable {
        /// Расшифровано тем, что уже знаем.
        case opened(Data)
        /// Ключа для этого файла ещё нет — нужен пароль от человека.
        case needPassword
        /// Ключ для этого файла уже есть (пароль подошёл к соседним файлам пачки), а файл им не открылся:
        /// скорее всего, файл повреждён. Спрашивать пароль без конца незачем.
        case keyFailed
    }

    /// Расшифровать тем, что уже знаем: готовым ключом, а если соль другая — последним введённым паролем.
    /// Ошибки заголовка (`damaged`, `newerVersion`) пробрасываются.
    func openKnown(_ data: Data) throws -> Known {
        let params = try ProfileCipher.params(of: data)
        if let key = keys[params] {
            return (try? ProfileCipher.open(data, with: key)).map(Known.opened) ?? .keyFailed
        }
        guard let lastPassword, let plain = try? open(data, password: lastPassword) else { return .needPassword }
        return .opened(plain)
    }

    /// Расшифровать введённым паролем; подошёл — ключ запоминается до конца захода.
    func open(_ data: Data, password: String) throws -> Data {
        guard !password.isEmpty else { throw ProfileCipher.Failure.wrongPassword }
        let key = try ProfileCipher.key(password: password, params: ProfileCipher.params(of: data))
        guard let plain = try? ProfileCipher.open(data, with: key) else {
            lastFailed = key
            throw ProfileCipher.Failure.wrongPassword
        }
        keys[key.params] = key
        lastPassword = password
        lastFailed = nil
        return plain
    }

    /// Пароль только что не открыл файл. Открывает ли он соседний файл той же пачки (та же соль — тот же ключ)?
    /// Да — пароль верный и ключ запоминается; значит, неоткрывшийся файл повреждён, и спрашивать о нём больше незачем.
    func fitsSibling(_ sibling: Data) -> Bool {
        guard let key = lastFailed, (try? ProfileCipher.params(of: sibling)) == key.params,
              (try? ProfileCipher.open(sibling, with: key)) != nil else { return false }
        keys[key.params] = key
        lastFailed = nil
        return true
    }

    /// Заход окончен: ключи и пароль больше не нужны.
    func forget() {
        keys = [:]
        lastPassword = nil
        lastFailed = nil
    }
}
