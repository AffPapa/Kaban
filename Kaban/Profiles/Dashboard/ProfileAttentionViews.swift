import SwiftUI

/// Строки над таблицей профилей про состояние: в списке «Требует внимания» — что не так и одна кнопка починки на
/// каждый вид беды; в «Запущенных» — раскладка окон и «Закрыть все окна профилей». В остальных разделах их нет.
struct ProfileStateLines: View {
    @ObservedObject var model: ProfilesModel
    @ObservedObject private var attention = ProfileAttention.shared
    @ObservedObject private var proxies = ProxiesWindow.model

    var body: some View {
        // Список «Требует внимания» и то же условие в фильтре или в своём списке: починка одной кнопкой нужна везде.
        if (attention.isOn && model.section == .all) || (model.quickFilter.attention && model.section != .archived) {
            AttentionLines(rows: model.rows, checking: !proxies.checking.isEmpty)
        } else if model.section == .running, !model.rows.isEmpty {
            OpenWindowsLine()
        }
    }
}

/// Что показать над списком «Требует внимания»: по строке на каждую починку, которая кому-то из строк поможет.
struct AttentionSummary: Equatable {
    struct Line: Equatable, Identifiable {
        var fix: ProfileHealth.Fix
        var profiles: [UUID]
        var id: ProfileHealth.Fix { fix }
    }

    var lines: [Line] = []
    /// Сколько строк с красным светофором.
    var bad = 0
    var total = 0

    /// Порядок строк: сначала то, без чего профиль не откроется.
    static let order: [ProfileHealth.Fix] = [.giveProxy, .recheckProxy, .acceptCountry, .renewProxy, .fitDevice]

    /// Один проход по строкам: строка над таблицей пересчитывается на каждом шаге проверки прокси.
    init(_ rows: [ProfileRow]) {
        total = rows.count
        var byFix: [ProfileHealth.Fix: [UUID]] = [:]
        for r in rows {
            var red = false
            for f in r.health.findings {
                if f.issue.level == .bad { red = true }
                // Две беды с одной починкой — профиль в строке один раз.
                if let fix = f.fix, byFix[fix]?.last != r.id { byFix[fix, default: []].append(r.id) }
            }
            if red { bad += 1 }
        }
        for fix in Self.order {
            if let ids = byFix[fix], !ids.isEmpty { lines.append(Line(fix: fix, profiles: ids)) }
        }
    }

    static func text(_ fix: ProfileHealth.Fix, _ n: Int) -> String {
        switch fix {
        case .giveProxy: String(localized: "Без прокси, напрямую не ходят: \(n)")
        case .recheckProxy: String(localized: "Прокси не отвечает или давно не проверен: \(n)")
        case .fitDevice: String(localized: "Устройство не подходит к прокси: \(n)")
        case .acceptCountry: String(localized: "Прокси сменил страну, пока профиль был закрыт: \(n)")
        case .renewProxy: String(localized: "Кончается оплата прокси: \(n)")
        }
    }

    static func button(_ fix: ProfileHealth.Fix) -> String {
        switch fix {
        case .giveProxy: String(localized: "Дать свободные прокси")
        case .recheckProxy: String(localized: "Перепроверить")
        case .fitDevice: String(localized: "Подобрать устройство")
        case .acceptCountry: String(localized: "Оставить новую страну")
        case .renewProxy: String(localized: "Оплачен до…")
        }
    }

    static func help(_ fix: ProfileHealth.Fix) -> String {
        switch fix {
        case .giveProxy: String(localized: "Каждому профилю без прокси — свой свободный рабочий прокси")
        case .recheckProxy: String(localized: "Проверить прокси этих профилей ещё раз")
        case .fitDevice: String(localized: "Поставить часовой пояс и место как у прокси. Только у профилей с маскировкой «Авто»")
        case .acceptCountry: String(localized: "Больше не предупреждать об этой стране. Нужна прежняя — смените адрес или прокси")
        case .renewProxy: String(localized: "Продлили прокси — запишите новую дату")
        }
    }

    @MainActor static func perform(_ fix: ProfileHealth.Fix, _ ids: [UUID]) {
        switch fix {
        case .giveProxy: ProfileAttention.giveProxy(ids)
        case .recheckProxy: ProfileAttention.recheck(ids)
        case .fitDevice: ProfileAttention.fitDevices(ids)
        case .acceptCountry: ProxyNotes.acceptCountry(ProfileAttention.proxies(ids, by: fix))
        case .renewProxy: ProxyDueSheet.show(ProfileAttention.proxies(ids, by: fix))
        }
    }
}

private struct AttentionLines: View {
    let rows: [ProfileRow]
    /// Идёт проверка прокси — «Перепроверить» ждёт её конца.
    let checking: Bool

    var body: some View {
        let s = AttentionSummary(rows)
        VStack(spacing: 0) {
            ForEach(s.lines) { line in
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(verbatim: AttentionSummary.text(line.fix, line.profiles.count)).font(.callout).monospacedDigit().summaryLineText()
                    Spacer(minLength: 0)
                    if line.fix == .recheckProxy, checking {
                        ProgressView().controlSize(.small).accessibilityLabel(Text("Прокси проверяются"))
                    }
                    Button(AttentionSummary.button(line.fix)) { AttentionSummary.perform(line.fix, line.profiles) }
                        .fixedSize()
                        .disabled(line.fix == .recheckProxy && checking)
                        .help(AttentionSummary.help(line.fix))
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
            }
            if !s.lines.isEmpty { Divider() }
        }
    }
}

/// Строка раздела «Открытые»: сколько окон открыто, «Разложить сеткой» и «Закрыть все окна профилей».
private struct OpenWindowsLine: View {
    var body: some View {
        let windows = BrowserApp.shared.windows.profileWindows.count
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Открыто окон: \(windows)").font(.callout).monospacedDigit().summaryLineText()
                Spacer(minLength: 0)
                Button("Разложить сеткой") { WorkSet.tileOpenWindows() }
                    .fixedSize().help("Разложить открытые окна по экрану без наложения")
                Button(WorkSetActions.closeAllTitle) { ProfileCloseGuard.closeAll() }
                    .fixedSize().help("Закрыть окна всех профилей. Пульт останется; окна можно вернуть — ⌘Z")
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
            Divider()
        }
    }
}

/// Пустой список «Требует внимания»: спокойная надпись вместо «Профилей нет».
struct AttentionEmptyState: View {
    var body: some View {
        ContentUnavailableView {
            Label("Всё в порядке", systemImage: "checkmark.circle")
        } description: {
            Text("Прокси отвечают, устройства подходят к прокси — по итогам последних проверок.")
        } actions: {
            Button("Все профили") { ProfilesWindow.model.resetFilter() }
        }
    }
}
