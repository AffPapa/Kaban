// Почта: общие типы — договор между заданиями ML1…ML6 (сеть, форматы, хранилище, синхронизация, экраны).
// Здесь только данные и чистые правила над ними: ни сети, ни диска, ни Связки ключей, ни слов интерфейса.
// У каждого типа строка «Заполняет / Читает». Менять тип — только согласовав с ведущим: по нему работают шесть заданий.
//
// Что где лежит (решения проекта `docs/redesign/67-проект-почта.md`):
//   `MailBox`        — `Mail/boxes.json` (ML3), правда о ящиках;
//   `MailHeader`, `MailFolderCursor` — `Mail/mail.sqlite` (ML3), кэш: можно стереть и скачать заново;
//   тело письма      — файл `.eml` как пришло (ML3); `MailParsed` из него каждый раз собирает ML2, на диск не кладётся;
//   пароль ящика     — только Связка ключей по имени `MailBox.secretKey`; ни в одном типе этого файла пароля нет,
//                      кроме `MailSecret`, который живёт в памяти на время входа и не кодируется.
import Foundation

// MARK: - Общие числа

/// Числа, одинаковые для всех слоёв.
/// Заполняет: ML0 (этот файл). Читает: ML1 (порт), ML3 (срок хранения), ML4 (глубина загрузки, начало текста), ML5.
enum MailRules {
    /// Единственный разрешённый порт: IMAP с шифрованием с первого байта.
    static let port = 993
    /// Сколько дней писем загружается и хранится.
    static let historyDays = 30
    /// Наибольшая длина «начала текста» в заголовке письма, знаков.
    static let previewLength = 200
    /// Наибольшая длина пояснения в ошибке, знаков (`MailError.detail`).
    static let detailLength = 200
    /// «Проверить сейчас» у ящика с ошибкой входа — не чаще раза в столько секунд: частые входы блокируют ящик у сервиса.
    static let loginRecheckPause: TimeInterval = 60
}

// MARK: - Ящик

/// Почтовый сервис ящика: от него зависят инструкция «пароль приложения», подсказки об ошибках и пределы очереди.
/// Заполняет: ML4 (`MailAutoconfig` по адресу), ML5 (ручной выбор). Читает: ML4 (очередь, подсказки), ML5 (инструкции, значок).
/// Незнакомое значение из файла читается как `.other` — старая сборка не падает на файле новой.
enum MailService: String, Codable, Sendable, CaseIterable {
    case gmail, yandex, other

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

/// Состояние ящика — цветная точка в списке и вид «Сломанные».
/// Заполняет: ML4 (после проверки и каждого прохода). Читает: ML5 (точка, вид «Сломанные»), ML4 (ходить ли в ящик).
enum MailBoxState: String, Codable, Sendable, CaseIterable {
    /// Ещё ни разу не соединялись.
    case unchecked
    /// Последний проход удался.
    case working
    /// Сервер не принял вход: ящик стоит до исправления, повторов нет (иначе сервис заблокирует ящик).
    case loginFailed
    /// Нет связи с сервером: повтор с растущей паузой.
    case offline
    /// Прокси профиля не отвечает: напрямую ящик не идёт.
    case proxyDown
    /// Остановлен: нет согласия «напрямую», слишком много попыток, сертификат, либо остановил человек.
    case stopped

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unchecked
    }

    /// Ящик сломан и ждёт человека (вид «Сломанные»).
    var isBroken: Bool { self != .unchecked && self != .working }
    /// Очередь сама повторит попытку; в остальных сломанных состояниях ждёт исправления.
    var retriesItself: Bool { self == .offline || self == .proxyDown }

    /// В какое состояние переводит ящик ошибка прохода. `nil` — состояние не менять: ошибка не о ящике
    /// (заперт Kaban, не разобралось одно письмо).
    static func after(_ reason: MailError.Reason) -> MailBoxState? {
        switch reason {
        case .needsAppPassword, .imapDisabled, .wrongPassword: .loginFailed
        case .serverUnreachable: .offline
        case .proxyUnreachable: .proxyDown
        case .directNotAllowed, .certificate, .tooManyAttempts, .other: .stopped
        case .locked, .parseFailed: nil
        }
    }
}

