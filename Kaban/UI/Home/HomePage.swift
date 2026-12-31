// Страница «Главной» по образцу Kaban Desk: сетка, плитки действий, заголовки блоков, карточки документов и писем.
import AppKit
import Combine
import SwiftUI

/// Сетка страницы: одни и те же числа у рисунка (`HomeView`) и у ходьбы стрелками (`HomeCursor.rows`).
enum HomeGrid {
    /// Наибольшая ширина страницы и поля по бокам (в узком окне поля меньше).
    static let maxWidth: CGFloat = 1250
    static func side(_ outer: CGFloat) -> CGFloat { outer < 700 ? 18 : 26 }
    /// Уже этой ширины содержимого плитки и карточки встают по две в ряд: в окне 980 четыре плитки обрезали бы подписи.
    static let narrowBelow: CGFloat = 760
    static let spacing: CGFloat = 10
    /// Расстояние между блоками и между заголовком блока и его карточками.
    static let blockGap: CGFloat = 18, titleGap: CGFloat = 8

    /// Плитки действий и карточки профилей — по четыре в ряд, в узком окне по две.
    static func tiles(_ width: CGFloat) -> Int { width < narrowBelow ? 2 : 4 }
    /// Карточки документов и таблиц — по три в ряд, в узком окне по две.
    static func files(_ width: CGFloat) -> Int { width < narrowBelow ? 2 : 3 }

    /// Ширина содержимого при такой ширине раздела — без полей и не шире наибольшей.
    static func content(_ outer: CGFloat) -> CGFloat { min(outer - 2 * side(outer), maxWidth) }

    static func columns(_ n: Int) -> [GridItem] { Array(repeating: GridItem(.flexible(), spacing: spacing), count: n) }
}

/// Действия создания. Обычно они в кнопке «+» шапки (`HomeCreateMenu`); рядом плиток под шапкой — по выбору в «Настроить»
/// (`HomeLayout.tileRow`, `HomeLayout.tiles`).
enum HomeAction: String, CaseIterable, Identifiable {
    case profile, text, sheet, note, proxy, mailbox
    var id: String { rawValue }
    /// Обычный набор: четыре плитки, как у образца.
    static let usual: [HomeAction] = [.profile, .text, .sheet, .note]

    var title: String {
        switch self {
        case .profile: String(localized: "Новый профиль")
        case .text: String(localized: "Новый документ")
        case .sheet: DocWords.newSheet
        case .note: String(localized: "Новая заметка")
        case .proxy: String(localized: "Добавить прокси")
        case .mailbox: String(localized: "Открыть почту")
        }
    }
    var symbol: String {
        switch self {
        case .profile: "person.badge.plus"
        case .text: "doc.badge.plus"
        case .sheet: "tablecells"
        case .note: "note.text.badge.plus"
        case .proxy: "network"
        case .mailbox: "envelope"
        }
    }
    var tint: Color {
        switch self {
        case .profile: .blue
        case .text: .indigo
        case .sheet: .green
        case .note: .orange
        case .proxy: .teal
        case .mailbox: .blue
        }
    }
    var help: String {
        switch self {
        case .profile: String(localized: "Новый профиль (⌘N)")
        case .text: String(localized: "Создать новый текст")
        case .sheet: String(localized: "Создать новую таблицу")
        case .note: String(localized: "Создать новую заметку")
        case .proxy: String(localized: "Открыть раздел «Прокси» и добавить прокси")
        case .mailbox: String(localized: "Открыть раздел «Почта»")
        }
    }

    @MainActor func run() {
        switch self {
        case .profile: ControlCenterMenus.newProfile()
        case .text: HomeFiles.create(.text)
        case .sheet: HomeFiles.create(.sheet)
        case .note: NotesHome.new()
        case .proxy:
            ControlCenter.show(.proxies)
            ProxiesWindow.model.adding = true
        case .mailbox: ControlCenter.show(.mail)
        }
    }
}

/// Документы и таблицы для «Главной»: то же хранилище, что у раздела «Документы». Запертый Kaban списка не отдаёт.
@MainActor
enum HomeFiles {
    /// Последние документы (`docs`) или таблицы (`sheets`): закреплённые, затем свежие — как в разделе.
    static func latest(_ group: DocGroup, limit: Int, store: DocStore = .shared) -> [DocCard] {
        var out: [DocCard] = []
        for c in store.list() where DocGroup.of(c) == group {
            out.append(c)
            if out.count == limit { break }
        }
        return out
    }

    static func count(_ group: DocGroup, store: DocStore = .shared) -> Int { store.list().count { DocGroup.of($0) == group } }

    static func open(_ id: UUID) {
        DocumentsModel.shared.reveal(id)
    }

