// Раздел «Пароли» пульта: список входов, поиск, показать, скопировать, удалить.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PasswordsModel: ObservableObject {
    @Published var profileID: UUID? { didSet { allProfiles = false; reload() } }
    /// Человек сам выбрал «Все профили»: раздел не подставляет профиль, с которым работают.
    private(set) var allProfiles = false
    @Published var items: [LoginItem] = [] { didSet { itemsStamp += 1 } }
    /// Растёт при каждой смене списка: по нему готовые строки таблицы (`filtered`, `groups`) узнают, что устарели.
    private var itemsStamp = 0
    private var filteredMemo: (stamp: Int, query: String, rows: [LoginItem])?
    private var groupsMemo: (stamp: Int, query: String, order: [KeyPathComparator<LoginItem>], groups: PasswordGroups)?
    /// Сколько раз список отбирался и раскладывался по группам заново (для проверок).
    private(set) var filterRuns = 0, groupRuns = 0
    @Published var query = "" {
        didSet {
            if !hasProfile, isSearching != Self.isSearch(oldValue) { reload() }
            if query != oldValue { hideFilteredOut() }
        }
    }
    @Published var selection = Set<UUID>()
    /// Сортировка таблицы паролей. Пусто — прежний порядок «сайт, имя». Запоминается между запусками.
    @Published var sortOrder: [KeyPathComparator<LoginItem>] = [] {
        didSet { if remembersSort, sortOrder != oldValue { PasswordSort.table.remember(sortOrder) } }
    }
    var remembersSort = TableSortMemory.atStart
    /// Показанные пароли. Спрятали все разом (ушли из раздела, закрыли пульт, сменили профиль) — прячутся и коды.
    @Published var revealed: [UUID: String] = [:] { didSet { if revealed.isEmpty, !keepingCodes { codes = [:]; backups = [:] } } }
    /// Ключи кодов входа, открытые после Touch ID: по ним ячейка каждую секунду считает действующий код.
    @Published var codes: [UUID: OneTimeCode] = [:]
    /// Запасные коды, показанные в полосе данных аккаунта.
    @Published var backups: [UUID: BackupCodes] = [:]
    /// Запись, чьи данные аккаунта правят в листе.
    @Published var editing: AccountEditing?
    private var keepingCodes = false
    private var lockWatch: NSObjectProtocol?
    init(profileID: UUID?) {
        self.profileID = profileID
        if remembersSort { sortOrder = PasswordSort.table.recalled() }
        reload()
        // Kaban заперли — показанные пароли, коды и запасные коды прячутся: после отпирания их на экране нет
        // (приём из Kaban Desk; раньше окна прятались, а показанное оставалось показанным).
        lockWatch = NotificationCenter.watch(.kabanLockChanged) { [weak self] in
            if KabanLock.shared.isLocked { self?.hideShownSecrets() }
        }
    }

    /// Спрятать всё показанное: пароли, коды входа, запасные коды.
    func hideShownSecrets() {
        revealed = [:]
        codes = [:]
        backups = [:]
        editing = nil   // лист «Данные аккаунта» показывает запасные коды открытым текстом
    }

    /// Поиск убрал запись из таблицы — её показанные пароль, код входа и запасные коды прячутся: того, чего нет в выдаче,
    /// на экране не остаётся. Показанное у записей, что остались в выдаче, не трогаем.
    private func hideFilteredOut() {
        guard !(revealed.isEmpty && codes.isEmpty && backups.isEmpty) else { return }
        let shown = Set(filtered.map(\.id))
        if codes.keys.contains(where: { !shown.contains($0) }) { codes = codes.filter { shown.contains($0.key) } }
        if backups.keys.contains(where: { !shown.contains($0) }) { backups = backups.filter { shown.contains($0.key) } }
        if revealed.keys.contains(where: { !shown.contains($0) }) { revealedKeepingCodes(revealed.filter { shown.contains($0.key) }) }
    }

    /// Сменить набор показанных паролей, не пряча показанные коды (человек скрыл один пароль — коды остаются).
    func revealedKeepingCodes(_ shown: [UUID: String]) {
        keepingCodes = true
        revealed = shown
        keepingCodes = false
    }

    func reload() {
        revealed = [:]
        let store = BrowserApp.shared.passwords
        items = hasProfile ? profileID.map(store.all) ?? [] : isSearching ? store.everywhere() : []
    }

    private static func isSearch(_ q: String) -> Bool { !q.trimmingCharacters(in: .whitespaces).isEmpty }
    var isSearching: Bool { Self.isSearch(query) }

    /// «Все профили»: список пуст, пока не ищут, — тысячи чужих друг другу входов разом ни к чему.
    func showAllProfiles() {
        selection = []
        profileID = nil
        allProfiles = true
    }

    /// Профиль выбран и существует. Без него раздел показывает выбор, а не берёт первый попавшийся профиль.
    var hasProfile: Bool { BrowserApp.shared.profiles.isActive(profileID) }
    /// Профиль, названный на экране. Архивный в выборе не показан (там «Все профили») — команды раздела его не трогают.
    var shownProfile: UUID? { hasProfile ? profileID : nil }

    /// Отбор поиском. Считается один раз на смену списка или запроса: раздел спрашивает его несколько раз за перерисовку.
    var filtered: [LoginItem] {
        if let m = filteredMemo, m.stamp == itemsStamp, m.query == query { return m.rows }
        filterRuns += 1
        let rows = Self.filter(items, query: query)
        filteredMemo = (itemsStamp, query, rows)
        return rows
    }

    /// Пароли сайтов и отдельно — скрытые строки бывших «Аккаунтов» профиля (то, что сейчас в поиске).
    /// Выбранная сортировка действует внутри каждой группы: скрытые строки остаются отдельной группой в конце.
    /// Выделенные записи, которые человек видит: спрятанное поиском удалять нельзя.
    var shownSelection: [UUID] { selection.isEmpty ? [] : filtered.map(\.id).filter(selection.contains) }

    /// Считается один раз на смену списка, запроса или порядка: выделение строки таблицу заново не сортирует.
    var groups: PasswordGroups {
        if let m = groupsMemo, m.stamp == itemsStamp, m.query == query, m.order == sortOrder { return m.groups }
        groupRuns += 1
        var g = Self.groups(filtered)
        if !sortOrder.isEmpty {
            g.sites = PasswordSort.table.sorted(g.sites, by: sortOrder)
            g.hidden = PasswordSort.table.sorted(g.hidden, by: sortOrder)
        }
        groupsMemo = (itemsStamp, query, sortOrder, g)
        return g
    }

    /// Раздел открыли: доделать перенос скрытых строк из Связки ключей (повтор безвреден — сделанное не повторяется)
    /// и показать то, что переехало.
    func opened() {
        LegacyAccountsMigration.runSecrets()
        BrowserApp.shared.passwords.restoreAccountMarks()
        BrowserApp.shared.passwords.finishCleanup()
        reload()
    }
}

