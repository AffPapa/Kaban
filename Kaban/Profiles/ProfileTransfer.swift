// Файл .kabanprofile: собрать профиль с куки и паролями и принять его обратно. Шифр — `ProfileCipher`.
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Как защитить файл профиля при записи. Значения по умолчанию нет: открытым текстом файл пишется только там,
/// где человек сам снял галочку «Зашифровать паролем».
enum ProfileFileProtection: Sendable {
    /// Зашифровать ключом из пароля (`ProfileCipher`). Одна пачка файлов — один ключ.
    case encrypted(ProfileCipher.Key)
    /// Открытым текстом — явный выбор человека.
    case plain
}

/// Экспорт/импорт профиля в файл .kabanprofile: внутри JSON, снаружи — шифр с паролем (`ProfileCipher`) или,
/// по явному выбору, ничего. Куки добавляются модулем Cookies (M4).
struct ProfilePackage: Codable {
    var format = "kaban-profile"
    var version = 1
    var name: String
    var color: String
    var icon: String
    var status: String
    /// Цвет этапа: незнакомый этап при переносе создаётся с ним. В файлах прежних версий поля нет.
    var stageColor: String?
    var note: String
    var startURL: String
    var tags: [String]
    /// Убранные «Аккаунты» версии 1.0. Читаем из старых файлов (в заметку и в «Пароли»), пишем всегда пустым:
    /// версия 1.0 без этого поля файл не откроет.
    var variables: [LegacyProfileVariable]?
    var leak: LeakSettings
    var fingerprintJSON: String
    var proxyLine: String?
    var bookmarks: [[String: String]]
    var cookiesJSON: String?
    /// Убранная «Передача» версии 1.0: читаем из старых файлов в заметку, пишем всегда `{}`.
    var handoverJSON: String?
    /// Скрытые строки профиля (записи «без сайта» из «Паролей») — только в файле «с паролями». Версия 1.0 поле не читает.
    var hiddenFields: [HiddenField]?
    /// Режим сети (`proxy` / `direct`). Необязательное: старые файлы без него читаются, версия 1.0 поле не читает.
    var netMode: String?
    /// Биты выключенных автоматов (`ProfileAutomation.offMask`); нет поля — все автоматы разрешены.
    var automationOff: Int?
    /// Входы сайтов с паролями и кодами входа (`AccountTransfer`) — только в зашифрованном файле и только по галочке.
    var accounts: [AccountRecord]?
    /// Напоминания профиля; прежние версии поле не читают.
    var reminders: [Reminder]?
    /// Ссылка смены адреса прокси — только в файле «с паролями»: в ней ключ к прокси у поставщика.
    var proxyChangeURL: String?
    /// Остальное, что человек задал профилю сам. Всё необязательное: старые файлы открываются, старые версии поля не читают.
    /// Нарочно не переносятся (и сказать об этом есть где — записка DD2): сайты «мимо прокси» и разрешения сайтов —
    /// файл не должен открывать настоящий адрес, камеру или место.
    var group: Group?
    var pinned: Bool?
    var sharedBookmarks: Bool?
    var saveTraffic: Bool?
    var sites: [Site]?
    var messengers: [Site]?
    var quickReplies: [String]?
    /// Папки закладок, родители раньше детей; закладка ссылается на папку ключом `folder` в своём словаре.
    var folders: [Folder]?

    struct Group: Codable, Equatable { var name: String; var color: String }
    struct Site: Codable, Equatable {
        var url: String; var title: String
        /// Имя, которое вкладке сайта дал человек; в старых файлах поля нет.
        var name: String?
    }
    struct Folder: Codable, Equatable { var id: String; var parent: String?; var title: String }
    /// Ключ папки «Избранное»: она общая и на каждом Mac своя.
    static let favorites = "favorites"

    struct Reminder: Codable, Equatable {
        var due: Double
        var text: String
        /// Как в столбце `profile_reminders.repeats`.
        var repeats: String
    }

    struct HiddenField: Codable, Equatable {
        var name: String
        var value: String
    }
}

