// Виды блоков «Главной»: меню «…» в заголовке блока, списки, карточки с предпросмотром, заметки, свёрнутая строка, таблица профилей блоком.
import AppKit
import SwiftUI

/// Меню «…» в заголовке блока: вид, сколько показывать, ширина, порядок, скрыть. Пишет сразу в `home.blocks`.
struct HomeBlockMenu: View {
    let block: HomeBlock
    let layout: HomeLayout
    /// Блоки, которые сейчас стоят на странице: «Выше» и «Ниже» ходят среди них.
    let among: [HomeBlock]
    let customize: () -> Void

    var body: some View {
        Menu {
            if block.looks.count > 1 {
                Picker("Вид", selection: Binding(get: { layout.look(block) }, set: { l in change { $0.setLook(block, l) } })) {
                    ForEach(block.looks) { l in Label { Text(verbatim: l.title(block)) } icon: { Image(systemName: l.symbol) }.tag(l) }
                }
                .pickerStyle(.inline)
            }
            if block == .pinned, layout.look(block) == .table {
                Picker("Высота таблицы", selection: Binding(get: { layout.tableRowCount }, set: { n in change { $0.setTableRows(n) } })) {
                    ForEach(HomeLayout.tableRowsChoices, id: \.self) { Text(verbatim: Self.rowsTitle($0)).tag($0) }
                }
                Picker("Какие профили", selection: Binding(get: { layout.pinnedOnly }, set: { on in change { $0.scope = on ? "pinned" : nil } })) {
                    Text("Все").tag(false)
                    Text("Закреплённые").tag(true)
                }
            } else if let l = block.limit, layout.look(block) != .folded, layout.look(block) != .summary {
                Picker("Сколько показывать", selection: Binding(get: { layout.limit(block) }, set: { n in change { $0.setLimit(block, n) } })) {
                    ForEach(Self.limits(l, now: layout.limit(block)), id: \.self) { Text(verbatim: String($0)).tag($0) }
                }
            }
            if !(block == .pinned && layout.look(block) == .table) {
                Toggle("В половину ширины", isOn: Binding(get: { layout.isHalf(block) }, set: { on in change { $0.setHalf(block, on) } }))
            }
            Divider()
            Button("Выше") { change { $0.move(block, by: -1, among: among) } }.disabled(among.first == block)
            Button("Ниже") { change { $0.move(block, by: 1, among: among) } }.disabled(among.last == block)
            Button("Скрыть блок") { change { $0.set(block, shown: false) } }
            Divider()
            Button("Настроить «Главную»…", action: customize)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Вид блока, сколько показывать, ширина и порядок")
        .accessibilityLabel(Text(verbatim: "\(String(localized: "Вид блока")): \(block.title(quiet: true))"))
    }

    static func rowsTitle(_ n: Int) -> String { n == 0 ? String(localized: "По высоте окна") : String(localized: "Строк: \(n)") }

    /// Несколько чисел на выбор в пределах блока и то, что стоит сейчас.
    static func limits(_ l: (usual: Int, range: ClosedRange<Int>), now: Int) -> [Int] {
        Set([l.range.lowerBound, l.usual, l.usual * 2, l.usual * 4, l.range.upperBound, now]).filter(l.range.contains).sorted()
    }

    private func change(_ c: (inout HomeLayout) -> Void) { var l = HomeLayout.current; c(&l); HomeLayout.current = l }
}

/// Блок одной строкой: значок, название, число — щелчок ведёт в раздел. Справа то же меню «…», чтобы развернуть обратно.
struct HomeFoldLine: View {
    let block: HomeBlock
    let title: String
    var count = 0
    var detail = ""
    let menu: HomeBlockMenu

    var body: some View {
        HStack(spacing: 8) {
            Button { block.openSection() } label: {
                HStack(spacing: 10) {
                    Image(systemName: block.symbol).foregroundStyle(block.tint).frame(width: 24)
                    Text(verbatim: title).fontWeight(.semibold)
                    if count > 0 { Text(verbatim: String(count)).foregroundStyle(.secondary).monospacedDigit() }
                    if !detail.isEmpty { Text(verbatim: detail).foregroundStyle(.secondary) }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain)
            .help(Text(verbatim: "\(String(localized: "Открыть")): \(title)"))
            menu
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .homeCard()
    }
}

/// Документ или таблица строкой списка: значок типа, название, вид файла и когда меняли.
struct HomeFileRow: View {
    let card: DocCard

    var body: some View {
        Button { HomeFiles.open(card.id) } label: {
            HStack(spacing: 10) {
                DocTypeBadge(card: card, side: 24)
                Text(verbatim: card.title).fontWeight(.medium)
                if card.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Закреплён") }
                Spacer(minLength: 8)
                Text(verbatim: DocTint.short(card)).font(.callout).foregroundStyle(.secondary)
                Text(verbatim: card.modified.formatted(date: .numeric, time: .shortened)).font(.callout).foregroundStyle(.secondary).monospacedDigit().layoutPriority(1)
            }
            .lineLimit(1)
            .homeRow()
        }
        .buttonStyle(.hitPlain)
        .help(Text(verbatim: "\(card.title)\n\(DocWords.kind(card))"))
        .accessibilityElement(children: .combine)
    }
}

/// Карточка с предпросмотром — та же, что в разделе «Документы» (миниатюры из общего запаса, строятся не на главном потоке).
struct HomeFilePreview: View {
    let card: DocCard

    var body: some View {
        Button { HomeFiles.open(card.id) } label: { DocumentCardView(model: .shared, card: card, selected: false, active: false) }
            .buttonStyle(.hitPlain)
    }
}

/// Заметка карточкой: название, две строки начала, когда меняли.
struct HomeNoteCard: View {
    let card: NoteCard
    let now: Date

    var body: some View {
        Button { NotesHome.open(card.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: NoteWords.title(card)).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 0)
                    if card.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Закреплена") }
                }
                Text(verbatim: card.preview.isEmpty ? " " : card.preview).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                Text(verbatim: HomeWhen.text(card.modified, now: now)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DocTileButtonStyle())
        .help(Text(verbatim: NoteWords.title(card)))
        .accessibilityElement(children: .combine)
    }
}

/// Заметка строкой списка.
struct HomeNoteRow: View {
    let card: NoteCard
    let now: Date

