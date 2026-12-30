import AppKit
import SwiftUI

/// Область нажатия мелких кнопок: не меньше 24×24 точки, а вид и раскладка — как были.
///
/// Зачем: кнопка-значок со стилем `.borderless`, `.plain` или `.link` нажимается ровно по размеру своего рисунка —
/// «глаз» в «Паролях» был около 20×13 точек, «скопировать» — 16×18. Попасть в такое мышью трудно.
///
/// Как пользоваться (SwiftUI): вместо `.buttonStyle(.borderless)` писать `.buttonStyle(.hitBorderless)`,
/// вместо `.plain` — `.hitPlain`, вместо `.link` — `.hitLink`. Две кнопки рядом делят промежуток между собой:
/// левой — `trailing: половина промежутка`, правой — `leading: половина промежутка`; недостающее добирается с другой стороны.
/// В AppKit — `HitAreaButton` с полем `hitOutset` (и `HitAreaStack`, если кнопки лежат в `NSStackView`).
///
/// Сторож по исходникам — `WHitAreaU2Tests`: новая кнопка с «голым» мелким стилем без записи в списке исключений не пройдёт.
enum HitArea {
    /// Наименьшая сторона области нажатия, точек.
    static let side: CGFloat = 24
    /// Подсветка под указателем: насколько она шире рисунка с каждой стороны, наименьшая сторона и скругление.
    static let glowOutset: CGFloat = 2
    static let glowSide: CGFloat = 22
    static let glowRadius: CGFloat = 5
    static var glowColor: Color { Color.primary.opacity(0.09) }
    /// Выключатель для проверок «до и после»: при `true` кнопки нажимаются по-старому, ровно по рисунку.
    /// В работе программы не меняется.
    @MainActor static var isOff = false
    /// Для проверок вида: подложка под указателем показана всегда (указатель в проверках навести нельзя).
    @MainActor static var glowAlways = false
}

// MARK: - SwiftUI

extension HitArea {
    /// Поля вокруг рисунка размером `size`, с которыми область нажатия становится не меньше 24×24.
    /// Сдвиг рисунка внутри области кратен `step` — одной точке экрана (на Retina это полточки): рисунок попадает
    /// в те же точки экрана, что и раньше, и не мутнеет.
    static func outset(for size: CGSize, leading: CGFloat?, trailing: CGFloat?, vertical: CGFloat?, step: CGFloat = 1) -> EdgeInsets {
        let needW = max(0, side - size.width), needH = max(0, side - size.height)
        let step = step > 0 ? step : 1
        var o = EdgeInsets()
        switch (leading, trailing) {
        case let (l?, t?): o.leading = l; o.trailing = t
        case let (l?, nil): o.leading = l; o.trailing = max(0, needW - l)
        case let (nil, t?): o.trailing = t; o.leading = (max(0, needW - t) / step).rounded(.up) * step
        case (nil, nil): o.leading = (needW / 2 / step).rounded(.down) * step; o.trailing = needW - o.leading
        }
        if let vertical { o.top = vertical; o.bottom = vertical } else { o.top = (needH / 2 / step).rounded(.down) * step; o.bottom = needH - o.top }
        return o
    }
}

/// Обёртка над системным стилем кнопки: рисует её как раньше, а нажимать даёт шире.
///
/// Устройство: место в раскладке занимает невидимая копия подписи (размер и базовая линия прежние), а сама кнопка
/// лежит поверх неё и шире её — соседей не сдвигает и строку не растит. Запоминать размер не нужно, лишних перерисовок нет.
struct HitAreaStyle<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let base: Base
    /// Предел расширения влево и вправо (`nil` — поровну с обеих сторон до 24 точек). Задан один — недостающее уходит на другую сторону.
    var leading: CGFloat?
    var trailing: CGFloat?
    /// Предел расширения вверх и вниз (`nil` — до 24 точек). Нужен, когда строки с кнопками идут чаще, чем через 24 точки.
    var vertical: CGFloat?
    /// Лёгкая подложка под указателем — кнопкам-значкам, у которых своей подсветки нет.
    var glow = false

    func makeBody(configuration: Configuration) -> some View {
        HitAreaBody(style: self, configuration: configuration)
    }
}

