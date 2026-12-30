import Foundation

/// Вход, который может пропасть сам: WebKit стирает данные сайта, если человек несколько дней на нём ничего не нажимал,
/// а страница при этом работала. Считаем такие дни у каждого чата; зовёт `WorkChatsModel.tick` раз в минуту.
extension WorkChatsModel {
    /// WebKit объявил 7 дней. На четвёртый предупреждаем, с пятого без человека страницу не открываем.
    static let idleWarn = 4, idlePause = 5

    /// Чат ждёт человека: сам Kaban его не открывает.
    func isPaused(_ c: WorkChat) -> Bool { c.idleDays >= Self.idlePause && !reopened.contains(c.id) && !keptBusy.contains(c.id) }
    /// Строка «давно не трогали» над страницей.
    func isLongIdle(_ c: WorkChat) -> Bool { c.idleDays >= Self.idleWarn && !isPaused(c) }

    /// Человек открыл приостановленную страницу сам: она открывается сразу, а не при следующем минутном обходе.
    /// Выбор аккаунта в разделе пульта здесь ни при чём — `select` сайтов не знает и раньше молча выходил.
    func resume(_ id: UUID) {
        guard store.chat(id) != nil else { return }
        reopened.insert(id)
        prepare(id)
        revision += 1
    }

    private var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: clock()) ?? 0 }

    /// Было новое нажатие или клавиша в странице — счёт с нуля. Прокрутка и скрипты не в счёт, как и у WebKit.
    func noteInput(_ id: UUID, _ t: BrowserTab) {
        guard let at = t.webViewIfLoaded?.lastUserInput, seenInput[id] != at, let c = WorkChatStore.shared.chat(id) else { return }
        seenInput[id] = at
        reopened.remove(id)
        guard c.idleDays != 0 || c.workDay != today else { return }
        WorkChatStore.shared.update(id) { $0.idleDays = 0; $0.workDay = self.today }
        redraw()
    }

    /// Учесть сегодняшний день работы. true — чат приостановлен, страницы у него нет.
    func countIdleDay(_ id: UUID) -> Bool {
        if let t = tabs[id] { noteInput(id, t) }
        guard let c = WorkChatStore.shared.chat(id) else { return true }
        // Спящий Telegram тоже: раз в 15 минут его хранилище работает. Спящий сайт не будят — его день не идёт.
        if let t = tabs[id], c.workDay != today, c.isTelegram || !t.isHibernated {
            WorkChatStore.shared.update(id) {
                if $0.workDay != 0 { $0.idleDays += 1 }   // самый первый день — не «без нажатий»
                $0.workDay = self.today
            }
            if WorkChatStore.shared.chat(id)?.idleDays == Self.idleWarn, isSignedIn(c) { SiteNotifications.shared.chatNeedsTouch(t, body: SidePanelWords.idle(c)) }
            redraw()
        }
        guard let c = WorkChatStore.shared.chat(id), c.idleDays >= Self.idlePause else { keptBusy.remove(id); return false }
        if !isOnScreen(id) { reopened.remove(id) }
        guard !reopened.contains(id) else { return false }
        guard let t = tabs[id] else { keptBusy.remove(id); return true }
        // Звонок, видео на весь экран, звук или набранный и не отправленный текст: страницу не закрываем, пока она
        // занята, — над ней строка «давно не трогали». Освободилась — закрывается при следующем обходе.
        if isCaptive(t) { keepBusy(id, true); return false }
        // Человек в страницу ни разу не нажимал — набранного в ней нет: закрываем сразу, не спрашивая её.
        guard t.canHoldText, t.webViewIfLoaded?.lastUserInput != nil else { keptBusy.remove(id); shut(id); return true }
        Task { @MainActor in
            let busy = await t.isBusy()
            guard self.tabs[id] === t, WorkChatStore.shared.chat(id).map({ $0.idleDays >= Self.idlePause }) == true, !self.reopened.contains(id) else { return }
            self.keepBusy(id, busy)
            if !busy { self.shut(id) }
        }
        return !keptBusy.contains(id)
    }

    private func keepBusy(_ id: UUID, _ on: Bool) {
        guard keptBusy.contains(id) != on else { return }
        if on { keptBusy.insert(id) } else { keptBusy.remove(id) }
        redraw()
    }
}