/// Состояние с причиной и временем: одна запись у ящика.
/// Заполняет: ML4. Читает: ML5 (причина словами — по `reason.reason` из таблицы ML4 `MailCheck`), ML3 (хранит в `boxes.json`).
struct MailBoxStatus: Codable, Sendable, Hashable {
    var state: MailBoxState
    /// Почему ящик не работает; у `.unchecked` и `.working` — `nil`.
    var reason: MailError?
    /// Когда состояние проверено в последний раз.
    var checkedAt: Date?

    init(_ state: MailBoxState = .unchecked, reason: MailError? = nil, checkedAt: Date? = nil) {
        (self.state, self.reason, self.checkedAt) = (state, reason, checkedAt)
    }

    /// Состояние после неудачного прохода; `nil` — прежнее оставить (`MailBoxState.after`).
    static func failed(_ error: MailError, at date: Date) -> MailBoxStatus? {
        MailBoxState.after(error.reason).map { MailBoxStatus($0, reason: error, checkedAt: date) }
    }
}

/// Ящик. Пароля здесь нет: он в Связке ключей под именем `secretKey`.
/// Заполняет: ML5 (добавление, привязка профиля, согласие «напрямую», закрепление), ML4 (`status`, массовое добавление).
/// Читает: ML1 (`host`, `port`, `profileID`, `allowsDirect` — каким путём идти), ML3 (хранит), ML4 (очередь), ML5, ML6 не читает.
struct MailBox: Codable, Sendable, Hashable, Identifiable {
    /// Номер ящика: имя папки с письмами и имя записи в Связке ключей. Не меняется.
    let id: UUID
    /// Адрес ящика, как ввёл человек, без пробелов по краям.
    var address: String
    /// Имя для входа, если оно не равно адресу (редкие серверы); `nil` — входить адресом.
    var login: String?
    /// Сервер IMAP, например `imap.example`.
    var host: String
    /// Порт; разрешён только `MailRules.port` (`usesAllowedPort`).
    var port: Int
    var service: MailService
    /// Профиль, через прокси которого ходит ящик; `nil` — «Без профиля».
    var profileID: UUID?
    /// Согласие человека «Разрешить напрямую, с моего адреса сети» — на этот ящик. Без него ящик без рабочего прокси
    /// не соединяется вовсе (решение 2 цели). По умолчанию выключено; само не включается никогда.
    var allowsDirect: Bool
    /// Закреплён: письма ящика попадают в вид «Важное», ящик держит постоянное ожидание.
    var isPinned: Bool
    /// Отправители «Всегда важное» этого ящика: адреса строчными буквами.
    var pinnedSenders: [String]
    /// Отправители «Всегда показывать картинки» этого ящика: адреса строчными буквами. На другие ящики не действует.
    var imageSenders: [String]
    var status: MailBoxStatus
    var addedAt: Date

    init(id: UUID = UUID(), address: String, login: String? = nil, host: String, port: Int = MailRules.port, service: MailService = .other,
         profileID: UUID? = nil, allowsDirect: Bool = false, isPinned: Bool = false, pinnedSenders: [String] = [],
         imageSenders: [String] = [], status: MailBoxStatus = MailBoxStatus(), addedAt: Date = Date()) {
        self.id = id
        self.address = address
        self.login = login
        self.host = host
        self.port = port
        self.service = service
        self.profileID = profileID
        self.allowsDirect = allowsDirect
        self.isPinned = isPinned
        self.pinnedSenders = pinnedSenders
        self.imageSenders = imageSenders
        self.status = status
        self.addedAt = addedAt
    }

