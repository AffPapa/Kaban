import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Перенос профилей и куки в файлы: экспорт и импорт `.kabanprofile`, выгрузка куки в папку.
extension ProfilesModel {
    /// Выгрузить куки выбранных профилей: каждый профиль — отдельный файл JSON в выбранной папке.
    func exportCookies(_ ids: [UUID]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Выгрузить сюда")
        panel.message = String(localized: "Куки каждого профиля сохранятся в отдельный файл JSON. С этими файлами можно войти в аккаунты — храните их бережно.")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let profiles = ids.compactMap { BrowserApp.shared.profiles.profile($0) }
        Task { @MainActor in
            // Куки входа — то же, что пароль: в файл только после подтверждения владельца Mac (как в окне «Куки»).
            if PasswordStore.needsAuthentication {
                guard await PasswordStore.authenticate(String(localized: "выгрузить куки профилей в файлы")) else { return }
            }
            var items: [(name: String, json: String?)] = []
            for p in profiles { items.append((p.name, await CookieWorkbench.exportJSON(profileID: p.id))) }
            var reason = ""
            let r = Self.writeCookieFiles(items, to: dir, reason: &reason)
            Self.showCookieExportResult(r, dir: dir, reason: reason)
        }
    }

    /// Итог выгрузки куки — плашкой «Выгружено файлов: N · Показать в Finder»; ошибки — с подробностями по кнопке.
    static func showCookieExportResult(_ r: (saved: Int, empty: [String], failed: [String]), dir: URL, reason: String = "") {
        let w = Toast.controlCenterWindow
        var info: [String] = []
        if !r.empty.isEmpty { info.append(String(localized: "Без куки: \(r.empty.joined(separator: ", "))")) }
        if !r.failed.isEmpty {
            info.append(String(localized: "Не удалось записать: \(r.failed.joined(separator: ", "))"))
            info.append(reason.isEmpty ? Self.writeFailedAdvice : reason)
        }
        if r.saved == 0 {
            Toast.showError(String(localized: "Куки не выгружены"), details: info.joined(separator: "\n"), in: w)
        } else if !r.failed.isEmpty {
            Toast.showError(String(localized: "Выгружено файлов: \(r.saved), с ошибками: \(r.failed.count)"), details: info.joined(separator: "\n"), in: w)
        } else {
            var text = String(localized: "Выгружено файлов: \(r.saved)")
            if !r.empty.isEmpty { text += " · " + String(localized: "без куки: \(r.empty.count)") }
            Toast.showSaved(text, files: [dir], in: w)
        }
    }

    /// Записать файлы куки «Имя профиля.json» (одинаковые имена — с номером, чужие файлы не затираются).
    static func writeCookieFiles(_ items: [(name: String, json: String?)], to dir: URL) -> (saved: Int, empty: [String], failed: [String]) {
        var reason = ""
        return writeCookieFiles(items, to: dir, reason: &reason)
    }

    /// Что делать, если причина записи неизвестна.
    static var writeFailedAdvice: String { String(localized: "Проверьте свободное место и права на папку и повторите.") }

    /// То же, а `reason` — слова для человека про первую неудачу (`ErrorWords`).
    static func writeCookieFiles(_ items: [(name: String, json: String?)], to dir: URL, reason: inout String) -> (saved: Int, empty: [String], failed: [String]) {
        var saved = 0
        var empty: [String] = [], failed: [String] = []
        var used = Set<String>()
        for item in items {
            guard let json = item.json, !json.isEmpty else { empty.append(item.name); continue }
            let file = freeFileURL(name: item.name, ext: "json", in: dir, used: &used)
            do { try SecureFile.write(json, to: file); saved += 1 } catch {
                failed.append(item.name)
                if reason.isEmpty { reason = ErrorWords.say(error, at: "выгрузка куки") }
            }
        }
        return (saved, empty, failed)
    }

