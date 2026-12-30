import SwiftUI

/// Строка пульта и раздела «Прогрев»: «С запуска открыто больше 150 профилей…» с кнопкой «Завершить Kaban».
/// Видна, только когда достигнут порог запаса WebKit (`StoreBudget`); ничего не блокирует.
struct StoreBudgetLine: View {
    @State private var tick = 0

    var body: some View {
        let _ = tick
        Group {
            if BrowserApp.shared.registry.isOverBudget {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(StoreBudget.notice).font(.callout).summaryLineText()
                    Spacer(minLength: 0)
                    Button(StoreBudget.quitTitle) { StoreBudget.quit() }.fixedSize().help(StoreBudget.quitHint)
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanStoreBudgetChanged)) { _ in tick += 1 }
    }
}

/// Счётчик в подвале бокового меню пульта: «Открыто с запуска: 120 из 150» и кнопка «Перезапустить Kaban».
/// Пока открыто меньше двух третей порога, его нет вовсе (`StoreBudget.counter`); ближе к порогу — со значком.
struct StoreBudgetCounter: View {
    @State private var tick = 0

    var body: some View {
        let _ = tick
        Group {
            if let c = StoreBudget.counter {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        if c.warns {
                            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).accessibilityHidden(true)
                        }
                        Text(StoreBudget.counterTitle(c)).monospacedDigit()
                            .foregroundStyle(c.warns ? Color.primary : Color.secondary)
                            .summaryLineText()
                    }
                    .font(.caption)
                    .help(StoreBudget.counterHint)
                    Button(StoreBudget.restartTitle) { AppRelaunch.request() }
                        .controlSize(.small)
                        .help(StoreBudget.restartHint)
                }
                .padding(.horizontal, 12).padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanStoreBudgetCounted)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .kabanStoreBudgetChanged)) { _ in tick += 1 }
    }
}

extension View {
    /// Текст общей строки пульта: кнопки справа не сжимаются, а текст в узком пульте переносится на вторую строку,
    /// а не обрывается на первом слове.
    /// Предел строк обязателен: без него `fixedSize` по высоте при расчёте наименьшего размера окна даёт столбик в тысячи
    /// точек, и раздел уезжает за край окна (`WPaneFitL1Tests`).
    func summaryLineText() -> some View {
        lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
}
