// Почта, хранилище (ML3): список ящиков в файле `Mail/boxes.json` и пароли ящиков в Связке ключей.
// Файл — правда о ящиках: адрес, сервер, профиль, согласие «напрямую», закрепления, состояние, настройки видов.
// Пароля в файле нет и быть не может: он лежит только в Связке под именем `MailBox.secretKey`.
import Foundation

// MARK: - Где лежит почта

/// Пути почты на диске. Корень — параметр: тесты работают во временной папке, программа — в папке данных.
/// Заполняет: ML3. Читает: ML3 (все хранилища), ML4 и ML5 — только через хранилища.
struct MailPaths: Sendable, Hashable {
    let root: URL

    init(root: URL = AppPaths.support.appendingPathComponent("Mail", isDirectory: true)) { self.root = root }

    static let standard = MailPaths()

    var boxesFile: URL { root.appendingPathComponent("boxes.json") }
    var indexFile: URL { root.appendingPathComponent("mail.sqlite") }
    func boxFolder(_ box: UUID) -> URL { root.appendingPathComponent(box.uuidString, isDirectory: true) }
    func folder(_ box: UUID, _ folder: MailFolder) -> URL { boxFolder(box).appendingPathComponent(folder.rawValue, isDirectory: true) }
    /// Имя файла тела: `<поколение>-<номер письма>.eml`.
    static func bodyName(_ key: MailMessageKey) -> String { "\(key.uidValidity)-\(key.uid).eml" }
    func bodyFile(_ key: MailMessageKey) -> URL { folder(key.box, key.folder).appendingPathComponent(Self.bodyName(key)) }

    /// Папка есть; создаётся с правами 0700 (вместе с недостающими папками выше неё).
    static func ensureFolder(_ url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            if isDir.boolValue { return }
            throw MailError(.other, detail: "mail folder is a file")
        }
        do { try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
            throw MailError(.other, detail: "mail folder is not created")
        }
    }
}

/// Заперт ли Kaban — вопрос из любого потока (хранилища указателей и тел живут вне главного).
typealias MailLockCheck = @Sendable () async -> Bool

enum MailLock {
    /// Настоящий замок программы.
    static let kaban: MailLockCheck = { await MainActor.run { KabanLock.shared.isLocked } }
}

// MARK: - Настройки вида

/// Плотность строки списка. Незнакомое значение из файла — как по умолчанию, «подробно» (`twoLines`).
enum MailDensity: String, Codable, Sendable, CaseIterable {
    case oneLine, twoLines
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .twoLines }
}

/// Сортировка списка писем: по дате (новые сверху), по отправителю, по ящику.
enum MailSort: String, Codable, Sendable, CaseIterable {
    case date, sender, box
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .date }
}

/// Группировка списка: нет, по дням, по ящику.
enum MailGrouping: String, Codable, Sendable, CaseIterable {
    case none, day, box
    init(from decoder: Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none }
}

/// Настройки одного вида (меню «Вид»): что видно в строке, плотность, сортировка, группировка.
/// Хранятся в `boxes.json` словарём «имя вида → настройки»; имя вида выбирает экран (`MailView.rawValue`, «ящик:<номер>»…).
/// Заполняет: ML5. Читает: ML5; ML3 только хранит.
struct MailViewSettings: Codable, Sendable, Hashable {
    var showsBoxLabel = true
    var showsPreview = true
    var showsTime = true
    var density = MailDensity.twoLines
    var sort = MailSort.date
    var grouping = MailGrouping.none

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showsBoxLabel = try c.decodeIfPresent(Bool.self, forKey: .showsBoxLabel) ?? true
        showsPreview = try c.decodeIfPresent(Bool.self, forKey: .showsPreview) ?? true
        showsTime = try c.decodeIfPresent(Bool.self, forKey: .showsTime) ?? true
        density = try c.decodeIfPresent(MailDensity.self, forKey: .density) ?? .twoLines
        sort = try c.decodeIfPresent(MailSort.self, forKey: .sort) ?? .date
        grouping = try c.decodeIfPresent(MailGrouping.self, forKey: .grouping) ?? .none
    }
}

