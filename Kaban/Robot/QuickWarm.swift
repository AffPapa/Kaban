import AppKit
import SwiftUI

/// «Прогреть» одним нажатием: обычный темп, сайты по стране прокси каждого профиля. Путь тот же, что у листа
/// «Прогреть N» (`RobotWarmSheet`): очередь `RobotQueue`, проверка прокси перед проходом, вопрос про адрес этого Mac.
@MainActor
enum QuickWarm {
    /// Больше стольких профилей разом — сначала вопрос.
    static let askFrom = 20

    /// Кого греть, а кого нет и почему.
    struct Plan: Equatable {
        var run: [UUID] = []
        /// Прокси нет, а напрямую профиль не ходит.
        var blocked: [UUID] = []
        /// Уже греются или ждут очереди.
        var busy: [UUID] = []
    }

    static func plan(_ ids: [UUID]) -> Plan {
        var plan = Plan()
        let queue = RobotQueue.shared
        let working = Set(queue.runs.lazy.filter { $0.state.isActive }.map(\.profileID))
        for id in ids {
            guard let p = BrowserApp.shared.usableProfile(id), p.state == .active else { continue }
            if working.contains(id) { plan.busy.append(id) }
            else if p.proxyID == nil, !RobotRun.directAllowed(p, auto: false) { plan.blocked.append(id) }
            else { plan.run.append(id) }
        }
        return plan
    }

    /// Вопросы перед запуском; подменяются в тестах.
    static var confirmDirect: @MainActor ([UUID]) -> Bool = { RobotWindow.confirmDirect($0) }
    static var confirmMany: @MainActor ([UUID]) -> Bool = { manyAlert($0).runModal() == .alertFirstButtonReturn }

    /// Нажали «Прогреть»; с ⌥ — лист с сайтами и темпом. Возвращает, сколько профилей встало в очередь.
    @discardableResult
    static func start(_ ids: [UUID], options: Bool = NSEvent.modifierFlags.contains(.option)) -> Int {
        if options { RobotWindow.show(profiles: ids); return 0 }
        let plan = plan(ids), window = ControlCenter.window
        guard !plan.run.isEmpty else {
            if !plan.blocked.isEmpty {
                Toast.show(verbatim: refusal(plan.blocked), in: window,
                           action: Toast.Action(String(localized: "Дать прокси")) { ProfilesWindow.model.assignFreeWorking(plan.blocked) }, isError: true)
            } else if !plan.busy.isEmpty {
                Toast.show("Эти профили уже прогреваются", in: window)
            }
            return 0
        }
        // Один вопрос, а не два: про адрес этого Mac важнее, число профилей в нём тоже есть.
        if RobotSetupModel.directProfiles(plan.run).isEmpty {
            guard plan.run.count <= askFrom || confirmMany(plan.run) else { return 0 }
        } else {
            guard confirmDirect(plan.run) else { return 0 }
        }
        for (preset, list) in routes(plan.run) { RobotQueue.shared.enqueue(profiles: list, preset: RobotTempo.normal.apply(preset)) }
        var text = String(localized: "Прогрев запущен: профилей \(plan.run.count)")
        if !plan.blocked.isEmpty { text += " · " + String(localized: "без прокси пропущено: \(plan.blocked.count)") }
        Toast.show(verbatim: text, in: window, action: Toast.Action(String(localized: "Стоп")) { stop(plan.run) })
        return plan.run.count
    }

    /// Сайты — по стране прокси самого профиля: в общей пачке русский профиль не идёт по американским сайтам.
    static func routes(_ ids: [UUID]) -> [(preset: RobotPreset, profiles: [UUID])] {
        var out: [(preset: RobotPreset, profiles: [UUID])] = []
        for id in ids {
            let preset = RobotRegion.suggestedPreset(for: [id])
            if let i = out.firstIndex(where: { $0.preset.id == preset.id }) { out[i].profiles.append(id) } else { out.append((preset, [id])) }
        }
        return out
    }

    /// Остановить прогрев этих профилей: и тех, что идут, и тех, что ждут.
    static func stop(_ ids: [UUID]) { RobotQueue.shared.stopByHand(Set(ids)) }

