// Временные адреса на этом Mac: список с заметками в `TempMail/addresses.json`, письма — кэш файлами рядом.
// Заметка «Для чего» и привязка к профилю живут только здесь, на сервер не уходят. Ключа установки в этих файлах нет:
// он в Связке ключей. Запись — рядом и переносом на место (`DocDisk.replace`). Запертый Kaban отдаёт пустое.
import Foundation

/// Домен долгих адресов и день (по UTC), до которого он оплачен. Срока нет — он неизвестен.
struct TempDomain: Equatable, Sendable, Identifiable {
    var name: String
    var until: Date?

    var id: String { name }

    /// Сколько дней до конца оплаты; nil — срок неизвестен.
    func daysLeft(_ now: Date) -> Int? { until.map { max(0, Int(($0.timeIntervalSince(now) / 86_400).rounded(.up))) } }

    /// Домену осталось меньше обычного срока адреса (90 дней): новый адрес проживёт меньше.
    func isShort(_ now: Date) -> Bool { until.map { $0.timeIntervalSince(now) < 90 * 86_400 } ?? false }

    /// Домен для нового адреса по умолчанию — с самым дальним сроком; неизвестный срок считается дальним.
    /// Сроков нет ни у кого (прежний ответ сервера) — nil: домен выбирает сервер, как раньше.
    static func best(_ list: [TempDomain]) -> String? {
        guard list.contains(where: { $0.until != nil }) else { return nil }
        return (list.first { $0.until == nil } ?? list.max { ($0.until ?? .distantFuture) < ($1.until ?? .distantFuture) })?.name
    }
}

/// Временный адрес: что сказал сервер и что дописал человек.
struct TempAddress: Codable, Identifiable, Equatable, Sendable {
    var id: Int
    var address: String
    var createdAt: Date
    var expiresAt: Date
    /// До какого дня адрес можно вернуть после конца срока.
    var graceUntil: Date
    /// С какого дня доступно продление.
    var extendAfter: Date
    /// «Для чего» — только на этом Mac.
    var note = ""
    /// Профиль, для которого заведён адрес, — только на этом Mac.
    var profile: UUID?
    /// На сервере адреса больше нет: освобождён.
    var released = false
    /// Последний код подтверждения из писем этого адреса.
    var lastCode: String?
    var lastMessageAt: Date?
    /// День, до которого оплачен домен адреса (каким его в последний раз назвал сервер). nil — срок неизвестен.
    var domainUntil: Date?
    /// Адрес попросили удалить, а запрос на сервер ещё не ушёл (идёт время отмены). Kaban закрыли в эти секунды —
    /// отметка остаётся в файле, и удаление доводится при следующем запуске, а не забывается.
    var deleteAsked: Date?

    /// Домен адреса — всё после «@».
    var domainName: String { address.split(separator: "@").last.map { $0.lowercased() } ?? "" }

    /// Срок адреса упёрся в срок домена: сервер обрезал его, и продлить адрес дальше нельзя.
    /// Минута запаса — на случай, если сервер ставит конец срока секундой раньше начала дня.
    var endsWithDomain: Bool { domainUntil.map { expiresAt >= $0.addingTimeInterval(-60) } ?? false }

    enum Phase: Equatable { case active, soon, grace, released }

    func phase(_ now: Date) -> Phase {
        if released || now >= graceUntil { return .released }
        if now >= expiresAt { return .grace }
        return now >= extendAfter ? .soon : .active
    }

    /// Сколько полных и неполных дней осталось до конца срока (в сроке возврата — до освобождения).
    func daysLeft(_ now: Date) -> Int {
        let end = now >= expiresAt ? graceUntil : expiresAt
        // Пять минут запаса: часы Mac и сервера расходятся на секунды, и новый адрес не должен показывать «91 день».
        return max(0, Int(((end.timeIntervalSince(now) - 300) / 86_400).rounded(.up)))
    }

    /// Пора ли показывать продление (за 30 дней до конца и в срок возврата).
    func canExtend(_ now: Date) -> Bool { let p = phase(now); return p == .soon || p == .grace }
    /// Сработает ли продление: адрес, упёршийся в срок домена, сервер не продлит.
    func extendWorks(_ now: Date) -> Bool { canExtend(now) && !endsWithDomain }
    /// Живой адрес принимает письма: только за такими Kaban ходит на сервер.
    func isLive(_ now: Date) -> Bool { let p = phase(now); return p == .active || p == .soon }