extension LoginItem {
    /// Ключи сортировки таблицы: «Последний раз» — как показано в ячейке (не входили — дата сохранения);
    /// «Код входа» — записи с кодом раньше записей без него.
    var usedSortKey: Date { lastUsed ?? createdAt }
    var codeSortKey: Int { hasCode ? 0 : 1 }
}

/// Порядок строк таблицы паролей и память о нём (только показ). Столбец «Пароль» не сортируется: пароли скрыты.
@MainActor
enum PasswordSort {
    static let table = TableSort<LoginItem>(settingKey: "passwords.view.sort", columns: [
        .text("site", \.host),
        .text("name", \.username, emptyLast: true),
        .value("code", \.codeSortKey),
        .value("used", \.usedSortKey),
    ])
}

/// Список паролей профиля в двух группах: сайты и скрытые строки (записи с «сайтом» `PasswordStore.notesHost`).
struct PasswordGroups: Equatable {
    var sites: [LoginItem] = []
    var hidden: [LoginItem] = []

    /// Заголовки в таблице: место строки → слова. Скрытых строк нет — список без заголовков.
    @MainActor var titles: [Int: String] {
        if hidden.isEmpty { return [:] }
        return sites.isEmpty ? [0: PasswordsModel.hiddenGroupTitle] : [0: String(localized: "Сайты"), sites.count + 1: PasswordsModel.hiddenGroupTitle]
    }
}

extension PasswordsModel {
    static var hiddenGroupTitle: String { String(localized: "Скрытые строки (из аккаунтов профиля)") }

    static func isHiddenNote(_ l: LoginItem) -> Bool { l.host == PasswordStore.notesHost }

