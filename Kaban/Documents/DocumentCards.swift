// Вид «Карточки» раздела «Документы»: сетка с миниатюрами настоящего содержимого. Те же группы, фильтр, порядок,
// поиск, меню и клавиши, что у списка. Карточки и миниатюры создаются только для видимой части.
import AppKit
import SwiftUI

/// Вид раздела: список или карточки.
enum DocLayout: String, CaseIterable, Identifiable, Sendable {
    case list, cards

    var id: String { rawValue }
    var title: String {
        switch self {
        case .list: String(localized: "Списком")
        case .cards: String(localized: "Карточками")
        }
    }
    var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

extension DocShelf {
    static let layoutKey = "documents.layout"
    static func savedLayout(_ d: UserDefaults = .standard) -> DocLayout { d.string(forKey: layoutKey).flatMap(DocLayout.init) ?? .list }
}

/// Сетка карточек: сколько столбцов помещается и куда ведут стрелки.
enum DocCardGrid {
    static let minWidth: CGFloat = 200, spacing: CGFloat = 12, padding: CGFloat = 16
    static let thumbHeight: CGFloat = 138

    static func columns(width: CGFloat) -> Int {
        max(1, Int((width - 2 * padding + spacing) / (minWidth + spacing)))
    }

    /// Ряды сетки: каждая группа начинается с нового ряда.
    static func rows(_ groups: [[UUID]], columns: Int) -> [[UUID]] {
        let n = max(1, columns)
        return groups.flatMap { g in stride(from: 0, to: g.count, by: n).map { Array(g[$0..<min($0 + n, g.count)]) } }
    }

    enum Step { case left, right, up, down }

    /// Куда уходит выделение по стрелке. Влево и вправо — по порядку, через края рядов; вверх и вниз — в тот же столбец
    /// соседнего ряда (ряд короче — в его последнюю карточку). Ничего не выделено — первая карточка.
    static func move(from id: UUID?, _ step: Step, rows: [[UUID]]) -> UUID? {
        guard let first = rows.first?.first else { return nil }
        guard let id, let r = rows.firstIndex(where: { $0.contains(id) }), let c = rows[r].firstIndex(of: id) else { return first }
        switch step {
        case .left: return c > 0 ? rows[r][c - 1] : r > 0 ? rows[r - 1].last : id
        case .right: return c + 1 < rows[r].count ? rows[r][c + 1] : r + 1 < rows.count ? rows[r + 1].first : id
        case .up: return r > 0 ? rows[r - 1][min(c, rows[r - 1].count - 1)] : id
        case .down: return r + 1 < rows.count ? rows[r + 1][min(c, rows[r + 1].count - 1)] : id
        }
    }
}

extension DocumentsModel {
    /// Нажатие на карточку: одно выделяет, двойное открывает — как строка списка.
    func cardClicked(_ id: UUID, clicks: Int) {
        selection = id
        if clicks >= 2 { open(id) }
    }

    /// Группы карточек на экране: при «Все» — таблицы и документы отдельно, иначе одна без заголовка.
    /// `plain` — раздел пульта: тип задан разделом, заголовок не нужен.
    func cardGroups(_ shown: [DocCard], plain: Bool = false) -> [(group: DocGroup?, cards: [DocCard])] {
        filter == .all && !plain ? DocShelf.sections(shown).map { ($0.group, $0.cards) } : [(nil, shown)]
    }

    /// Стрелка в сетке: новое выделение; nil — карточек нет.
    @discardableResult
    func moveCard(_ step: DocCardGrid.Step, columns: Int, among cards: [DocCard]? = nil) -> UUID? {
        let groups = cards.map { [$0.map(\.id)] } ?? cardGroups(shown).map { $0.cards.map(\.id) }
        let rows = DocCardGrid.rows(groups, columns: columns)
        guard let next = DocCardGrid.move(from: selection, step, rows: rows) else { return nil }
        selection = next
        return next
    }
}

struct DocumentCards: View {
    @ObservedObject var model: DocumentsModel
    @ObservedObject var store: DocStore
    let shown: [DocCard]
    /// Раздел пульта одного типа: карточки без заголовков групп, стрелки ходят по показанному.
    var plain = false
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let count = DocCardGrid.columns(width: geo.size.width)
            let columns = Array(repeating: GridItem(.flexible(minimum: 60), spacing: DocCardGrid.spacing, alignment: .top), count: count)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(model.cardGroups(shown, plain: plain), id: \.group) { part in
                            Section {
                                ForEach(part.cards) { c in
                                    DocumentCardView(model: model, card: c, selected: model.selection == c.id, active: focused)
                                        .id(c.id)
                                        .onTapGesture {
                                            focused = true
                                            model.cardClicked(c.id, clicks: NSApp.currentEvent?.clickCount ?? 1)
                                        }
                                        .contextMenu { DocumentMenu(model: model, card: c) }
                                }
                            } header: {
                                if let g = part.group {
                                    Text(verbatim: "\(g.title) · \(part.cards.count)")
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                        }
                    }
                    .padding(DocCardGrid.padding)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                    // Нажатие мимо карточек снимает выделение, как в Finder.
                    .background { Color.clear.contentShape(Rectangle()).onTapGesture { focused = true; model.selection = nil } }
                }
                .focusable(interactions: .edit).focusEffectDisabled().focused($focused)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    let step: DocCardGrid.Step = press.key == .leftArrow ? .left : press.key == .rightArrow ? .right : press.key == .upArrow ? .up : .down
                    if let id = model.moveCard(step, columns: count, among: plain ? shown : nil) { proxy.scrollTo(id) }
                    return .handled
                }
                .onKeyPress(.return) {
                    guard let id = model.selection else { return .ignored }
                    model.open(id)
                    return .handled
                }
                .onDeleteCommand { if let id = model.selection { model.delete(id) } }
                .onAppear {
                    focused = true
                    model.thumbs.sweepOnce()
                }
            }
        }
        .accessibilityLabel("Документы карточками")
    }
}

