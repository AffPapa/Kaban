import SwiftUI

/// Кнопка «выбрать профиль»: по щелчку — всплывающий список с поиском (`ProfileChooserList`).
/// Ставится там, где раньше было меню из всех профилей: меню на тысячи пунктов строилось секундами при каждом
/// показе раздела, а список рисует только видимые строки и только когда его открыли.
struct ProfilePickButton<Content: View>: View {
    /// Профиль, отмеченный в списке галочкой (обычно текущий).
    var selected: UUID?
    var excluded: UUID? = nil
    let onSelect: (UUID) -> Void
    @ViewBuilder let label: () -> Content
    @State private var open = false

    var body: some View {
        Button(action: { open.toggle() }, label: label)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ProfileChooserList(selected: selected, excluded: excluded) { id in
                    open = false
                    onSelect(id)
                }
            }
    }
}

/// Середина раздела данных, пока профиль не выбран: выбрать его можно прямо здесь, а не искать кнопку вверху.
struct ProfileMissingPane: View {
    let note: LocalizedStringKey
    let onSelect: (UUID) -> Void

    var body: some View {
        EmptyPane("Выберите профиль", "person.crop.circle.badge.questionmark", note) {
            ProfilePickButton(selected: nil, onSelect: onSelect) { Text("Выбрать профиль…") }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Подпись «название, справа значок» — для кнопок выбора (стрелки вверх-вниз после названия).
struct TitleThenIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}
