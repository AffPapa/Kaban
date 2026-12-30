import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Менеджер куки и данных сайтов профиля.
@MainActor
enum CookiesWindow {
    static let model = CookiesModel()
    /// Раздел «Куки и данные сайтов» в пульте.
    static func show(profile: ProfileRef? = nil) { ControlCenter.show(.cookies(profile: profile)) }
}

@MainActor
final class CookiesModel: ObservableObject {
    @Published var ref: ProfileRef = .persistent(BrowserApp.shared.defaultProfile.id) {
        didSet {
            // Другой профиль — прежние куки убираются сразу: пока читаются новые, удалить или выгрузить чужие нельзя.
            if oldValue != ref { profileRevision += 1; message = ""; cookies = []; sites = []; selection = []; siteSelection = []; editing = nil }
            reload()
        }
    }
    /// Даже возврат к тому же профилю отменяет ранее начатую выгрузку.
    private var profileRevision = 0

    private func current(_ revision: Int) -> Bool {
        revision == profileRevision && !Task.isCancelled && !KabanLock.shared.isLocked
    }

    /// Номер последнего чтения: ответ более раннего не перекрывает новый.
    private var readings = 0
    @Published var tab = 0
    @Published var cookies: [CookieItem] = [] { didSet { cookiesStamp += 1 } }
    /// Растёт при каждой смене списка: по нему готовые строки таблицы (`rows`, `tableRows`) узнают, что устарели.
    private var cookiesStamp = 0
    private var rowsMemo: (stamp: Int, query: String, rows: [CookieItem])?
    private var tableMemo: (stamp: Int, query: String, order: [KeyPathComparator<CookieItem>], rows: [CookieItem])?
    /// Сколько раз список отбирался и сортировался заново (для проверок).
    private(set) var filterRuns = 0, sortRuns = 0
    @Published var sites: [CookieWorkbench.SiteRecord] = []
    @Published var selection = Set<CookieItem>()
    @Published var siteSelection = Set<String>()
    @Published var query = ""
    /// Сортировка таблицы куки. Пусто — прежний порядок «сайт, имя». Запоминается между запусками.
    @Published var sortOrder: [KeyPathComparator<CookieItem>] = [] {
        didSet { if remembersSort, sortOrder != oldValue { CookieSort.table.remember(sortOrder) } }
    }
    var remembersSort = TableSortMemory.atStart
    @Published var importing = false
    @Published var editing: CookieItem?
    @Published var busy = false
    @Published var message = ""

    /// Отбор поиском. Считается один раз на смену списка или запроса, а не на каждую перерисовку раздела.
    var rows: [CookieItem] {
        if let m = rowsMemo, m.stamp == cookiesStamp, m.query == query { return m.rows }
        let q = query.lowercased()
        if !q.isEmpty { filterRuns += 1 }
        let rows = q.isEmpty ? cookies : cookies.filter { "\($0.domain) \($0.name) \($0.value)".lowercased().contains(q) }
        rowsMemo = (cookiesStamp, query, rows)
        return rows
    }

    /// Строки таблицы в выбранном порядке. Счётчик и «экспорт всех» берут `rows` — им порядок не нужен.
    /// Считается один раз на смену списка, запроса или порядка: выделение строки таблицу заново не сортирует.
    var tableRows: [CookieItem] {
        if let m = tableMemo, m.stamp == cookiesStamp, m.query == query, m.order == sortOrder { return m.rows }
        if !sortOrder.isEmpty { sortRuns += 1 }
        let rows = CookieSort.table.sorted(self.rows, by: sortOrder)
        tableMemo = (cookiesStamp, query, sortOrder, rows)
        return rows
    }

    init() { if remembersSort { sortOrder = CookieSort.table.recalled() } }

    /// Для экспорта и копирования: выбранные куки, а не выбрано ничего — все, что в поиске. Выбранное, но спрятанное
    /// поиском, не уходит: человек его сейчас не видит. Спрятано всё выбранное — пусто (действие скажет об этом).
    var chosen: [CookieItem] { selection.isEmpty ? rows : rows.filter(selection.contains) }

