// «Давно не открывали» на «Главной»: сколько профилей не запускали 7 и 30 дней; щелчок отбирает их в таблице профилей.
import SwiftUI

extension PultScale {
    /// Блок «Давно не открывали» нужен, когда профилей уже много, чтобы терять их из виду; до девяти — нет.
    static func showsIdle(_ profiles: Int) -> Bool { !isQuiet(profiles) }
}

@MainActor
enum HomeIdle {
    /// Два порога: неделя и месяц.
    static let days = [7, 30]
    /// Блок показан с «Главной», а не поставлен руками: «Все профили» его отбор забывают (как «Все закреплённые»).
    static var shownByHome = false

    /// Тот же отбор, что «Давно не открывался» в фильтре таблицы (`ProfileQuickFilter.idleDays`): последний запуск —
    /// `days` суток назад или раньше; ни разу не запускали — тоже. Число на «Главной» и строки таблицы совпадают.
    nonisolated static func isIdle(_ p: Profile, days: Int, now: Date) -> Bool {
        guard let opened = p.lastOpenedAt else { return true }
        return opened <= now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func filter(days: Int) -> ProfileQuickFilter { ProfileQuickFilter(idleDays: days) }
    static func matches(_ f: ProfileQuickFilter) -> Bool { days.contains { f == filter(days: $0) } }

    static func title(days: Int) -> String { days == 7 ? String(localized: "Больше 7 дней") : String(localized: "Больше 30 дней") }

    /// Щелчок по строке. Таблица под плитками на «Главной» — отбираем в ней (ещё раз — снова все); иначе — раздел «Профили».
    static func open(days: Int) {
        if HomeTable.isOn { HomeTable.toggle(filter(days: days)) } else { ControlCenter.model.showIdle(days: days) }
    }
}

extension ControlCenterModel {
    /// «Давно не открывали»: «Все профили» с одним условием. Прежний фильтр раздела не забывается и вернётся при уходе.
    func showIdle(days: Int) {
        sidebarSelection = .profiles(.all)
        let m = ProfilesWindow.model
        m.recallingView = true
        m.query = ""
        m.quickFilter = HomeIdle.filter(days: days)
        m.recallingView = false
        HomeIdle.shownByHome = true
    }

    /// Человек пошёл в «Профили» сам — отбора с «Главной» больше нет. Свой такой же отбор, поставленный руками, остаётся.
    func leaveIdle() {
        let m = ProfilesWindow.model
        guard HomeIdle.shownByHome else { return }
        HomeIdle.shownByHome = false
        guard m.activeList == nil, HomeIdle.matches(m.quickFilter) else { return }
        m.recallingView = true
        m.quickFilter = ProfileQuickFilter()
        m.recallingView = false
        m.recallView()
    }
}

/// Строка блока: «Больше 7 дней — 14». Одна строка текста и число.
struct HomeIdleRow: View {
    let days: Int
    let count: Int
    var compact = false

    var body: some View {
        Button { HomeIdle.open(days: days) } label: {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 24)
                Text(verbatim: HomeIdle.title(days: days))
                Spacer(minLength: 8)
                Text(verbatim: String(count)).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .lineLimit(1)
            .homeRow(compact: compact)
        }
        .buttonStyle(.hitPlain)
        .help("Показать эти профили в таблице")
        .accessibilityElement(children: .combine)
    }
}

/// Одна или две строки на общей подложке; строка без профилей не рисуется.
struct HomeIdleCard: View {
    struct Line: Identifiable { let days: Int; let count: Int; var id: Int { days } }
    let idle7: Int
    let idle30: Int
    var compact = false
    var at: HomeSpot?
    var radius: CGFloat = 10

    static func lines(_ idle7: Int, _ idle30: Int) -> [Line] { [Line(days: 7, count: idle7), Line(days: 30, count: idle30)].filter { $0.count > 0 } }

    var body: some View {
        HomeCard(Self.lines(idle7, idle30)) { l in
            HomeIdleRow(days: l.days, count: l.count, compact: compact)
                .homeSpot(HomeSpot(block: HomeBlock.stale.rawValue, kind: .idle(l.days)), at: at, radius: radius)
        }
    }
}