    init(_ a: TempMailAPI.Address, note: String = "", profile: UUID? = nil, now: Date) {
        id = a.id
        address = a.address
        createdAt = a.createdAt ?? now
        expiresAt = a.expiresAt
        graceUntil = a.graceUntil ?? a.expiresAt.addingTimeInterval(14 * 86_400)
        extendAfter = a.extendAfter ?? a.expiresAt.addingTimeInterval(-30 * 86_400)
        lastMessageAt = a.lastMessageAt
        self.note = note
        self.profile = profile
    }
}

/// Письмо временного адреса: строка списка и, после открытия, тело.
struct TempMessage: Codable, Identifiable, Equatable, Sendable {
    var id: Int
    var addressID: Int
    var from: String
    var subject: String
    var receivedAt: Date
    var code: String?
    var link: String?
    var size: Int
    var unread: Bool
    var attachmentsCount: Int

    init(_ m: TempMailAPI.Message) {
        id = m.id
        addressID = m.addressId
        from = m.from ?? ""
        subject = m.subject ?? ""
        receivedAt = m.receivedAt
        code = m.code.flatMap { $0.isEmpty ? nil : $0 }
        link = m.link.flatMap { $0.isEmpty ? nil : $0 }
        size = m.size ?? 0
        unread = m.unread ?? true
        attachmentsCount = m.attachmentsCount ?? 0
    }
}

/// Тело открытого письма — отдельным файлом.
struct TempMessageBody: Codable, Equatable, Sendable {
    var text: String?
    var html: String?
    var attachments: [TempMailAPI.Attachment] = []
    var truncated = false
}

@MainActor
final class TempMailStore {
    private struct Saved: Codable, Equatable {
        var version = 1
        /// Номер последнего принятого письма: следующий опрос спросит только новее.
        var lastMessageID = 0
        var addresses: [TempAddress] = []
    }

    let root: URL
    var isLocked: @MainActor () -> Bool
    private var saved: Saved?
    /// Куда отложен повреждённый `addresses.json` (в этом запуске); `nil` — файл читался.
    private(set) var brokenAside: URL?
    /// Файл списка повреждён, и отложить его не вышло: список пуст, запись запрещена, чтобы не затереть прежнее.
    private(set) var isUnreadable = false
    private var lists: [Int: [TempMessage]] = [:]

    init(root: URL = AppPaths.support.appendingPathComponent("TempMail", isDirectory: true),
         isLocked: @escaping @MainActor () -> Bool = { KabanLock.shared.isLocked }) {
        (self.root, self.isLocked) = (root, isLocked)
    }

    var file: URL { root.appendingPathComponent("addresses.json") }
    private func folder(_ address: Int) -> URL { root.appendingPathComponent("messages/\(address)", isDirectory: true) }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func load() -> Saved {
        if let saved { return saved }
        var s = Saved()
        if FileManager.default.fileExists(atPath: file.path) {
            if let read = (try? Data(contentsOf: file)).flatMap({ try? Self.decoder().decode(Saved.self, from: $0) }) {
                s = read
            } else {
                setAside()
            }
        }
        saved = s
        return s
    }