    /// Можно ли отдать эти куки наружу — в буфер, файл или другой профиль. false — причина уже в строке `message`.
    /// Куки входа открывают аккаунт так же, как пароль: если в «Паролях» включена проверка владельца Mac, она нужна и здесь.
    func mayHandOut(_ items: [CookieItem], format: CookieFormat? = nil) async -> Bool {
        guard !items.isEmpty else {
            message = String(localized: "Выбранные куки скрыты поиском — очистите поиск или выберите заново")
            return false
        }
        // В строке Cookie адресов нет: куки разных сайтов при обратном импорте легли бы на один сайт.
        let sites = Set(items.map { CookieSites.site(of: $0.bareDomain) })
        if format == .header, sites.count > 1 {
            message = String(localized: "В строке Cookie нет адресов сайтов, а выбраны куки \(sites.count) сайтов — выберите один сайт или JSON")
            return false
        }
        let revision = profileRevision
        guard current(revision) else { return false }
        if PasswordStore.needsAuthentication, !(await PasswordStore.authenticate(String(localized: "выгрузить куки входа профиля"))) {
            guard current(revision) else { return false }
            message = String(localized: "Нет подтверждения владельца Mac — куки не выгружены")
            return false
        }
        return current(revision)
    }

    var siteRows: [CookieWorkbench.SiteRecord] {
        let q = query.lowercased()
        return q.isEmpty ? sites : sites.filter { $0.name.lowercased().contains(q) }
    }

    func reload() {
        let r = ref
        readings += 1
        let mine = readings
        Task { @MainActor in
            busy = true
            let got = await CookieWorkbench.all(r)
            if let pid = r.profileID { CookieStats.remember(got, profileID: pid) }   // «1 284 куки с 37 сайтов» в карточке профиля
            // Пока читали, профиль сменили: этот ответ — про прежний, показывать его под новым именем нельзя
            // (новое чтение уже идёт и само снимет «занято»).
            guard r == ref, mine == readings else { return }
            cookies = got
            let gotSites = await CookieWorkbench.siteRecords(r)
            guard r == ref, mine == readings else { return }
            sites = gotSites
            selection = selection.intersection(cookies)
            busy = false
        }
    }

    /// Удалить сразу: внизу «Удалено куки: N · Вернуть», и ⌘Z. Значения куки держатся в памяти, только пока можно вернуть.
    func delete(_ items: [CookieItem]) {
        guard !items.isEmpty else { return }
        let r = ref
        Task { @MainActor [weak self] in
            // Удалено то, что удалилось на самом деле: куку, которую сайт успел обновить, старый список не стирает
            // и «Вернуть» прежним значением поверх нового входа не предлагает.
            let items = await CookieWorkbench.delete(items, in: r)
            self?.reload()
            guard !items.isEmpty else {
                self?.message = String(localized: "Куки уже изменились — список обновлён, ничего не удалено")
                return
            }
            let text = items.count == 1 ? String(localized: "Кука «\(items[0].name)» удалена") : String(localized: "Удалено куки: \(items.count)")
            UndoCenter.offer(text, actionName: String(localized: "удаление куки"), holdsSecret: true,
                             restoredMessage: String(localized: "Возвращено куки: \(items.count)"),
                             profiles: Set([r.profileID].compactMap { $0 })) { [weak self] in
                self?.restore(items, into: r)
            }
        }
    }

    /// Вернуть удалённые куки — записью, как при импорте.
    func restore(_ items: [CookieItem], into r: ProfileRef) {
        Task { @MainActor in
            let n = await CookieWorkbench.restore(items, into: r)
            if r == ref {
                reload()
                if n < items.count { message = String(localized: "Возвращено куки: \(n) из \(items.count) — остальные сайт уже записал заново") }
            }
        }
    }

    func transfer(_ items: [CookieItem], to target: UUID) {
        let revision = profileRevision
        Task { @MainActor in
            guard current(revision), await mayHandOut(items), current(revision) else { return }
            let n = await CookieWorkbench.transfer(items, to: .persistent(target))
            guard current(revision) else { return }
            message = String(localized: "Скопировано в «\(BrowserApp.shared.profileName(.persistent(target)))»: \(n)")
        }
    }

    func export(_ items: [CookieItem], format: CookieFormat, toFile: Bool) {
        let revision = profileRevision
        Task { @MainActor in
            guard current(revision), await mayHandOut(items, format: format), current(revision) else { return }
            deliver(items, format: format, toFile: toFile)
        }
    }