    /// «Перенести профили…»: одно окно сохранения. Формат (файл профиля Kaban или таблица CSV), галочки
    /// «с паролями прокси» и «зашифровать паролем» — прямо в окне сохранения; итог — плашкой «Сохранено · Показать в Finder».
    /// Файл профиля по умолчанию шифруется: после окна сохранения лист спрашивает пароль (один на всю пачку).
    func transfer(_ ids: [UUID], format: ProfileTransferFormat? = nil) {
        let app = BrowserApp.shared
        let profiles = ids.compactMap { app.profiles.profile($0) }.filter { $0.state != .pendingDeletion }
        guard !profiles.isEmpty else { return }
        let panel = NSSavePanel()
        let options = ProfileTransferOptions(panel: panel, profiles: profiles, format: format ?? ProfileTransferFormat.remembered,
                                             passwordProfiles: Self.proxyPasswordCount(profiles.map(\.id)),
                                             accountProfiles: AccountTransfer.profilesWithAccounts(profiles.map(\.id)))
        panel.accessoryView = options.view
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = String(localized: "Сохранить")
        options.apply()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let chosen = options.format
        let include = options.includeSecrets
        let encrypt = options.encrypt
        let accounts = options.includeAccounts
        ProfileTransferFormat.remembered = chosen
        Task { @MainActor in
            // Пароли сайтов и ключи кодов входа уходят в файл — сначала подтверждение владельца Mac, как перед показом пароля.
            if accounts { guard await AccountTransfer.authorize() else { return } }
            // Скрытые строки профиля лежат в «Паролях» и уходят в файл вместе с паролями прокси — тоже только с подтверждением.
            else if include, chosen == .kaban, profiles.contains(where: { app.passwords.hasHiddenNotes($0.id) }) {
                guard await PasswordStore.authenticate(String(localized: "сохранить в файл скрытые строки профилей")) else { return }
            }
            // Разрешение на пароли сайтов общее для всех выгрузок: снимает его только та, что сама его спрашивала,
            // иначе выгрузка таблицы оборвала бы идущий рядом перенос с паролями.
            defer { if accounts { AccountTransfer.revoke() } }
            var protection = ProfileFileProtection.plain   // без пароля — только если человек сам снял галочку
            if chosen == .kaban, encrypt {
                // Отмена в листе пароля — ничего не пишем: открытым текстом вместо шифра файл не сохраняется.
                guard let key = await ProfilePasswordSheets.newKey(profiles: profiles.count) else { return }
                protection = .encrypted(key)
            }
            let r = await self.writeTransfer(profiles.map(\.id), format: chosen, includeSecrets: include, includeAccounts: accounts,
                                             protection: protection, to: url)
            Self.showExportResult(r)
        }
    }

