import AppKit
import SwiftUI

/// Раскрывающийся раздел — один вид на весь Kaban («Дополнительно», «Данные аккаунта»).
///
/// Зачем свой, а не `DisclosureGroup`: у системного в форме нажимается только маленькая стрелка и слово, на команду
/// «нажать» у VoiceOver он не откликается, а раскрытое содержимое лежит одним куском без разделителей.
/// Здесь заголовок — настоящая кнопка во всю строку, а содержимое встаёт в форму обычными строками: тело вида —
/// заголовок и следом строки содержимого, форма сама раскладывает их по строкам с разделителями и отступами.
///
/// Вызов такой же, как у `DisclosureGroup`: `DisclosureRow("Дополнительно", isExpanded: $more) { … }`.
/// «Голый» `DisclosureGroup` в `Kaban/` не проходит тест `WDisclosureU1Tests`.
///
/// Грабля (см. `NoticeTick`): строка, которая бывает пустой, не получает `.onAppear` и `.task`. Раздел сам на
/// содержимое ничего такого не вешает и от появления строк не зависит: раскрыт или нет — решается при отрисовке.
struct DisclosureRow<Content: View>: View {
    private let title: LocalizedStringResource
    private let outer: Binding<Bool>?
    @State private var own = false
    private let content: Content

    /// Состояние хранит владелец (например, чтобы раскрыть раздел заранее).
    init(_ title: LocalizedStringResource, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.outer = isExpanded
        self.content = content()
    }

    /// Состояние хранит сам раздел; сначала свёрнут.
    init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = title
        self.outer = nil
        self.content = content()
    }

    var body: some View {
        let expanded = outer ?? $own
        DisclosureRowHeader(title: title, isExpanded: expanded)
        if expanded.wrappedValue { content }
    }
}

/// Размеры заголовка раздела. Числа подобраны по форме macOS (`Form` со стилем `.grouped`), см. записку У1.
enum DisclosureRowMetrics {
    /// Наименьшая высота области нажатия.
    static let minHeight: CGFloat = 28
    /// Отступы строки блока формы `.grouped` (как у соседних строк: 10 по бокам, 10 сверху и снизу — строка 38 точек).
    static let rowInset = CGSize(width: 10, height: 10)
    /// Сколько подсветка не доходит до края строки (и до скругления блока формы).
    static let highlightInset: CGFloat = 4
    static let highlightRadius: CGFloat = 6
    /// Вне блока формы подсветка и область нажатия выступают за стрелку на столько.
    static let plainOutset: CGFloat = 6
    static let hoverFill: Double = 0.055
    static let pressedFill: Double = 0.10
    /// Ширина места под стрелку и зазор до названия.
    static let chevronWidth: CGFloat = 11
    static let chevronGap: CGFloat = 6
    /// Раскрытие и поворот стрелки.
    static let duration: Double = 0.18
}

/// Заголовок раздела: кнопка во всю ширину строки. Стрелка слева, название; под указателем — лёгкая подсветка.
///
/// Рисует SwiftUI, а нажатия, клавиши и доступность держит прозрачная кнопка AppKit поверх (`DisclosureHeaderControl`):
/// у неё настоящая рамка во всю строку, она отвечает на «нажать» VoiceOver и автоматики, и её видно тестам.
struct DisclosureRowHeader: View {
    let title: LocalizedStringResource
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.disclosureRowHoverPreview) private var hoverPreview
    @Environment(\.disclosureRowPlace) private var place
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        let m = DisclosureRowMetrics.self
        // Насколько кнопка выступает за название: в блоке формы — на отступы строки (занимает строку целиком,
        // а название стоит как у соседних строк); вне блока — чуть влево и вправо, чтобы подсветка не липла к стрелке.
        // (`.listRowInsets` форма со стилем `.grouped` на macOS не слушает — проверено снимком.)
        let out = place == .formRow ? m.rowInset : CGSize(width: m.plainOutset, height: 0)
        let inset = place == .formRow ? m.highlightInset : 0
        let fill = Color.primary.opacity(pressed ? m.pressedFill : (hovering || hoverPreview ? m.hoverFill : 0))
        HStack(spacing: m.chevronGap) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: m.chevronWidth)
            Text(title)
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)   // для VoiceOver заголовок — одна кнопка (кнопка AppKit ниже)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, out.width).padding(.vertical, out.height)
        .frame(minHeight: m.minHeight)
        .background { RoundedRectangle(cornerRadius: m.highlightRadius, style: .continuous).fill(fill).padding(inset) }
        .overlay {
            DisclosureHitArea(label: String(localized: title), isExpanded: isExpanded, ringInset: inset,
                              set: { set($0) }, hover: { hovering = $0 }, press: { pressed = $0 })
        }
        .padding(.horizontal, -out.width).padding(.vertical, -out.height)
    }

    private func set(_ open: Bool) {
        guard open != isExpanded else { return }
        if reduceMotion { isExpanded = open } else { withAnimation(.easeInOut(duration: DisclosureRowMetrics.duration)) { isExpanded = open } }
    }
}