@MainActor
enum ProfileTransfer {
    /// Содержимое файла профиля открытым текстом (JSON). В файл оно пишется через `fileData` — с шифром или без.
    static func export(_ id: UUID, includeSecrets: Bool, cookiesJSON: String? = nil) -> Data? {
        let app = BrowserApp.shared
        guard let p = app.profiles.profile(id) else { return nil }
        // Пароль прокси не прочитался — файл «с паролями» не пишется: в нём был бы прокси с пустым паролем.
        if includeSecrets, let px = app.proxies.proxy(p.proxyID), app.proxies.passwordState(px) == .missing { return nil }
        // Связка ключей не отдала значение скрытой строки — файл не пишется: «с паролями» без части строк хуже отказа.
        guard let notes = includeSecrets ? app.passwords.hiddenNotesChecked(id) : [] else { return nil }
        let hidden = notes.map { ProfilePackage.HiddenField(name: $0.name, value: $0.value) }
        let proxyLine = app.proxies.proxy(p.proxyID).map { app.proxies.line($0, withPassword: includeSecrets) }
        let (folders, bms) = bookmarks(of: id)
        var pkg = ProfilePackage(name: p.name, color: p.color.rawValue, icon: p.icon, status: p.ownStage, stageColor: ProfileStages.stage(p.ownStage)?.color.rawValue, note: p.note, startURL: p.startURL,
                                 tags: app.profiles.tags(of: id).map(\.name), variables: [], leak: p.leak, fingerprintJSON: p.fingerprintJSON,
                                 proxyLine: proxyLine, bookmarks: bms, cookiesJSON: cookiesJSON, handoverJSON: "{}",
                                 hiddenFields: hidden.isEmpty ? nil : hidden,
                                 netMode: p.netMode.rawValue, automationOff: p.automation.offMask == 0 ? nil : p.automation.offMask)
        let reminders = ProfileReminders.shared.of(id).map { ProfilePackage.Reminder(due: $0.due.timeIntervalSince1970, text: $0.text, repeats: $0.storedRepeats) }
        if !reminders.isEmpty { pkg.reminders = reminders }
        if includeSecrets, let link = app.proxies.proxy(p.proxyID)?.changeIPURL, !link.isEmpty { pkg.proxyChangeURL = link }
        pkg.group = app.profiles.groups().first { $0.id == p.groupID }.map { .init(name: $0.name, color: $0.color.rawValue) }
        if p.pinned { pkg.pinned = true }
        if p.sharedBookmarks { pkg.sharedBookmarks = true }
        if TrafficSaver.shared.isOn(id) { pkg.saveTraffic = true }
        func some<T>(_ list: [T]) -> [T]? { list.isEmpty ? nil : list }
        pkg.sites = some(ProfileSites.shared.sites(id).map { .init(url: $0.url, title: $0.title, name: $0.name) })
        pkg.messengers = some(MessengerStore.all(id).map { .init(url: $0.url, title: $0.title) })
        pkg.quickReplies = some(QuickReplies.list(id).map(\.text))
        pkg.folders = some(folders)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(pkg)
    }

    /// Почему файл «с паролями» этого профиля не будет записан (словами для человека); nil — препятствий нет.
    /// Названия профилей — не секрет; самих паролей и строк прокси в тексте нет.
    static func secretsGap(_ id: UUID) -> String? {
        let app = BrowserApp.shared
        guard let p = app.profiles.profile(id) else { return nil }
        if let px = app.proxies.proxy(p.proxyID), app.proxies.passwordState(px) == .missing {
            return String(localized: "Пароль прокси профиля «\(p.name)» не прочитался из Связки ключей. Файл с паролями не сохранён — в нём остался бы пустой пароль. Введите пароль этого прокси заново в «Прокси» или сохраните файл без паролей.")
        }
        if app.passwords.hiddenNotesChecked(id) == nil {
            return String(localized: "Скрытые строки профиля «\(p.name)» не прочитались из Связки ключей. Файл с паролями не сохранён — в нём не хватало бы части строк. Попробуйте ещё раз или сохраните файл без паролей.")
        }
        return nil
    }

    /// Свои закладки профиля вместе с папками; родители раньше детей. Папка, до которой не дойти от корня, — в корень.
    private static func bookmarks(of id: UUID) -> (folders: [ProfilePackage.Folder], items: [[String: String]]) {
        let store = BrowserApp.shared.bookmarks, all = store.folders(profile: id), favorites = store.favoritesID
        var out: [ProfilePackage.Folder] = [], known: Set<UUID> = []
        // Дети каждой папки собираются за один проход: перебор всего списка на каждую папку — это 25 млн сравнений на 5000 папок.
        let children = Dictionary(grouping: all, by: \.parentID)
        func walk(_ parent: UUID?) {
            for f in children[parent] ?? [] where known.insert(f.id).inserted {
                out.append(.init(id: f.id.uuidString, parent: parent.map { $0 == favorites ? ProfilePackage.favorites : $0.uuidString }, title: f.title))
                walk(f.id)
            }
        }
        walk(nil); walk(favorites)
        for f in all where known.insert(f.id).inserted { out.append(.init(id: f.id.uuidString, parent: nil, title: f.title)); walk(f.id) }
        let items = store.bookmarks(profile: id).map { b in
            var d = ["title": b.title, "url": b.url]
            if let f = b.folderID { d["folder"] = f == favorites ? ProfilePackage.favorites : known.contains(f) ? f.uuidString : nil }
            return d
        }
        return (out, items)
    }