    /// Записать перенос без окон: CSV — один файл; профили Kaban — один файл, а несколько — папка с файлами.
    /// `protection` действует на файлы профиля (вся пачка — одним ключом); таблица CSV всегда открытый текст.
    /// `includeAccounts` — положить в файл профиля входы сайтов с паролями и кодами входа; действует только вместе
    /// с шифрованием: в открытый файл и в таблицу CSV они не попадают.
    func writeTransfer(_ ids: [UUID], format: ProfileTransferFormat, includeSecrets: Bool, includeAccounts: Bool = false,
                       protection: ProfileFileProtection, to url: URL) async -> ExportResult {
        switch format {
        case .csv:
            var r = ExportResult()
            do { _ = try ProfileCsvExport.write(ids, includePassword: includeSecrets, to: url); r.saved = [url] }
            catch { r.failed = [url.lastPathComponent]; r.error = (error as? ProfileCsvExport.MissingPasswords)?.text ?? ErrorWords.say(error, at: "выгрузка профиля") }
            return r
        case .kaban:
            if ids.count == 1 {
                return await writeProfilePackage(ids[0], includeSecrets: includeSecrets, includeAccounts: includeAccounts, protection: protection, file: url)
            }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                return ExportResult(saved: [], failed: [url.lastPathComponent], error: ErrorWords.say(error, at: "выгрузка профиля"))
            }
            var r = await writeProfilePackages(ids, includeSecrets: includeSecrets, includeAccounts: includeAccounts, protection: protection, to: url)
            r.folder = url
            return r
        }
    }

    struct ExportResult {
        var saved: [URL] = []
        var failed: [String] = []
        /// Текст ошибки записи (для «Подробнее»).
        var error = ""
        /// Несколько профилей сохранены в папку — её и показать в Finder.
        var folder: URL?
    }

    /// Сколько профилей с прокси, у которого есть пароль.
    static func proxyPasswordCount(_ ids: [UUID]) -> Int {
        let app = BrowserApp.shared
        // Ссылка смены адреса — тоже ключ к прокси (в ней номер доступа у поставщика): уходит в файл по той же галочке.
        return ids.filter { id in
            guard let px = app.proxies.proxy(app.profiles.profile(id)?.proxyID) else { return false }
            return px.hasPassword || !px.changeIPURL.isEmpty
        }.count
    }

    /// Записать профили в папку: каждый — «Имя.kabanprofile» (одинаковые имена — с номером, чужие файлы не затираются).
    func writeProfilePackages(_ ids: [UUID], includeSecrets: Bool, includeAccounts: Bool = false, protection: ProfileFileProtection,
                              to dir: URL) async -> ExportResult {
        var r = ExportResult()
        var used = Set<String>()
        // Имена — как были в начале: профиль, удалённый за время выгрузки, в итоге назван, а не пропущен молча.
        let names = Dictionary(ids.compactMap { id in BrowserApp.shared.profiles.profile(id).map { (id, $0.name) } }, uniquingKeysWith: { a, _ in a })
        for id in ids {
            guard let p = BrowserApp.shared.profiles.profile(id), p.state != .pendingDeletion else {
                r.failed.append(names[id] ?? String(localized: "Профиль удалён"))
                continue
            }
            let url = Self.freeFileURL(name: p.name, ext: "kabanprofile", in: dir, used: &used)
            await writePackage(p, includeSecrets: includeSecrets, includeAccounts: includeAccounts, protection: protection, url: url, into: &r)
        }
        return r
    }

    /// Записать один профиль в выбранный файл.
    func writeProfilePackage(_ id: UUID, includeSecrets: Bool, includeAccounts: Bool = false, protection: ProfileFileProtection, file: URL) async -> ExportResult {
        var r = ExportResult()
        guard let p = BrowserApp.shared.profiles.profile(id) else { return r }
        await writePackage(p, includeSecrets: includeSecrets, includeAccounts: includeAccounts, protection: protection, url: file, into: &r)
        return r
    }

    private func writePackage(_ p: Profile, includeSecrets: Bool, includeAccounts: Bool, protection: ProfileFileProtection, url: URL,
                              into r: inout ExportResult) async {
        if includeSecrets, let gap = ProfileTransfer.secretsGap(p.id) {
            r.failed.append(p.name)
            r.error = r.error.isEmpty ? gap : r.error + "\n" + gap
            return
        }
        let cookies = await CookieWorkbench.exportJSON(profileID: p.id)
        // Пока читались куки, профиль могли удалить: его хранилище уже пустое, файл вышел бы неполным.
        guard BrowserApp.shared.profiles.profile(p.id).map({ $0.state != .pendingDeletion }) == true else { r.failed.append(p.name); return }
        guard var package = ProfileTransfer.export(p.id, includeSecrets: includeSecrets, cookiesJSON: cookies) else { r.failed.append(p.name); return }
        // Входы сайтов с паролями и ключами кодов входа — только в файл, который сейчас будет зашифрован.
        if includeAccounts, case .encrypted = protection {
            guard let withAccounts = AccountTransfer.attach(package, profileID: p.id) else { r.failed.append(p.name); return }
            package = withAccounts
        }
        guard let data = ProfileTransfer.fileData(package, protection: protection) else { r.failed.append(p.name); return }
        do {
            try Self.writePrivate(data, to: url)
            r.saved.append(url)
        } catch {
            r.failed.append(p.name)
            r.error = ErrorWords.say(error, at: "выгрузка профиля")
        }
    }

    /// Файл с куки и паролями — только владельцу (права 0600), и с паролем, и без.
    static func writePrivate(_ data: Data, to url: URL) throws {
        // Поверх прежнего файла — заменой: сначала новый целиком рядом, потом подмена. Не вышло (кончилось место) —
        // прежний файл профиля цел. Новый файл создаётся сразу с правами 0600, без мгновения «видно всем».
        if FileManager.default.fileExists(atPath: url.path) { try SecureFile.replace(data, at: url) } else { try SecureFile.write(data, to: url) }
    }

    static func freeFileURL(name: String, ext: String, in dir: URL, used: inout Set<String>) -> URL {
        let base = DownloadManager.safeName(name.isEmpty ? "profile" : name)
        var file = "\(base).\(ext)"
        var n = 2
        while used.contains(file.lowercased()) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path) {
            file = "\(base) \(n).\(ext)"; n += 1
        }
        used.insert(file.lowercased())
        return dir.appendingPathComponent(file)
    }

    /// Итог переноса — плашкой, без окна «Готово». Ошибки — плашкой с подробностями по кнопке.
    static func showExportResult(_ r: ExportResult) {
        let w = Toast.controlCenterWindow
        var details: [String] = []
        if !r.failed.isEmpty { details.append(String(localized: "Не удалось записать: \(r.failed.joined(separator: ", "))")) }
        if !r.error.isEmpty { details.append(r.error) } else if !r.failed.isEmpty { details.append(writeFailedAdvice) }
        if r.saved.isEmpty {
            Toast.showError(String(localized: "Не удалось сохранить профили"), details: details.joined(separator: "\n"), in: w)
        } else if !r.failed.isEmpty {
            Toast.showError(String(localized: "Сохранено: \(r.saved.count), с ошибками: \(r.failed.count)"), details: details.joined(separator: "\n"), in: w)
        } else {
            let text = r.saved.count == 1 ? String(localized: "Сохранено: \(r.saved[0].lastPathComponent)") : String(localized: "Сохранено профилей: \(r.saved.count)")
            Toast.showSaved(text, files: r.folder.map { [$0] } ?? r.saved, in: w)
        }
    }

}

