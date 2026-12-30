import AppKit

/// Выгрузка давно неактивных фоновых вкладок (экономия памяти, как в Safari/Arc).
@MainActor
final class TabHibernation {
    static let shared = TabHibernation()
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                TabHibernation.shared.tick()
                WorkChatsModel.shared.tick()
                ProfileSidePages.shared.tick()    // страницы профиля в панели сайтов: полчаса не перед человеком — сон
                SleepWatch.shared.tick()          // спящие мессенджеры ненадолго просыпаются за числом непрочитанного
                DoNotDisturb.shared.refresh()     // запасная проверка: часы Mac перевели, вкладку мессенджера открыли в тишине
                QuietSound.shared.refresh()
            }
        }
        timer?.tolerance = 10   // минута с допуском: Mac собирает такие проверки вместе и реже просыпается
    }

    func tick() {
        let minutes = BrowserApp.shared.settings.hibernateAfterMinutes
        guard minutes > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(minutes) * 60)
        for wc in BrowserApp.shared.windows.controllers {
            Self.noteSeen(wc, inFront: NSApp.isActive && wc.window?.isKeyWindow == true, now: Date())
            let own = wc.ref.profileID.map(MessengerStore.ownHosts) ?? []   // один запрос на окно, а не на вкладку
            for tab in wc.tabs where !wc.isShowing(tab) && Self.maySleep(tab, selected: wc.selectedTab, cutoff: cutoff, messengerHosts: own) {
                Task { await tab.hibernateIfIdle() }   // звук, звонок и недописанную форму не выгружаем
            }
        }
    }

    /// Страница, которая сейчас перед человеком (выбранная вкладка главного окна и её соседка в режиме «две страницы
    /// рядом»), считается активной: иначе после долгого чтения она засыпала сразу, как только человек переключался.
    static func noteSeen(_ wc: BrowserWindowController, inFront: Bool, now: Date) {
        guard inFront else { return }
        for tab in wc.tabs where wc.isShowing(tab) { tab.lastActive = now }
    }

    /// Можно ли усыплять вкладку по сроку. Не спят: открытая, закреплённая, недавно активная, вкладка с веб-мессенджером
    /// (Telegram, WhatsApp и другие из окна «Мессенджеры» или добавленные человеком) — иначе в ней встанут сообщения —
    /// и вкладка сайта, которому человек разрешил уведомления: спящая страница уведомлений не присылает.
    /// Не спит и вкладка, которую человек велел обновлять по времени (`TabAutoReload`): спящая не обновляется.
    /// Звук, видео, звонок и недописанный текст проверяет сама вкладка (`hibernateIfIdle`).
    static func maySleep(_ tab: BrowserTab, selected: BrowserTab?, cutoff: Date, messengerHosts: Set<String>) -> Bool {
        tab.kind == .page && tab !== selected && !tab.pinned && tab.lastActive < cutoff && !MessengerPanel.isMessenger(tab.url, ownHosts: messengerHosts)
            && !SiteNotifications.keepsAwake(tab) && tab.reloadMinutes == nil
    }
}