    private static func addBookmarks(_ pkg: ProfilePackage, to id: UUID) {
        guard !pkg.bookmarks.isEmpty || pkg.folders?.isEmpty == false else { return }
        let store = BrowserApp.shared.bookmarks
        // Тысячи закладок — одной записью и с одной рассылкой: иначе каждая закладка отдельно писалась на диск и
        // перерисовывала панель закладок во всех окнах.
        let notify = store.onChange
        store.onChange = nil
        defer { store.onChange = notify; notify?() }
        var made: [String: UUID] = [:]
        func add() {
            made = [ProfilePackage.favorites: store.favoritesID]
            for f in pkg.folders ?? [] where made[f.id] == nil {
                made[f.id] = store.addFolder(title: f.title, parentID: f.parent.flatMap { made[$0] }, profileID: id).id
            }
            for b in pkg.bookmarks {
                guard let t = b["title"], let u = b["url"] else { continue }
                store.add(title: t, url: u, folderID: b["folder"].flatMap { made[$0] }, profileID: id)
            }
        }
        if (try? BrowserApp.shared.database.db.transaction(add)) == nil { add() }   // транзакция не открылась — как раньше, по одной
    }

    /// Группа с таким названием уже есть — берём её, иначе заводим.
    private static func groupID(_ g: ProfilePackage.Group?) -> UUID? {
        guard let g, case let name = g.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let store = BrowserApp.shared.profiles
        if let have = store.groups().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return have.id }
        let id = store.addGroup(name).id
        if let color = ProfileColor(rawValue: g.color) { store.setGroupColor(id, color) }
        return id
    }

    /// Байты файла: содержимое `export`, зашифрованное или нет — как велено. Ошибка шифрования — nil, открытым текстом
    /// вместо шифра файл не пишется никогда.
    nonisolated static func fileData(_ package: Data, protection: ProfileFileProtection) -> Data? {
        switch protection {
        case .plain: package
        case .encrypted(let key): try? ProfileCipher.seal(package, with: key)
        }
    }

    struct Imported {
        var profile: Profile
        var cookiesJSON: String?
        /// Скрытые строки из файла, которые «Пароли» не приняли (Связка ключей недоступна). В заметку они не пишутся.
        var hiddenFailed = 0
        /// Входы сайтов из файла (пароль, ключ кодов входа, запасные коды), которые «Пароли» не приняли целиком.
        var accountsFailed = 0
        /// В файле была строка прокси, но она не разобралась: профиль создан «только через прокси» и без прокси —
        /// в сеть он не выйдет, пока человек не назначит прокси.
        var proxyUnread = false
        /// Сколько видов данных из файла (теги, напоминания, закладки) база приняла не целиком.
        var dataFailed = 0
    }

    /// Новый профиль из файла — всегда с новым хранилищем. Из старого файла (версия 1.0) обычные строки «Аккаунтов» и передача
    /// попадают в заметку, скрытые — в «Пароли» нового профиля. `passwords` подменяется в тестах.
    static func importFull(_ data: Data, passwords: PasswordStore? = nil) -> Imported? {
        try? importChecked(data, passwords: passwords)
    }

    /// То же, а ошибка говорит, почему профиль не добавлен. `storesLeft` — сколько новых хранилищ WebKit осталось на этот
    /// запуск: файл с куки сверх запаса не добавляется вовсе — куки в нём могли бы не сохраниться.
    static func importChecked(_ data: Data, passwords: PasswordStore? = nil, storesLeft: Int = .max) throws -> Imported {
        guard let pkg = try? JSONDecoder().decode(ProfilePackage.self, from: data), pkg.format == "kaban-profile" else {
            throw ProfileFileImport.Problem.notProfile
        }
        if storesLeft <= 0, pkg.cookiesJSON?.isEmpty == false { throw ProfileFileImport.Problem.afterRestart }
        let app = BrowserApp.shared
        // Имя уже занято — «Имя 2», чтобы не путать с существующим профилем.
        let taken = Set(app.profiles.profiles.filter { $0.state != .pendingDeletion }.map(\.name))
        let name = taken.contains(pkg.name) ? ProfileCreator.freeName(prefix: pkg.name, taken: taken, start: 2) : pkg.name
        // Профиль собирается целиком и только потом пишется: пустой профиль с прямым выходом в сеть не должен появиться
        // в базе ни на миг.
        var p = app.profiles.draft(name: name, color: ProfileColor(rawValue: pkg.color) ?? .blue, icon: pkg.icon)
        let old = pkg.variables ?? []
        let plain = Dictionary(old.filter { !$0.secret }.map { ($0.name, $0.value) }, uniquingKeysWith: { _, last in last })
        // Что появится в справочниках ради этого профиля: не записался профиль — новые пустые группа и этап убираются.
        let stagesBefore = Set(app.profiles.stageBook.list.map(\.id)), groupsBefore = Set(app.profiles.groups().map(\.id))
        app.profiles.adoptStages([pkg.status], color: pkg.stageColor.flatMap(ProfileColor.init(rawValue:)) ?? .gray)
        p.status = ProfileStages.display(pkg.status); p.startURL = pkg.startURL; p.leak = pkg.leak
        p.note = LegacyAccountsMigration.note(pkg.note, adding: LegacyAccountsMigration.noteBlock(plain: plain, handoverJSON: pkg.handoverJSON ?? "{}"))
        p.fingerprintJSON = pkg.fingerprintJSON
        var proxyUnread = false
        var addedProxy: UUID?
        if let line = pkg.proxyLine?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
            if var parsed = ProxyParser.parse(line) {
                if parsed.changeIPURL.isEmpty, let link = pkg.proxyChangeURL, link.lowercased().hasPrefix("http") { parsed.changeIPURL = link }
                if let existing = app.proxies.existing(parsed) { p.proxyID = existing.id } else {
                    // Прокси мог не записаться: профиль не привязывается к прокси, которого нет в списке, —
                    // он остаётся «только через прокси» и ждёт назначения.
                    if let added = app.proxies.added(parsed, label: "\(pkg.name)")?.id { addedProxy = added; p.proxyID = added } else { proxyUnread = true }
                }
            } else {
                proxyUnread = true
            }
        }
        // Режим сети: с прокси из файла — всегда «только через прокси» (ставит сама модель). Строка прокси в файле была,
        // но не разобралась (старый файл, пароль с пробелом, IPv6 без скобок) — тоже «только через прокси»: профиль
        // работал через прокси и напрямую выйти не должен; без прокси его закроют ворота (`ProxyGate.hardBlock`).
        // Без строки прокси — как в файле; в старом файле поля нет — прямой выход, как было.
        if p.proxyID == nil {
            if proxyUnread { p.netMode = .proxy }
            else if let mode = pkg.netMode { p.netMode = ProfileNetMode(rawValue: mode) ?? .proxy }   // незнакомый режим — закрыто
        }
        p.automation = ProfileAutomation(offMask: pkg.automationOff ?? 0)
        p.groupID = groupID(pkg.group)
        p.pinned = pkg.pinned ?? false
        p.sharedBookmarks = pkg.sharedBookmarks ?? false
        guard app.profiles.saveMany([p]) else {
            if let addedProxy { app.proxies.delete([addedProxy]) }
            for s in app.profiles.stageBook.list where !stagesBefore.contains(s.id) { app.profiles.deleteStage(s.id, moveTo: nil) }
            for g in app.profiles.groups() where !groupsBefore.contains(g.id) { app.profiles.deleteGroup(g.id) }
            throw ProfileFileImport.Problem.notSaved
        }
        // Теги, напоминания и закладки пишутся отдельно от профиля: что не записалось — считается и попадает в итог.
        var dataFailed = app.profiles.setTags(p.id, pkg.tags) ? 0 : 1
        let hidden = old.filter { $0.secret }.map { ($0.name, $0.value) } + (pkg.hiddenFields ?? []).map { ($0.name, $0.value) }
        let store = passwords ?? app.passwords
        let failed = hidden.filter { !$0.1.isEmpty && !store.adoptSecret(profileID: p.id, name: $0.0, value: $0.1) }.count
        let accountsFailed = AccountTransfer.adopt(pkg.accounts, into: p.id, store: store)
        let reminders = (pkg.reminders ?? []).filter(\.due.isFinite).map { r in
            let (repeats, anchor) = ProfileReminder.readRepeats(r.repeats)
            return ProfileReminder(profileID: p.id, due: Date(timeIntervalSince1970: r.due), text: r.text, repeats: repeats, anchor: anchor)
        }
        ProfileReminders.shared.save(reminders)
        if ProfileReminders.shared.of(p.id).count < reminders.count { dataFailed += 1 }
        addBookmarks(pkg, to: p.id)
        let marks = pkg.bookmarks.filter { $0["title"] != nil && $0["url"] != nil }.count
        if app.bookmarks.bookmarks(profile: p.id).count < marks { dataFailed += 1 }
        if pkg.saveTraffic == true { TrafficSaver.shared.setOn(p.id, true) }
        // Файл чужой: берутся только адреса сайтов (`isSite`), как в списке закреплённых.
        ProfileSites.shared.adopt(p.id, (pkg.sites ?? []).map { PinnedSite(url: $0.url, title: $0.title, name: $0.name) })
        for m in pkg.messengers ?? [] where ProfileSites.isSite(URL(string: m.url)) { MessengerStore.add(p.id, title: m.title, url: m.url) }
        QuickReplies.save((pkg.quickReplies ?? []).map { QuickReply(text: $0) }, profile: p.id)
        return Imported(profile: app.profiles.profile(p.id) ?? p, cookiesJSON: pkg.cookiesJSON, hiddenFailed: failed,
                        accountsFailed: accountsFailed, proxyUnread: proxyUnread, dataFailed: dataFailed)
    }
}