/// Формат переноса профилей.
enum ProfileTransferFormat: String, CaseIterable {
    /// Файл профиля Kaban (.kabanprofile): всё для входа — куки, устройство, прокси, закладки. По умолчанию с паролем.
    case kaban
    /// Таблица CSV для Excel и Numbers: список профилей и прокси, без куки.
    case csv

    var title: String {
        switch self {
        case .kaban: String(localized: "Профиль Kaban — с куки и устройством")
        case .csv: String(localized: "Таблица CSV — для Excel и Numbers")
        }
    }

    /// Какой формат выбирали в прошлый раз.
    @MainActor static var remembered: ProfileTransferFormat {
        get { UserDefaults.standard.string(forKey: "profileTransferFormat").flatMap(ProfileTransferFormat.init) ?? .kaban }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "profileTransferFormat") }
    }

    /// Имя файла по умолчанию (для нескольких профилей Kaban — имя папки).
    @MainActor static func defaultName(_ format: ProfileTransferFormat, profiles: [Profile]) -> String {
        let date = ProfileCsvExport.dateText(Date()).prefix(10)
        switch format {
        case .csv: return String(localized: "Профили Kaban") + " \(date).csv"
        case .kaban:
            if profiles.count == 1 { return DownloadManager.safeName(profiles[0].name) + ".kabanprofile" }
            return String(localized: "Профили Kaban") + " \(date)"
        }
    }
}

/// Нижняя часть окна сохранения: «Формат», «С паролями прокси» и «Зашифровать паролем», под ними — что попадёт в файл.
/// «Зашифровать паролем» включена при каждом открытии окна: снятая галочка не запоминается.
@MainActor
final class ProfileTransferOptions: NSObject {
    private weak var panel: NSSavePanel?
    private let profiles: [Profile]
    private let passwordProfiles: Int
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let secrets = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let cipher = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let accounts = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let accountProfiles: Int
    private let note = NSTextField(wrappingLabelWithString: "")
    let view: NSView
    private(set) var format: ProfileTransferFormat

    /// Галочка, которую в этом формате снять нельзя (она погашена), не действует.
    var includeSecrets: Bool { secrets.isEnabled && secrets.state == .on }
    /// Файл профиля зашифровать паролем. У таблицы CSV шифра нет.
    var encrypt: Bool { format == .kaban && cipher.state == .on }
    /// Положить в файл входы сайтов с паролями и кодами входа. Только вместе с шифрованием; галочка не запоминается.
    var includeAccounts: Bool { encrypt && accountProfiles > 0 && accounts.state == .on }

