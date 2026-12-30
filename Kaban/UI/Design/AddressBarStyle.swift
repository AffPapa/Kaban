import AppKit

/// Вид адресной строки: все размеры, отступы, скругления, шрифты и цвета — здесь.
/// Правки вида «как в Safari» вносятся в этот файл; раскладка и поведение — в `UI/Address/*`.
@MainActor
enum AddressBarStyle {
    // Сама строка
    static let height: CGFloat = 28
    /// macOS 26+: капсулу и стекло вокруг строки рисует панель окна — свой фон и скругление не нужны.
    static var systemCapsule: Bool { if #available(macOS 26.0, *) { true } else { false } }
    /// Скругление и фон своей подложки — только на macOS 14–15.
    static let cornerRadius: CGFloat = 8
    static var background: NSColor { NSColor.quaternaryLabelColor.withAlphaComponent(0.12) }
    static var font: NSFont { .systemFont(ofSize: 13) }
    /// Запас при выборе длинной подсказки в пустом поле: живое поле обрезает текст чуть раньше, чем говорит расчёт ячейки.
    static let placeholderSlack: CGFloat = 8

    // Кольцо фокуса, пока в строке курсор. На macOS 26+ идёт по системной капсуле (она выше и чуть шире строки).
    static let focusRingWidth: CGFloat = 3
    static var focusRingOutset: NSSize { systemCapsule ? NSSize(width: 1, height: 3) : NSSize(width: 2, height: 2) }
    static var focusRingColor: NSColor { NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.7) }

    // Полоска загрузки снизу: скруглённая, с отступом от краёв — не торчит из скругления строки
    static let progressHeight: CGFloat = 2
    static var progressInset: CGFloat { systemCapsule ? 12 : 6 }
    static var progressColor: NSColor { .controlAccentColor }
    /// Наименьшая видимая доля полоски, пока страница грузится.
    static let progressFloor = 0.08

    // Значки (замок, ключ, щит)
    static var iconTint: NSColor { .secondaryLabelColor }
    static let lockWidth: CGFloat = 14
    static let trailingIconWidth: CGFloat = 18
    static let trailingIconSpacing: CGFloat = 4
    static let keySymbol = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    static let shieldSymbol = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    // Значок «маскировка на этом сайте неполная»
    static let maskingSymbolName = "eye.trianglebadge.exclamationmark"
    static let maskingSymbol = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    static var maskingTint: NSColor { .systemOrange }
    /// Ширина окошка с объяснением.
    static let maskingNoteWidth: CGFloat = 300

    // Плашка профиля и значок прокси слева
    static var chipFont: NSFont { .systemFont(ofSize: 11, weight: .semibold) }
    static let chipChevron = NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
    /// Плашка занимает не больше этой доли строки: длинное имя обрезается.
    static let chipMaxWidthShare: CGFloat = 0.45
    // Цветная плашка рабочего профиля: капсула цвета профиля, внутри имя, номер, флаг прокси и стрелка
    static let chipHeight: CGFloat = 20
    static let chipPadLeading: CGFloat = 8
    static let chipPadTrailing: CGFloat = 6
    static let chipTextToChevron: CGFloat = 3
    static let chipChevronWidth: CGFloat = 9
    /// Насколько темнеет плашка, пока на неё нажимают.
    static let chipPressedShade: CGFloat = 0.15
    /// Тонкая полоска цвета профиля под панелью окна.
    static let accentHeight: CGFloat = 2
    /// Кружок цвета профиля у окна в меню «Окно».
    static let menuDotSize: CGFloat = 14
    static let proxyBadgeWidth: CGFloat = 16
    static let proxyBadgeSymbol = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    static func proxyBadgeColor(_ kind: AddressBar.ProxyBadge.Kind) -> NSColor {
        switch kind {
        case .noProxy: .systemOrange
        case .direct: .secondaryLabelColor
        case .proxyDown: .systemRed
        }
    }

    // Отступы по горизонтали, слева направо: край · плашка · значок прокси · замок · поле · значки · край
    static let leadingInset: CGFloat = 6
    static let chipToBadge: CGFloat = 4
    static let badgeToLock: CGFloat = 8
    static let lockToField: CGFloat = 6
    static let fieldToIcons: CGFloat = 4
    static let trailingInset: CGFloat = 8
    /// На сколько ниже строки открываются меню плашки профиля и ключа.
    static let menuDrop: CGFloat = 4
}

/// Вид всплывающего списка подсказок под адресной строкой.
@MainActor
enum SuggestionsStyle {
    static let rowHeight: CGFloat = 38
    /// Поля сверху и снизу внутри списка.
    static let verticalPadding: CGFloat = 8
    /// Зазор между адресной строкой и списком.
    static let gapBelowBar: CGFloat = 8
    /// Список шире адресной строки на столько с каждой стороны (если хватает места в окне).
    static let sideOutset: CGFloat = 60
    /// Не ближе этого к краю окна.
    static let windowMargin: CGFloat = 8
    static let cornerRadius: CGFloat = 16
    /// Материал на macOS 14–15; на macOS 26+ — системное стекло.
    static let material: NSVisualEffectView.Material = .menu
    static let rowSpacing: CGFloat = 10
    static let rowSideInset: CGFloat = 14
    // Выделенная строка — скруглённая плашка с отступами
    static let selectionInset: CGFloat = 8
    static let selectionRadius: CGFloat = 10
    // Значок вида подсказки — в плитке
    static let tileSize: CGFloat = 26
    static let tileRadius: CGFloat = 6
    static var tileFill: NSColor { NSColor.labelColor.withAlphaComponent(0.07) }
    static let iconSymbol = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    static var iconTint: NSColor { .secondaryLabelColor }
    static var titleFont: NSFont { .systemFont(ofSize: 13) }
    static var detailColor: NSColor { .secondaryLabelColor }
    static var detailFont: NSFont { .systemFont(ofSize: 11) }
    /// Сколько строк в списке самое большее.
    static let maxRows = 12
}
