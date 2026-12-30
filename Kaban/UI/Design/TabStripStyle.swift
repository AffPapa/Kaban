import AppKit

// Вид полосы вкладок: все цвета, размеры, отступы, скругления и шрифты — здесь.
// Правки вида «как в Safari» вносятся в этот файл; раскладка и поведение — в `UI/Tabs/*`.

/// Цвета полосы вкладок как в Safari 26–27: сама полоса прозрачная (цвет окна), вкладки лежат в скруглённой
/// «дорожке», активная вкладка — светлая капсула с мягкой тенью. Цвета полупрозрачные от цвета текста,
/// поэтому сами следуют светлой и тёмной теме и частному окну.
@MainActor
enum TabStripColors {
    nonisolated private static func make(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
    /// Дорожка, в которой лежат вкладки.
    static let bar = make(light: NSColor(white: 0, alpha: 0.075), dark: NSColor(white: 1, alpha: 0.075))
    /// Подсветка неактивной вкладки под курсором.
    static let hover = make(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.07))
    /// Активная вкладка — капсула.
    static let active = make(light: NSColor(white: 1, alpha: 1), dark: NSColor(white: 1, alpha: 0.2))
    /// Тень активной вкладки (в тёмной теме почти не видна — там вкладку отделяет сама заливка).
    static let activeShadow = make(light: NSColor(white: 0, alpha: 0.22), dark: NSColor(white: 0, alpha: 0.3))
    /// Значок-число непрочитанного: спокойная серая капсула и цифры на ней. Сплошной цвет — чтобы число читалось
    /// и на белой активной вкладке, и поверх значка сайта у закреплённой.
    static let unreadFill = make(light: NSColor(white: 0.45, alpha: 1), dark: NSColor(white: 0.78, alpha: 1))
    static let unreadText = make(light: NSColor(white: 1, alpha: 1), dark: NSColor(white: 0.1, alpha: 1))
}

/// Размеры полосы вкладок и одной вкладки на ней.
@MainActor
enum TabStripMetrics {
    // Полоса
    /// Ширина закреплённой вкладки (только значок).
    static let pinnedWidth: CGFloat = 40
    /// Уже этого вкладка не становится — дальше полоса прокручивается.
    static let minTabWidth: CGFloat = 120
    /// Высота полосы целиком (дорожка и поля над и под ней).
    static let stripHeight: CGFloat = 36
    /// Поля дорожки слева и справа от краёв окна.
    static let sideInset: CGFloat = 8
    /// Поля дорожки сверху и снизу внутри полосы.
    static let trackInsetTop: CGFloat = 2
    static let trackInsetBottom: CGFloat = 6
    /// Шаг прокрутки полосы обычным колесом мыши (без точных значений).
    static let wheelStep: CGFloat = 10

    // Подложка вкладки (активной и под курсором)
    // Капсула: скругление — половина высоты.
    static let pillInsetX: CGFloat = 2
    static let pillInsetY: CGFloat = 2
    static let activeShadowBlur: CGFloat = 2
    static let activeShadowOffset: CGFloat = 0.5
    /// Вкладка, которую тащат мышью: приподнята (тень заметнее) и чуть прозрачна.
    static let draggedAlpha: CGFloat = 0.92
    /// С какого сдвига мыши щелчок по вкладке становится перетаскиванием.
    static let dragThreshold: CGFloat = 4

    // Разделитель между неактивными вкладками
    static var dividerColor: NSColor { .separatorColor }
    static let dividerWidth: CGFloat = 1
    static let dividerInsetY: CGFloat = 8

    // Значок сайта и заголовок
    static let iconSize: CGFloat = 16
    static let iconToTitle: CGFloat = 5
    static var titleFont: NSFont { .systemFont(ofSize: 12) }
    /// Поля ячейки заголовка: прибавляются к ширине текста.
    static let titleCellPadding: CGFloat = 6
    static var iconTint: NSColor { .secondaryLabelColor }
    static func iconAlpha(selected: Bool, hibernated: Bool) -> CGFloat { hibernated ? 0.5 : (selected ? 1 : 0.85) }
    static func titleColor(selected: Bool, hibernated: Bool) -> NSColor {
        hibernated ? .tertiaryLabelColor : (selected ? .labelColor : .secondaryLabelColor)
    }

    // Крестик закрытия — только под курсором, на месте значка сайта (как в Safari)
    static let closeSize: CGFloat = 16
    static let closeSymbol = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
    static let closeRadius: CGFloat = 8
    static var closeTint: NSColor { .secondaryLabelColor }
    static var closeHoverFill: NSColor { .quaternaryLabelColor }
    static var closePressedFill: NSColor { .tertiaryLabelColor }

    // Поля содержимого вкладки слева и справа
    static let contentLeading: CGFloat = 10
    static let contentTrailing: CGFloat = 8

    // Плитка с буквой — у сайта без своего значка
    static let tileRadius: CGFloat = 4
    static var tileFont: NSFont { .systemFont(ofSize: 10, weight: .bold) }
    static let tileColors: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemTeal, .systemPink, .systemIndigo, .systemBrown]

    // Отметка справа от заголовка (вопрос сайта или выключенный звук)
    static let markSize: CGFloat = 14
    static let markGap: CGFloat = 4
    static var markSlot: CGFloat { markSize + markGap }
    static var markWaitingTint: NSColor { .systemOrange }
    static var markMutedTint: NSColor { .secondaryLabelColor }

    // Значок-число непрочитанного: после заголовка; у закреплённой вкладки — мелкий, на верхнем правом углу значка сайта
    static let unreadHeight: CGFloat = 15
    static let unreadPadX: CGFloat = 4.5
    static let unreadGap: CGFloat = 4
    static var unreadFont: NSFont { .monospacedDigitSystemFont(ofSize: 10, weight: .semibold) }
    static let unreadPinnedHeight: CGFloat = 13
    static let unreadPinnedPadX: CGFloat = 3
    static var unreadPinnedFont: NSFont { .monospacedDigitSystemFont(ofSize: 9, weight: .bold) }
    /// На сколько мелкий значок выступает за значок сайта вправо и вверх.
    static let unreadPinnedOutset: CGFloat = 5
}

/// Размеры списка вертикальных вкладок.
@MainActor
enum VerticalTabsMetrics {
    /// Ширина списка слева (на столько же сдвигается страница).
    static let width: CGFloat = 230
    static let rowHeight: CGFloat = 30
    static let iconSize: CGFloat = 16
    static let rowSpacing: CGFloat = 8
    static let rowSideInset: CGFloat = 6
    /// Кнопка «Новая вкладка» над списком.
    static let newButtonLeading: CGFloat = 12
    static let newButtonTop: CGFloat = 8
    static let material: NSVisualEffectView.Material = .sidebar
    static let pinSymbol = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
}