private struct HitAreaBody<Base: PrimitiveButtonStyle>: View {
    let style: HitAreaStyle<Base>
    let configuration: PrimitiveButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let step = 1 / max(1, displayScale)
        if HitArea.isOff {
            Button(role: configuration.role, action: configuration.trigger) { configuration.label }.buttonStyle(style.base)
        } else {
            HitAreaOuter(leading: style.leading, trailing: style.trailing, vertical: style.vertical, step: step) {
                configuration.label.hidden().accessibilityHidden(true)   // копия подписи только держит место
                Button(role: configuration.role, action: configuration.trigger) {
                    HitAreaInner(leading: style.leading, trailing: style.trailing, vertical: style.vertical, step: step) { configuration.label }
                        .contentShape(Rectangle())
                }
                .buttonStyle(style.base)
                .onHover { hovering = $0 }
            }
            .background {
                if style.glow, hovering || HitArea.glowAlways, isEnabled {
                    RoundedRectangle(cornerRadius: HitArea.glowRadius).fill(HitArea.glowColor).accessibilityHidden(true)
                        .frame(minWidth: HitArea.glowSide - 2 * HitArea.glowOutset, minHeight: HitArea.glowSide - 2 * HitArea.glowOutset)
                        .padding(-HitArea.glowOutset)
                }
            }
        }
    }
}

/// Внутри кнопки: подпись и поля вокруг неё — вместе это область нажатия.
private struct HitAreaInner: Layout {
    let leading: CGFloat?
    let trailing: CGFloat?
    let vertical: CGFloat?
    let step: CGFloat

    /// Размер подписи и поля вокруг неё при таком предложении места. Заданные поля из предложения вычитаются —
    /// подпись, которая тянется во всю ширину (строка карточки), занимает ровно прежнее место.
    private func measure(_ proposal: ProposedViewSize, _ label: LayoutSubview) -> (CGSize, EdgeInsets) {
        let fixedW = (leading ?? 0) + (trailing ?? 0), fixedH = 2 * (vertical ?? 0)
        let inner = ProposedViewSize(width: proposal.width.map { max(0, $0 - fixedW) }, height: proposal.height.map { max(0, $0 - fixedH) })
        let size = label.sizeThatFits(inner)
        return (size, HitArea.outset(for: size, leading: leading, trailing: trailing, vertical: vertical, step: step))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let label = subviews.first else { return .zero }
        let (size, o) = measure(proposal, label)
        return CGSize(width: size.width + o.leading + o.trailing, height: size.height + o.top + o.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let label = subviews.first else { return }
        let (size, o) = measure(proposal, label)
        label.place(at: CGPoint(x: bounds.minX + o.leading, y: bounds.minY + o.top), proposal: ProposedViewSize(size))
    }
}

/// Снаружи: место занимает невидимая копия подписи (первая), кнопка (вторая) лежит поверх и шире на те же поля.
private struct HitAreaOuter: Layout {
    let leading: CGFloat?
    let trailing: CGFloat?
    let vertical: CGFloat?
    let step: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        let o = HitArea.outset(for: bounds.size, leading: leading, trailing: trailing, vertical: vertical, step: step)
        subviews[1].place(at: CGPoint(x: bounds.minX - o.leading, y: bounds.minY - o.top),
                          proposal: ProposedViewSize(width: bounds.width + o.leading + o.trailing, height: bounds.height + o.top + o.bottom))
    }
}

extension PrimitiveButtonStyle where Self == HitAreaStyle<BorderlessButtonStyle> {
    /// Кнопка-значок без рамки: область нажатия не меньше 24×24, под указателем — лёгкая подложка.
    static var hitBorderless: Self { .init(base: .borderless, glow: true) }
    /// То же для кнопок, стоящих рядом: пределы расширения в сторону соседа (или края ячейки таблицы).
    static func hitBorderless(leading: CGFloat? = nil, trailing: CGFloat? = nil, vertical: CGFloat? = nil, glow: Bool = true) -> Self {
        .init(base: .borderless, leading: leading, trailing: trailing, vertical: vertical, glow: glow)
    }
}

extension PrimitiveButtonStyle where Self == HitAreaStyle<PlainButtonStyle> {
    /// Кнопка без оформления: область нажатия не меньше 24×24. Своя подсветка — дело подписи.
    static var hitPlain: Self { .init(base: .plain) }
    static func hitPlain(leading: CGFloat? = nil, trailing: CGFloat? = nil, vertical: CGFloat? = nil, glow: Bool = false) -> Self {
        .init(base: .plain, leading: leading, trailing: trailing, vertical: vertical, glow: glow)
    }
}