    static func create(_ kind: DocKind) {
        DocumentsModel.shared.createShown(kind)
    }

    /// «Открыть» у блока: раздел своего типа — «Документы» или «Таблицы», списком.
    static func show(_ group: DocGroup) {
        ControlCenter.show(group.section)
        DocumentsModel.shared.backToList()
    }
}

/// Заметки для «Главной»: последние общие заметки раздела «Заметки». Запертый Kaban списка не отдаёт.
@MainActor
enum HomeNotes {
    /// Подмена в тестах и на снимках.
    static var fixed: [NoteCard]?
    static func recent(_ limit: Int) -> [NoteCard] {
        if HomeLock.isLocked() { return [] }
        return fixed.map { Array($0.prefix(limit)) } ?? NotesHome.recent(limit)
    }
}

/// Почта для «Главной»: сколько непрочитанного и последние письма — только из того, что уже лежит в хранилище.
/// В сеть не ходит и проверку ящиков не запускает; перечитывает по событию двигателя и при запирании.
@MainActor
final class HomeMail: ObservableObject {
    static let shared = HomeMail(storage: .shared)
    /// Больше строк на «Главной» не бывает (`HomeBlock.mail.limit`).
    static let keep = 8

    @Published private(set) var unread = 0
    @Published private(set) var latest: [MailHeader] = []
    @Published private(set) var boxes = 0
    /// Ящики с числом непрочитанного во «Входящих» — для вида «Сводка по ящикам».
    struct Box: Identifiable, Equatable { let id: UUID; var address: String; var unread: Int }
    @Published private(set) var perBox: [Box] = []
    private let storage: MailStorage
    private var watch: Set<AnyCancellable> = []
    private var asked = false

    init(storage: MailStorage) {
        self.storage = storage
        NotificationCenter.default.publisher(for: .kabanMailChanged).merge(with: NotificationCenter.default.publisher(for: .kabanLockChanged))
            .receive(on: RunLoop.main).sink { [weak self] _ in Task { await self?.refresh() } }.store(in: &watch)
        storage.boxes.$revision.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in Task { await self?.refresh() } }.store(in: &watch)
    }

    /// Первое чтение — когда «Главную» показали; дальше — только по событиям.
    func wake() {
        guard !asked else { return }
        asked = true
        Task { await refresh() }
    }

    func refresh() async {
        if let f = Self.fixed { (unread, latest, boxes) = (f.unread, f.latest, f.boxes); return }
        let known = storage.boxes.boxes
        guard !known.isEmpty else { (unread, latest, boxes, perBox) = (0, [], 0, []); return }
        var q = MailQuery()
        q.folder = .inbox
        let rows = ((try? await storage.index.page(q))?.rows ?? []).prefix(Self.keep)
        let counts = (try? await storage.index.unreadCounts(folder: .inbox)) ?? [:]
        let n = counts.values.reduce(0, +)
        // Пока шло чтение, Kaban могли запереть: запертому — пусто.
        let live = storage.boxes.boxes
        (unread, latest, boxes) = live.isEmpty ? (0, [], 0) : (n, Array(rows), live.count)
        perBox = live.map { Box(id: $0.id, address: $0.address, unread: counts[$0.id] ?? 0) }
    }

    /// Подмена в тестах и на снимках: настоящих ящиков в копии для проверок нет.
    static var fixed: (unread: Int, latest: [MailHeader], boxes: Int)? {
        didSet { let f = fixed; (shared.unread, shared.latest, shared.boxes) = (f?.unread ?? 0, f?.latest ?? [], f?.boxes ?? 0); shared.asked = f != nil }
    }
}

/// Заперт ли Kaban — для «Главной». Запертому не показываются ни профили, ни документы, ни письма, и стрелки по ним не ходят.
@MainActor
enum HomeLock {
    /// Подменяется в тестах.
    static var isLocked: @MainActor () -> Bool = { KabanLock.shared.isLocked }
}

// MARK: Вид

/// Шапка страницы одной строкой: название и сегодняшняя дата, справа — «+» (создать) и «Настроить».
struct HomeTitle: View {
    let now: Date
    let narrow: Bool
    let customize: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Главная").font(.system(size: 26, weight: .bold, design: .rounded)).accessibilityAddTraits(.isHeader).layoutPriority(1)
            if !narrow { Text(verbatim: Self.day(now)).font(.callout).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            HomeCreateMenu()
            Button(action: customize) { Label("Настроить", systemImage: "slider.horizontal.3") }
                .help("Какие блоки показывать, в каком порядке и сколько карточек в каждом")
        }
        .lineLimit(1)
        .buttonStyle(.bordered).buttonBorderShape(.capsule)
        .labelStyle(PultBarLabelStyle(titled: !narrow))
    }

    /// «Понедельник, 28 декабря» — на языке программы, а не системы.
    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ru")
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        let s = f.string(from: date)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

