import SwiftUI

/// Журнал прогрева: «Очередь запусков» внизу раздела — строки запусков и по щелчку журнал страниц выбранного.
/// Только показывает `RobotQueue` и управляет запусками (пауза, стоп, показать окно); что и для кого запускать — не здесь.
struct RobotRunsPanel: View {
    @ObservedObject var model: RobotSetupModel
    @ObservedObject var queue: RobotQueue

    var body: some View {
        let active = queue.busyCount
        return VStack(spacing: 0) {
            HStack {
                Text("Очередь запусков").font(.headline)
                if queue.runs.isEmpty {
                    Text("Пусто. Отметьте профили и нажмите «Запустить»").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else { Text("в работе \(active) из \(queue.runs.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                if !queue.runs.isEmpty {
                    let again = queue.retryable.map(\.profileID)
                    if !again.isEmpty {
                        Button(String(localized: "Повторить неудачные") + " (\(again.count))") { if RobotWindow.confirmDirect(again) { queue.retryFailed() } }
                            .help("Запустить те же сайты для профилей, у которых прогрев не вышел")
                    }
                    Button("Остановить все") { queue.stopAll() }.disabled(active == 0)
                    Button("Очистить список") { queue.clearFinished() }.disabled(queue.runs.count == active)
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            if !queue.runs.isEmpty { Divider() }
            AutoWarmSummaryLine()
            WarmLeftoverLine(queue: queue)
            StoreBudgetLine()
            if !queue.runs.isEmpty {
                HStack(spacing: 0) {
                    List(queue.runs, selection: $model.focusRun) { r in RunRow(run: r).tag(r.id) }
                        .frame(minWidth: 300, maxWidth: .infinity)
                    if let id = model.focusRun, let r = queue.runs.first(where: { $0.id == id }) {
                        Divider()
                        RunLog(run: r).frame(minWidth: 240, idealWidth: 320, maxWidth: 420)
                    }
                }
            }
        }
    }
}

/// Прокси профиля в списке робота: флаг и название, «без прокси» (оранжевым, у «Личного» серым: для него это норма) или «прокси не отвечает» (красным).
struct RobotProxyBadge: View {
    let proxy: ProxyRecord?
    var direct = false
    var body: some View {
        if let x = proxy {
            if x.lastStatus == "fail" {
                Text("прокси не отвечает").font(.caption).foregroundStyle(.red).help(x.lastError)
            } else {
                Text(verbatim: "\(x.flag) \(x.display)").font(.caption).foregroundStyle(.secondary).lineLimit(1).help(x.checkedText)
            }
        } else {
            Text("без прокси").font(.caption).foregroundStyle(direct ? Color.secondary : .orange).help("Прогрев пойдёт с IP этого Mac")
        }
    }
}

struct RunRow: View {
    @ObservedObject var run: RobotRun
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(run.profileName) · \(run.preset.name)").fontWeight(.medium)
                    // Проход запустил автомат «Прогрев сам», а не человек.
                    if run.auto { Text("сам").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1).background(Color.secondary.opacity(0.15), in: Capsule()) }
                }
                // Не открывшиеся сайты — оранжевым: «готово» не значит «всё открылось».
                Text(detail).font(.caption).foregroundStyle(run.missed.isEmpty ? Color.secondary : Color.orange).lineLimit(2).help(detail)
                if run.state == .failed, !run.failReason.isEmpty {
                    Text(run.failReason).font(.caption).foregroundStyle(.red).lineLimit(2).help(run.failReason)
                }
            }
            Spacer()
            if run.state == .running { ProgressView(value: Double(run.visited), total: Double(max(run.total, 1))).frame(width: 140) }
            if run.state == .running { Button { run.pause() } label: { Image(systemName: "pause.fill") }.help("Пауза").accessibilityLabel("Пауза") }
            if run.state == .paused { Button { run.resume() } label: { Image(systemName: "play.fill") }.help("Продолжить").accessibilityLabel("Продолжить") }
            if run.state.holdsPlace {
                Button { run.showWindow() } label: { Label("Показать окно", systemImage: "macwindow") }
                    .labelStyle(.titleAndIcon).help("Показать, какой сайт сейчас открыт")
            }
            if run.state.isActive { Button { run.stop() } label: { Image(systemName: "stop.fill") }.help("Стоп").accessibilityLabel("Стоп") }
        }.buttonStyle(.hitBorderless)
    }

    private var detail: String {
        switch run.state {
        case .finished, .stopped, .failed:
            return String(localized: "\(run.state.title) · \(run.sitesText) · куки: было \(run.cookiesBefore) → стало \(run.cookiesAfter)")
        case .queued where BrowserApp.shared.profiles.profile(run.profileID).map({ !BrowserApp.shared.registry.canOpen($0.storeUUID) }) == true:
            return StoreBudget.warmWaits   // запас хранилищ исчерпан: место само не освободится
        default:
            let host = run.current.isEmpty || run.state != .running ? "" : " · \(URL(string: run.current)?.host ?? "")"
            return String(localized: "\(run.state.title) · \(run.sitesText) · куки +\(max(0, run.cookieGain))") + host
        }
    }
}

struct RunLog: View {
    @ObservedObject var run: RobotRun
    var body: some View {
        List(run.log) { e in
            HStack(alignment: .top) {
                Text(e.time.formatted(date: .omitted, time: .standard)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(e.title.isEmpty ? e.url : e.title).lineLimit(1)
                    Text(e.note).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