/// Закреплённое — снимок для запросов к указателям (вид «Важное», фильтр «отправители из закреплённых»).
/// Заполняет: ML3 (`MailBoxStore.pinned`). Читает: ML5 (кладёт в `MailQuery.pinned`), ML3 (`MailIndex`).
struct MailPinned: Sendable, Hashable {
    /// Закреплённые ящики.
    var boxes: Set<UUID> = []
    /// Отправители «Всегда важное» по ящикам: адреса строчными буквами.
    var senders: [UUID: Set<String>] = [:]

    static let none = MailPinned()
    var isEmpty: Bool { boxes.isEmpty && senders.values.allSatisfy(\.isEmpty) }
}

// MARK: - Список ящиков

/// Содержимое `boxes.json`.
private struct MailBoxFile: Codable {
    var version = 1
    var boxes: [MailBox] = []
    /// Смена пароля пишется в свободное место. Выбор активной записи и адрес
    /// сервера попадают на диск одной атомарной заменой boxes.json.
    var alternateKeys = Set<UUID>()

    func passwordKey(_ id: UUID, spare: Bool = false) -> String {
        MailBox.secretKey(id) + (alternateKeys.contains(id) != spare ? ".alternate" : "")
    }

    var views: [String: MailViewSettings] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        boxes = try c.decode([MailBox].self, forKey: .boxes)
        alternateKeys = try c.decodeIfPresent(Set<UUID>.self, forKey: .alternateKeys) ?? []
        views = try c.decodeIfPresent([String: MailViewSettings].self, forKey: .views) ?? [:]
    }
}

/// Список ящиков и их пароли.
/// - Запись файла — «рядом и переносом» (`DocDisk.replace`): сбой посреди записи прежний файл не портит; память меняется
///   только после удачной записи.
/// - Повреждённый файл не затирается: откладывается рядом как `boxes.broken-<время>.json` (`brokenAside`), список начинается пустым.
///   Не удалось даже отложить — хранилище «не читается» (`isUnreadable`) и ничего не пишет.
/// - Запертый Kaban: чтение отдаёт пустое, правки бросают `MailError(.locked)`. Синхронизация ходит своим входом —
///   функции с приставкой `sync`: они замок не спрашивают (письма при запертом Kaban тихо складываются на диск).
/// Заполняет: ML5 (ящики, привязка, согласие, закрепления, виды), ML4 (состояние, массовое добавление). Читает: ML4, ML5.
@MainActor
final class MailBoxStore: ObservableObject {
    let paths: MailPaths
    let index: MailIndex
    let bodies: MailBodies
    private let secrets: SecretStore
    var isLocked: @MainActor () -> Bool
    /// Растёт при каждой записи списка: экран перечитывает ящики.
    @Published private(set) var revision = 0
    /// Куда отложен повреждённый `boxes.json` (в этом запуске); `nil` — файл читался.
    private(set) var brokenAside: URL?
    /// Файл списка повреждён, и отложить его не вышло: список пуст, запись запрещена, чтобы не затереть прежнее.
    private(set) var isUnreadable = false
    private var state: MailBoxFile?
    /// Сколько раз в этом запуске меняли пароль ящика: по счёту очередь узнаёт, что идущий вход начат со старым паролем.
    private var passwordMarks: [UUID: Int] = [:]
    /// Время проверки ящика, которое лежит в файле (в памяти оно может быть свежее).
    private var writtenCheck: [UUID: Date] = [:]
    /// Если у ящика сменилось только время проверки, файл переписывается не чаще, чем раз в столько секунд.
    static let statusWritePause: TimeInterval = 3600
    private let fm = FileManager.default

    init(paths: MailPaths = .standard, secrets: SecretStore, index: MailIndex, bodies: MailBodies,
         isLocked: @escaping @MainActor () -> Bool = { KabanLock.shared.isLocked }) {
        (self.paths, self.secrets, self.index, self.bodies, self.isLocked) = (paths, secrets, index, bodies, isLocked)
    }

    // MARK: Чтение файла и запись