/// «+» в шапке: всё, что создаётся с «Главной», одним меню — вместо ряда больших плиток. Те же команды есть в меню программы.
struct HomeCreateMenu: View {
    /// Что в меню сверху вниз; после создания — то, что добавляют (ящик, прокси).
    static let create: [HomeAction] = [.profile, .text, .sheet, .note], add: [HomeAction] = [.mailbox, .proxy]

    var body: some View {
        let side = SidebarLayout.current
        let add = Self.shown(Self.add, sidebar: side)
        return Menu {
            ForEach(Self.shown(Self.create, sidebar: side)) { item($0) }
            if !add.isEmpty { Divider() }
            ForEach(add) { item($0) }
        } label: {
            Label("Создать", systemImage: "plus")
        }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        .help("Создать профиль, документ, таблицу или заметку, добавить почтовый ящик или прокси")
    }

    /// Раздел, к которому относится действие; nil — профиль, он есть всегда.
    static func pane(of a: HomeAction) -> ControlPane? {
        switch a {
        case .profile: nil
        case .text: .documents
        case .sheet: .sheets
        case .note: .notes
        case .proxy: .proxies
        case .mailbox: .mail
        }
    }

    /// Действия, раздел которых не скрыт из левого меню (мастер «Что показывать…» или «Настроить меню…»): человеку,
    /// выбравшему «только браузер», меню не предлагает документ и заметку. Скрытое создаётся из ⌘K и верхнего меню.
    static func shown(_ actions: [HomeAction], sidebar: SidebarLayout) -> [HomeAction] {
        actions.filter { a in pane(of: a).map { !sidebar.hidden.contains($0.rawValue) } ?? true }
    }

    private func item(_ a: HomeAction) -> some View {
        Button { a.run() } label: { Label { Text(verbatim: Self.title(a)) } icon: { Image(systemName: a.symbol) } }
    }

    /// Название строки меню: у ящика — «Добавить почтовый ящик» (плитка зовётся «Открыть почту»).
    static func title(_ a: HomeAction) -> String { a == .mailbox ? String(localized: "Добавить почтовый ящик") : a.title }
}

/// Плитка действия: цветной значок в скруглённом квадрате и подпись. Нажимается всей площадью.
struct HomeActionTile: View {
    let action: HomeAction

    var body: some View {
        Button { action.run() } label: {
            HStack(spacing: 10) {
                HomeBadge(symbol: action.symbol, tint: action.tint, side: 34)
                Text(verbatim: action.title).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.86)
                Spacer(minLength: 0)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: HomeProfileButton.cardHeight)
        }
        .buttonStyle(DocTileButtonStyle())
        .help(Text(verbatim: action.help))
    }
}

/// Цветной значок в скруглённом квадрате — как у плиток раздела «Документы».
struct HomeBadge: View {
    let symbol: String
    let tint: Color
    var side: CGFloat = 32

    var body: some View {
        Image(systemName: symbol).font(.system(size: side * 0.47, weight: .medium)).foregroundStyle(tint)
            .frame(width: side, height: side).background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: side * 0.3))
            .accessibilityHidden(true)
    }
}

/// Блок страницы: заголовок с цветным значком, справа ссылка «Открыть» в свой раздел, ниже содержимое.
struct HomeBlockView<Content: View>: View {
    let block: HomeBlock
    let title: String
    var count = 0
    var tint: Color
    /// Подсказка у «Открыть»: куда ведёт.
    let help: String
    let open: () -> Void
    /// Меню «…»: вид блока, сколько показывать, ширина, порядок.
    var menu: HomeBlockMenu?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: HomeGrid.titleGap) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label { Text(verbatim: title) } icon: { Image(systemName: block.symbol).foregroundStyle(tint) }
                    .font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                if count > 0 { Text(verbatim: String(count)).font(.system(size: 16)).foregroundStyle(.secondary).monospacedDigit() }
                Spacer(minLength: 12)
                if let menu { menu }
                Button(action: open) { Label("Открыть", systemImage: "chevron.right").labelStyle(.titleAndIcon).font(.callout) }
                    .buttonStyle(.hitLink)
                    .help(Text(verbatim: help))
                    .accessibilityLabel(Text(verbatim: "\(String(localized: "Открыть")): \(title)"))
            }
            .lineLimit(1)
            content
        }
    }
}

