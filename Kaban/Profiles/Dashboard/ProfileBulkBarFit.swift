import AppKit
import SwiftUI

/// Вид полосы массовых действий по ширине пульта: `full` — все частые действия кнопками; `compact` — без
/// «Группы», «Тегов», «Синхронизировать окна» и «В архив»; `short` — «Открыть», «Прокси», «Прогреть»; `tiny` — только
/// «Открыть». Остальное всегда в «Ещё».
enum BulkBarVariant: Int, CaseIterable, Comparable, Sendable {
    case full, compact, short, tiny
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Какой вид полосы массовых действий помещается по ширине — без того, чтобы строить и мерить все три на каждую
/// перерисовку пульта.
///
/// Ширина каждого вида зависит только от подписей кнопок (языка и шрифта), а не от выделенных профилей. Поэтому она
/// измеряется один раз за запуск — вне экрана, в момент первого появления полосы, — и дальше вид выбирается простым
/// сравнением с шириной пульта. Выбор тот же, что делала система (`ViewThatFits`): первый вид, который помещается;
/// с запасом в `slack` точек — в спорном случае берётся вид поуже.
@MainActor
enum BulkBarFit {
    /// Ширина полосы (она же ширина таблицы профилей); 0 — пульт ещё не раскладывался.
    static var barWidth: CGFloat = 0
    /// Ширина подписи «Выбрано: N» по числу цифр в N (измеренная на экране).
    static var countWidths: [Int: CGFloat] = [:]
    /// Ширины видов: для обычных разделов и для архива (там другие кнопки).
    private static var widths: [Bool: [BulkBarVariant: CGFloat]] = [:]
    /// Измерение не удалось (ширины не по убыванию): полосу и дальше подбирает система.
    private static var failed: Set<Bool> = []
    /// Запас при сравнении, точки.
    static let slack: CGFloat = 2
    /// Всё в полосе, кроме подписи и кнопок: поля (12 + 12), промежутки (10 + 10) и наименьшая распорка (6).
    static let chrome: CGFloat = 12 + 12 + 10 + 10 + 6

    /// Сколько раз ширины видов измерялись (для тестов: один раз на вид раздела).
    private(set) static var measurements = 0
    /// Сколько раз строился набор кнопок полосы (для тестов: одна перерисовка — один вид, а не три).
    private(set) static var builds = 0
    static func noteBuild() { builds &+= 1 }

    /// Вид полосы для нынешней ширины пульта; nil — ширины ещё не известны (подбирает система).
    static func pick(archived: Bool, digits: Int) -> BulkBarVariant? {
        guard barWidth > 0, let known = widths[archived] else { return nil }
        let label = countWidths[digits] ?? estimateCount(digits)
        return pick(room: barWidth - chrome - label, widths: known)
    }

    /// Первый вид, который помещается в `room` точек; не помещается ни один — самый узкий.
    static func pick(room: CGFloat, widths: [BulkBarVariant: CGFloat]) -> BulkBarVariant {
        for v in BulkBarVariant.allCases {
            if let w = widths[v], w + slack <= room { return v }
        }
        return .tiny
    }

    /// Ширина подписи «Выбрано: N», пока она не измерена на экране: тем же шрифтом, с запасом в точку.
    static func estimateCount(_ digits: Int) -> CGFloat {
        let n = Int(String(repeating: "8", count: max(1, min(digits, 9)))) ?? 8
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        return ceil((String(localized: "Выбрано: \(n)") as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    /// Измерить ширины видов (один раз на вид раздела). Зовётся не из построения экрана, а после него.
    static func measure(archived: Bool, model: ProfilesModel) {
        guard widths[archived] == nil, !failed.contains(archived) else { return }
        var out: [BulkBarVariant: CGFloat] = [:]
        for v in BulkBarVariant.allCases {
            let host = NSHostingView(rootView: BulkBarButtons(model: model, ids: [], archived: archived, variant: v)
                .controlSize(.small).fixedSize())
            out[v] = ceil(host.fittingSize.width)
        }
        measurements += 1
        let sizes = BulkBarVariant.allCases.compactMap { out[$0] }
        guard sizes.allSatisfy({ $0 > 0 }), zip(sizes, sizes.dropFirst()).allSatisfy({ $0 >= $1 }) else {
            failed.insert(archived)
            return
        }
        widths[archived] = out
    }

    /// Ширины видов (для тестов).
    static func measured(archived: Bool) -> [BulkBarVariant: CGFloat]? { widths[archived] }
}
