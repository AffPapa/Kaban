// Шаги «Как это работает» картинками и перенос длинного текста в разделах.
import SwiftUI

extension View {
    /// Пояснение переносится по словам, но не выше шести строк: без предела расчёт наименьшего размера окна
    /// даёт столбик в тысячи точек (`summaryLineText`, `WPaneFitL1Tests`).
    func wrapped() -> some View { lineLimit(6).fixedSize(horizontal: false, vertical: true) }
}

/// Один шаг объяснения: значок, два-три слова и строка подробнее.
struct HowStep: Identifiable {
    let symbol: String, title: String, text: String
    var id: String { title }
}

/// Объяснение раздела тремя шагами: карточки в ряд (пустой раздел) или строки друг под другом (окошко «Как это работает»).
struct HowStepsRow: View {
    let steps: [HowStep]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { n, s in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: s.symbol).font(.title2).foregroundStyle(Color.accentColor).frame(height: 26)
                        Spacer(minLength: 0)
                        Text(verbatim: "\(n + 1)").font(.title3.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .accessibilityHidden(true)
                    Text(verbatim: s.title).font(.headline)
                    Text(verbatim: s.text).font(.callout).foregroundStyle(.secondary).wrapped()
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Кнопка «Как это работает»: окошко с шагами. Стоит в разделе всегда, чтобы объяснение можно было вернуть.
struct HowItWorksButton: View {
    let steps: [HowStep]
    var note = ""
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: { Label("Как это работает", systemImage: "questionmark.circle") }
            .buttonStyle(.hitBorderless(glow: false))
            .popover(isPresented: $shown, arrowEdge: .bottom) { HowItWorksNote(steps: steps, note: note) }
    }
}

struct HowItWorksNote: View {
    let steps: [HowStep]
    var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { n, s in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: s.symbol).foregroundStyle(Color.accentColor).frame(width: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(n + 1). \(s.title)").font(.headline)
                        Text(verbatim: s.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !note.isEmpty {
                Divider()
                Text(verbatim: note).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }
}