extension PrimitiveButtonStyle where Self == HitAreaStyle<LinkButtonStyle> {
    /// Кнопка-ссылка: область нажатия выше строки текста (до 24 точек), вид прежний.
    static var hitLink: Self { .init(base: .link) }
    static func hitLink(leading: CGFloat? = nil, trailing: CGFloat? = nil, vertical: CGFloat? = nil) -> Self {
        .init(base: .link, leading: leading, trailing: trailing, vertical: vertical)
    }
}

// MARK: - AppKit

extension HitArea {
    /// Поля вокруг вида поменялись: само место (рисунок, ряд) остаётся где было, меняется только рамка вокруг него.
    /// Вид, который ещё не расставлен, получит рамку с новыми полями при первой раскладке.
    @MainActor static func reframe(_ view: NSView, from old: NSEdgeInsets, to new: NSEdgeInsets) {
        let f = view.frame
        let place = NSRect(x: f.minX + old.left, y: f.minY + old.bottom, width: f.width - old.left - old.right, height: f.height - old.top - old.bottom)
        guard place.width > 0, place.height > 0 else { return }
        view.frame = NSRect(x: place.minX - new.left, y: place.minY - new.bottom,
                            width: place.width + new.left + new.right, height: place.height + new.top + new.bottom)
    }
}

/// Кнопка-значок AppKit: рисуется как раньше, а нажимается шире — на `hitOutset` с каждой стороны.
///
/// В автораскладке ограничения по-прежнему относятся к самому рисунку (`alignmentRectInsets`), рамка же кнопки больше;
/// при ручной расстановке рамку задаёт `setVisualFrame`. Рисует кнопка только внутри `visualRect`.
@MainActor
class HitAreaButton: NSButton {
    /// Насколько область нажатия шире рисунка. Сверху и снизу — одинаково (кнопка «перевёрнута» по вертикали).
    var hitOutset = NSEdgeInsets() {
        didSet {
            guard !NSEdgeInsetsEqual(oldValue, hitOutset) else { return }
            HitArea.reframe(self, from: oldValue, to: hitOutset)
            needsDisplay = true
        }
    }

    override class var cellClass: AnyClass? {
        get { HitAreaButtonCell.self }
        set {}
    }

    override var alignmentRectInsets: NSEdgeInsets { hitOutset }
    /// `NSControl` считает свой размер как «размер ячейки минус поля» — возвращаем поля обратно: рисунок занимает столько же, сколько раньше.
    override var intrinsicContentSize: NSSize {
        let s = super.intrinsicContentSize
        return NSSize(width: s.width == NSView.noIntrinsicMetric ? s.width : s.width + hitOutset.left + hitOutset.right,
                      height: s.height == NSView.noIntrinsicMetric ? s.height : s.height + hitOutset.top + hitOutset.bottom)
    }

    /// Размер самого рисунка — каким кнопка была бы без добавленных полей.
    var naturalSize: NSSize { cell?.cellSize ?? .zero }

    /// Где кнопка рисуется (в своих координатах): рамка без добавленных полей.
    var visualRect: NSRect {
        NSRect(x: bounds.minX + hitOutset.left, y: bounds.minY + hitOutset.top,
               width: max(0, bounds.width - hitOutset.left - hitOutset.right), height: max(0, bounds.height - hitOutset.top - hitOutset.bottom))
    }

    /// Ручная расстановка: `rect` — место рисунка в координатах родителя, рамка кнопки выйдет шире на `hitOutset`.
    func setVisualFrame(_ rect: NSRect) {
        frame = NSRect(x: rect.minX - hitOutset.left, y: rect.minY - hitOutset.bottom,
                       width: rect.width + hitOutset.left + hitOutset.right, height: rect.height + hitOutset.top + hitOutset.bottom)
    }
}

/// Ячейка `HitAreaButton`: рисует в прежнем месте, сколько бы полей ни добавили вокруг.
final class HitAreaButtonCell: NSButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.draw(withFrame: (controlView as? HitAreaButton)?.visualRect ?? cellFrame, in: controlView)
    }
}

/// Ряд кнопок-значков: сам ряд в раскладке прежний, а его рамка шире — иначе она обрезала бы области нажатия своих кнопок.
@MainActor
final class HitAreaStack: NSStackView {
    var hitOutset = NSEdgeInsets() {
        didSet { if !NSEdgeInsetsEqual(oldValue, hitOutset) { HitArea.reframe(self, from: oldValue, to: hitOutset) } }
    }
    override var alignmentRectInsets: NSEdgeInsets { hitOutset }
}