    /// Файл без нового поля читается: недостающее берёт значение по умолчанию (согласие «напрямую» — выключено).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        address = try c.decode(String.self, forKey: .address)
        login = try c.decodeIfPresent(String.self, forKey: .login)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? MailRules.port
        service = try c.decodeIfPresent(MailService.self, forKey: .service) ?? .other
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        allowsDirect = try c.decodeIfPresent(Bool.self, forKey: .allowsDirect) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        pinnedSenders = try c.decodeIfPresent([String].self, forKey: .pinnedSenders) ?? []
        imageSenders = try c.decodeIfPresent([String].self, forKey: .imageSenders) ?? []
        status = try c.decodeIfPresent(MailBoxStatus.self, forKey: .status) ?? MailBoxStatus()
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date(timeIntervalSince1970: 0)
    }

    /// Имя записи в Связке ключей с паролем ящика (`SecretStore`). В `cachedPrefixes` не добавлять.
    var secretKey: String { Self.secretKey(id) }
    static func secretKey(_ id: UUID) -> String { "mail." + id.uuidString }
    /// Чем входить на сервер.
    var loginName: String { login ?? address }
    /// Порт разрешён (только 993). Ящик с другим портом не соединяется: ML1 отвечает `MailError(.other)`.
    var usesAllowedPort: Bool { port == MailRules.port }
    /// Домен адреса строчными буквами (для таблицы сервисов); пусто, если адрес без «@».
    var domain: String { address.split(separator: "@", omittingEmptySubsequences: false).dropFirst().last.map { $0.lowercased() } ?? "" }
}

// MARK: - Папки и письма

/// Папка ящика. Читаются только две: коды часто падают в спам.
/// Заполняет: ML4 (находит настоящее имя папки на сервере). Читает: ML3 (ключ хранения, имя подпапки на диске), ML5 (фильтр «спам»).
enum MailFolder: String, Codable, Sendable, CaseIterable {
    case inbox, spam
}

/// Место папки на сервере и докуда она прочитана — «закладка» синхронизации.
/// Заполняет: ML4 (после каждого прохода). Читает: ML4 (с чего продолжить), ML3 (хранит; при смене `uidValidity` стирает кэш папки).
struct MailFolderCursor: Codable, Sendable, Hashable {
    var box: UUID
    var folder: MailFolder
    /// Имя папки на сервере как есть, в его кодировке (например `INBOX`, `[Gmail]/Spam`, `&BCEEPwQwBDw-`).
    var serverName: String
    /// Поколение папки (UIDVALIDITY). Сменилось — прежние номера писем недействительны.
    var uidValidity: UInt32
    /// Наибольший номер письма (UID), уже записанный в кэш; 0 — ещё ничего.
    var highestUID: UInt32
    /// Когда папку читали в последний раз.
    var syncedAt: Date?

    init(box: UUID, folder: MailFolder, serverName: String, uidValidity: UInt32, highestUID: UInt32 = 0, syncedAt: Date? = nil) {
        (self.box, self.folder, self.serverName, self.uidValidity, self.highestUID, self.syncedAt) = (box, folder, serverName, uidValidity, highestUID, syncedAt)
    }
}

/// Полное имя письма: ящик, папка, поколение папки и номер. Одинаково у заголовка, тела на диске и выбранной строки.
/// Заполняет: ML4. Читает: ML3 (ключ строки и имя файла `.eml`), ML5 (выделение, открытие письма).
struct MailMessageKey: Codable, Sendable, Hashable {
    var box: UUID
    var folder: MailFolder
    /// Поколение папки (UIDVALIDITY), при котором выдан `uid`.
    var uidValidity: UInt32
    /// Номер письма в папке (UID).
    var uid: UInt32

    init(box: UUID, folder: MailFolder, uidValidity: UInt32, uid: UInt32) {
        (self.box, self.folder, self.uidValidity, self.uid) = (box, folder, uidValidity, uid)
    }
}

/// Имя и адрес отправителя или получателя, уже раскодированные.
/// Заполняет: ML2 (из заголовков письма), ML6 (из ответа сервера временной почты). Читает: ML3, ML4, ML5, ML6.
struct MailAddress: Codable, Sendable, Hashable {
    /// Имя для показа; пусто, если в письме только адрес.
    var name: String
    var address: String

    init(name: String = "", address: String) { (self.name, self.address) = (name, address) }