/// Открытие файлов `.kabanprofile`: из «Импорт профиля…», двойным щелчком в Finder и перетаскиванием на значок Kaban.
/// Файл профиля никогда не открывается вкладкой (в нём куки входа).
@MainActor
enum ProfileFileImport {
    /// Объявлен в Info.plist как «данные» (не JSON и не текст); запасное соответствие здесь — то же самое.
    static let type = UTType(exportedAs: "app.kaban.profile", conformingTo: .data)

    struct Outcome: Equatable {
        var file: String
        var profileID: UUID?
        var name = ""
        var cookies = 0
        /// У прокси есть логин, а пароля в файле не было — прокси не заработает, пока не ввести пароль.
        var proxyNeedsPassword = false
        /// Скрытые строки из файла не приняты (Связка ключей недоступна).
        var hiddenFailed = 0
        /// Входы сайтов из файла не приняты целиком (пароль, ключ кодов входа или запасные коды не легли в Связку ключей).
        var accountsFailed = 0
        /// Строка прокси из файла не разобралась: профиль закрыт для сети, пока не назначат прокси.
        var proxyUnread = false
        /// Теги, напоминания или закладки из файла записались не целиком (сколько видов данных).
        var dataFailed = 0
        /// Почему профиль не добавлен (когда `profileID == nil`).
        var problem: Problem?
    }