    var body: some View {
        Button { NotesHome.open(card.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: card.pinned ? "pin.fill" : "note.text").foregroundStyle(.orange).frame(width: 24)
                Text(verbatim: NoteWords.title(card)).fontWeight(.medium)
                Text(verbatim: card.preview).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(verbatim: HomeWhen.text(card.modified, now: now)).font(.callout).foregroundStyle(.secondary).layoutPriority(1)
            }
            .lineLimit(1)
            .homeRow()
        }
        .buttonStyle(.hitPlain)
        .help(Text(verbatim: NoteWords.title(card)))
        .accessibilityElement(children: .combine)
    }
}

/// «Сводка по ящикам»: адрес и сколько непрочитанного во «Входящих». Щелчок ведёт в раздел «Почта».
struct HomeMailSummary: View {
    let boxes: [HomeMail.Box]
    let unread: Int

    var body: some View {
        Button { ControlCenter.show(.mail) } label: {
            VStack(spacing: 0) {
                if boxes.isEmpty {
                    line(String(localized: "Новых писем"), unread)
                } else {
                    ForEach(Array(boxes.enumerated()), id: \.element.id) { i, b in
                        if i > 0 { Divider().padding(.leading, 46) }
                        line(b.address, b.unread)
                    }
                }
            }
        }
        .buttonStyle(.hitPlain)
        .homeCard()
        .help("Открыть раздел «Почта»")
    }

    private func line(_ title: String, _ n: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "envelope").foregroundStyle(.blue).frame(width: 24)
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(verbatim: n > 0 ? String(n) : String(localized: "нет новых")).foregroundStyle(n > 0 ? .primary : .secondary).monospacedDigit()
                .fontWeight(n > 0 ? .semibold : .regular)
        }
        .homeRow()
    }
}

/// Таблица профилей блоком страницы: та же таблица и та же модель, что во «Всех профилях» (столбцы, сортировка, выделение,
/// меню правой кнопки, двойной щелчок), со своей прокруткой — тысячи строк целиком не строятся.
struct HomeTableBlock: View {
    /// Строк в высоту; 0 — таблица тянется сама: по содержимому, но не выше окна.
    let rows: Int
    /// Высота раздела.
    let viewport: CGFloat
    /// Сколько места над таблицей занято сверх обычного (плашки, ряд плиток).
    var above: CGFloat = 0
    /// Число строк таблицы меняется (поиск, фильтр, новый профиль) — высота идёт за ним.
    @ObservedObject private var model = ProfilesWindow.model
    /// Число строк прошлого показа: пока «Главная» спрятана, строки модели ради неё не пересчитываются (H11).
    private static var lastCount = 0

    var body: some View {
        let count = HomeTable.isOn ? model.rows.count : Self.lastCount
        let _ = Self.lastCount = count
        VStack(alignment: .leading, spacing: 6) {
            ProfilesDashboard(model: model, embedded: Self.height(rows: rows, viewport: viewport - above, count: count))
            // Таблица-блок показывает часть списка — остальное в разделе «Все профили» (U9).
            if Self.cut(rows: rows, count: count) {
                Button { HomeBlock.pinned.openSection() } label: { Text("Все профили →") }
                    .buttonStyle(.hitLink).help("Открыть раздел «Все профили»: вся таблица на всё окно").padding(.leading, 10)
            }
        }
    }

    /// Сколько строк у таблицы «сама»: длинный список не занимает всю «Главную», блоки под ним видны (U9).
    static let usualRows = 15
    /// Таблица показывает не весь список: под ней ссылка «Все профили →».
    static func cut(rows: Int, count: Int) -> Bool { count > (rows > 0 ? rows : usualRows) }

    /// Шапка страницы, заголовок блока, строка поиска над таблицей и поля — всё, что стоит в окне кроме самой таблицы.
    static let chrome: CGFloat = 156
    /// Высота пустой таблицы: заголовок столбцов и место на слова «Профилей нет».
    static let least: CGFloat = 130

    /// Высота самой таблицы: заголовок столбцов и строки. `count` — сколько в ней профилей; nil — не знаем.
    @MainActor static func height(rows: Int, viewport: CGFloat, count: Int? = nil) -> CGFloat {
        let row = ProfileRowSize.current.height
        if rows > 0 { return 34 + CGFloat(rows) * row }
        let room = max(260, viewport - chrome)
        // Профилей мало — по содержимому (с запасом в пару точек, чтобы не появилась прокрутка); много — не больше
        // `usualRows` строк и не ниже низа окна: остальные блоки «Главной» остаются на виду.
        // Пустой (поиск ничего не нашёл) оставляем место на слова «Профилей нет»; от одного профиля — ровно по строкам:
        // у новичка с одним-тремя профилями таблица не стоит полупустой (H4).
        let cap = min(room, 34 + CGFloat(usualRows) * row)
        return count.map { $0 == 0 ? min(room, least) : min(cap, 36 + CGFloat($0) * row) } ?? cap
    }
}