    private func deliver(_ items: [CookieItem], format: CookieFormat, toFile: Bool) {
        let text = CookieCodec.encode(items, as: format)
        if toFile {
            let revision = profileRevision
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "cookies-\(DownloadManager.safeName(BrowserApp.shared.profileName(ref))).\(format == .json ? "json" : "txt")"
            guard panel.runModal() == .OK, current(revision), let url = panel.url else { return }
            do {
                try SecureFile.save(Data(text.utf8), to: url)
                Toast.showSaved(String(localized: "Сохранено куки: \(items.count)"), files: [url], in: Toast.controlCenterWindow)
            } catch {
                Toast.showError(String(localized: "Не удалось сохранить куки"), details: ErrorWords.say(error, at: "сохранение куки"), in: Toast.controlCenterWindow)
            }
        } else {
            NSPasteboard.general.putConcealed(text)   // куки входа — как пароль
            message = String(localized: "Скопировано куки: \(items.count)")
        }
    }

    func removeSites(_ names: Set<String>) {
        let r = ref
        let a = NSAlert()
        a.messageText = String(localized: "Удалить данные сайтов: \(names.count)?")
        a.informativeText = String(localized: "Куки, данные и кэш этих сайтов в профиле «\(BrowserApp.shared.profileName(ref))». На сайтах придётся войти заново.")
        a.addButton(withTitle: String(localized: "Удалить")); a.addButton(withTitle: String(localized: "Отмена"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor in
            let left = await CookieWorkbench.removeSites(names, in: r)
            message = left.isEmpty ? String(localized: "Данные удалены") : String(localized: "Не удалось удалить до конца: \(left.joined(separator: ", ")). Закройте страницы этих сайтов и повторите.")
            siteSelection = []
            reload()
        }
    }
}

struct CookiesView: View {
    @ObservedObject var model: CookiesModel
    /// Ширина прошлого показа: с неё начинает новый вход, иначе верх раздела объявляется дважды.
    @MainActor static var lastWords = false
    @State private var words = lastWords

    /// Профиль выбран и существует (не частное окно, не удалён).
    private var hasProfile: Bool { BrowserApp.shared.profiles.isActive(model.ref.profileID) }