    enum Problem: Error, Equatable {
        /// Не файл профиля Kaban.
        case notProfile
        /// Зашифрованный файл изменён или записан не полностью.
        case damaged
        /// Файл записан более новой версией Kaban.
        case newerVersion
        /// Файл с паролем, а пароль не ввели (отмена) или спросить было некого.
        case noPassword
        /// Пароль, которым открылись соседние файлы пачки, к этому файлу не подошёл, и повторный вопрос не помог:
        /// пароль не тот или файл повреждён — различить нельзя.
        case wrongPasswordOrDamaged
        /// Файл больше предела `maxFileSize` — файл профиля таким не бывает.
        case tooLarge
        /// База не приняла профиль — ничего не добавлено.
        case notSaved
        /// В файле куки, а запас хранилищ на этот запуск кончился.
        case afterRestart
    }

    /// Что `verify` отвечает спрашивающему после попытки пароля.
    enum PasswordVerdict: Sendable {
        /// Пароль подошёл — вопрос закрыт.
        case fits
        /// Не подошёл — спросить ещё раз.
        case wrong
        /// Не подошёл, и спрашивать дальше незачем (попытка была последней) — закрыть вопрос, файл будет пропущен.
        case giveUp
    }

    /// Спросить у человека пароль от файла. `verify` пробует пароль; спрашивающий повторяет вопрос, пока ответ `.wrong`.
    /// `lastTry` — пароль от соседних файлов пачки к этому файлу не подошёл: вопрос задаётся один раз.
    /// Ответ `false` — человек отказался.
    typealias PasswordPrompt = @MainActor (_ file: String, _ lastTry: Bool,
                                           _ verify: @escaping @MainActor (String) async -> PasswordVerdict) async -> Bool

    /// Больше файл профиля не читаем: он целиком ложится в память (а зашифрованный — ещё и копией при расшифровке).
    /// Настоящий файл с тысячами куки весит единицы мегабайт; предел взят с большим запасом.
    nonisolated static let maxFileSize = 256 * 1024 * 1024

    static func isProfileFile(_ url: URL) -> Bool { url.isFileURL && url.pathExtension.lowercased() == "kabanprofile" }

    /// Файлы, пришедшие до окончания запуска, ждут здесь.
    private static var pending: [URL] = []
    private static var launched = false