    /// Что показать в столбце «Сайт»: у скрытой строки сайта нет — служебный адрес человеку не показываем.
    static func siteLabel(_ l: LoginItem) -> String {
        isHiddenNote(l) ? String(localized: "Скрытая строка") : l.host
    }

    /// Как назвать запись в подтверждении Touch ID и в плашке: сайт, а у скрытой строки — её имя.
    static func subject(_ l: LoginItem) -> String {
        isHiddenNote(l) ? String(localized: "строки «\(l.username)»") : l.host
    }

    /// Поиск: по сайту, имени, почте, телефону и заметке записи; у скрытых строк — только по имени (служебный адрес
    /// в поиске не участвует). Пароль, ключ кодов входа и запасные коды в поиске не участвуют: они в Связке ключей.
    static func filter(_ items: [LoginItem], query: String) -> [LoginItem] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { l in
            if l.username.lowercased().contains(q) { return true }
            guard !isHiddenNote(l) else { return false }
            return l.host.contains(q) || l.email.lowercased().contains(q) || l.phone.lowercased().contains(q) || l.note.lowercased().contains(q)
        }
    }

    /// Запись, чьи данные аккаунта показать под таблицей: выбрана ровно одна, и это вход сайта, а не скрытая строка.
    /// Ищется среди того, что сейчас в таблице: запись, спрятанная поиском, свою полосу данных не показывает.
    var detailItem: LoginItem? {
        guard selection.count == 1, let id = selection.first, let l = filtered.first(where: { $0.id == id }), !Self.isHiddenNote(l) else { return nil }
        return l
    }

    /// Сайты — в прежнем порядке, скрытые строки — отдельной группой в конце, по имени.
    static func groups(_ items: [LoginItem]) -> PasswordGroups {
        PasswordGroups(sites: items.filter { !isHiddenNote($0) },
                       hidden: items.filter(isHiddenNote).sorted { $0.username.localizedStandardCompare($1.username) == .orderedAscending })
    }
}

