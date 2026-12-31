// Копия базы: сделать, вернуть, правила пароля; всегда с подтверждением личности.
import AppKit

/// Правила пароля копии базы. Строже, чем у файла одного профиля: в копии все пароли и ключи сразу, поэтому пароль
/// из одних цифр не принимается вовсе (восемь цифр подбираются перебором за часы).
enum BackupPasswordRules {
    static func digitsOnly(_ password: String) -> Bool {
        !password.isEmpty && password.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
    }

    static func acceptable(_ password: String) -> Bool {
        ProfileCipher.acceptable(password) && !digitsOnly(password)
    }
}

/// Копия базы: настройки расписания, пароль копий по расписанию, сама работа «сделать копию» и «подготовить замену».
///
/// Где что лежит:
/// — настройки (расписание, сколько копий хранить, когда была последняя) — в таблице настроек базы, как остальные;
/// — пароль копий по расписанию — в Связке ключей (`backup.password`); без него в копию по расписанию пароли сайтов
///   и прокси не кладутся;
/// — копии «перед заменой» всегда внутри Kaban. Для расписания можно выбрать свою папку, только с шифрованием.
/// Подтверждение владельца Mac (Touch ID или пароль этого Mac) — перед копией с паролями кнопкой, перед сменой и
/// снятием пароля копий по расписанию и перед заменой данных из копии. Спрашивается здесь, а не в листах: обойти
/// его другим путём по интерфейсу нельзя. От настроек в базе (выключатель Touch ID в «Паролях», замок) оно не зависит.
/// В тестах цикл расписания не запускается — шаги зовут явно, часы и папки подменяются.
@MainActor
final class BackupCenter: ObservableObject {
    static let shared = BackupCenter(destination: BackupDestination(defaults: .standard))

    enum Key {
        static let schedule = "backup.schedule"
        static let keep = "backup.keep"
        static let lastAt = "backup.lastAt"
        static let lastFailed = "backup.lastFailed"
        static let partialAt = "backup.externalPartialAt"
        /// Когда последний раз сделали копию кнопкой («Сделать копию сейчас…») и когда спрятали напоминание о копии.
        static let lastManualAt = "backup.lastManualAt"
        static let reminderHiddenAt = "backup.reminderHiddenAt"
        /// Пароль копий по расписанию — запись Связки ключей.
        static let password = BackupMaker.ownPrefix + "password"
    }

    /// Сколько копий по расписанию можно хранить (выбор в настройках) и сколько по умолчанию.
    static let keepChoices = [3, 7, 14, 30]
    static let defaultKeep = 7
    /// Копий «перед заменой» хранится столько.
    static let keepBeforeRestore = 3
    /// Расписание по умолчанию. Выключено: копия — это ещё один файл с именами профилей и логинами, который живёт
    /// и после удаления профиля; включает его человек сам.
    static let defaultSchedule = BackupSchedule.off
    /// Первая проверка расписания — через две минуты после запуска, дальше раз в час.
    static let launchDelay: TimeInterval = 120
    static let checkEvery: TimeInterval = 3600

    private let databaseProvider: () -> AppDatabase
    private let secretsProvider: () -> SecretStore
    private let sourceProvider: () -> BackupSource
    private let profilesProvider: () -> ProfileStore
    let destination: BackupDestination
    let folder: URL
    let stageFolder: URL
    // Подменяется в тестах.
    var now: () -> Date = { Date() }
    /// Перезапуск программы после подготовки замены.
    var relaunch: () -> Void = { BackupCenter.relaunchApp() }
    /// Кто подтверждает владельца Mac. Настоящий — системное окно Touch ID / пароля Mac; под проверками настоящего
    /// запроса нет никогда: там молчаливая заглушка с ответом «закрыли», тесты подставляют свою.
    var authenticator: LockAuthenticator = KabanLock.defaultAuthenticator()

    /// Идёт копия или подготовка замены: вторую не начинаем.
    @Published private(set) var working = false
    private var loop: Task<Void, Never>?

    private var database: AppDatabase { databaseProvider() }
    private var secrets: SecretStore { secretsProvider() }