    var body: some View {
        let rows = model.tableRows, sites = model.siteRows
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ProfileChooser(selected: model.ref.profileID,
                               detail: hasProfile ? String(localized: "Куки: \(model.cookies.count) · сайтов: \(model.sites.count)") : "") { id in
                    model.ref = .persistent(id)
                }
                Picker("", selection: $model.tab) { Text("Куки").tag(0); Text("Данные сайтов").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .disabled(!hasProfile)
                Spacer(minLength: 8)
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.message).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if model.ref.isPrivate {
                ContentUnavailableView {
                    Label("Частное окно", systemImage: "eye.slash")
                } description: {
                    Text("У частного окна куки не сохраняются: всё стирается, когда окно закрывают. Выберите обычный профиль.")
                }
            } else if !hasProfile {
                ProfileMissingPane(note: "Куки и данные сайтов хранятся отдельно у каждого профиля.") { model.ref = .persistent($0) }
            } else {
                if model.tab == 0 { cookieTable(rows) } else { siteTable(sites) }
                if !model.query.isEmpty { HStack {   // без поиска то же число уже стоит под именем профиля
                    Text(model.tab == 0 ? String(localized: "Куки: \(rows.count)") : String(localized: "Сайтов: \(sites.count)")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding(.horizontal, 12).padding(.vertical, 6) }
            }
        }
        .toolbarWords($words, from: 820)
        .onChange(of: words) { _, now in Self.lastWords = now }
        .paneTop(.cookies, Self.top(model, words: words, hasProfile: hasProfile, hasRows: !rows.isEmpty))
        .sheet(isPresented: $model.importing) { CookieImportSheet(ref: model.ref) { model.importing = false; model.reload() } }
        .sheet(item: $model.editing) { c in CookieEditSheet(original: c, ref: model.ref) { model.editing = nil; model.reload() } }
    }

    /// Что «Куки» кладут в строку окна: импорт, экспорт, копия в другой профиль, «Обновить» и поиск. Создавать здесь нечего.
    static func top(_ model: CookiesModel, words: Bool, hasProfile: Bool, hasRows: Bool) -> PaneTop {
        PaneTop(
            search: .init(Binding(get: { model.query }, set: { model.query = $0 }), prompt: String(localized: "Поиск в куки")),
            items: [
                .button(String(localized: "Импорт"), symbol: "square.and.arrow.down", help: String(localized: "Импорт куки: вставить текст или выбрать файл"),
                        titled: words, enabled: hasProfile) { model.importing = true },
                .menu(String(localized: "Экспорт"), symbol: "square.and.arrow.up", help: String(localized: "Экспорт куки: скопировать или сохранить в файл (выбранные или все)"),
                      titled: words, enabled: !model.cookies.isEmpty && hasProfile) {
                    PaneTop.menu(CookieFormat.allCases.map { f in .item(String(localized: "Скопировать как \(f.title)")) { model.export(model.chosen, format: f, toFile: false) } } + [
                        .separator,
                        .item(String(localized: "Сохранить JSON…")) { model.export(model.chosen, format: .json, toFile: true) },
                        .item(String(localized: "Сохранить cookies.txt…")) { model.export(model.chosen, format: .netscape, toFile: true) },
                    ])
                },
                // Не меню из всех профилей (на тысячах оно строилось секундами): список с поиском по щелчку, только другие профили.
                .button(String(localized: "Скопировать в профиль"), symbol: "doc.on.doc",
                        help: String(localized: "Скопировать выбранные куки (или все) в другой профиль — здесь они останутся"),
                        enabled: hasRows && hasProfile && BrowserApp.shared.profiles.active.count >= 2) {
                    PanePopover.toggle("cookies.copy") { close in
                        ProfileChooserList(selected: nil, excluded: model.ref.profileID) { id in
                            close()
                            guard ProfileRef.persistent(id) != model.ref else { return }
                            model.transfer(model.chosen, to: id)
                        }
                    }
                },
                .button(String(localized: "Обновить"), symbol: "arrow.clockwise", help: String(localized: "Обновить список"), enabled: hasProfile) { model.reload() },
            ])
    }

    @ViewBuilder private func cookieTable(_ rows: [CookieItem]) -> some View {
        if rows.isEmpty, !model.busy {
            if model.query.isEmpty {
                ContentUnavailableView {
                    Label("Куки нет", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Откройте сайты в этом профиле или импортируйте куки: текстом или из файла.")
                } actions: {
                    Button("Импорт куки…") { model.importing = true }.buttonStyle(.borderedProminent)
                }
                .frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView.search(text: model.query).frame(maxHeight: .infinity)
            }
        } else {
            PieceTable(rows: rows, columns: CookieColumns.cookies, rowHeight: CookieColumns.rowHeight, label: String(localized: "Куки"),
                       sort: CookieSort.table, order: $model.sortOrder, selection: $model.selection,
                       primary: { model.editing = $0 }, delete: model.delete, keep: "cookies", scope: "\(model.ref)") { items in
                if items.count == 1 { Button("Изменить…") { model.editing = items[0] } }
                Button("Скопировать как JSON") { model.export(items, format: .json, toFile: false) }
                Divider()
                Button("Удалить", role: .destructive) { model.delete(items) }
            }
        }
    }

    @ViewBuilder private func siteTable(_ rows: [CookieWorkbench.SiteRecord]) -> some View {
        if rows.isEmpty, !model.busy {
            Group {
                if model.query.isEmpty {
                    ContentUnavailableView {
                        Label("Данных сайтов нет", systemImage: "externaldrive")
                    } description: {
                        Text("Здесь появятся сайты, которые что-то сохранили в профиле: куки, данные, кэш.")
                    } actions: {
                        if let pid = model.ref.profileID { OpenProfileButton(profile: pid) }
                    }
                } else {
                    ContentUnavailableView.search(text: model.query)
                }
            }.frame(maxHeight: .infinity)
        } else {
            PieceTable(rows: rows, columns: CookieColumns.sites, rowHeight: CookieColumns.rowHeight, label: String(localized: "Данные сайтов"),
                       selection: $model.siteSelection, delete: { model.removeSites(Set($0)) }, keep: "cookies.sites", scope: "\(model.ref)") { names in
                Button("Удалить данные", role: .destructive) { model.removeSites(Set(names)) }
            }
        }
    }
}

extension CookieItem {
    /// Ключ сортировки столбца «Истекает». Куки «с сеансом» срока не имеют — они в конце при любом направлении
    /// (`CookieSort`), само значение ключа для них роли не играет.
    var expiresSortKey: Date { expires ?? .distantFuture }
}

/// Порядок строк таблицы куки и память о нём (только показ).
@MainActor
enum CookieSort {
    static let table = TableSort<CookieItem>(settingKey: "cookies.view.sort", columns: [
        .text("site", \.bareDomain),
        .text("name", \.name),
        .text("value", \.value),
        .value("expires", \.expiresSortKey, isEmpty: { $0.expires == nil }),
    ])
}

/// Столбцы таблиц «Куки» и «Данные сайтов».
@MainActor
enum CookieColumns {
    static let rowHeight: CGFloat = 24

    static let cookies: [PieceColumn<CookieItem>] = [
        .init(id: "site", title: String(localized: "Сайт"), min: 100, ideal: 150) { .text($0.domain) },
        .init(id: "name", title: String(localized: "Имя"), min: 80, ideal: 120) { .text($0.name, GridPaint.medium) },
        .init(id: "value", title: String(localized: "Значение"), min: 140, ideal: 240) {
            PieceFill(lines: [[.text($0.value, GridPaint.mono, style: GridPaint.middle)]])
        },
        .init(id: "expires", title: String(localized: "Истекает"), min: 125, ideal: 130) {
            .text($0.expires?.formatted(date: .numeric, time: .shortened) ?? String(localized: "с сеансом"), nil, .secondary)
        },
        .init(id: "flags", title: String(localized: "Флаги"), min: CookieFlags.columnMin, ideal: CookieFlags.columnMin) { c in
            let flags = CookieFlags.of(c)
            var fill = PieceFill.text(flags.map(\.title).joined(separator: ", "), GridPaint.caption, .secondary)
            if !flags.isEmpty { fill.tip = { flags.map(\.help).joined(separator: "\n") } }
            return fill
        },
    ]

    static let sites: [PieceColumn<CookieWorkbench.SiteRecord>] = [
        .init(id: "site", title: String(localized: "Сайт"), min: 160, ideal: 260) { .text($0.name) },
        .init(id: "types", title: String(localized: "Что хранится"), min: ProfileGridColumn.defaultMin, ideal: 100) {
            .text(Set($0.types.map(CookieWorkbench.typeTitle)).sorted().joined(separator: ", "), nil, .secondary)
        },
    ]
}

/// Флаги куки по-русски, с подсказками (Secure, HttpOnly, SameSite).
enum CookieFlags {
    struct Flag { let title: String; let help: String }
    /// Столбец «Флаги» не уже: три коротких слова («HTTPS, без скриптов, все сайты») видны целиком и в окне 980.
    static let columnMin: CGFloat = 170
    static func of(_ c: CookieItem) -> [Flag] {
        var out: [Flag] = []
        if c.secure { out.append(Flag(title: String(localized: "HTTPS"), help: String(localized: "Secure: браузер отправляет куку только по защищённому соединению"))) }
        if c.httpOnly { out.append(Flag(title: String(localized: "без скриптов"), help: String(localized: "HttpOnly: скрипты страницы не видят эту куку"))) }
        switch c.sameSite.lowercased() {
        case "strict": out.append(Flag(title: String(localized: "свой сайт"), help: String(localized: "SameSite=Strict: не отправляется при переходе с других сайтов")))
        case "lax": out.append(Flag(title: String(localized: "свой и ссылки"), help: String(localized: "SameSite=Lax: отправляется своему сайту и при переходе по ссылке")))
        case "none": out.append(Flag(title: String(localized: "все сайты"), help: String(localized: "SameSite=None: отправляется и во встроенных чужих страницах")))
        default: break
        }
        return out
    }
}

struct CookieImportSheet: View {
    let ref: ProfileRef
    let done: () -> Void
    @State private var text = ""
    @State private var format: CookieFormat?
    @State private var domain = ""
    @State private var preview = CookieImportPreview.empty
    @State private var working = false
    /// Идущая запись: «Отмена» её останавливает, и закрыть чужой (следующий) лист она уже не может.
    @State private var job: Task<Void, Never>?
    /// Сайт, который Kaban сам вписал в поле «Сайт» по именам куки (пусто — поле заполнял человек).
    @State private var guessedDomain = ""

    var body: some View {
        let detected = CookieCodec.detect(text)
        let effective = format ?? detected
        VStack(alignment: .leading, spacing: 10) {
            Text("Импорт куки в «\(BrowserApp.shared.profileName(ref))»").sheetTitle()
            TextEditor(text: $text).font(.system(.callout, design: .monospaced)).frame(minHeight: 190)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            HStack {
                Picker("Формат", selection: $format) {
                    Text("Сам определить\(detected.map { " (\($0.title))" } ?? "")").tag(CookieFormat?.none)
                    ForEach(CookieFormat.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.frame(width: 340)
                if effective == .header || effective == .setCookie {
                    TextField("Сайт, например example.com", text: $domain)
                }
            }
            if !guessedDomain.isEmpty, domain == guessedDomain {
                Label(CookieSiteGuess.guessedNote, systemImage: "questionmark.circle").font(.caption).foregroundStyle(.orange)
            }
            CookiePreviewLine(preview: preview)
            HStack {
                Button("Из файла…") {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.json, .plainText, .data]
                    if p.runModal() == .OK, let u = p.url, let s = try? String(contentsOf: u, encoding: .utf8) { text = s }
                }
                Spacer()
                Button("Отмена") { job?.cancel(); done() }.keyboardShortcut(.cancelAction)
                Button("Импортировать") { run() }.keyboardShortcut(.defaultAction).disabled(!canImport || working)
            }
        }
        .padding().frame(width: 680, height: 470)
        .onChange(of: text) { _, _ in guessSite(); refresh() }
        .onChange(of: format) { _, _ in guessSite(); refresh() }
        .onChange(of: domain) { _, _ in refresh() }
    }

    /// Сайт строки Cookie, узнанный по именам куки, вписывается в поле «Сайт»: его видно и можно поправить до записи.
    /// То, что человек ввёл сам, не трогаем.
    private func guessSite() {
        guard domain.isEmpty || domain == guessedDomain else { return }
        guessedDomain = CookieSiteGuess.headerSite(text, format: format) ?? ""
        if domain != guessedDomain { domain = guessedDomain }
    }

    /// Итог виден до записи: сколько годных, для каких сайтов, до какого числа — или почему это не куки.
    private func refresh() { preview = CookieImportPreview.make(text, format: format, domain: domain) }

    /// Записывать есть что: хотя бы одна кука с невышедшим сроком (просроченные WebKit не примет).
    private var canImport: Bool { if case .summary(let s, _) = preview { return s.usable > 0 }; return false }

    private func run() {
        guard let items = try? CookieCodec.decode(text, format: format, domain: domain.isEmpty ? nil : domain) else { refresh(); return }
        guard !working else { return }
        working = true
        let unknown = CookieCodec.expiryUnknown(text, format: format)
        let asked = CookieSummary(items, expiryUnknown: unknown)
        let ref = ref
        job = Task { @MainActor in
            var kept = await CookieWorkbench.writeKept(items, into: ref)
            let stopped = Task.isCancelled
            // Просроченные из текста остаются в сводке: «просрочено 3» — тоже правда об этом импорте.
            if !unknown { let now = Date(); kept += items.filter { ($0.expires ?? .distantFuture) <= now } }
            // Сообщение — только в окно того же профиля: пока шла запись, человек мог выбрать другой.
            if CookiesWindow.model.ref == ref {
                CookiesWindow.model.message = CookieImportReport.line(asked, kept: CookieSummary(kept, expiryUnknown: unknown), stopped: stopped)
            }
            // Лист уже закрыт «Отменой»: повторный `done` закрыл бы следующий лист импорта.
            if stopped { if CookiesWindow.model.ref == ref { CookiesWindow.model.reload() } } else { done() }
        }
    }
}

/// Строка под полем куки: итог («34 куки · facebook.com · вход жив до …»), просьба указать сайт или «Это не куки» с примерами.
struct CookiePreviewLine: View {
    let preview: CookieImportPreview

    var body: some View {
        switch preview {
        case .empty:
            Text("Вставьте куки: JSON, Netscape (cookies.txt), строку Cookie, строки Set-Cookie или любой из них в Base64.")
                .font(.caption).foregroundStyle(.secondary)
        case .summary(let s, _):
            Label(s.line(), systemImage: s.looksAlive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(s.looksAlive ? Color.primary : Color.orange)
                .lineLimit(2).textSelection(.enabled)
        case .needsSite:
            Label(String(localized: "Для строки Cookie укажите сайт"), systemImage: "questionmark.circle").font(.callout).foregroundStyle(.orange)
        case .notCookies:
            VStack(alignment: .leading, spacing: 3) {
                Label(String(localized: "Это не куки"), systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                Text("Подойдёт любой из видов:").font(.caption).foregroundStyle(.secondary)
                ForEach(CookieExamples.all) { e in
                    Text(verbatim: "\(e.title): \(e.sample)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }
}

/// Строка итога после записи куки в профиль.
enum CookieImportReport {
    /// «34 куки · facebook.com · вход жив до 12.03.2027 · просрочено 3»; не всё легло — «· не принято 2».
    static func line(_ summary: CookieSummary, written: Int) -> String {
        guard written > 0 else {
            return summary.usable == 0 ? summary.line() : String(localized: "Куки не записаны: профиль их не принял")
        }
        var text = String(localized: "Добавлено: \(summary.line(count: written))")
        if written < summary.usable { text += " · " + String(localized: "не принято \(summary.usable - written)") }
        return text
    }

    /// То же, но слова о сайтах и о входе — по тем куки, что легли в профиль, а не по тем, что были в тексте:
    /// отвергнутая кука входа не должна давать «вход жив до…». `stopped` — запись остановили «Отменой».
    static func line(_ asked: CookieSummary, kept: CookieSummary, stopped: Bool = false) -> String {
        if stopped { return String(localized: "Импорт остановлен, записано куки: \(kept.usable)") }
        guard kept.usable > 0 else { return line(asked, written: 0) }
        var text = String(localized: "Добавлено: \(kept.line(count: kept.usable))")
        if kept.usable < asked.usable { text += " · " + String(localized: "не принято \(asked.usable - kept.usable)") }
        return text
    }
}

struct CookieEditSheet: View {
    let original: CookieItem
    let ref: ProfileRef
    let done: () -> Void
    @State private var c: CookieItem
    @State private var hasExpiry: Bool
    @State private var saving = false

    init(original: CookieItem, ref: ProfileRef, done: @escaping () -> Void) {
        self.original = original; self.ref = ref; self.done = done
        _c = State(initialValue: original)
        _hasExpiry = State(initialValue: original.expires != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Изменить куку").sheetTitle().frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 20)
            Form {
                TextField("Имя", text: $c.name)
                TextField("Значение", text: $c.value, axis: .vertical).lineLimit(2...6).font(.system(.body, design: .monospaced))
                TextField("Сайт (с точкой — и поддомены)", text: $c.domain)
                TextField("Путь", text: $c.path)
                Toggle("Срок действия", isOn: $hasExpiry)
                if hasExpiry {
                    DatePicker("Истекает", selection: Binding(get: { c.expires ?? Date().addingTimeInterval(30 * 86400) }, set: { c.expires = $0 }))
                }
                Toggle("Только по HTTPS (Secure)", isOn: $c.secure)
                Toggle("Недоступна скриптам (HttpOnly)", isOn: $c.httpOnly)
                Picker("SameSite", selection: $c.sameSite) { Text("Не задано").tag(""); Text("Lax").tag("lax"); Text("Strict").tag("strict"); Text("None").tag("none") }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    if !hasExpiry { c.expires = nil }
                    let new = c
                    saving = true
                    Task { @MainActor in
                        let outcome = await CookieWorkbench.edit(original, with: new, in: ref)
                        saving = false
                        if outcome == .done { return done() }
                        let a = NSAlert()
                        if outcome == .taken {
                            a.messageText = String(localized: "Такая кука у этого сайта уже есть")
                            a.informativeText = String(localized: "Кука с таким именем, сайтом и путём уже записана — сохранение стёрло бы её. Измените или удалите её саму. Обе куки оставлены как были.")
                        } else {
                            a.messageText = String(localized: "Куку с такими данными сайт не примет"); a.informativeText = String(localized: "Проверьте сайт, путь и срок. Старая кука оставлена.")
                        }
                        a.runModal()
                    }
                }.keyboardShortcut(.defaultAction).disabled(c.name.isEmpty || c.domain.isEmpty || saving)
            }.padding()
        }.frame(width: 520, height: 540)
    }
}