    /// Что показать в строке списка: имя, а без него — адрес.
    var shown: String { name.isEmpty ? address : name }
    /// Адрес строчными буквами — для сравнения с `MailBox.pinnedSenders`.
    var key: String { address.lowercased() }

    // Имена, которыми пользуется разбор писем (`Mail/Mime`): то же самое под другим словом.
    init(name: String, email: String) { (self.name, self.address) = (name, email) }
    var email: String { get { address } set { address = newValue } }
    var display: String { shown }
}

/// Найденное в письме: код подтверждения и ссылка подтверждения.
/// Заполняет: ML2 (`MailCodeFinder`), ML6 (поля `code` и `link` ответа сервера). Читает: ML3 (хранит в заголовке), ML5 и ML6 («пилюля», полоса найденного).
struct MailFound: Codable, Sendable, Hashable {
    /// Код подтверждения, как его надо вставить (без пробелов и дефисов).
    var code: String?
    /// Ссылка подтверждения. Открывается только в окне профиля, никогда в системном браузере.
    var link: URL?

    init(code: String? = nil, link: URL? = nil) { (self.code, self.link) = (code, link) }

    static let nothing = MailFound()
    var isEmpty: Bool { code == nil && link == nil }
}

/// Заголовок письма — строка списка. Тела здесь нет.
/// Заполняет: ML4 (из ответа сервера через разбор ML2); `isRead` и `isImportant` — ML5 через ML3.
/// Читает: ML3 (хранит и отдаёт страницами), ML5 (список, фильтры, сортировка).
struct MailHeader: Codable, Sendable, Hashable, Identifiable {
    var key: MailMessageKey
    var from: MailAddress
    var to: [MailAddress]
    var subject: String
    /// Время письма: когда его принял сервер (INTERNALDATE), а если сервер не сказал — из заголовка Date.
    var date: Date
    /// Размер письма на сервере, байт.
    var size: Int
    /// Начало текста одной строкой, не длиннее `MailRules.previewLength`; пусто, пока текст не загружен.
    var preview: String
    var found: MailFound
    var hasAttachments: Bool
    /// Местная отметка «прочитано»: сервер о ней не знает (папки открыты только на просмотр).
    var isRead: Bool
    /// Местная отметка «важное», поставленная рукой. Закреплённые ящики и отправители считаются отдельно (`MailBox`).
    var isImportant: Bool

    init(key: MailMessageKey, from: MailAddress, to: [MailAddress] = [], subject: String = "", date: Date, size: Int = 0, preview: String = "",
         found: MailFound = .nothing, hasAttachments: Bool = false, isRead: Bool = false, isImportant: Bool = false) {
        self.key = key
        self.from = from
        self.to = to
        self.subject = subject
        self.date = date
        self.size = size
        self.preview = preview
        self.found = found
        self.hasAttachments = hasAttachments
        self.isRead = isRead
        self.isImportant = isImportant
    }

    var id: MailMessageKey { key }
    var box: UUID { key.box }
    var folder: MailFolder { key.folder }
    var uid: UInt32 { key.uid }
    var uidValidity: UInt32 { key.uidValidity }
}

// MARK: - Разобранное письмо

/// Вложение: только сведения. Байты по `part` достаёт ML2 из файла `.eml`, когда человек сохраняет вложение.
/// Заполняет: ML2; ML6 (у временной почты сервер отдаёт только имя и размер — `part` пуст, сохранить нельзя).
/// Читает: ML5 (список «Вложения», сохранение).
struct MailAttachment: Codable, Sendable, Hashable, Identifiable {
    /// Номер части в письме (`2`, `2.1`); пусто — байтов нет.
    var part: String
    /// Имя файла, раскодированное; опасные знаки пути убирает тот, кто сохраняет (ML5).
    var name: String
    /// Размер после раскодирования, байт.
    var size: Int
    /// Тип содержимого строчными буквами, например `application/pdf`.
    var mimeType: String