/// Область нажатия заголовка — прозрачная кнопка AppKit во всю строку.
struct DisclosureHitArea: NSViewRepresentable {
    let label: String
    let isExpanded: Bool
    let ringInset: CGFloat
    let set: @MainActor (Bool) -> Void
    let hover: @MainActor (Bool) -> Void
    let press: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> DisclosureHeaderControl {
        let v = DisclosureHeaderControl()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: DisclosureHeaderControl, context: Context) {
        v.setAccessibilityLabel(label)
        v.cell?.setAccessibilityLabel(label)
        v.isEnabled = context.environment.isEnabled
        v.expanded = isExpanded
        v.ringInset = ringInset
        v.onSet = set
        v.onHover = hover
        v.onPress = press
    }

    /// Кнопка занимает всё отведённое место, а не свой природный размер.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DisclosureHeaderControl, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: DisclosureRowMetrics.minHeight, height: DisclosureRowMetrics.minHeight))
    }
}

/// Кнопка заголовка раздела: настоящая кнопка AppKit вида «треугольник раскрытия», только невидимая (рисует SwiftUI).
/// От системы ей достаются щелчок с отпусканием внутри, обход по Tab при «Навигации с клавиатуры»,
/// для VoiceOver — название и «свёрнуто / развёрнуто», для автоматики — действие «нажать».
/// Рамка кнопки — вся строка вместе с её полями; что щелчок в любой точке рамки достаётся кнопке, проверяет
/// `WDisclosureU1Tests` (разбор попадания окна, без показа окна).
final class DisclosureHeaderControl: NSButton {
    var expanded = false { didSet { state = expanded ? .on : .off } }
    var ringInset: CGFloat = 0 { didSet { if oldValue != ringInset { noteFocusRingMaskChanged() } } }
    /// Раскрыть (true) или свернуть (false).
    var onSet: (@MainActor (Bool) -> Void)?
    var onHover: (@MainActor (Bool) -> Void)?
    var onPress: (@MainActor (Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        cell = DisclosureHeaderCell()
        setButtonType(.pushOnPushOff)
        bezelStyle = .disclosure
        title = ""
        isTransparent = true
        target = self
        action = #selector(fire)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) не используется") }

    /// Щелчок, пробел и «нажать» доступности приходят сюда. Кнопка уже переключила себя сама — возвращаем как было:
    /// раскрыт раздел или нет, решает владелец состояния, а кнопка его только показывает.
    @objc fileprivate func fire() {
        let want = !expanded
        state = expanded ? .on : .off
        onSet?(want)
    }

    // MARK: Мышь

    override func mouseDown(with event: NSEvent) {
        onPress?(true)
        super.mouseDown(with: event)   // возвращается, когда кнопку мыши отпустили
        onPress?(false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }

    override func mouseExited(with event: NSEvent) { onHover?(false) }

    // MARK: Клавиатура: пробел и стрелки, как у треугольника раскрытия

    override func keyDown(with event: NSEvent) {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        switch event.keyCode {
        case 49: performClick(nil)           // пробел
        case 124: onSet?(!rightToLeft)       // стрелка вправо — раскрыть
        case 123: onSet?(rightToLeft)        // стрелка влево — свернуть
        default: super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        let r = DisclosureRowMetrics.highlightRadius
        NSBezierPath(roundedRect: bounds.insetBy(dx: ringInset, dy: ringInset), xRadius: r, yRadius: r).fill()
    }
}

/// Ячейка кнопки заголовка. У кнопок AppKit элемент доступности — ячейка; команду «нажать» она передаёт прямо
/// разделу и не зависит от того, как система решит изобразить щелчок.
private final class DisclosureHeaderCell: NSButtonCell {
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let button = controlView as? DisclosureHeaderControl else { return false }
        button.fire()
        return true
    }
}

/// Где стоит раздел: от этого зависят отступы заголовка.
enum DisclosureRowPlace {
    /// Строка блока формы со стилем `.grouped` (почти везде в Kaban).
    case formRow
    /// Обычная форма со столбцами или свободная раскладка (лист «Добавить запись» в «Паролях»).
    case plain
}

private struct DisclosureRowHoverPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

private struct DisclosureRowPlaceKey: EnvironmentKey {
    static let defaultValue = DisclosureRowPlace.formRow
}

extension EnvironmentValues {
    /// Только для снимков: показать заголовок раздела так, будто над ним указатель.
    var disclosureRowHoverPreview: Bool {
        get { self[DisclosureRowHoverPreviewKey.self] }
        set { self[DisclosureRowHoverPreviewKey.self] = newValue }
    }

    var disclosureRowPlace: DisclosureRowPlace {
        get { self[DisclosureRowPlaceKey.self] }
        set { self[DisclosureRowPlaceKey.self] = newValue }
    }
}

extension View {
    /// Раздел стоит не в блоке формы `.grouped` — заголовку не нужны отступы строки блока.
    func disclosureRowPlace(_ place: DisclosureRowPlace) -> some View { environment(\.disclosureRowPlace, place) }
}