/// Цвет типа: таблица — зелёный, текст — синий (индиго), PDF — красный, презентация — оранжевый, картинка — бирюзовый.
enum DocTint {
    static func color(_ c: DocCard) -> Color {
        switch c.kind {
        case .sheet: return .green
        case .text: return .indigo
        case .file:
            if DocGroup.of(c) == .sheets { return .green }
            return switch c.ext.lowercased() {
            case "pdf": .red
            case "pages", "docx": .indigo
            case "pptx", "key": .orange
            default: .teal
            }
        }
    }

    /// Короткая подпись типа на карточке: вид файла заглавными («XLSX»), у созданного в Kaban — слово.
    static func short(_ c: DocCard) -> String { c.ext.isEmpty ? DocWords.kind(c) : c.ext.uppercased() }
}

/// Цветной значок типа в скруглённом квадрате — один и тот же в списке и на карточке.
struct DocTypeBadge: View {
    let card: DocCard
    var side: CGFloat = 32

    var body: some View {
        let tint = DocTint.color(card)
        Image(systemName: DocWords.symbol(card)).font(.system(size: side * 0.5, weight: .medium)).foregroundStyle(tint)
            .frame(width: side, height: side).background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: side * 0.26))
            .accessibilityHidden(true)
    }
}

/// Плашка: мягкий фон и тонкая рамка. На ней стоят плитки действий и карточки.
struct DocPlate: ViewModifier {
    var radius: CGFloat = 12
    var selected = false
    var active = true
    var pressed = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background {
                ZStack {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                    if selected { shape.fill((active ? Color.accentColor : Color.primary).opacity(0.12)) }
                }
            }
            .overlay { if pressed { shape.fill(Color.primary.opacity(0.06)) } }
            .overlay { shape.strokeBorder(selected ? (active ? Color.accentColor : Color.secondary.opacity(0.6)) : Color.secondary.opacity(0.18), lineWidth: selected ? 2 : 1) }
            .clipShape(shape)
            .contentShape(shape)
    }
}

/// Плитка главного действия: нажимается всей площадью.
struct DocTileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(DocPlate(radius: 13, pressed: configuration.isPressed)).opacity(enabled ? 1 : 0.5)
    }
}

/// Карточка: плашка с миниатюрой сверху, под ней значок типа, название и «ТИП · дата». Все карточки одной высоты.
struct DocumentCardView: View {
    let model: DocumentsModel
    let card: DocCard
    let selected: Bool
    /// Сетка в фокусе: выделение цветом акцента, иначе серое.
    let active: Bool

    var body: some View {
        VStack(spacing: 0) {
            DocThumbView(card: card, thumbs: model.thumbs)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
                .frame(maxWidth: .infinity).frame(height: DocCardGrid.thumbHeight)
                .background(Color.primary.opacity(0.045))
            Divider()
            HStack(spacing: 9) {
                DocTypeBadge(card: card, side: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title).fontWeight(.medium).lineLimit(1)
                    Text(verbatim: "\(DocTint.short(card)) · \(card.modified.formatted(date: .numeric, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if card.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Закреплён") }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity)
        .modifier(DocPlate(selected: selected, active: active))
        .help(Text(verbatim: "\(card.title)\n\(DocWords.kind(card)) · \(card.modified.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Миниатюра документа: лист с тонкой рамкой и тенью. Пока строится или предпросмотра нет — крупный значок типа.
struct DocThumbView: View {
    let card: DocCard
    let thumbs: DocThumbs
    /// Последняя построенная картинка: при правке документа старая видна, пока строится новая.
    @State private var loaded: (key: String, image: CGImage?)?

    var body: some View {
        let key = DocThumbs.key(card)
        let image = thumbs.cached(card) ?? (loaded?.key == key || loaded?.image != nil ? loaded?.image : nil)
        ZStack {
            if let image {
                Image(decorative: image, scale: DocThumbRender.scale)
                    .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
            } else {
                Image(systemName: DocWords.symbol(card)).font(.system(size: 46, weight: .light)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
        .task(id: key) {
            let fresh = await thumbs.image(for: card)
            if !Task.isCancelled { loaded = (key, fresh) }
        }
    }
}