    init(part: String = "", name: String, size: Int, mimeType: String = "application/octet-stream") {
        (self.part, self.name, self.size, self.mimeType) = (part, name, size, mimeType)
    }

    var id: String { part.isEmpty ? name : part }
    var canSave: Bool { !part.isEmpty }
}

/// Картинка, вложенная в само письмо (ссылка `cid:` в HTML): подставляется прямо из письма, без сети.
/// Заполняет: ML2. Читает: ML2 (`MailHtmlSafe` подставляет в HTML), ML5 (показ).
struct MailInlineImage: Codable, Sendable, Hashable {
    /// Имя из заголовка Content-ID без угловых скобок.
    var contentID: String
    var mimeType: String
    var data: Data

    init(contentID: String, mimeType: String, data: Data) { (self.contentID, self.mimeType, self.data) = (contentID, mimeType, data) }
}

/// Разобранное письмо для показа. Собирается из `.eml` каждый раз, на диск не кладётся.
/// Заполняет: ML2 (из байтов письма), ML6 (из ответа сервера временной почты). Читает: ML5 (`MailMessageView`), ML6, ML4 (начало текста и найденное — в заголовок).
struct MailParsed: Codable, Sendable, Hashable {
    var from: MailAddress?
    var to: [MailAddress]
    var subject: String
    /// Время из заголовка Date; `nil` — в письме его нет или оно не читается.
    var date: Date?
    /// Простой текст письма; `nil` — текстовой части нет.
    var text: String?
    /// HTML письма КАК ПРИШЁЛ, не чищенный. Показывать только после `MailHtmlSafe` (ML2) и только так, как описано в проекте
    /// («Показ письма»): скрипты выключены, сеть запрещена. `nil` — HTML-части нет.
    var html: String?
    var attachments: [MailAttachment]
    var inlineImages: [MailInlineImage]
    var found: MailFound
    /// Письмо не разобралось, и `text` — это оно целиком как простой текст («не разобрал — покажи текстом»).
    var isFallback: Bool

    init(from: MailAddress? = nil, to: [MailAddress] = [], subject: String = "", date: Date? = nil, text: String? = nil, html: String? = nil,
         attachments: [MailAttachment] = [], inlineImages: [MailInlineImage] = [], found: MailFound = .nothing, isFallback: Bool = false) {
        self.from = from
        self.to = to
        self.subject = subject
        self.date = date
        self.text = text
        self.html = html
        self.attachments = attachments
        self.inlineImages = inlineImages
        self.found = found
        self.isFallback = isFallback
    }
}

// MARK: - Ошибка

/// Ошибка почты: причина из перечня и короткое пояснение. Пароля внутри нет и быть не может: пояснение проходит
/// через `init`, который вырезает переданные секреты, переводы строк и лишнюю длину.
/// Заполняет: ML1 (соединение, вход), ML2 (`parseFailed`), ML3 (`locked`), ML4 (сводит ответы сервера к причине).
/// Читает: ML4 (`MailBoxState.after`, таблица подсказок `MailCheck`), ML5 (причина словами), ML3 (хранит в `MailBoxStatus`).
struct MailError: Error, Codable, Sendable, Hashable, CustomStringConvertible {
    enum Reason: String, Codable, Sendable, CaseIterable {
        /// Сервис ждёт пароль приложения, а не обычный (Gmail, Яндекс).
        case needsAppPassword
        /// В настройках ящика выключен доступ почтовых программ (Яндекс, Mail.ru).
        case imapDisabled
        /// Сервер не принял адрес или пароль, и более точной причины он не назвал.
        case wrongPassword
        /// Сервер не отвечает на порту 993, оборвал связь или не уложился во время.
        case serverUnreachable
        /// Прокси профиля не отвечает или удалён.
        case proxyUnreachable
        /// Прокси нет, а согласия «напрямую» у ящика нет: соединение даже не начиналось.
        case directNotAllowed
        /// Сертификат сервера не прошёл проверку.
        case certificate
        /// Сервер просит подождать: слишком много попыток входа.
        case tooManyAttempts
        /// Kaban заперт: хранилище ничего не отдаёт.
        case locked
        /// Ответ сервера или письмо не разобрались.
        case parseFailed
        /// Всё остальное; что именно — в `detail`.
        case other