    static func isWarming(_ ids: [UUID]) -> Bool {
        let set = Set(ids)
        return RobotQueue.shared.runs.contains { $0.state.isActive && set.contains($0.profileID) }
    }

    static func refusal(_ blocked: [UUID]) -> String {
        blocked.count == 1
            ? String(localized: "«\(BrowserApp.shared.profiles.profile(blocked[0])?.name ?? "")» не прогреть: прокси нет, а напрямую профиль не ходит")
            : String(localized: "Прогреть нельзя: у профилей нет прокси, а напрямую они не ходят — \(blocked.count)")
    }

    /// «Продолжить» в строке «Прогрев не закончен»: тот же вопрос про адрес этого Mac, что и при запуске.
    @discardableResult
    static func resume() -> Int {
        let queue = RobotQueue.shared
        guard confirmDirect(queue.leftoverProfiles) else { return 0 }
        return queue.resumeLeftover()
    }

    static func manyAlert(_ ids: [UUID]) -> NSAlert {
        NSAlert(String(localized: "Прогреть профили: \(ids.count)?"),
                RobotSetupModel.estimateText(profiles: ids.count, preset: RobotTempo.normal.apply(RobotRegion.suggestedPreset(for: ids))) ?? "",
                buttons: [String(localized: "Прогреть"), String(localized: "Отмена")])
    }
}

/// Пункты меню о прогреве — одни и те же в строке таблицы, полосе выделенных и карточке.
struct WarmMenuItems: View {
    let ids: [UUID]

    var body: some View {
        if QuickWarm.isWarming(ids) {
            Button("Остановить прогрев") { QuickWarm.stop(ids) }
        } else {
            Button("Прогреть") { QuickWarm.start(ids) }
        }
        Button("Прогреть с настройками…") { RobotWindow.show(profiles: ids) }
    }
}

/// Строка над таблицей, пока идёт запущенный человеком прогрев: сколько идёт и ждёт, рядом «Стоп».
struct WarmNowLine: View {
    @ObservedObject private var queue = RobotQueue.shared

    var body: some View {
        let runs = queue.runs.filter { !$0.auto && $0.state.isActive }
        if let shown = Self.fixed ?? (runs.isEmpty ? nil : Self.text(runs)) {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: shown).font(.callout).monospacedDigit().summaryLineText()
                Spacer(minLength: 0)
                Group {
                    Button("Стоп") { QuickWarm.stop(runs.map(\.profileID)) }
                    Button("Подробнее") { ControlCenter.show(.robot()) }
                }
                .fixedSize()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))
        } else {
            WarmLeftoverLine(queue: queue)
        }
    }

    /// Для тестов высоты и картинок: строка без настоящего прогрева.
    static var fixed: String?

    private static func text(_ runs: [RobotRun]) -> String {
        let waiting = runs.filter { $0.state == .queued }.count
        return text(running: runs.count - waiting, waiting: waiting)
    }

    static func text(running: Int, waiting: Int) -> String {
        waiting == 0 ? String(localized: "Прогреваются профили: \(running)") : String(localized: "Прогреваются профили: \(running), ждут: \(waiting)")
    }
}

/// «Прогрев не закончен: осталось профилей N · Продолжить»: ручной прогрев, который оборвало закрытие Kaban.
/// Сам он после запуска не стартует. Строки нет, когда продолжать нечего.
struct WarmLeftoverLine: View {
    @ObservedObject var queue: RobotQueue

    var body: some View {
        let count = Self.fixed ?? queue.leftoverProfiles.count
        if count > 0 {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: Self.text(count)).font(.callout).monospacedDigit().summaryLineText()
                Spacer(minLength: 0)
                Group {
                    Button("Продолжить") { QuickWarm.resume() }
                    Button("Не продолжать") { queue.dropLeftover() }
                }
                .fixedSize()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))
        }
    }

    /// Для тестов высоты: строка без настоящей очереди.
    static var fixed: Int?

    static func text(_ count: Int) -> String { String(localized: "Прогрев не закончен: осталось профилей \(count)") }
}