    /// `panel == nil` — только для тестов: галочки и пояснение живут без окна сохранения.
    /// `accountProfiles` — у скольких профилей есть входы сайтов в «Паролях» (0 — галочки про них нет).
    init(panel: NSSavePanel?, profiles: [Profile], format: ProfileTransferFormat, passwordProfiles: Int, accountProfiles: Int = 0) {
        self.panel = panel
        self.profiles = profiles
        self.format = format
        self.passwordProfiles = passwordProfiles
        self.accountProfiles = accountProfiles
        for f in ProfileTransferFormat.allCases { popup.addItem(withTitle: f.title); popup.lastItem?.representedObject = f.rawValue }
        popup.selectItem(at: ProfileTransferFormat.allCases.firstIndex(of: format) ?? 0)
        let label = NSTextField(labelWithString: String(localized: "Формат:"))
        let row = NSStackView(views: [label, popup])
        row.spacing = 8
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 420
        cipher.state = .on
        let stack = NSStackView(views: [row, secrets, cipher, accounts, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        view = stack
        super.init()
        popup.target = self
        popup.action = #selector(formatChanged)
        secrets.target = self
        secrets.action = #selector(secretsChanged)
        cipher.target = self
        cipher.action = #selector(secretsChanged)
        accounts.target = self
        accounts.action = #selector(secretsChanged)
    }

    /// Для тестов: поставить галочки так, как это сделал бы человек.
    func set(secrets on: Bool? = nil, encrypt: Bool? = nil, accounts withAccounts: Bool? = nil) {
        if let on { secrets.state = on ? .on : .off }
        if let encrypt { cipher.state = encrypt ? .on : .off }
        if let withAccounts { accounts.state = withAccounts ? .on : .off }
        updateNote()
    }

    var noteText: String { note.stringValue }

    @objc private func formatChanged() {
        format = ProfileTransferFormat.allCases[max(0, popup.indexOfSelectedItem)]
        apply()
    }

    @objc private func secretsChanged() { updateNote() }

    /// Подогнать окно под формат: тип и имя файла, подпись галочки.
    func apply() {
        if let panel {
            let folder = format == .kaban && profiles.count > 1
            panel.allowedContentTypes = folder ? [] : [format == .csv ? .commaSeparatedText : ProfileFileImport.type]
            var name = panel.nameFieldStringValue
            if name.isEmpty || isDefaultName(name) { name = ProfileTransferFormat.defaultName(format, profiles: profiles) }
            panel.nameFieldStringValue = name
            panel.message = folder ? String(localized: "Профилей: \(profiles.count). Будет создана папка — в ней каждый профиль своим файлом.")
                                   : (profiles.count == 1 ? String(localized: "Профиль «\(profiles[0].name)»") : String(localized: "Профилей: \(profiles.count)"))
        }
        secrets.title = String(localized: "С паролями прокси")
        secrets.isEnabled = format == .kaban || passwordProfiles > 0
        if !secrets.isEnabled { secrets.state = .off }   // погашенную галочку не снять — она не должна остаться включённой
        cipher.title = String(localized: "Зашифровать файл паролем")
        cipher.isHidden = format != .kaban
        accounts.title = String(localized: "С паролями сайтов и кодами входа")
        accounts.isHidden = format != .kaban || accountProfiles == 0
        updateNote()
    }

    private func isDefaultName(_ name: String) -> Bool {
        ProfileTransferFormat.allCases.contains { ProfileTransferFormat.defaultName($0, profiles: profiles) == name }
    }

    private func updateNote() {
        // Без шифра входы сайтов в файл не идут: галочка гаснет и снимается.
        accounts.isEnabled = encrypt
        if !encrypt { accounts.state = .off }
        var t: String
        switch format {
        case .kaban: t = String(localized: "Переносятся куки входа, устройство, прокси, закладки, теги и заметка. На другом Mac — двойной щелчок по файлу.")
        case .csv: t = String(localized: "Имя, группа, теги, этап, заметка и прокси. Куки и устройство в таблицу не попадают.")
        }
        if !includeSecrets, passwordProfiles > 0 {
            t += "\n" + String(localized: "У прокси (\(passwordProfiles)) есть пароль — без галочки на другом Mac его придётся ввести заново.")
        }
        if encrypt {
            t += "\n" + String(localized: "Пароль для файла спросим следующим шагом. Без него файл не откроется; восстановить пароль нельзя.")
        } else if format == .kaban {
            t += "\n" + (includeSecrets
                ? String(localized: "⚠ Без пароля куки входа и пароли прочитает любой, у кого окажется файл. Не отправляйте его в чаты и почту.")
                : String(localized: "⚠ Без пароля куки входа прочитает любой, у кого окажется файл. Не отправляйте его в чаты и почту."))
        } else if includeSecrets {
            t += "\n" + String(localized: "⚠ Пароли будут видны любому, у кого окажется файл. Не отправляйте его в чаты и почту.")
        }
        if format == .kaban, accountProfiles > 0 {
            if includeAccounts {
                t += "\n" + String(localized: "В файл попадут пароли сайтов, ключи кодов входа и запасные коды из «Паролей» — под защитой пароля файла.")
            } else if encrypt {
                t += "\n" + String(localized: "Пароли сайтов и коды входа из «Паролей» останутся на этом Mac. Чтобы перенести их — отметьте галочку.")
            } else {
                t += "\n" + String(localized: "Пароли сайтов и коды входа переносятся только в зашифрованном файле.")
            }
        }
        note.stringValue = t
    }
}

/// «Добавить из файла…» — единственный путь (меню «+», пустое состояние, ⌘K): одно окно выбора,
/// файл профиля Kaban (.kabanprofile), таблицу CSV или Excel (.xlsx) и список прокси (.txt, по профилю на строку) узнаёт само.
@MainActor
enum ProfileImportChooser {
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [ProfileFileImport.type, .json, .zip, .commaSeparatedText, .plainText, UTType(filenameExtension: "tsv") ?? .plainText] + spreadsheetTypes
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Файл профиля Kaban, выгрузка другого браузера (AdsPower, Dolphin Anty, GoLogin, Octo, Vision, MoreLogin), таблица CSV или Excel, список прокси. Вид файла Kaban узнает сам.")
        panel.prompt = String(localized: "Добавить")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        open(panel.urls)
    }

    /// Таблицы Excel: .xlsx читается, а старый .xls выбрать можно — чтобы сказать, как его пересохранить, а не молча не пускать.
    static let spreadsheetExtensions = ["xlsx", "xlsm", "xls"]
    static var spreadsheetTypes: [UTType] { spreadsheetExtensions.compactMap { UTType(filenameExtension: $0) } }

    /// Разложить выбранные файлы: профили Kaban — сразу, список прокси — в пачку профилей,
    /// таблица — в лист сопоставления столбцов.
    static func open(_ urls: [URL]) {
        let split = classify(urls)
        if !split.profiles.isEmpty { ProfileFileImport.open(split.profiles) }
        var tables: [URL] = []
        for url in split.tables {
            if let text = proxyListText(url) {
                ProfileBatchCreator.show(groupID: ProfilesWindow.model.currentGroup, pasted: text)
            } else if AccountListSheet.isAccountListFile(url) {
                // «логин:пароль:куки» построчно. Здесь читается только начало файла; сам файл лист читает и разбирает не на главном потоке.
                AccountListSheet.show(groupID: ProfilesWindow.model.currentGroup, file: url)
            } else {
                tables.append(url)
            }
        }
        if let csv = tables.first {
            ProfileCsvImportFlow.open(csv)
            if tables.count > 1 {
                Toast.show(verbatim: String(localized: "Таблица добавляется по одной — открыта «\(csv.lastPathComponent)»"), in: Toast.controlCenterWindow)
            }
        }
    }

    /// Текст файла, если это список прокси (каждая непустая строка — прокси), иначе nil.
    static func proxyListText(_ url: URL) -> String? {
        // Файл больше предела списком прокси не считаем и целиком в память не читаем.
        guard !spreadsheetExtensions.contains(url.pathExtension.lowercased()),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= AccountListSheet.maxFileBytes,
              let text = try? String(contentsOf: url, encoding: .utf8), ProfileCreator.isProxyList(text) else { return nil }
        return text
    }

    /// Что это за файлы: по расширению, а файл без расширения .kabanprofile — по содержимому
    /// (файл профиля — это JSON или, с паролем, байты с меткой `ProfileCipher.magic`).
    static func classify(_ urls: [URL]) -> (profiles: [URL], tables: [URL]) {
        var profiles: [URL] = [], tables: [URL] = []
        for u in urls {
            switch u.pathExtension.lowercased() {
            case "kabanprofile", "json": profiles.append(u)
            case "csv", "tsv", "txt", "xlsx", "xlsm", "xls": tables.append(u)
            default:
                let head = (try? Data(contentsOf: u, options: .alwaysMapped))?.prefix(64) ?? Data()
                let text = String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("{") || ProfileCipher.isEncrypted(head) { profiles.append(u) } else { tables.append(u) }
            }
        }
        return (profiles, tables)
    }
}
