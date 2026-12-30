import SwiftUI

// Что человек видит от автоматов «Прогрев сам» и «Обслуживание само»: одна строка — одна кнопка.
// Здесь только вид; решения — в `AutoWarm` и `AutoUpkeep`.

/// Строка «прогрев» в карточке профиля. Автомат профиль не трогает — строки нет.
struct AutoWarmCardLine: View {
    let profileID: UUID
    @ObservedObject private var auto = AutoWarm.shared

    var body: some View {
        // Автомат профиль не трогает — в карточке не появляется ничего (и места строка не занимает).
        if let line = auto.line(for: profileID) {
            if line.button == .stop {
                // Пока проход идёт, счёт сайтов обновляется сам.
                TimelineView(.periodic(from: .now, by: 3)) { _ in row(auto.line(for: profileID) ?? line) }
            } else {
                row(line)
            }
        }
    }

    private func row(_ line: AutoWarmLine) -> some View {
        HStack(spacing: 6) {
            Image(systemName: line.isProblem ? "exclamationmark.triangle" : "wand.and.stars")
                .foregroundStyle(line.isProblem ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(line.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 4)
            if let b = line.button {
                Button(b.title) { auto.perform(b, profile: profileID) }.buttonStyle(.hitLink(vertical: 5)).font(.caption)   // строки карточки идут плотно
            }
        }
    }
}

/// Общая строка очереди самостоятельного прогрева — наверху журнала раздела «Прогрев». Очередь пуста — строки нет.
struct AutoWarmSummaryLine: View {
    @ObservedObject private var auto = AutoWarm.shared

    var body: some View {
        if let s = auto.summary() {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(s.text).font(.callout).monospacedDigit().summaryLineText()
                Spacer(minLength: 0)
                Group {
                    switch s.state {
                    case .running:
                        Button("Приостановить") { auto.pause() }
                        Button("Не прогревать остальные") { cancelRest() }
                    case .paused:
                        Button("Продолжить") { auto.resume() }
                    case .disabled:
                        Button("Включить") { auto.enabled = true }
                    case .cancelled:
                        Button("Вернуть") { auto.undoCancelRest() }
                    case .held:   // запас WebKit на число профилей за запуск (`StoreBudget`)
                        if !BrowserApp.shared.registry.budgetResetsItself { Button(StoreBudget.quitTitle) { StoreBudget.quit() }.help(StoreBudget.quitHint) }
                    }
                }
                .fixedSize()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.secondary.opacity(0.08))
        }
    }
}

extension AutoWarmSummaryLine {
    /// «Не прогревать остальные» — сразу, с общим «Вернуть» (плашка и ⌘Z); строка «Отменён прогрев… · Вернуть» остаётся и после плашки.
    private func cancelRest() {
        let n = auto.cancelRest()
        guard n > 0 else { return }
        UndoCenter.offer(String(localized: "Отменён прогрев профилей: \(n)"), actionName: String(localized: "отмену прогрева")) {
            AutoWarm.shared.undoCancelRest()
        }
    }
}

/// Настройки, «Прогрев»: выключатель «Прогревать новые профили».
struct AutoWarmSettingsRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingToggle("Прогревать новые профили", "Новый профиль с прокси сам пройдёт по популярным сайтам страны прокси.", isOn: live.binding({ AutoWarm.shared.enabled }, { AutoWarm.shared.enabled = $0 }))
    }
}

/// Настройки, «Дополнительно»: сон фоновых вкладок. Срок не выбирают; «Включить» — тем, кто выключил его в прошлых версиях.
struct TabSleepSettingsRow: View {
    @ObservedObject private var upkeep = AutoUpkeep.shared
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingRow("Сон фоновых вкладок", "Вкладка без дела засыпает через 30 минут, при нехватке памяти — раньше. Вернётесь к ней — страница загрузится снова. Закреплённые не засыпают.") {
            if upkeep.sleepIsOff { Button("Включить") { upkeep.turnSleepOn() } }
        }
        SettingToggle("Реже проверять спящие вкладки на платном прокси", "Спящий мессенджер сам просыпается за новыми сообщениями, и каждая такая проверка загружает страницу через прокси. Если у прокси указано «оплачен до», проверка идёт раз в час, а не раз в 15 минут; сообщения придут с задержкой. У профилей с экономией трафика — всегда раз в час.",
                      isOn: live.binding({ SleepWatch.shared.thriftyOnPaid }, { SleepWatch.shared.thriftyOnPaid = $0 }))
    }
}

/// Настройки, «Дополнительно»: данные без владельца (строка — только когда они есть) и последняя уборка.
struct CleanupSettingsRows: View {
    @ObservedObject private var upkeep = AutoUpkeep.shared

    var body: some View {
        SettingToggle("Убирать старую историю", "Раз в сутки Kaban убирает из истории каждого профиля записи старше 180 дней и всё сверх 10 000 самых свежих. Вернуть их нельзя. По умолчанию выключено: история остаётся целиком.",
                      isOn: Binding(get: { upkeep.historyTrimOn }, set: { upkeep.historyTrimOn = $0 }))
        if let text = upkeep.orphansText {
            SettingRow("Данные без владельца", note: text) {
                Button("Удалить…") { confirmRemove() }
            }
        }
        LabeledContent {} label: {
            Text("Последняя уборка")
            Text(upkeep.lastCleanupText ?? String(localized: "Раз в сутки Kaban сам убирает данные удалённых профилей. Пока убирать было нечего.")).settingNote()
        }
    }

    /// Удаление без отмены — только после явного «Удалить» человека.
    private func confirmRemove() {
        guard NSAlert.ask(String(localized: "Удалить данные без владельца?"),
                          String(localized: "Это данные сайтов и пароли профилей и прокси, которых в Kaban больше нет. Kaban ждал неделю — владелец не нашёлся. Вернуть удалённое будет нельзя."),
                          yes: String(localized: "Удалить"), no: String(localized: "Не удалять"), destructive: true) else { return }
        Task { await upkeep.removeOrphans() }
    }
}
