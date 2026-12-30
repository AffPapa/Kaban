import AppKit
import SwiftUI

/// Маленькая плавающая панель, пока идёт запись или повтор: что делается сейчас и одна кнопка, чтобы остановить.
/// Замок убирает её вместе с остальными окнами и возвращает после отпирания.
@MainActor
enum ScenarioHUD {
    private(set) static var panel: NSPanel?

    static func show() {
        let p = panel ?? FloatingPanel.make(String(localized: "Сценарии"), ScenarioHUDView(recorder: .shared, runner: .shared),
                                            size: NSSize(width: 340, height: 130), style: .hudWindow, name: "KabanScenarioHUD", corner: .bottomRight)
        panel = p
        KabanLock.shared.front(p)
    }

    /// Работа кончилась — панель уходит.
    static func refresh() {
        guard !ScenarioRecorder.shared.isRecording, !ScenarioRunner.shared.isRunning else { return }
        panel?.orderOut(nil)
    }
}

struct ScenarioHUDView: View {
    @ObservedObject var recorder: ScenarioRecorder
    @ObservedObject var runner: ScenarioRunner
    /// Человек работает в другом окне браузера: там ничего не записывается.
    @State private var elsewhere = false
    static let width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if recorder.isRecording { recording } else { running }
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
    }

    @ViewBuilder private var recording: some View {
        Label { Text("Идёт запись · шагов: \(recorder.steps.count)") } icon: { Image(systemName: "record.circle").foregroundStyle(.red) }.font(.headline)
        Text("Профиль «\(ScenarioStart.name(recorder.window))»").font(.callout).foregroundStyle(.secondary).lineLimit(1)
        if elsewhere {
            HStack(alignment: .firstTextBaseline) {
                Text("Это окно не записывается").font(.callout).foregroundStyle(.orange)
                Spacer(minLength: 4)
                Button("Показать нужное") { KabanLock.shared.front(recorder.window?.window, key: true) }.controlSize(.small)
            }
        }
        Text(verbatim: Self.recordingNote(recorder.steps.last, isFull: recorder.isFull, unrecorded: recorder.unrecorded))
            .font(.callout).foregroundStyle(recorder.isFull || recorder.unrecorded != nil ? Color.orange : Color.primary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        Text("Пароли, коды и данные карт не записываются").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Не сохранять") { recorder.stop() }
            Spacer()
            Button("Готово") { ScenarioPaneModel.shared.finishRecording() }.keyboardShortcut(.defaultAction)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            guard let wc = (n.object as? NSWindow)?.windowController as? BrowserWindowController else { return }
            elsewhere = wc !== recorder.window
        }
        .onAppear { elsewhere = false }
    }

    /// Что сказать во время записи: с чего начать, что записано последним, почему пароля в шагах нет и что место кончилось.
    static func recordingNote(_ last: ScenarioStep?, isFull: Bool, unrecorded: String? = nil) -> String {
        if isFull { return String(localized: "Записано шагов: \(Scenario.maxSteps) — это предел. Дальнейшие действия не записываются, нажмите «Готово»") }
        if let unrecorded { return unrecorded }
        guard let last else { return String(localized: "Откройте сайт и сделайте всё как обычно") }
        guard last.kind == .human else { return last.title }
        return switch last.value {
        case "pay": String(localized: "Данные карты не записаны. При повторе Kaban подождёт вас")
        case "frame": String(localized: "Встроенная страница: действия в ней не записываются. При повторе Kaban подождёт вас")
        case "file": String(localized: "Выбор файла не записывается. При повторе Kaban подождёт, пока вы выберете файл сами")
        default: String(localized: "Пароль не записан. При повторе Kaban подождёт вас")
        }
    }

    @ViewBuilder private var running: some View {
        let now = runner.current
        Text(verbatim: runner.scenario?.name ?? "").font(.headline).lineLimit(1)
        Text(verbatim: status(now)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        if now?.state == .human {
            Text(verbatim: Self.humanNote(now, runner.scenario)).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Стоп") { runner.stop() }
            Spacer()
            if now?.state == .human { Button("Дальше") { runner.resume() }.keyboardShortcut(.defaultAction) }
        }
    }

    /// Что сделать человеку, когда повтор его ждёт: зависит от шага, на котором встали.
    static func humanNote(_ now: ScenarioRun?, _ scenario: Scenario?) -> String {
        if now?.note.isEmpty == false { return String(localized: "Можно продолжать на этом сайте — нажмите «Дальше», нет — «Стоп»") }
        let i = (now?.step ?? 0) - 1, steps = scenario?.steps ?? []
        let step = steps.indices.contains(i) ? steps[i] : nil
        return switch step?.kind == .human ? step?.value : nil {
        case "frame": String(localized: "Сделайте нужное во встроенной странице сами и нажмите «Дальше»")
        case "pay": String(localized: "Заполните данные оплаты сами и нажмите «Дальше»")
        case "file": String(localized: "Выберите файл сами и нажмите «Дальше»")
        default: String(localized: "Введите пароль или код сами и нажмите «Дальше»")
        }
    }

    private func status(_ now: ScenarioRun?) -> String {
        guard let now else { return "" }
        return String(localized: "Профиль \(runner.position) из \(runner.total): \(now.name), \(now.title)")
    }
}