extension HomeBlock {
    /// Цвет значка в заголовке блока — как у раздела в левом меню.
    var tint: Color {
        switch self {
        case .pinned: .blue
        case .tasks: .orange
        case .docs: .indigo
        case .sheets: .green
        case .mail: .blue
        case .notes: .orange
        case .news: .teal
        case .open, .recent, .stale: .secondary
        }
    }
}

/// Пустой блок целиком — одной тихой строкой без подложки: значок и название блока, что сделать, чтобы здесь что-то
/// появилось, справа то же меню «…» (скрыть, переставить). Заголовок и карточки появятся с первым содержимым.
struct HomeQuietLine: View {
    let block: HomeBlock
    let title: String
    let hint: String
    var menu: HomeBlockMenu?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label { Text(verbatim: title) } icon: { Image(systemName: block.symbol).foregroundStyle(block.tint) }
                .font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Button(action: action) { Label { Text(verbatim: hint) } icon: { Image(systemName: "plus.circle") }.labelStyle(.titleAndIcon).font(.callout) }
                .buttonStyle(.hitLink)
            Spacer(minLength: 8)
            if let menu { menu }
        }
        .lineLimit(1)
    }
}

/// Одна спокойная строка пустого блока: что сделать, чтобы здесь что-то появилось.
struct HomeEmptyLine: View {
    let title: String
    var symbol = "plus.circle"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label { Text(verbatim: title) } icon: { Image(systemName: symbol) }.foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(minHeight: 28, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
    }
}

/// Карточка документа или таблицы: цветной значок типа из раздела «Документы», название, «ТИП · дата».
struct HomeFileCard: View {
    let card: DocCard

    var body: some View {
        Button { HomeFiles.open(card.id) } label: {
            HStack(spacing: 10) {
                DocTypeBadge(card: card, side: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: card.title).fontWeight(.medium).lineLimit(1)
                    Text(verbatim: "\(DocTint.short(card)) · \(card.modified.formatted(date: .numeric, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if card.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Закреплён") }
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: HomeProfileButton.cardHeight, alignment: .leading)
        }
        .buttonStyle(DocTileButtonStyle())
        .help(Text(verbatim: "\(card.title)\n\(DocWords.kind(card)) · \(card.modified.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityElement(children: .combine)
    }
}

/// Письмо на «Главной»: от кого, тема и когда; непрочитанное — с точкой. Щелчок ведёт в раздел «Почта».
struct HomeMailRow: View {
    let header: MailHeader
    let now: Date

    var body: some View {
        Button { ControlCenter.show(.mail) } label: {
            HStack(spacing: 10) {
                Circle().fill(header.isRead ? Color.clear : Color.accentColor).frame(width: 8, height: 8).frame(width: 24)
                    .accessibilityLabel(header.isRead ? Text(verbatim: "") : Text("Не прочитано"))
                Text(verbatim: header.from.shown).fontWeight(header.isRead ? .regular : .semibold).frame(maxWidth: 200, alignment: .leading)
                Text(verbatim: header.subject.isEmpty ? String(localized: "Без темы") : header.subject).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(verbatim: MailWords.time(header.date, now: now)).foregroundStyle(.secondary).monospacedDigit().layoutPriority(1)
            }
            .lineLimit(1)
            .homeRow()
        }
        .buttonStyle(.hitPlain)
        .help("Открыть раздел «Почта»")
        .accessibilityElement(children: .combine)
    }
}

/// Запертый Kaban: на «Главной» нет ни профилей, ни документов, ни писем.
struct HomeLockedView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.tertiary)
            Text("Kaban заперт").font(.title3.weight(.semibold))
            Text("Профили, документы и письма появятся здесь после входа.").foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Перемены данных для «Главной» (H11): напоминания, «Входящие», документы, почта, заметки. Пока страница спрятана
/// (человек в другом разделе пульта), перемены не доходят до неё, а копятся отметкой «устарело» — как у закрытого
/// пульта (`PultRefresh`); при возврате — одна перерисовка.
@MainActor
final class HomeFeed: ObservableObject {
    static let shared = HomeFeed()
    /// Страница на экране. Прячет и показывает её `HomeStage`.
    var shown = true {
        didSet {
            guard shown, !oldValue, stale else { return }
            stale = false
            objectWillChange.send()
        }
    }
    /// Данные менялись, пока страница была спрятана.
    private(set) var stale = false
    private var watch: [AnyCancellable] = []

    private init() {
        let all = [ProfileReminders.shared.objectWillChange, InboxModel.shared.objectWillChange, DocStore.shared.objectWillChange,
                   HomeMail.shared.objectWillChange, NoteStore.shared.objectWillChange]
        watch = all.map { $0.sink { [weak self] _ in self?.changed() } }
    }

    private func changed() {
        if shown { objectWillChange.send() } else { stale = true }
    }
}