    /// Повреждённый список не затирается первой же записью, а откладывается рядом как `addresses.broken-<время>.json`:
    /// в нём заметки «Для чего» и привязки к профилям, которых нет на сервере. Сами адреса вернёт сверка с сервером.
    /// Не удалось отложить — список считается нечитаемым, и запись в него запрещена (как у «Почты», `MailBoxStore`).
    private func setAside() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        var aside = root.appendingPathComponent("addresses.broken-\(f.string(from: Date())).json")
        if FileManager.default.fileExists(atPath: aside.path) {
            aside = root.appendingPathComponent("addresses.broken-\(f.string(from: Date()))-\(UUID().uuidString.prefix(8)).json")
        }
        if rename(file.path, aside.path) == 0 {
            brokenAside = aside
        } else {
            isUnreadable = true
        }
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: DocDisk.folderRights)
            try DocDisk.replace(try Self.encoder().encode(value), at: url)
        } catch { throw TempMailError.disk }
    }

    private func change(_ body: (inout Saved) -> Void) throws {
        guard !isLocked() else { throw TempMailError.locked }
        var s = load()
        guard !isUnreadable else { throw TempMailError.disk }
        let before = s
        body(&s)
        guard s != before else { return }   // сверка адресов без перемен файл не переписывает
        try write(s, to: file)
        saved = s
    }

    // MARK: Адреса

    /// Адреса, новые сверху. Запертый Kaban — пусто.
    var addresses: [TempAddress] { isLocked() ? [] : load().addresses }
    func address(_ id: Int) -> TempAddress? { addresses.first { $0.id == id } }
    var lastMessageID: Int { isLocked() ? 0 : load().lastMessageID }

    /// Добавить новый адрес или заменить прежний с тем же номером.
    func put(_ a: TempAddress) throws {
        try change { s in
            if let i = s.addresses.firstIndex(where: { $0.id == a.id }) { s.addresses[i] = a } else { s.addresses.insert(a, at: 0) }
        }
    }

    func update(_ id: Int, _ body: (inout TempAddress) -> Void) throws {
        try change { s in
            if let i = s.addresses.firstIndex(where: { $0.id == id }) { body(&s.addresses[i]) }
        }
    }

    /// Убрать адрес вместе с его письмами.
    func remove(_ id: Int) throws {
        try change { s in s.addresses.removeAll { $0.id == id } }
        lists[id] = nil
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Стереть всё: «Удалить всё и забыть меня».
    func wipe() throws {
        guard !isLocked() else { throw TempMailError.locked }
        (saved, lists, isUnreadable, brokenAside) = (Saved(), [:], false, nil)
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        do { try fm.removeItem(at: root) } catch { throw TempMailError.disk }
    }

    // MARK: Письма

    /// Письма адреса, новые сверху. Запертый Kaban — пусто.
    func messages(of address: Int) -> [TempMessage] {
        guard !isLocked() else { return [] }
        if let list = lists[address] { return list }
        let list = (try? Data(contentsOf: folder(address).appendingPathComponent("list.json")))
            .flatMap { try? Self.decoder().decode([TempMessage].self, from: $0) } ?? []
        lists[address] = list
        return list
    }

    func unread(of address: Int) -> Int { messages(of: address).count { $0.unread } }

    /// Принять новые письма (от старых к новым, как отдаёт сервер). На адрес хранится не больше 200 — как на сервере.
    func add(_ new: [TempMessage]) throws {
        guard !new.isEmpty else { return }
        guard !isLocked() else { throw TempMailError.locked }
        for (address, batch) in Dictionary(grouping: new, by: \.addressID) {
            var list = messages(of: address)
            for m in batch where !list.contains(where: { $0.id == m.id }) { list.insert(m, at: 0) }
            for old in list.dropFirst(200) { try? FileManager.default.removeItem(at: bodyFile(old)) }
            list = Array(list.prefix(200))
            try write(list, to: folder(address).appendingPathComponent("list.json"))
            lists[address] = list
        }
        try bump(new.map(\.id).max() ?? 0)
    }

    /// Запомнить номер последнего принятого письма (назад номер не идёт).
    /// Новый ключ установки — чужие номера писем: читать с начала.
    func resetLastMessage() throws {
        if load().lastMessageID != 0 { try change { $0.lastMessageID = 0 } }
    }

    func bump(_ id: Int) throws {
        if id > load().lastMessageID { try change { $0.lastMessageID = id } }
    }

    private func bodyFile(_ m: TempMessage) -> URL { folder(m.addressID).appendingPathComponent("\(m.id).json") }

    func body(_ m: TempMessage) -> TempMessageBody? {
        guard !isLocked() else { return nil }
        return (try? Data(contentsOf: bodyFile(m))).flatMap { try? Self.decoder().decode(TempMessageBody.self, from: $0) }
    }

    /// Положить тело открытого письма и снять с письма отметку «новое».
    func open(_ m: TempMessage, body: TempMessageBody?, found code: String?) throws {
        guard !isLocked() else { throw TempMailError.locked }
        if let body { try write(body, to: bodyFile(m)) }
        var list = messages(of: m.addressID)
        guard let i = list.firstIndex(where: { $0.id == m.id }) else { return }
        list[i].unread = false
        if list[i].code == nil { list[i].code = code }
        try write(list, to: folder(m.addressID).appendingPathComponent("list.json"))
        lists[m.addressID] = list
    }

    func remove(message m: TempMessage) throws {
        guard !isLocked() else { throw TempMailError.locked }
        var list = messages(of: m.addressID)
        list.removeAll { $0.id == m.id }
        try write(list, to: folder(m.addressID).appendingPathComponent("list.json"))
        lists[m.addressID] = list
        try? FileManager.default.removeItem(at: bodyFile(m))
    }
}