    private func loaded() -> MailBoxFile {
        if let state { return state }
        var file = MailBoxFile()
        let url = paths.boxesFile
        if fm.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url), let read = try? JSONDecoder().decode(MailBoxFile.self, from: data) {
                file = read
            } else {
                setAside(url)
            }
        }
        state = file
        return file
    }

    /// Повреждённый файл — в сторону, с пометкой и временем. Его не читаем и не трогаем: человек или поддержка разберут.
    private func setAside(_ url: URL) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        var aside = paths.root.appendingPathComponent("boxes.broken-\(f.string(from: Date())).json")
        if fm.fileExists(atPath: aside.path) {
            aside = paths.root.appendingPathComponent("boxes.broken-\(f.string(from: Date()))-\(UUID().uuidString.prefix(8)).json")
        }
        if rename(url.path, aside.path) == 0 {
            brokenAside = aside
            NSLog("Kaban: список почтовых ящиков повреждён и отложен в сторону")
        } else {
            isUnreadable = true
            NSLog("Kaban: список почтовых ящиков повреждён, отложить его не удалось — запись списка остановлена")
        }
    }

    private func save(_ file: MailBoxFile) throws {
        guard !isUnreadable else { throw MailError(.other, detail: "boxes file is unreadable") }
        do {
            try MailPaths.ensureFolder(paths.root)
            try DocDisk.replace(try JSONEncoder().encode(file), at: paths.boxesFile)
        } catch {
            throw MailError(.other, detail: "boxes file is not written")
        }
        state = file
        revision += 1
    }

    private func requireUnlocked() throws {
        if isLocked() { throw MailError(.locked) }
    }

    /// Поправить ящики по номерам и записать. Замок не спрашивает — его спрашивают открытые функции.
    @discardableResult
    private func change(_ ids: some Sequence<UUID>, _ body: (inout MailBox) -> Void) throws -> Int {
        let wanted = Set(ids)
        var file = loaded()
        var touched = 0
        for i in file.boxes.indices where wanted.contains(file.boxes[i].id) {
            let before = file.boxes[i]
            body(&file.boxes[i])
            if file.boxes[i] != before { touched += 1 }
        }
        if touched > 0 { try save(file) }
        return touched
    }

    // MARK: Чтение (запертый Kaban — пусто)

    /// Все ящики в порядке добавления.
    var boxes: [MailBox] { isLocked() ? [] : loaded().boxes }
    func box(_ id: UUID) -> MailBox? { boxes.first { $0.id == id } }
    /// Ящик с таким адресом (без учёта регистра) — чтобы не добавить второй раз.
    func box(address: String) -> MailBox? {
        let key = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return boxes.first { $0.address.lowercased() == key }
    }
    /// Ящики профиля; `nil` — «Без профиля».
    /// Закреплённые ящики и отправители — для `MailQuery.pinned`.
    var pinned: MailPinned { isLocked() ? .none : Self.pinned(loaded().boxes) }
    /// Настройки вида; не заданы — по умолчанию.
    func viewSettings(_ view: String) -> MailViewSettings { isLocked() ? MailViewSettings() : loaded().views[view] ?? MailViewSettings() }
    /// Пароль ящика из Связки ключей; `nil` — пароля нет, Связка не отдала или Kaban заперт.
    func password(for id: UUID) -> MailSecret? { isLocked() ? nil : syncPassword(for: id) }
    func hasPassword(_ id: UUID) -> Bool { password(for: id) != nil }

    private static func pinned(_ boxes: [MailBox]) -> MailPinned {
        var p = MailPinned()
        for b in boxes {
            if b.isPinned { p.boxes.insert(b.id) }
            if !b.pinnedSenders.isEmpty { p.senders[b.id] = Set(b.pinnedSenders.map { $0.lowercased() }) }
        }
        return p
    }

    // MARK: Правки (запертый Kaban — ошибка «заперто»)

    /// Добавить ящик; пароль сразу уходит в Связку ключей. Список не записался — пароль из Связки убирается.
    func add(_ box: MailBox, password: MailSecret?) throws { try add([(box, password)]) }

    /// Добавить ящики пачкой (массовое добавление): одна запись файла.
    func add(_ items: [(box: MailBox, password: MailSecret?)]) throws {
        try requireUnlocked()
        var file = loaded()
        let known = Set(file.boxes.map(\.id))
        guard Set(items.map(\.box.id)).count == items.count, !items.contains(where: { known.contains($0.box.id) }) else {
            throw MailError(.other, detail: "box is already in the list")
        }
        guard !isUnreadable else { throw MailError(.other, detail: "boxes file is unreadable") }
        var written: [String] = []
        func undo() { written.forEach { secrets.set($0, nil) } }
        for item in items {
            guard let password = item.password, !password.isEmpty else { continue }
            guard secrets.set(item.box.secretKey, password.reveal) else {
                undo()
                throw MailError(.other, detail: "keychain did not accept the password")
            }
            written.append(item.box.secretKey)
        }
        file.boxes += items.map(\.box)
        do { try save(file) } catch {
            undo()
            throw error
        }
    }

    /// Записать ящик целиком поверх прежнего с тем же номером (адрес, сервер, имя входа, сервис…).
    func update(_ box: MailBox) throws {
        try requireUnlocked()
        guard loaded().boxes.contains(where: { $0.id == box.id }) else { throw MailError(.other, detail: "box is not in the list") }
        try change([box.id]) { $0 = box }
    }

    struct PasswordRollbackFailure: Error {}

    /// Пустое поле при исправлении ящика оставляет пароль прежним. До согласия Связки новый сервер не публикуем.
    func update(_ box: MailBox, replacingPassword password: MailSecret) throws {
        guard !password.isEmpty else { return try update(box) }
        try requireUnlocked()
        var file = loaded()
        let id = box.id
        guard let index = file.boxes.firstIndex(where: { $0.id == id }) else {
            throw MailError(.other, detail: "box is not in the list")
        }
        let current = file.passwordKey(id), spare = file.passwordKey(id, spare: true)
        if case .unavailable = secrets.lookup(current) {
            throw MailError(.other, detail: "previous password unavailable")
        }
        try writePassword(password, key: spare)
        file.boxes[index] = box
        if !file.alternateKeys.insert(id).inserted { file.alternateKeys.remove(id) }
        do {
            try save(file)
        } catch {
            guard secrets.set(spare, nil) else { throw PasswordRollbackFailure() }
            throw error
        }
        passwordMarks[id, default: 0] += 1
        _ = secrets.set(current, nil)
    }

    /// Общая точка записи для смены пароля и исправления ящика. Оповещает вызывающий после сохранения.
    private func writePassword(_ password: MailSecret, key: String) throws {
        guard secrets.set(key, password.isEmpty ? nil : password.reveal) else {
            throw MailError(.other, detail: "keychain did not accept the password")
        }
    }

    /// Сменить пароль ящика (только Связка ключей; файл не меняется).
    func setPassword(_ password: MailSecret, for id: UUID) throws {
        try requireUnlocked()
        guard loaded().boxes.contains(where: { $0.id == id }) else { throw MailError(.other, detail: "box is not in the list") }
        try writePassword(password, key: loaded().passwordKey(id))
        passwordMarks[id, default: 0] += 1
        revision += 1
    }

    /// Привязать ящики к профилю; `nil` — «Без профиля». Согласие «напрямую» не меняется.
    func setProfile(_ profile: UUID?, for ids: [UUID]) throws {
        try requireUnlocked()
        try change(ids) { $0.profileID = profile }
    }

    /// Согласие «Разрешить напрямую, с моего адреса сети» — на каждый ящик отдельно, только рукой человека.
    func setAllowsDirect(_ allowed: Bool, for id: UUID) throws {
        try requireUnlocked()
        try change([id]) { $0.allowsDirect = allowed }
    }

    /// Закрепить ящик (вид «Важное», постоянное ожидание).
    func setPinned(_ pinned: Bool, for id: UUID) throws {
        try requireUnlocked()
        try change([id]) { $0.isPinned = pinned }
    }

    /// Отправитель «Всегда важное» в ящике: адрес хранится строчными буквами, без повторов.
    func setSender(_ address: String, pinned: Bool, in id: UUID) throws {
        try requireUnlocked()
        let key = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        try change([id]) {
            $0.pinnedSenders.removeAll { $0.lowercased() == key }
            if pinned { $0.pinnedSenders.append(key) }
        }
    }

    /// Отправитель «Всегда показывать картинки» — отдельно в каждом ящике (у другого ящика и профиля свой список).
    func setImageSender(_ address: String, always: Bool, in id: UUID) throws {
        try requireUnlocked()
        let key = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        try change([id]) {
            $0.imageSenders.removeAll { $0.lowercased() == key }
            if always { $0.imageSenders.append(key) }
        }
    }

    func setViewSettings(_ settings: MailViewSettings, for view: String) throws {
        try requireUnlocked()
        var file = loaded()
        guard file.views[view] != settings else { return }
        file.views[view] = settings
        try save(file)
    }

    /// Удалить ящики совсем: пароль из Связки, строка из списка, указатели писем и тела с диска.
    /// Сначала пароль: ящик, чей пароль Связка не дала удалить, остаётся в списке (иначе пароль осиротел бы навсегда) —
    /// остальные удаляются, и в конце бросается ошибка.
    func remove(_ ids: [UUID]) async throws {
        try requireUnlocked()
        var file = loaded()
        let wanted = Set(ids)
        var gone: Set<UUID> = []
        for b in file.boxes where wanted.contains(b.id) {
            if secrets.set(file.passwordKey(b.id, spare: true), nil), secrets.set(file.passwordKey(b.id), nil) {
                gone.insert(b.id)
                file.alternateKeys.remove(b.id)
            }
        }
        let kept = wanted.intersection(file.boxes.map(\.id)).subtracting(gone)
        if !gone.isEmpty {
            file.boxes.removeAll { gone.contains($0.id) }
            try save(file)
            for id in gone {
                // Кэш: не стёрлось сейчас — доберёт уборка (`MailRetention`), она знает список живых ящиков.
                try? await index.syncDropBox(id)
                await bodies.syncDropBox(id)
            }
        }
        if !kept.isEmpty { throw MailError(.other, detail: "keychain did not delete the password") }
    }

    // MARK: Удаление профиля

    /// Профиль удалён: его ящики остаются, привязка снимается. Согласия «напрямую» это не даёт — наоборот, оно
    /// сбрасывается (человек соглашался, когда у ящика был прокси профиля), и ящик встаёт (`stopped`, причина
    /// «нет согласия напрямую»), пока человек не привяжет другой профиль или не разрешит напрямую сам.
    /// Замок не спрашивает. Возвращает номера затронутых ящиков.
    @discardableResult
    func profileRemoved(_ profile: UUID, at date: Date = Date()) throws -> [UUID] {
        let hit = loaded().boxes.filter { $0.profileID == profile }.map(\.id)
        try change(hit) {
            $0.profileID = nil
            $0.allowsDirect = false
            $0.status = MailBoxStatus(.stopped, reason: MailError(.directNotAllowed), checkedAt: date)
        }
        return hit
    }

    /// Профилям назначили прокси: согласие «напрямую» у их ящиков снимается. Человек соглашался, когда прокси у профиля
    /// не было; если прокси потом снимут, ящик не должен молча снова пойти с домашнего адреса — он встанет и спросит заново.
    /// Замок не спрашивает. Возвращает номера затронутых ящиков; без согласий файл не пишется.
    @discardableResult
    func profilesGotProxy(_ profiles: Set<UUID>) throws -> [UUID] {
        guard !profiles.isEmpty else { return [] }
        let hit = loaded().boxes.filter { $0.allowsDirect && $0.profileID.map(profiles.contains) == true }.map(\.id)
        guard !hit.isEmpty else { return [] }
        try change(hit) { $0.allowsDirect = false }
        return hit
    }

    // MARK: Вход для синхронизации (замок не спрашивается)

    /// Все ящики — для очереди синхронизации, и при запертом Kaban.
    func syncBoxes() -> [MailBox] { loaded().boxes }
    /// Пароль ящика для входа на сервер — и при запертом Kaban. В память надолго не класть.
    func syncPassword(for id: UUID) -> MailSecret? { secrets.get(loaded().passwordKey(id)).map(MailSecret.init) }
    /// Записать состояния ящиков после прохода — одной записью файла.
    /// Сменилось только время проверки (ящик как работал, так и работает) — оно обновляется в памяти, а файл и экран
    /// не трогаются: иначе каждый проход каждого ящика переписывал бы весь список и перерисовывал его. В файл такое время
    /// попадает с ближайшей записью списка и не реже раза в `statusWritePause`.
    func syncSetStatus(_ statuses: [UUID: MailBoxStatus]) throws {
        var file = loaded()
        var loud: [UUID] = []
        var quiet = false
        for i in file.boxes.indices {
            let id = file.boxes[i].id, old = file.boxes[i].status
            guard let new = statuses[id], new != old else { continue }
            let onDisk = writtenCheck[id] ?? old.checkedAt
            if new.state == old.state, new.reason == old.reason, let onDisk, let at = new.checkedAt,
               at >= onDisk, at.timeIntervalSince(onDisk) < Self.statusWritePause {
                writtenCheck[id] = onDisk
                file.boxes[i].status = new
                quiet = true
            } else {
                loud.append(id)
            }
        }
        if quiet { state = file }
        guard !loud.isEmpty else { return }
        try change(loud) { box in
            if let s = statuses[box.id] { box.status = s }
        }
        for id in loud { writtenCheck[id] = statuses[id]?.checkedAt }
    }
    /// Счёт смен пароля ящика в этом запуске (`passwordMarks`).
    func syncPasswordMark(_ id: UUID) -> Int { passwordMarks[id] ?? 0 }
    /// Закреплённое — для очереди (кому постоянное ожидание), и при запертом Kaban.
    func syncPinned() -> MailPinned { Self.pinned(loaded().boxes) }
    /// Номера живых ящиков для уборки; `nil` — список не читается, по нему ничего стирать нельзя.
    func syncKnownBoxes(now: Date = Date()) -> Set<UUID>? {
        let all = Set(loaded().boxes.map(\.id))
        // После повреждения даже новый, читаемый список может быть неполным.
        // Пока отложенный файл свежий, уборка по сроку идёт, а по отсутствию ящика — нет. Запрет не вечный:
        // через срок хранения писем (`MailRules.historyDays`) письма пропавших ящиков всё равно ушли бы по возрасту,
        // поэтому старый отложенный файл уборку больше не держит (сам файл остаётся лежать).
        guard !isUnreadable, let files = try? fm.contentsOfDirectory(atPath: paths.root.path) else { return nil }
        let edge = now.addingTimeInterval(-Double(MailRules.historyDays) * 86400)
        for name in files where name.hasPrefix("boxes.broken-") && name.hasSuffix(".json") {
            let made = (try? fm.attributesOfItem(atPath: paths.root.appendingPathComponent(name).path))?[.modificationDate] as? Date
            // Время файла не читается — считаем свежим: лучше лишний хвост, чем стёртое письмо.
            guard let made, made < edge else { return nil }
        }
        return all
    }
}

// MARK: - Всё хранилище почты одним местом

/// Хранилище почты программы: ящики, указатели, тела, уборка и вход для синхронизации — на настоящей папке данных.
/// Заполняет: ML3. Читает: ML4 (`door`, `retention`, `boxes.sync…`), ML5 (`boxes`, `index`, `bodies`).
@MainActor
final class MailStorage {
    static let shared = MailStorage(secrets: BrowserApp.shared.secrets)

    let boxes: MailBoxStore
    let index: MailIndex
    let bodies: MailBodies
    let door: MailSyncDoor
    let retention: MailRetention

    init(paths: MailPaths = .standard, secrets: SecretStore, isLocked: @escaping MailLockCheck = MailLock.kaban,
         isLockedOnMain: @escaping @MainActor () -> Bool = { KabanLock.shared.isLocked }) {
        index = MailIndex(paths: paths, isLocked: isLocked)
        bodies = MailBodies(paths: paths, isLocked: isLocked)
        boxes = MailBoxStore(paths: paths, secrets: secrets, index: index, bodies: bodies, isLocked: isLockedOnMain)
        door = MailSyncDoor(index: index, bodies: bodies)
        retention = MailRetention(index: index, bodies: bodies)
    }
}