struct PasswordsView: View {
    @ObservedObject var model: PasswordsModel
    @State private var adding = false
    /// Настройки паролей живут здесь, в меню «Ещё» (а не в общих настройках): их ищут там, где пароли.
    @State private var touchID = BrowserApp.shared.settings.passwordsTouchID
    @State private var offerSave = BrowserApp.shared.settings.offerSavePasswords

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ProfileChooser(selected: model.profileID,
                               detail: model.hasProfile ? String(localized: "Паролей: \(model.items.count)") : "", onAll: model.showAllProfiles) { id in
                    model.selection = []
                    model.profileID = id
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if !model.hasProfile, !model.isSearching {
                ProfileMissingPane(note: "Пароли хранятся отдельно у каждого профиля. Не помните, в каком вход, — найдите по сайту или имени: поиск идёт по всем профилям.") { model.profileID = $0 }
            } else if model.filtered.isEmpty {
                Group {
                    if model.query.isEmpty {
                        ContentUnavailableView {
                            Label("Паролей нет", systemImage: "key")
                        } description: {
                            Text("Kaban предложит сохранить пароль, когда вы войдёте на сайт в этом профиле.")
                        } actions: {
                            Button("Добавить пароль…") { adding = true }.buttonStyle(.borderedProminent)
                        }
                    } else if model.hasProfile {
                        ContentUnavailableView {
                            Label("В этом профиле не нашлось", systemImage: "magnifyingglass")
                        } actions: {
                            Button("Искать во всех профилях") { model.showAllProfiles() }.buttonStyle(.borderedProminent)
                        }
                    } else {
                        ContentUnavailableView.search(text: model.query)
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                table(model.groups).id(model.hasProfile)   // столбцы у одного профиля и у всех разные
            }
            if let detail = model.detailItem {
                Divider()
                AccountDetailBar(model: model, item: detail)
            }
            Divider()
            Text("Пароли лежат в Связке ключей macOS отдельно для каждого профиля.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .paneTop(.passwords, Self.top(model, touchID: $touchID, offerSave: $offerSave, add: { adding = true }, importCSV: { importCSV() }))
        .sheet(isPresented: $adding) { AddLoginSheet(profileID: model.profileID) { adding = false; model.reload() } }
        .sheet(item: $model.editing) { e in
            AccountEditSheet(item: e.item, fields: e.fields, save: { model.saveAccount(e.item, $0) }, cancel: { model.editing = nil })
        }
        .onChange(of: touchID) { _, v in
            // Выключение — только с подтверждением владельца Mac; отказ возвращает выключатель на место.
            Task { @MainActor in if !(await PasswordStore.setTouchIDRequired(v)) { touchID = BrowserApp.shared.settings.passwordsTouchID } }
        }
        .onChange(of: offerSave) { _, v in BrowserApp.shared.settings.offerSavePasswords = v }
        .onAppear { model.opened() }
    }

    /// Что «Пароли» кладут в строку окна: импорт, удаление, «…» с настройками паролей, «+ Пароль» и поиск.
    static func top(_ model: PasswordsModel, touchID: Binding<Bool>, offerSave: Binding<Bool>,
                    add: @escaping @MainActor () -> Void, importCSV: @escaping @MainActor () -> Void) -> PaneTop {
        PaneTop(
            search: .init(Binding(get: { model.query }, set: { model.query = $0 }), prompt: String(localized: "Сайт или имя")),
            create: .button(String(localized: "Пароль"), help: String(localized: "Добавить пароль вручную"), enabled: model.hasProfile, action: add),
            items: [
                .button(String(localized: "Импорт из CSV"), symbol: "square.and.arrow.down",
                        help: String(localized: "Импорт паролей из CSV: Safari, Chrome, Firefox, 1Password, Bitwarden"), enabled: model.hasProfile, action: importCSV),
                .button(String(localized: "Удалить"), symbol: "trash", help: String(localized: "Удалить выбранные пароли (можно вернуть)"),
                        enabled: !model.shownSelection.isEmpty) { model.delete(model.shownSelection) },
                .more(help: String(localized: "Ещё")) {
                    let pid = model.shownProfile, store = BrowserApp.shared.passwords
                    return PaneTop.menu([
                        .item(String(localized: "Спрашивать Touch ID перед показом и вставкой пароля"), on: touchID.wrappedValue) { touchID.wrappedValue.toggle() },
                        .item(String(localized: "Предлагать сохранить пароль после входа"), on: offerSave.wrappedValue) { offerSave.wrappedValue.toggle() },
                        .separator,
                        .item(String(localized: "Забыть исключения «Никогда для этого сайта»"), enabled: pid.map { !store.neverSaveHosts($0).isEmpty } ?? false) {
                            if let pid { store.forgetNeverSave(pid) }
                        },
                    ])
                },
            ])
    }

    /// Показан код входа — таблица раз в секунду обновляет код и отсчёт.
    private func table(_ g: PasswordGroups) -> some View {
        TimelineView(.animation(minimumInterval: 1, paused: model.codes.isEmpty)) { _ in
            PieceTable(rows: g.sites + g.hidden, titles: g.titles, columns: columns, rowHeight: 24, label: String(localized: "Пароли"),
                       sort: PasswordSort.table, order: $model.sortOrder, selection: $model.selection, delete: model.delete,
                       keep: model.hasProfile ? "passwords" : "passwords.all", scope: model.profileID?.uuidString ?? "") { ids in
                // Пункты одной записи — только когда выделена одна: при нескольких непонятно, чей пароль уйдёт в буфер.
                if ids.count == 1, let l = model.items.first(where: { $0.id == ids[0] }) {
                    Button("Скопировать имя") { put(l.username) }
                    Button("Скопировать пароль") { copy(l) }
                    if !PasswordsModel.isHiddenNote(l) {
                        if l.hasCode {
                            Button("Скопировать код входа") { Task { @MainActor in await model.copyCode(l) } }
                            Button("Скопировать ключ кодов входа") { Task { @MainActor in await model.copyCodeKey(l) } }
                        }
                        Button("Данные аккаунта…") { model.selection = [l.id]; model.edit(l) }
                    }
                }
                if !model.hasProfile, let owner = model.items.first(where: { $0.id == ids.first })?.profileID, ids.count == 1 {
                    Button("Открыть профиль") { OpenProfileButton.open(owner) }
                }
                Divider()
                Button("Удалить", role: .destructive) { model.delete(ids) }
            }
        }
    }

    private var columns: [PieceColumn<LoginItem>] {
        let profiles = BrowserApp.shared.profiles
        let owner = PieceColumn<LoginItem>(id: "profile", title: String(localized: "Профиль"), min: 120, ideal: 170) { l in
            .text(profiles.profile(l.profileID).map { "\($0.icon) \($0.name)" } ?? "")
        }
        return (model.hasProfile ? [] : [owner]) + [
            .init(id: "site", title: String(localized: "Сайт"), min: ProfileGridColumn.defaultMin, ideal: 200) {
                .text(PasswordsModel.siteLabel($0), nil, PasswordsModel.isHiddenNote($0) ? .secondary : .primary)
            },
            .init(id: "name", title: String(localized: "Имя"), min: ProfileGridColumn.defaultMin, ideal: 200) { PieceFill(selectable: $0.username.isEmpty ? "—" : $0.username) },
            .init(id: "password", title: String(localized: "Пароль"), min: ProfileGridColumn.defaultMin, ideal: 200) { l in
                PasswordCells.password(model.revealed[l.id], reveal: { toggleReveal(l) }, copy: { copy(l) })
            },
            .init(id: "code", title: String(localized: "Код входа"), min: ProfileGridColumn.defaultMin, ideal: 200) { l in
                l.hasCode ? PasswordCells.code(model.codes[l.id], reveal: { model.toggleCode(l) }, copy: { Task { @MainActor in await model.copyCode(l) } })
                          : .text("—", nil, .tertiary)
            },
            .init(id: "used", title: String(localized: "Последний раз"), min: 120, ideal: 120, max: 120) {
                .text(($0.lastUsed ?? $0.createdAt).formatted(date: .abbreviated, time: .omitted), nil, .secondary)
            },
        ]
    }

    private func put(_ s: String, secret: Bool = false) {
        if secret { AccountClipboard.copyHidden(s) } else { AccountClipboard.copyPlain(s) }
    }

    private func toggleReveal(_ l: LoginItem) {
        if model.revealed[l.id] != nil {
            var shown = model.revealed
            shown[l.id] = nil
            model.revealedKeepingCodes(shown)
            return
        }
        Task { @MainActor in
            guard await PasswordStore.authenticate(String(localized: "показать пароль для \(PasswordsModel.subject(l))")) else { return }
            guard model.stillShowing(l) else { return }
            guard let p = BrowserApp.shared.passwords.password(l) else { return unreadable() }
            model.revealed[l.id] = p
        }
    }

    /// Связка ключей пароль не отдала: сказать об этом, а не показывать пустую строку.
    private func unreadable() {
        Toast.show(verbatim: String(localized: "Связка ключей не отдала пароль. Попробуйте ещё раз."), in: Toast.controlCenterWindow, isError: true)
    }

    private func copy(_ l: LoginItem) {
        Task { @MainActor in
            if await PasswordStore.authenticate(String(localized: "скопировать пароль для \(PasswordsModel.subject(l))")) {
                // Пока висел Touch ID, Kaban могли запереть или сменить раздел: в буфер пароль уже не идёт.
                guard !KabanLock.shared.isLocked, model.stillShowing(l) else { return }
                guard let p = BrowserApp.shared.passwords.password(l) else { return unreadable() }
                put(p, secret: true)
                Toast.show("Пароль скопирован", in: Toast.controlCenterWindow)
            }
        }
    }

    private func importCSV() {
        guard let pid = model.profileID else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Файл из русского Excel бывает в Windows-1251 или UTF-16: читаем так же, как таблицу профилей.
        guard let text = (try? Data(contentsOf: url)).flatMap(CsvCodec.text(from:)) else { return }
        let r = BrowserApp.shared.passwords.importCSV(text, into: pid)
        model.reload()
        PasswordsModel.showImportResult(r, file: url)
    }
}

extension PasswordsModel {
    /// Удалить сразу: «Удалено паролей: N · Вернуть» и ⌘Z. Пароли для возврата держатся в памяти,
    /// только пока можно вернуть (`UndoCenter.secretLifetime`), и при возврате снова ложатся в Связку ключей.
    func delete(_ ids: [UUID]) {
        let store = BrowserApp.shared.passwords
        let wanted = Set(ids)
        let list = items.filter { wanted.contains($0.id) }
        guard !list.isEmpty else { return }
        store.finishCleanup()
        // Удаляется только то, что потом можно вернуть целиком и что база действительно удалила (`deleteReturnable`).
        let saved = store.deleteReturnable(list)
        selection.subtract(saved.map(\.0.id))
        reload()
        let kept = list.count - saved.count
        guard !saved.isEmpty else {
            Toast.show(verbatim: Self.notDeletedText(kept), in: Toast.controlCenterWindow, isError: true)
            return
        }
        var text = saved.count == 1 ? String(localized: "Пароль для \(Self.subject(saved[0].0)) удалён") : String(localized: "Удалено паролей: \(saved.count)")
        if kept > 0 { text += " · " + Self.notDeletedText(kept) }
        offerRestore(text, saved)
    }

    /// Сколько входов осталось на месте: Связка ключей не отдала их пароль или коды, либо база не удалила строку.
    static func notDeletedText(_ n: Int) -> String {
        String(localized: "Не удалено: \(n). Связка ключей или база Kaban сейчас недоступны — попробуйте ещё раз")
    }

    /// «Вернуть» удалённые пароли. Что Связка ключей не приняла — не «Возвращено»: плашка говорит, сколько вернулось,
    /// и предлагает «Вернуть» остальное ещё раз (их скрытое не выбрасывается после первой неудачи).
    private func offerRestore(_ text: String, _ saved: [(LoginItem, LoginSecrets)]) {
        UndoCenter.offerReporting(text, actionName: String(localized: "удаление паролей"), holdsSecret: true,
                                  profiles: Set(saved.map(\.0.profileID))) { [weak self] in
            let store = BrowserApp.shared.passwords
            var failed: [(LoginItem, LoginSecrets)] = []
            store.batch { failed = saved.filter { !store.restore($0.0, secrets: $0.1) } }
            self?.reload()
            self?.selection = Set(saved.map(\.0.id))
            guard !failed.isEmpty else { return .restored }
            // Сайт и имя заняты новым входом — это не отказ Связки ключей: новый вход цел, старый можно вернуть, убрав новый.
            let taken = failed.filter { store.restoreConflicts($0.0) }.count
            let message = taken == failed.count
                ? String(localized: "Возвращено паролей: \(saved.count - failed.count) из \(saved.count). У остальных сайт и имя уже заняты новым входом — он оставлен как есть")
                : String(localized: "Возвращено паролей: \(saved.count - failed.count) из \(saved.count). Остальные Связка ключей не приняла")
            guard let self else { return .failed(message) }
            self.offerRestore(message, failed)
            return .handled
        }
    }

    /// Итог импорта — плашкой; в CSV пароли открытым текстом, поэтому кнопка сразу убирает файл в Корзину.
    static func showImportResult(_ r: PasswordStore.ImportResult, file: URL) {
        Toast.show(verbatim: importSummary(r), in: Toast.controlCenterWindow, action: Toast.Action(String(localized: "Файл CSV — в Корзину")) {
            NSWorkspace.shared.recycle([file]) { _, _ in }
        }, isError: r.refused > 0 || r.codesFailed > 0)
    }

    /// Итог импорта словами: сколько паролей принято, сколько строк пропущено, что не легло в Связку ключей и что
    /// с ключами кодов входа (если они в файле были).
    static func importSummary(_ r: PasswordStore.ImportResult) -> String {
        var parts = [String(localized: "Импортировано паролей: \(r.added)")]
        if r.updated > 0 { parts.append(String(localized: "из них заменили пароль уже сохранённого входа: \(r.updated)")) }
        if r.skipped > 0 { parts.append(String(localized: "пропущено строк: \(r.skipped)")) }
        if r.refused > 0 { parts.append(String(localized: "Связка ключей не приняла паролей: \(r.refused)")) }
        if r.codes > 0 || r.codesFailed > 0 {
            parts.append(r.codesFailed > 0 ? String(localized: "ключей кодов входа: \(r.codes), не принято: \(r.codesFailed)")
                                           : String(localized: "ключей кодов входа: \(r.codes)"))
        }
        return parts.joined(separator: " · ")
    }
}

/// Ячейки с секретом: точки, пока человек не нажал «глаз»; «глаз» и «скопировать» — под указателем, у выделенной строки
/// и пока секрет показан (как в Safari).
@MainActor
enum PasswordCells {
    static func password(_ shown: String?, reveal: @escaping @MainActor () -> Void, copy: @escaping @MainActor () -> Void) -> PieceFill {
        PieceFill(lines: shown == nil ? [[.text("••••••••", GridPaint.mono)]] : [], selectable: shown, concealed: true, font: GridPaint.mono,
                  buttons: [.button(shown == nil ? "eye" : "eye.slash", shown == nil ? String(localized: "Показать пароль") : String(localized: "Скрыть пароль"), reveal),
                            .button("doc.on.doc", String(localized: "Скопировать пароль"), copy)], pinned: shown != nil)
    }

    /// Код нельзя выделить мышью: так он лёг бы в буфер без пометки «скрытое». Последние пять секунд отсчёт красный.
    static func code(_ code: OneTimeCode?, reveal: @escaping @MainActor () -> Void, copy: @escaping @MainActor () -> Void) -> PieceFill {
        var line = [GridPiece.text(code.map { OneTimeCode.spaced($0.code()) } ?? "••• •••", GridPaint.mono)]
        if let left = code?.secondsLeft() {
            line.append(.text(String(localized: "\(left) с"), GridPaint.captionDigits, left <= 5 ? .tint(.systemRed) : .secondary))
        }
        return PieceFill(lines: [line],
                         buttons: [.button(code == nil ? "eye" : "eye.slash", code == nil ? String(localized: "Показать код входа") : String(localized: "Скрыть код входа"), reveal),
                                   .button("doc.on.doc", String(localized: "Скопировать код входа"), copy)], pinned: code != nil)
    }
}

/// Лист «Добавить пароль» без окна: запись входа и данных аккаунта с честным ответом (проверяется тестами).
enum AddLogin {
    enum Problem: Equatable {
        /// Пароль не лёг в Связку ключей (или строку не приняла база): записи в списке нет.
        case password
        /// Пароль сохранён, а данные аккаунта — нет или не все.
        case account(AccountFields.Problem)

        var text: String {
            switch self {
            case .password: String(localized: "Пароль не сохранён: Связка ключей не приняла запись. Попробуйте ещё раз.")
            case .account(.details): String(localized: "Пароль, ключ кодов входа и запасные коды сохранены, а почту, телефон и заметку база Kaban не приняла. Нажмите «Сохранить» ещё раз.")
            case .account: String(localized: "Пароль сохранён, а ключ кодов входа и запасные коды Связка ключей не приняла. Нажмите «Сохранить» ещё раз или «Отмена» — пароль останется в списке.")
            }
        }
    }

    /// nil — записано всё, лист можно закрыть.
    @MainActor
    static func save(profileID: UUID, host: String, username: String, password: String, account: AccountFields, store: PasswordStore) -> Problem? {
        guard let item = store.saveChecked(profileID, host: host, username: username, password: password) else { return .password }
        // Такой вход уже был (тот же сайт и имя): пустые поля листа — «не менять», а не «стереть» почту, телефон и заметку.
        var account = account
        if account.email.isEmpty { account.email = item.email }
        if account.phone.isEmpty { account.phone = item.phone }
        if account.note.isEmpty { account.note = item.note }
        return account.apply(to: item, store: store).map(Problem.account)
    }
}

struct AddLoginSheet: View {
    let profileID: UUID?
    let done: () -> Void
    @State private var host = ""
    @State private var user = ""
    @State private var pwd = PasswordStore.generate()
    @State private var length = 20.0
    @State private var symbols = true
    @State private var account = AccountFields()
    /// Что не сохранилось — словами; лист при этом не закрывается.
    @State private var failure: String?

    var body: some View {
        Form {
            TextField("Сайт", text: $host, prompt: Text("example.com"))
            TextField("Имя пользователя", text: $user)
            HStack {
                TextField("Пароль", text: $pwd).font(.system(.body, design: .monospaced))
                Button("Создать") { pwd = PasswordStore.generate(length: Int(length), symbols: symbols) }
            }
            HStack {
                Slider(value: $length, in: 8...64, step: 1) { Text("Длина: \(Int(length))") }
                Toggle("Символы", isOn: $symbols)
            }
            DisclosureRow("Данные аккаунта") {
                AccountFieldsView(fields: $account, hasCode: false)
            }
            .disclosureRowPlace(.plain)
            if let failure {
                Text(verbatim: failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Отмена") { done() }
                Button("Сохранить") {
                    if let pid = profileID {
                        failure = AddLogin.save(profileID: pid, host: host, username: user, password: pwd, account: account,
                                                store: BrowserApp.shared.passwords)?.text
                        guard failure == nil else { return }
                    }
                    done()
                }.keyboardShortcut(.defaultAction).disabled(PasswordStore.normalize(host).isEmpty || pwd.isEmpty || account.codeProblem != nil)
            }
        }.padding().frame(width: 500)
    }
}