    /// По умолчанию — база и Связка ключей программы. Под автотестами база программы живёт в памяти: снимок
    /// снимается с открытого соединения.
    init(database: (() -> AppDatabase)? = nil, secrets: (() -> SecretStore)? = nil, source: (() -> BackupSource)? = nil,
         folder: URL = BackupFolder.url, stageFolder: URL = BackupRestore.stageFolder,
         profiles: (() -> ProfileStore)? = nil, destination: BackupDestination = BackupDestination()) {
        self.destination = destination
        destination.managedDirectories = [folder, stageFolder, AppPaths.support]
        profilesProvider = profiles ?? { BrowserApp.shared.profiles }
        databaseProvider = database ?? { BrowserApp.shared.database }
        secretsProvider = secrets ?? { BrowserApp.shared.secrets }
        sourceProvider = source ?? {
            Self.underTests ? .connection(BrowserApp.shared.database.db) : .file(AppPaths.database)
        }
        self.folder = folder
        self.stageFolder = stageFolder
    }

    /// Идут автотесты. Проверяется только в отладочной сборке: в сборке для людей переменная окружения или
    /// подгруженный класс не должны молча выключать расписание и показ итога замены.
    static var underTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }

    // MARK: Подтверждение владельца Mac

    /// Есть ли чем подтвердить владельца. У Mac без пароля входа подтверждать нечем (и сам Mac ничем не закрыт) —
    /// тогда, как и замок при отпирании, действие проходит без вопроса.
    var asksOwner: Bool { authenticator.availability != .noPassword }

    /// Подтверждение владельца Mac: Touch ID или пароль этого Mac. Спрашивается всегда, когда у Mac есть пароль входа.
    func confirmOwner(_ reason: String) async -> Bool {
        guard asksOwner else { return true }
        let who = authenticator
        return await withCheckedContinuation { (waiting: CheckedContinuation<Bool, Never>) in
            who.confirm(reason: reason) { waiting.resume(returning: $0 == .confirmed) }
        }
    }

    // MARK: Настройки

    var schedule: BackupSchedule {
        get { database.setting(Key.schedule).flatMap(BackupSchedule.init(rawValue:)) ?? Self.defaultSchedule }
        set { database.setSetting(Key.schedule, newValue.rawValue); objectWillChange.send() }
    }

    /// Сколько копий по расписанию хранить. Уменьшили число — лишние копии уходят не сразу, а при следующей копии:
    /// случайный щелчок в настройках ничего не удаляет.
    var keep: Int {
        get { database.setting(Key.keep).flatMap(Int.init).map { max(1, $0) } ?? Self.defaultKeep }
        set { database.setSetting(Key.keep, String(max(1, newValue))); objectWillChange.send() }
    }

    /// Когда сделана последняя копия по расписанию.
    var lastAt: Date? {
        database.setting(Key.lastAt).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
    }

    /// Когда сделана последняя копия кнопкой (файл лежит там, куда указал человек).
    var lastManualAt: Date? {
        get { database.setting(Key.lastManualAt).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
        set { database.setSetting(Key.lastManualAt, newValue.map { String($0.timeIntervalSince1970) }); objectWillChange.send() }
    }

    /// Последняя копия любым способом — по расписанию или кнопкой. По ней решает мягкое напоминание (`BackupReminder`).
    var lastCopyAt: Date? { [lastAt, lastManualAt].compactMap { $0 }.max() }

    /// Когда человек спрятал напоминание о копии (оно вернётся через `BackupReminder.quietDays`).
    var reminderHiddenAt: Date? {
        get { database.setting(Key.reminderHiddenAt).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
        set { database.setSetting(Key.reminderHiddenAt, newValue.map { String($0.timeIntervalSince1970) }); objectWillChange.send() }
    }

    /// Последняя попытка копии по расписанию не удалась (следующая — при ближайшей проверке).
    var lastPartial: Bool { database.setting(Key.lastFailed) == "partial" }
    var lastFailed: Bool { database.setting(Key.lastFailed) == "1" || lastPartial }
    var canChangePassword: Bool { !working && !PendingRestore.isPending(in: stageFolder) }

    // MARK: Пароль копий по расписанию

    var hasPassword: Bool { !(secrets.get(Key.password) ?? "").isEmpty }

    enum PasswordChange: Equatable, Sendable {
        case saved
        /// Владелец Mac не подтвердил — пароль прежний.
        case notConfirmed
        /// Пароль не годится или Связка ключей не приняла запись.
        case refused
    }

    /// Запомнить пароль копий по расписанию в Связке ключей — только с подтверждением владельца Mac: с этим паролем
    /// в копии по расписанию уходят все пароли сайтов и прокси, а задать его мог бы любой, кто сел за незапертый Mac.
    @discardableResult
    func setPassword(_ password: String) async -> PasswordChange {
        guard canChangePassword, BackupPasswordRules.acceptable(password) else { return .refused }
        guard await confirmOwner(String(localized: "задать пароль копий базы по расписанию")) else { return .notConfirmed }
        guard canChangePassword, !KabanLock.shared.isLocked, secrets.set(Key.password, password), secrets.get(Key.password) == password else { return .refused }
        objectWillChange.send()
        Task { @MainActor [weak self] in await self?.copyAfterPassword() }
        return .saved
    }

    /// Убрать пароль копий по расписанию — тоже с подтверждением. false — не подтверждено, пароль остался.
    @discardableResult
    func removePassword() async -> Bool {
        guard canChangePassword, !destination.isCustom else { return false }
        guard await confirmOwner(String(localized: "убрать пароль копий базы по расписанию")) else { return false }
        guard canChangePassword, !destination.isCustom else { return false }
        secrets.set(Key.password, nil)
        objectWillChange.send()
        return true
    }

    /// Ключ из пароля копий по расписанию; nil — пароль не задан. Получение ключа идёт не на главном потоке.
    func storedKey() async -> ProfileCipher.Key? {
        try? await scheduleKey()
    }

    /// То же, но «пароль не задан» (nil) отличается от «пароль есть, а прочитать его не вышло» (ошибка): во втором
    /// случае копию без шифра молча делать нельзя.
    func scheduleKey() async throws -> ProfileCipher.Key? {
        switch secrets.lookup(Key.password) {
        case .missing: return nil
        case .unavailable: throw BackupError.keychainUnavailable
        case .value(let password):
            guard !password.isEmpty else { return nil }
            guard let key = await Task.detached(priority: .utility, operation: { try? ProfileCipher.makeKey(password: password) }).value else {
                throw BackupError.keychainUnavailable
            }
            return key
        }
    }

    /// Открывает ли пароль копий по расписанию этот файл (копии по расписанию на том же Mac открываются без вопроса).
    func storedKey(for data: Data) async -> ProfileCipher.Key? {
        guard let password = secrets.get(Key.password), !password.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) { try? BackupRestore.key(password: password, for: data) }.value
    }

    // MARK: Копии в папке

    /// Сменить место записи может только владелец. Вне Kaban файлы всегда закрыты паролем.
    func selectFolder(_ url: URL?) async throws {
        guard !working, !PendingRestore.isPending(in: stageFolder) else { throw BackupError.writeFailed }
        working = true
        defer { working = false }
        guard await confirmOwner(String(localized: "изменить папку копий по расписанию")),
              !KabanLock.shared.isLocked else { throw BackupError.notConfirmed }
        if url != nil, !hasPassword { throw BackupError.keychainUnavailable }
        do { try destination.select(url) } catch { throw BackupError.writeFailed }
        // Первую копию в новом месте сделаем сразу, даже если в прежнем она была сегодня.
        database.setSetting(Key.lastAt, nil)
        database.setSetting(Key.partialAt, nil)
        database.setSetting(Key.lastFailed, nil)
    }

    /// Статистика внутренних копий. Папку человека не просматриваем и не чистим.
    var copies: [BackupFolder.Entry] { BackupFolder.list(in: folder) }

    /// Чистка после записи копии `fresh`: её саму чистка не удаляет никогда.
    private func prune(keeping fresh: URL) {
        BackupFolder.prune(.schedule, keep: keep, in: folder, protecting: fresh)
        BackupFolder.prune(.beforeRestore, keep: Self.keepBeforeRestore, in: folder, protecting: fresh)
        BackupFolder.prune(.partial, keep: 1, in: folder, protecting: fresh)
    }

    /// Сколько чего в базе сейчас — для сравнения с копией перед заменой.
    var currentCounts: BackupFile.Counts { BackupMaker.counts(database.db) }

    /// Строка под настройками: когда была последняя копия, сколько их и сколько занимают. nil — сказать нечего.
    var statusText: String? {
        let all = copies
        var parts: [String] = []
        if lastPartial, schedule != .off {
            parts.append(String(localized: "Копия сохранена без части паролей. Kaban повторит попытку в течение часа."))
        } else if lastFailed, schedule != .off {
            parts.append(String(localized: "Копия по расписанию не удалась — Kaban попробует снова в течение часа."))
        } else if let lastAt, schedule != .off {
            parts.append(String(localized: "Последняя копия по расписанию: \(Self.dateText(lastAt))."))
        }
        if !all.isEmpty, !destination.isCustom {
            let size = ByteCountFormatter.string(fromByteCount: Int64(all.reduce(0) { $0 + $1.size }), countStyle: .file)
            parts.append(String(localized: "Копий в папке: \(all.count), \(size)."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    func showFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.activateFileViewerSelecting([copies.first?.url ?? folder])
    }

    // MARK: Сделать копию

    private struct AlreadySavedPartial: Error {}

    /// Копия в папку копий. `key` nil — без пароля и без записей Связки ключей.
    @discardableResult
    func makeInFolder(_ reason: BackupFile.Reason, key: ProfileCipher.Key?) async throws
        -> (url: URL, manifest: BackupFile.Manifest, unreadableKeys: [String]) {
        let external = reason == .schedule && destination.isCustom
        if external, key == nil { throw BackupError.keychainUnavailable }
        let at = now()
        // Прошлая копия по расписанию вышла неполной (часть паролей не прочиталась). Пока срок расписания с неё
        // не прошёл, базу заново не снимаем и не шифруем: сначала дёшево смотрим, читаются ли пароли теперь.
        // Читаются — полная копия сразу; нет — ждём срока. Одинаково для своей папки и папки человека.
        if reason == .schedule, key != nil, partialIsFresh(at), !(try await BackupMaker.gather(secrets)).names.isEmpty {
            throw AlreadySavedPartial()
        }
        let access = external ? try await destination.openScheduled() : nil
        defer { access?.stop() }
        let product = try await BackupMaker.make(source: sourceProvider(), secrets: secrets, key: key, reason: reason, now: at)
        let dir = access?.url ?? folder
        // Копия по расписанию без части паролей пишется под своим именем: прежнюю полную она не вытесняет.
        let kind = reason == .schedule && !product.unreadableKeys.isEmpty ? BackupFolder.Kind.partial : BackupFolder.Kind(reason)
        // Пароли перестали читаться между проверкой выше и снимком: повторную неполную всё равно не пишем чаще срока.
        if reason == .schedule, !product.unreadableKeys.isEmpty, partialIsFresh(at) { throw AlreadySavedPartial() }
        let url = try await Task.detached(priority: .utility) {
            try BackupFolder.write(product.data, kind: kind, at: at, in: dir, createDirectory: !external)
        }.value
        if !external { prune(keeping: url) }
        objectWillChange.send()
        return (url, product.manifest, product.unreadableKeys)
    }

    /// Неполная копия по расписанию уже сделана, и срок расписания с неё ещё не прошёл.
    private func partialIsFresh(_ at: Date) -> Bool {
        guard let raw = database.setting(Key.partialAt), let stamp = Double(raw) else { return false }
        return !schedule.isDue(last: Date(timeIntervalSince1970: stamp), now: at)
    }

    /// Из введённого пароля не получился ключ шифра (сбой системного шифрования) — копия не сделана.
    enum NoKey: Error { case typed }

    /// Каким паролем закрыть копию, сделанную кнопкой.
    enum CopyPassword: Sendable {
        /// Введённым в листе.
        case typed(String)
        /// Тем же, что у копий по расписанию (он в Связке ключей).
        case stored
    }

    /// «Сделать копию сейчас»: файл туда, куда указал человек. Всегда с паролем — файл уходит за пределы данных программы.
    /// В копии все пароли сайтов и прокси и ключи кодов входа, а пароль файла задаёт тот, кто сидит за Mac, — поэтому
    /// сначала подтверждение владельца Mac. Без него Связка ключей не читается и файл не пишется (`notConfirmed`).
    func makeManual(to url: URL, password: CopyPassword) async throws -> BackupFile.Manifest {
        guard !working else { throw BackupError.databaseUnavailable }
        working = true
        defer { working = false }
        guard await confirmOwner(String(localized: "сохранить копию базы с паролями сайтов и кодами входа")) else {
            throw BackupError.notConfirmed
        }
        // Ключа нет — копию не пишем: открытым текстом вместо шифра файл не сохраняется.
        let key: ProfileCipher.Key
        switch password {
        case .typed(let typed):
            guard let made = await Task.detached(priority: .userInitiated, operation: { try? ProfileCipher.makeKey(password: typed) }).value else {
                throw NoKey.typed
            }
            key = made
        case .stored:
            guard let stored = await storedKey() else { throw BackupError.keychainUnavailable }
            key = stored
        }
        let product = try await BackupMaker.make(source: sourceProvider(), secrets: secrets, key: key, reason: .manual, now: now())
        do {
            // Файл заменяется целиком: не записалось — прежняя копия с тем же именем остаётся на месте.
            try await Task.detached(priority: .utility) { try SecureFile.replace(product.data, at: url) }.value
        } catch {
            throw BackupError.writeFailed
        }
        lastManualAt = now()
        return product.manifest
    }

    // MARK: Расписание

    /// Старт программы: показать итог замены данных, если она была, и запустить проверку расписания.
    func start() {
        guard loop == nil, !Self.underTests, !SmokeTest.isActive else { return }
        // Программа открылась с прежними данными, а замена так и лежит подготовленной (прежняя копия программы не вышла
        // вовремя): снять её и сказать об этом, а не заменить базу молча при каком-то следующем запуске.
        if let outcome = PendingRestore.takeOutcome(in: stageFolder) ?? PendingRestore.dropDeferred(in: stageFolder, secrets: secrets, now: now()) {
            DispatchQueue.main.async {
                // Запертому Kaban итог показывается после подтверждения: системное окно вопроса поверх заставки не всплывает.
                let show: @MainActor () -> Void = { BackupCenter.show(outcome, folder: self.folder) }
                if KabanLock.shared.gate("backupOutcome", ask: false, later: show) { show() }
            }
        }
        // Замены не готовили — в папке «к замене» не должно лежать ничего (база из копии, оставшаяся после сбоя
        // программы), а в Связке ключей — одноразового ключа. Рабочие папки оборванных копий тоже убираются.
        if !PendingRestore.isPending(in: stageFolder) { BackupRestore.clearStage(in: stageFolder, secrets: secrets) }
        BackupMaker.sweepWorkFolders()
        loop = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.launchDelay * 1e9))
            while !Task.isCancelled {
                await self?.runScheduledIfDue()
                try? await Task.sleep(nanoseconds: UInt64(Self.checkEvery * 1e9))
            }
        }
    }

    var isDue: Bool { !working && !PendingRestore.isPending(in: stageFolder) && (schedule != .off && lastFailed || schedule.isDue(last: lastAt, now: now())) }

    /// Пора — сделать копию по расписанию. Не удалось — отметка, следующая попытка при ближайшей проверке.
    @discardableResult
    func runScheduledIfDue() async -> URL? {
        guard isDue else { return nil }
        return await runScheduled()
    }

    /// Пароль копий по расписанию только что задали (13-Н16): первая копия при включении расписания вышла раньше,
    /// чем пароль можно было задать, — без шифра и без паролей сайтов и прокси. Сразу делаем полную, закрытую паролем.
    @discardableResult
    func copyAfterPassword() async -> URL? {
        guard schedule != .off, !working, !PendingRestore.isPending(in: stageFolder) else { return nil }
        return await runScheduled()
    }

    private func runScheduled() async -> URL? {
        working = true
        defer { working = false; objectWillChange.send() }
        do {
            let made = try await makeInFolder(.schedule, key: try await scheduleKey())
            guard made.unreadableKeys.isEmpty else {
                database.setSetting(Key.partialAt, String(now().timeIntervalSince1970))
                database.setSetting(Key.lastFailed, "partial")
                return made.url
            }
            database.setSetting(Key.partialAt, nil)
            database.setSetting(Key.lastAt, String(now().timeIntervalSince1970))
            database.setSetting(Key.lastFailed, nil)
            return made.url
        } catch is AlreadySavedPartial {
            database.setSetting(Key.lastFailed, "partial")
            return nil
        } catch {
            NSLog("Kaban: копия по расписанию не удалась")   // без подробностей: в журнал не пишем ни путей, ни содержимого
            database.setSetting(Key.lastFailed, "1")
            return nil
        }
    }

    // MARK: Возврат одного профиля

    func restoreProfile(_ id: String, from opened: BackupRestore.Opened,
                        cancelled: () -> Bool = { false }) async throws -> Profile {
        guard !working, !PendingRestore.isPending(in: stageFolder),
              let choice = opened.preview.profiles.first(where: { $0.id == id }) else { throw BackupError.stageFailed }
        working = true
        defer { working = false }
        guard await confirmOwner(String(localized: "добавить профиль из копии базы")),
              !KabanLock.shared.isLocked, !cancelled() else { throw BackupError.notConfirmed }
        let file = opened.databaseFile, checksum = opened.databaseSHA256
        var profile = try await Task.detached(priority: .userInitiated) {
            try choice.read(file: file, checksum: checksum)
        }.value
        guard !KabanLock.shared.isLocked, !cancelled(), !Task.isCancelled,
              !PendingRestore.isPending(in: stageFolder) else { throw BackupError.notConfirmed }
        let store = profilesProvider()
        guard store.dbHandle === database.db, !store.listUnread, store.profile(profile.id) == nil else {
            throw BackupError.stageFailed
        }
        let taken = Set(store.profiles.map(\.name))
        if taken.contains(profile.name) {
            profile.name = ProfileCreator.freeName(prefix: profile.name, taken: taken, start: 2)
        }
        let last = store.profiles.map(\.sortOrder).max() ?? 0
        profile.sortOrder = last == Int.max ? last : last + 1
        guard store.save(profile) else { throw BackupError.stageFailed }
        return profile
    }

    // MARK: Замена данных из копии

    /// Копия нынешнего состояния и подготовка замены. После этого остаётся перезапуск (`relaunch`).
    /// Сначала — подтверждение владельца Mac: замена подменяет все данные программы. Не подтверждено — `notConfirmed`,
    /// ничего не сделано, проверенный файл копии остаётся (можно подтвердить ещё раз).
    /// Ошибка на любом другом шаге — данные Kaban не тронуты, подготовленное убрано.
    /// Копия «перед заменой» шифруется паролем копий по расписанию, если он задан (его человек знает и через месяц);
    /// иначе — паролем файла, из которого возвращаем; у файла без пароля — без паролей (такая замена Связку ключей
    /// не трогает). Чем закрыта копия, говорится в итоге.
    @discardableResult
    func prepareRestore(_ opened: BackupRestore.Opened) async throws -> URL {
        guard !working else {
            opened.discard()
            throw BackupError.stageFailed
        }
        working = true
        defer { working = false }
        guard await confirmOwner(String(localized: "заменить данные Kaban данными из копии")) else { throw BackupError.notConfirmed }
        var safetyKey: ProfileCipher.Key?
        do { safetyKey = try await scheduleKey() } catch {
            opened.discard()
            throw error
        }
        var safetyLock: BackupRestore.SafetyLock? = safetyKey == nil ? nil : .schedule
        if safetyKey == nil, let key = opened.key {
            safetyKey = key
            safetyLock = .file
        }
        // Замена, которая пишет в Связку ключей, без копии прежних паролей не делается.
        guard opened.secrets == nil || safetyKey != nil else {
            opened.discard()
            throw BackupError.stageFailed
        }
        let safety: URL
        do {
            let made = try await makeInFolder(.beforeRestore, key: safetyKey)
            // Пароль, который замена перезапишет, в копию «перед заменой» не попал (Связка ключей его не отдала):
            // после замены вернуть его было бы неоткуда. Замена не готовится.
            if let incoming = opened.secrets, made.unreadableKeys.contains(where: { incoming[$0] != nil }) {
                throw BackupError.keychainUnavailable
            }
            safety = made.url
        } catch {
            opened.discard()
            throw error
        }
        try BackupRestore.stage(opened, in: stageFolder, secrets: secrets, safetyCopy: safety.lastPathComponent, safetyLock: safetyLock, now: now())
        return safety
    }

    /// Новая копия Kaban уже запускается и ждёт нашего выхода: отменить его нельзя, иначе обе откроют одну базу.
    /// Поэтому про незаконченные загрузки спрашивают раньше (`mayInterruptDownloads`), а не при выходе.
    private(set) static var isRelaunching = false
    /// Можно ли оборвать загрузки ради замены. Подменяется в тестах.
    var mayInterruptDownloads: () -> Bool = { AppDelegate.confirmsLosingDownloads() }

    /// Запустить новую копию программы и закрыть эту. Новая дождётся выхода этой и заменит базу до её открытия.
    /// Эта закрывается, как только система сообщила о запуске новой, и в любом случае через секунду: новая копия
    /// ждёт нашего выхода, а система может сообщить о запуске только после того, как та дождётся, — ждать друг друга
    /// нельзя. Новая не запустилась — замена выполнится, когда человек откроет Kaban сам.
    static func relaunchApp() {
        isRelaunching = true
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
    }

    // MARK: Итог замены

    static func outcomeTitle(_ o: PendingRestore.Outcome) -> String {
        switch o.status {
        case .applied: String(localized: "Данные возвращены из копии")
        case .failed: String(localized: "Вернуть данные из копии не удалось")
        case .expired, .rejected: String(localized: "Возврат из копии не выполнен")
        case .partial: String(localized: "Возврат из копии оборвался")
        }
    }

    /// Каким паролем открывается копия «перед заменой».
    static func safetyLockText(_ lock: BackupRestore.SafetyLock?) -> String {
        switch lock {
        case .schedule: String(localized: "Она открывается паролем копий по расписанию.")
        case .file: String(localized: "Она открывается тем же паролем, что и файл, из которого возвращали.")
        case nil: String(localized: "Она без пароля, и паролей сайтов и прокси в ней нет.")
        }
    }

    /// Строка о том, что настройки защиты из копии не берутся (в окне «что внутри» и в итоге — одни слова).
    static var keptProtectionText: String {
        String(localized: "Настройки защиты этого Mac из копии не берутся: замок Kaban, Touch ID для паролей, «Скрывать логины», показ уведомлений, режим отладки и расписание копий остаются нынешними.")
    }

    static func outcomeText(_ o: PendingRestore.Outcome) -> String {
        switch o.status {
        case .applied:
            var lines = [String(localized: "Копия от \(dateText(Date(timeIntervalSince1970: o.backupDate))): профилей — \(o.counts.profiles), прокси — \(o.counts.proxies), записей «Паролей» — \(o.counts.logins).")]
            lines.append(o.hasSecrets ? String(localized: "Пароли сайтов и прокси и ключи кодов входа возвращены.")
                                      : String(localized: "Паролей и ключей в копии не было — в Связке ключей остались прежние."))
            lines.append(String(localized: "Куки и данные сайтов замена не трогала."))
            if o.keptProtection { lines.append(keptProtectionText) }
            if o.resumed { lines.append(String(localized: "Замену прервали на полпути — Kaban довёл её до конца при этом запуске.")) }
            if let name = o.safetyCopy {
                lines.append(String(localized: "Прежнее состояние сохранено копией «\(name)».") + " " + safetyLockText(o.safetyLock))
            }
            return lines.joined(separator: "\n")
        case .failed:
            return String(localized: "Все данные остались как были. Попробуйте вернуть из копии ещё раз.")
        case .expired:
            return String(localized: "Kaban не был перезапущен вовремя. Все данные остались как были — повторите возврат из копии.")
        case .rejected:
            return String(localized: "Kaban нашёл подготовленную замену данных, но не смог убедиться, что её готовили вы, и не стал её выполнять. В этом запуске Kaban ничего не менял. Если замену готовили вы — повторите возврат из копии.")
        case .partial:
            var lines = [String(localized: "Замена данных не удалась, и вернуть прежнее Kaban смог не полностью: часть данных или паролей могла остаться из копии.")]
            if let name = o.safetyCopy {
                lines.append(String(localized: "Прежнее состояние целиком — в копии «\(name)»: верните данные из неё.") + " " + safetyLockText(o.safetyLock))
            }
            if let name = o.previousDatabase { lines.append(String(localized: "Прежняя база лежит рядом с базой Kaban в файле «\(name)».")) }
            return lines.joined(separator: "\n")
        }
    }

    private static func show(_ outcome: PendingRestore.Outcome, folder: URL) {
        let safety = outcome.safetyCopy.map { folder.appendingPathComponent($0) }
        let a = NSAlert(outcomeTitle(outcome), outcomeText(outcome),
                        buttons: [String(localized: "Продолжить")] + (safety == nil ? [] : [String(localized: "Показать копию в Finder")]))
        if outcome.status == .applied { a.alertStyle = .informational }
        if a.runModal() == .alertSecondButtonReturn, let safety { NSWorkspace.shared.activateFileViewerSelecting([safety]) }
    }
}