        init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    let reason: Reason
    /// Короткое пояснение для человека и журнала (обычно слова сервера): одна строка, не длиннее `MailRules.detailLength`.
    let detail: String?

    /// - Parameter hiding: строки, которых в пояснении быть не должно (пароль, имя для входа с паролем): заменяются на «•••».
    ///   Передавать пароль сюда обязан всякий, кто кладёт в `detail` слова сервера, полученные после команды входа.
    init(_ reason: Reason, detail: String? = nil, hiding secrets: [String] = []) {
        self.reason = reason
        self.detail = Self.clean(detail, hiding: secrets)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Reason.self, forKey: .reason), detail: try c.decodeIfPresent(String.self, forKey: .detail))
    }

    /// В журнал и в отчёт уходит только это: причина и вычищенное пояснение.
    var description: String { detail.map { "\(reason.rawValue): \($0)" } ?? reason.rawValue }

    static func clean(_ detail: String?, hiding secrets: [String]) -> String? {
        guard var s = detail else { return nil }
        for secret in secrets where !secret.isEmpty { s = s.replacingOccurrences(of: secret, with: "•••") }
        s = s.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if s.count > MailRules.detailLength { s = String(s.prefix(MailRules.detailLength)) + "…" }
        return s.isEmpty ? nil : s
    }
}

// MARK: - Секрет на время входа

/// Пароль ящика в памяти на время входа. Не кодируется, не сравнивается, в журнал и в отладочную печать не попадает
/// (вместо текста — «•••»). Достать текст можно только словом `reveal` — по нему находятся все места, где пароль уходит дальше.
/// Заполняет: ML3 (читает из Связки ключей), ML5 (поле ввода), ML4 (строка массового списка). Читает: ML1 (команда входа), ML3 (запись в Связку).
struct MailSecret: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    init(_ value: String) { self.value = value }

    /// Текст пароля. Только для команды входа и записи в Связку ключей.
    var reveal: String { value }
    var isEmpty: Bool { value.isEmpty }
    var description: String { "•••" }
    var debugDescription: String { "•••" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

// MARK: - Транспорт

/// «Поток байтов» до почтового сервера: всё, что нужно разборщику IMAP от сети. Настоящий (TLS с первого байта, порт 993,
/// прокси профиля) даёт ML1; тесты подставляют поток в памяти с записанными ответами сервера (`MailMemoryTransport` в тестах).
/// Реализует: ML1. Вызывает: ML1 (`ImapSession`), через него ML4. Правила для реализации:
/// - любая неудача бросает `MailError` (не `NWError` и не `URLError`): `serverUnreachable`, `proxyUnreachable`, `directNotAllowed`, `certificate`;
/// - `read` ждёт данных и отдаёт от 1 до `max` байт; пустые `Data` — сервер закрыл соединение без ошибки;
/// - отмена задачи (`Task.cancel`) прерывает ожидание `open`, `read` и `write`;
/// - `close` можно звать сколько угодно раз и в любом состоянии; после него `read` и `write` бросают ошибку.
protocol MailTransport: Sendable {
    /// Соединиться и закончить рукопожатие шифрования.
    func open() async throws
    /// Прочитать не больше `max` байт.
    func read(upTo max: Int) async throws -> Data
    /// Записать все байты; возвращается, когда они ушли.
    func write(_ data: Data) async throws
    /// Закрыть соединение.
    func close() async
}

/// Как получить транспорт для ящика. Настоящая — у ML1 (`MailProxy`: прокси профиля, ворота, согласие «напрямую»);
/// в тестах — замыкание, отдающее поток в памяти. Ящик без рабочего прокси и без согласия — `MailError(.directNotAllowed)`.
/// Заполняет: ML1. Читает: ML4 (`MailSync`, `MailCheck` получают её параметром и сами сеть не трогают).
typealias MailConnect = @Sendable (MailBox) async throws -> any MailTransport
