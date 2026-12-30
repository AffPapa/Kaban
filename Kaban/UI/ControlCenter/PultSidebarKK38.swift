// Левое меню пульта, заход KK38: счётчик «из 150» в значках и в скрытом виде, ⌘1…⌘9 по разделам, «Группы» выше «Данных»,
// буква в значке группы, числа на значках без вида «непрочитанного». Всё чистое (порядок, буквы, цифры) — здесь же, для тестов.
import AppKit
import SwiftUI

// MARK: «Группы» выше «Данных»

extension PultScale {
    /// Было правилом «„Группы“ встают над „Данными“ с девятого профиля». С N1 (28.12.2026) группы стоят под «Профилями»
    /// у всех — это обычный порядок (`SidebarLayout.Block`), правило на порядок больше не влияет.
    static func groupsFirst(profiles: Int, groups: Int) -> Bool { !isQuiet(profiles) && groups > 0 }
}

extension SidebarLayout {
    /// Разделы меню сверху вниз — ровно тот порядок, что показывает и сохраняет «Настроить меню…».
    func shownBlocks(profiles: Int, groups: Int) -> [Block] { orderedBlocks }
}

// MARK: Значок группы и числа

extension PultRail {
    /// Что рисовать поверх папки группы: первая буква названия (заглавная) или эмодзи, если название с него начинается.
    /// Название с точки, тире или пробела — нет (остаётся голая папка).
    static func glyph(of name: String) -> String? {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        let scalars = first.unicodeScalars
        if let s = scalars.first, s.properties.isEmojiPresentation || (scalars.count > 1 && s.properties.isEmoji && !first.isLetter && !first.isNumber) {
            return String(first)
        }
        return first.isLetter || first.isNumber ? String(first).uppercased() : nil
    }

    static func isEmoji(_ glyph: String) -> Bool { glyph.first.map { !$0.isLetter && !$0.isNumber } ?? false }
}

/// Как показывать число на значке. Пузырь — только у того, что требует глаза: «Требует внимания», «Входящие», «Открытые»,
/// напоминания, чаты. «Сколько всего» (все профили, группы, прокси) — мелкая подпись цветом вторичного текста: серый
/// пузырь читался как «непрочитанное».
enum PultRailBadgeKind: Equatable { case alert, unread, total }

extension PultRailItem {
    var badgeKind: PultRailBadgeKind {
        switch selection {
        case .attention: .alert
        case .profiles(.running): .unread
        case .pane(.inbox), .pane(.workChats), .pane(.today), .pane(.mail): .unread
        default: .total
        }
    }
}

// MARK: ⌘1…⌘9 — разделы пульта

/// Цифровые клавиши пульта. Пока впереди пульт, ⌘1…⌘9 из меню «Окно» («Вкладка N» — тот же пункт, что в окне профиля)
/// идут сюда: в браузерном окне они остаются вкладками, пульт их там не слышит.
@MainActor
enum PultKeys {
    /// Девять — предел цифр.
    static let limit = 9

    /// Разделы по порядку левого меню: «Главная», «Входящие», … «Все профили», «Прокси» … Скрытое в меню не нумеруется.
    /// Отбор профилей («Открытые», «Требует внимания», «Архив»), группы, списки и этапы — не разделы, у них цифр нет;
    /// «Настройки» — ⌘, .
    static func numbered(_ items: [PultRailItem]) -> [ControlSidebarItem] {
        let sections = items.map(\.selection).filter { s in
            switch s {
            case .pane(.settings): false
            case .pane, .profiles(.all): true
            default: false
            }
        }
        return Array(sections.prefix(limit))
    }

    static var current: [ControlSidebarItem] { numbered(PultRail.items(model: ControlCenter.model, profiles: ProfilesWindow.model, listCounts: false)) }

    /// Раздел под цифрой 1…9; нет такого — nil.
    static func target(_ n: Int) -> ControlSidebarItem? {
        let list = current
        return list.indices.contains(n - 1) ? list[n - 1] : nil
    }

    static func open(_ n: Int) {
        guard let t = target(n) else { return }
        ControlCenter.model.sidebarSelection = t
    }

    /// Пункт «Вкладка N» меню «Окно», пока впереди пульт: включён, если под цифрой есть раздел. nil — пункт не наш.
    static func validate(_ item: NSMenuItem) -> Bool? {
        guard item.action == #selector(ControlCenterWindow.selectTabByNumber(_:)) else { return nil }
        return target(item.tag) != nil
    }
}

extension ControlCenterWindow {
    /// ⌘1…⌘9 при переднем пульте (меню «Окно», скрытые пункты «Вкладка N»).
    @objc func selectTabByNumber(_ sender: NSMenuItem) { PultKeys.open(sender.tag) }
}

// MARK: Счётчик «из 150» в значках и в скрытом меню

enum PultBudgetTone: Equatable { case calm, warn, over }

extension StoreBudget {
    /// Порог близко — оранжевый, порог достигнут — красный; раньше — спокойный серый.
    static func tone(_ c: Counter) -> PultBudgetTone { c.used >= c.limit ? .over : c.warns ? .warn : .calm }
}

/// Плашка счётчика: в полосе значков — число, у скрытого меню — «120/150». Щелчок открывает окошко с пояснением и
/// кнопкой «Перезапустить Kaban». Нет счётчика (меньше двух третей порога) — плашки нет.
struct PultBudgetBadge: View {
    enum Style { case rail, floating }
    let style: Style
    @State private var tick = 0
    @State private var shown = false

    var body: some View {
        let _ = tick
        Group {
            if let c = StoreBudget.counter {
                Button { shown = true } label: { label(c) }
                    .buttonStyle(.hitPlain)
                    .help(Text(verbatim: StoreBudget.counterTitle(c)))
                    .accessibilityLabel(Text(verbatim: StoreBudget.counterTitle(c)))
                    .popover(isPresented: $shown, arrowEdge: style == .rail ? .trailing : .top) { PultBudgetPopover(counter: c) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanStoreBudgetCounted)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .kabanStoreBudgetChanged)) { _ in tick += 1 }
    }

    private func label(_ c: StoreBudget.Counter) -> some View {
        let tone = StoreBudget.tone(c)
        let fill: Color = tone == .over ? .red : tone == .warn ? .orange : Color.secondary.opacity(0.18)
        return HStack(spacing: 3) {
            if tone != .calm { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).accessibilityHidden(true) }
            Text(verbatim: style == .rail ? String(c.used) : "\(c.used)/\(c.limit)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(tone == .calm ? Color.secondary : Color.white)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(fill))
        .frame(maxWidth: .infinity)
        .frame(height: 24)
    }
}

/// Окошко плашки: то же, что строка в полном меню — число, пояснение и «Перезапустить Kaban».
struct PultBudgetPopover: View {
    let counter: StoreBudget.Counter

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: StoreBudget.counterTitle(counter)).font(.headline).monospacedDigit()
            Text(verbatim: StoreBudget.counterHint).font(.callout).foregroundStyle(.secondary).summaryLineText()
            Button(StoreBudget.restartTitle) { AppRelaunch.request() }
                .help(StoreBudget.restartHint)
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
    }
}
