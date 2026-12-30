// Раздел пульта «Почта». Название, поиск писем, «+ Ящик», «Проверить» и «…» — в строке окна (`PaneTop`, G6).
// В разделе: выбор ящика и «Писем · N», строка вкладок-видов, ниже одна скруглённая плашка — слева список писем, справа письмо.
// Узкое окно: письмо заменяет список («Назад»). Пусто — одна кнопка. Запертый Kaban — только «Отпереть», без имён и писем.
// Верх раздела — `MailHead.swift`, список — `MailList.swift` и `MailTable.swift`, письмо — `MailMessageView.swift`,
// модель — `MailModel.swift`, слова — `MailWords.swift`, общие типы — `Kaban/Mail/MailTypes.swift`.
import AppKit
import SwiftUI

struct MailPane: View {
    @ObservedObject var model: MailModel

    init(model: MailModel = .shared) { self.model = model }

    var body: some View {
        Group {
            if !model.loadedOnce {
                Color.clear
            } else if model.locked {
                MailLockedState(model: model)
            } else if model.boxes.isEmpty && model.panel == nil {
                EmptyPane("Ящиков пока нет", ControlPane.mail.systemImage,
                          "Добавьте ящик Gmail, Яндекса или другого сервера — письма и коды подтверждения появятся здесь. Kaban только читает почту: на сервере ничего не меняется.") {
                    Button("Добавить ящик") { model.panel = .add }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(MailPlate())
                .padding(MailLayout.padding(wide: false))
            } else {
                MailColumns(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.reload() }
        // Верх раздела — в строке окна. Enter в поиске: запрос уходит сразу, ввод возвращается списку писем.
        .paneTop(.mail, Self.top(model))
        .onSubmit(of: .search) { model.commitSearch(); model.focusList() }
    }
}

/// Размеры раздела.
enum MailLayout {
    /// С этой ширины раздела письмо стоит рядом со списком; уже — заменяет его.
    static let wideFrom: CGFloat = 900
    static let listMin: CGFloat = 340
    static let listMax: CGFloat = 430
    static let radius: CGFloat = 12

    static func isWide(_ width: CGFloat) -> Bool { width >= wideFrom }
    /// Поля раздела вокруг плашки — как у «Документов».
    static func padding(wide: Bool) -> CGFloat { wide ? 16 : 12 }
    /// Ширина списка в плашке, когда письмо стоит рядом: чуть больше трети, в разумных пределах.
    static func listWidth(_ width: CGFloat) -> CGFloat {
        min(listMax, max(listMin, ((width - padding(wide: true) * 2) * 0.38).rounded()))
    }
}

/// Плашка: мягкий фон, тонкая рамка, скругление — на ней стоят список и письмо.
struct MailPlate: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: MailLayout.radius)
        content
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1) }
    }
}

struct MailColumns: View {
    @ObservedObject var model: MailModel

    var body: some View {
        GeometryReader { geo in
            let wide = MailLayout.isWide(geo.size.width)
            VStack(alignment: .leading, spacing: 0) {
                MailHead(model: model, wide: wide)
                MailTabs(model: model).padding(.top, 10)
                if model.panel == nil, model.source != .broken { MailTroubleLine(model: model) }
                content(wide: wide, width: geo.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(MailPlate())
                    .padding(.top, 8)
            }
            .padding(MailLayout.padding(wide: wide))
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .onAppear { model.isWide = wide }
            .onChange(of: wide) { _, now in model.isWide = now }
        }
        .background(MailKeyCatcher(model: model, focus: model.listFocus))
        .onChange(of: model.searchFocus) { _, _ in if model.panel == nil { MailPane.focusSearch() } }
    }

    @ViewBuilder private func content(wide: Bool, width: CGFloat) -> some View {
        if let panel = model.panel {
            MailPanelHost(model: model, kind: panel)
        } else if model.source == .broken {
            MailBrokenList(model: model)
        } else if model.source == .view(.codes) {
            MailList(model: model)
        } else if wide {
            HStack(spacing: 0) {
                MailList(model: model).frame(width: MailLayout.listWidth(width))
                Divider()
                MailMessageColumn(model: model, showsBack: false)
            }
        } else if model.opened != nil {
            MailMessageColumn(model: model, showsBack: true)
        } else {
            MailList(model: model)
        }
    }
}

/// Клавиши списка писем: вид принимает их, только когда сам держит ввод (после нажатия на строку списка).
/// Поле поиска, поля панелей и сочетания меню получают свои клавиши как обычно — перехвата событий здесь нет.
struct MailKeyCatcher: NSViewRepresentable {
    let model: MailModel
    /// Растёт, когда список просит ввод себе (нажали на строку).
    let focus: Int

    func makeNSView(context: Context) -> MailKeyView {
        let view = MailKeyView()
        view.model = model
        view.seen = focus
        return view
    }

    func updateNSView(_ view: MailKeyView, context: Context) {
        view.model = model
        guard view.seen != focus else { return }
        view.seen = focus
        view.window?.makeFirstResponder(view)
    }
}

final class MailKeyView: NSView {
    weak var model: MailModel?
    var seen = 0

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let model, let action = MailKeys.action(keyCode: event.keyCode, modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask), editing: false),
              model.takes(action) else { return super.keyDown(with: event) }
        model.perform(action)
    }
}