    /// Импортировать файлы и показать итог в пульте. `confirm` — файл пришёл не из нашего окна выбора
    /// (двойной щелчок в Finder, перетаскивание на значок): сначала спросить, чтобы чужой файл не добавил
    /// профиль молча и повторный щелчок не плодил копии.
    static func open(_ urls: [URL], confirm: Bool = false) {
        guard !urls.isEmpty else { return }
        guard launched else { pending += urls; return }
        ControlCenter.show(.profiles())
        if confirm, !SmokeTest.isActive {
            let a = NSAlert()
            a.messageText = urls.count == 1 ? String(localized: "Добавить профиль из файла «\(urls[0].deletingPathExtension().lastPathComponent)»?")
                                            : String(localized: "Добавить профили из файлов: \(urls.count)?")
            a.informativeText = String(localized: "Будет создан новый профиль с куки и настройками из файла. Добавляйте только файлы, которым доверяете.")
            a.addButton(withTitle: String(localized: "Добавить"))
            a.addButton(withTitle: String(localized: "Отмена"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { @MainActor in
            let urls = await ProfileCsvImportFlow.takeForeign(urls)   // .json из GoLogin, Octo, Vision, MoreLogin — в лист импорта
            guard !urls.isEmpty else { return }
            // Пароль от зашифрованного файла спрашивает лист на пульте; в проверочном запуске спросить некого.
            let ask: PasswordPrompt = { file, lastTry, verify in await ProfilePasswordSheets.unlock(file: file, lastTry: lastTry, verify: verify) }
            let outcomes = await importFiles(urls, prompt: SmokeTest.isActive ? nil : ask)
            if let last = outcomes.last(where: { $0.profileID != nil })?.profileID { ProfilesWindow.model.focus(last) }
            showSummary(outcomes)
        }
    }

    /// Вызывается, когда приложение запустилось: открыть отложенные файлы.
    static func didFinishLaunching() {
        launched = true
        let urls = pending
        pending = []
        open(urls, confirm: true)   // до запуска файлы приходят только из Finder
    }

    /// Расшифрованное содержимое, которое положил `verify` из вопроса о пароле.
    @MainActor private final class Opened {
        var data: Data?
        /// Пароль верный (открыл соседний файл пачки), а этот файл им не открылся — файл пропускается.
        var skipped = false
    }

    /// Столько следующих файлов пачки пробуем введённым паролем, когда он не открыл текущий (каждый читается целиком).
    private static let siblingProbe = 4

    /// Прочитать файл с правом доступа, которое дал человек (выбор в окне, двойной щелчок).
    private static func readScoped(_ url: URL, limit: Int) -> Result<Data, Problem> {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return read(url, limit: limit)
    }

    /// Содержимое файла открытым текстом. Зашифрованный файл узнаётся по метке сам: сначала пробуем то, что уже
    /// знаем (пачка зашифрована одним паролем), потом спрашиваем. Отказ от ввода — остальные файлы не спрашиваем.
    /// Ключ для файла уже есть, а файл им не открылся (испорчен) — один повторный вопрос, дальше файл пропускается,
    /// остальные файлы пачки добавляются как обычно. Испорчен первый файл пачки (ключа ещё нет): введённый пароль
    /// пробуем на следующих файлах (`later`) — открыл соседа, значит, пароль верный, а этот файл пропускается.
    private static func plainData(_ data: Data, file: String, ring: ProfileKeyRing, prompt: PasswordPrompt?,
                                  later: [URL], sizeLimit: Int, declined: inout Bool) async -> Result<Data, Problem> {
        guard ProfileCipher.isEncrypted(data) else { return .success(data) }
        var lastTry = false
        do {
            switch try await ring.openKnown(data) {
            case .opened(let known): return .success(known)
            case .needPassword: break
            case .keyFailed: lastTry = true
            }
        } catch ProfileCipher.Failure.newerVersion {
            return .failure(.newerVersion)
        } catch {
            return .failure(.damaged)
        }
        guard let prompt, !declined else { return .failure(lastTry ? .wrongPasswordOrDamaged : .noPassword) }
        let opened = Opened()
        let once = lastTry
        let ok = await prompt(file, once) { password in
            opened.data = try? await ring.open(data, password: password)
            if opened.data != nil { return .fits }
            if once { return .giveUp }
            for url in later.prefix(siblingProbe) {
                guard case .success(let sibling) = readScoped(url, limit: sizeLimit), ProfileCipher.isEncrypted(sibling),
                      await ring.fitsSibling(sibling) else { continue }
                opened.skipped = true
                return .giveUp
            }
            return .wrong
        }
        if ok, let plain = opened.data { return .success(plain) }
        // Повторный вопрос был одолжением: не помог или от него отказались — пропускаем только этот файл.
        if once || (ok && opened.skipped) { return .failure(.wrongPasswordOrDamaged) }
        declined = true
        return .failure(.noPassword)
    }

    /// Прочитать файл профиля, но не больше `limit` байт: чужой файл на гигабайты не должен занять столько же памяти.
    /// Размер сверяется дважды — по сведениям о файле (дёшево) и по тому, сколько реально прочиталось.
    nonisolated static func read(_ url: URL, limit: Int = maxFileSize) -> Result<Data, Problem> {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { return .failure(.tooLarge) }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.notProfile) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { return .failure(.notProfile) }
        return data.count > limit ? .failure(.tooLarge) : .success(data)
    }

    /// Импорт без окон (для тестов и для `open`). `prompt` — кто спросит пароль от зашифрованного файла;
    /// без него такие файлы не открываются (`Problem.noPassword`).
    /// `sizeLimit` подменяется в тестах (отказ по размеру проверяется без файла в сотни мегабайт).
    static func importFiles(_ urls: [URL], prompt: PasswordPrompt? = nil, sizeLimit: Int = maxFileSize) async -> [Outcome] {
        var out: [Outcome] = []
        let ring = ProfileKeyRing()
        var declined = false
        for (index, url) in urls.enumerated() {
            var o = Outcome(file: url.lastPathComponent)
            let raw: Data
            switch readScoped(url, limit: sizeLimit) {
            case .success(let d): raw = d
            case .failure(let problem): o.problem = problem; out.append(o); continue
            }
            let data: Data
            switch await plainData(raw, file: url.lastPathComponent, ring: ring, prompt: prompt,
                                   later: Array(urls[(index + 1)...]), sizeLimit: sizeLimit, declined: &declined) {
            case .success(let d): data = d
            case .failure(let problem): o.problem = problem; out.append(o); continue
            }
            do {
                let imported = try ProfileTransfer.importChecked(data, storesLeft: BrowserApp.shared.registry.budgetLeft)
                let p = imported.profile
                o.profileID = p.id
                o.name = p.name
                o.hiddenFailed = imported.hiddenFailed
                o.accountsFailed = imported.accountsFailed
                o.proxyUnread = imported.proxyUnread
                o.dataFailed = imported.dataFailed
                if let cookies = imported.cookiesJSON { o.cookies = await CookieWorkbench.importText(cookies, into: p.id) }
                if let px = BrowserApp.shared.proxies.proxy(p.proxyID), !px.username.isEmpty, !px.hasPassword { o.proxyNeedsPassword = true }
            } catch {
                // Расшифровалось, а внутри не профиль — файл собран не Kaban; открытый файл — просто не наш.
                let why = error as? Problem ?? .notProfile
                o.problem = why == .notProfile && ProfileCipher.isEncrypted(raw) ? .damaged : why
            }
            out.append(o)
        }
        await ring.forget()
        return out
    }

    /// Заголовок итога, когда единственный файл не подошёл.
    static func problemTitle(_ problem: Problem?) -> String {
        switch problem {
        case .damaged: String(localized: "Файл профиля повреждён")
        case .newerVersion: String(localized: "Файл создан более новой версией Kaban")
        case .noPassword: String(localized: "Профиль не добавлен: нужен пароль от файла")
        case .wrongPasswordOrDamaged: String(localized: "Профиль не добавлен: пароль не подошёл или файл повреждён")
        case .tooLarge: String(localized: "Файл слишком большой для файла профиля")
        case .notSaved: String(localized: "Профиль не добавлен: база Kaban не приняла запись")
        case .afterRestart: String(localized: "Профиль не добавлен: сначала перезапустите Kaban")
        case .notProfile, nil: String(localized: "Это не файл профиля Kaban")
        }
    }

    /// Что делать с единственным неподошедшим файлом.
    static func problemAdvice(_ problem: Problem?) -> String {
        switch problem {
        case .damaged: String(localized: "Файл изменён или записан не полностью. Попросите прислать его ещё раз.")
        case .newerVersion: String(localized: "Обновите Kaban на этом Mac и добавьте файл ещё раз.")
        case .noPassword: String(localized: "Пароль знает тот, кто сохранял файл. Восстановить пароль нельзя.")
        case .wrongPasswordOrDamaged: String(localized: "Проверьте пароль или попросите прислать файл ещё раз.")
        case .tooLarge: String(localized: "Файл профиля Kaban не бывает больше \(maxFileSize / 1_048_576) МБ. Проверьте, тот ли это файл.")
        case .notSaved: String(localized: "Проверьте свободное место на диске и добавьте файл ещё раз.")
        case .afterRestart: String(localized: "С запуска открыто слишком много профилей: куки из файла могли бы не сохраниться. После перезапуска добавьте файл ещё раз.")
        case .notProfile, nil: ""
        }
    }

    static func summaryText(_ outcomes: [Outcome]) -> (title: String, info: String) {
        let ok = outcomes.filter { $0.profileID != nil }
        let bad = outcomes.filter { $0.profileID == nil }
        let title: String
        if ok.isEmpty {
            title = outcomes.count == 1 ? problemTitle(outcomes[0].problem) : String(localized: "Профили не добавлены")
        } else if ok.count == 1 {
            title = String(localized: "Профиль «\(ok[0].name)» добавлен")
        } else {
            title = String(localized: "Добавлено профилей: \(ok.count)")
        }
        var lines: [String] = []
        if ok.count == 1 { lines.append(String(localized: "Куки: \(ok[0].cookies)")) }
        else if ok.count > 1 { lines += ok.map { String(localized: "\($0.name) — куки: \($0.cookies)") } }
        let noPass = ok.filter(\.proxyNeedsPassword)
        if !noPass.isEmpty {
            lines.append(String(localized: "Прокси без пароля: \(noPass.map(\.name).joined(separator: ", ")). Введите пароль в разделе «Прокси», иначе сайты не откроются."))
        }
        let unread = ok.filter(\.proxyUnread)
        if !unread.isEmpty {
            lines.append(String(localized: "Прокси из файла не распознан: \(unread.map(\.name).joined(separator: ", ")). Без прокси профиль в сеть не выйдет — назначьте прокси в карточке профиля."))
        }
        let hiddenFailed = ok.reduce(0) { $0 + $1.hiddenFailed }
        if hiddenFailed > 0 {
            lines.append(String(localized: "Скрытые строки не перенесены: \(hiddenFailed) — Связка ключей недоступна. Файл не удаляйте, добавьте его ещё раз позже."))
        }
        // Своя строка для входов сайтов: это пароли и ключи кодов входа, без них в аккаунт не войти.
        let accountsFailed = ok.reduce(0) { $0 + $1.accountsFailed }
        if accountsFailed > 0 {
            lines.append(String(localized: "Пароли сайтов и коды входа не перенесены: \(accountsFailed) — Связка ключей недоступна. Файл не удаляйте, добавьте его ещё раз позже."))
        }
        let dataFailed = ok.filter { $0.dataFailed > 0 }
        if !dataFailed.isEmpty {
            lines.append(String(localized: "Теги, напоминания или закладки перенесены не полностью: \(dataFailed.map(\.name).joined(separator: ", ")) — база Kaban не приняла запись. Сверьте их с файлом; файл не удаляйте."))
        }
        if ok.isEmpty, outcomes.count == 1 {
            let advice = problemAdvice(outcomes[0].problem)
            if !advice.isEmpty { lines.append(advice) }
        } else if !bad.isEmpty {
            func files(_ problem: Problem) -> String {
                bad.filter { ($0.problem ?? .notProfile) == problem }.map(\.file).joined(separator: ", ")
            }
            if !files(.notProfile).isEmpty { lines.append(String(localized: "Не файлы профиля Kaban: \(files(.notProfile))")) }
            if !files(.noPassword).isEmpty { lines.append(String(localized: "Не открыты без пароля: \(files(.noPassword))")) }
            if !files(.wrongPasswordOrDamaged).isEmpty {
                lines.append(String(localized: "Не подошёл пароль или файл повреждён: \(files(.wrongPasswordOrDamaged))"))
            }
            if !files(.damaged).isEmpty { lines.append(String(localized: "Повреждены: \(files(.damaged))")) }
            if !files(.tooLarge).isEmpty { lines.append(String(localized: "Слишком большие для файла профиля: \(files(.tooLarge))")) }
            if !files(.notSaved).isEmpty { lines.append(String(localized: "Не записались в базу: \(files(.notSaved))")) }
            if !files(.afterRestart).isEmpty { lines.append(String(localized: "Добавьте после перезапуска Kaban: \(files(.afterRestart))")) }
            if !files(.newerVersion).isEmpty { lines.append(String(localized: "Созданы более новой версией Kaban: \(files(.newerVersion))")) }
        }
        return (title, lines.joined(separator: "\n"))
    }

    /// Итог показывается сразу с подробностями: часть данных профиля не перенеслась или прокси не распознан; либо
    /// у добавленного профиля прокси без пароля, а другие файлы при этом не подошли — короткая плашка «Открыть „Прокси“»
    /// скрыла бы и число непринятых файлов, и причины.
    static func detailsFirst(_ outcomes: [Outcome]) -> Bool {
        if outcomes.contains(where: { $0.hiddenFailed > 0 || $0.accountsFailed > 0 || $0.proxyUnread || $0.dataFailed > 0 }) { return true }
        return outcomes.contains(where: \.proxyNeedsPassword) && outcomes.contains { $0.profileID == nil }
    }

    /// Итог — плашкой (новый профиль уже выделен в таблице), без окна «Готово». Прокси без пароля — кнопка «Прокси».
    static func showSummary(_ outcomes: [Outcome]) {
        let (title, info) = summaryText(outcomes)
        let w = Toast.controlCenterWindow
        if outcomes.allSatisfy({ $0.profileID == nil }) {
            Toast.showError(title, details: info, in: w)
        } else if detailsFirst(outcomes) {
            // Часть данных осталась только в файле, прокси не распознан — сказать об этом сразу, а не под «Подробнее».
            Toast.showError(title, details: info, in: w)
        } else if outcomes.contains(where: \.proxyNeedsPassword) {
            Toast.show(verbatim: title + " · " + String(localized: "у прокси нет пароля"), in: w,
                       action: Toast.Action(String(localized: "Открыть «Прокси»")) { ProxiesWindow.show() })
        } else {
            let cookies = outcomes.reduce(0) { $0 + $1.cookies }
            let bad = outcomes.filter { $0.profileID == nil }.count
            var text = title + " · " + String(localized: "куки: \(cookies)")
            if bad > 0 { text += " · " + String(localized: "не подошло файлов: \(bad)") }
            if bad > 0, !info.isEmpty {
                Toast.show(verbatim: text, in: w, action: Toast.Action(String(localized: "Подробнее")) {
                    let a = NSAlert(); a.messageText = title; a.informativeText = info; a.runModal()
                })
            } else {
                Toast.show(verbatim: text, in: w)
            }
        }
    }
}
