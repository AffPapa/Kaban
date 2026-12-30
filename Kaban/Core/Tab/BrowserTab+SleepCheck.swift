import AppKit
import WebKit

/// Что было у спящей вкладки до короткого пробуждения: после проверки всё это возвращается на место.
struct TabSleepCheck {
    let savedState: Any?
    let pendingURL: URL?
    let gatedURL: URL?
    let url: URL?
    let title: String
    let favicon: NSImage?
    let faviconURL: URL?
    /// Последний заголовок с числом непрочитанного: мессенджеры мигают заголовком, и в миг проверки числа может не быть.
    var countedTitle: String?
    /// Число со значка страницы Telegram, пришедшее за время проверки.
    var badge: Int?
    /// Страница сама показала уведомление, пока её будили, — второго от Kaban не нужно.
    var notified = false
}

// MARK: - Короткое пробуждение спящей вкладки («Сон с пробуждением», см. `SleepWatch`)

extension BrowserTab {
    /// Разбудить ненадолго: страница грузится без звука, не показывается и в историю не пишется, а число вкладки,
    /// значок и место в полосе до конца проверки остаются прежними. false — будить нельзя.
    func startSleepCheck() -> Bool {
        guard isHibernated, sleepCheck == nil, !isClosed, questions.isEmpty, context.gate == nil, !context.isUnavailable,
              ["http", "https"].contains((url ?? pendingURL)?.scheme?.lowercased() ?? "") else { return false }
        gateIfNeeded()
        guard context.gate == nil else { return false }   // прокси профиля не отвечает — в сеть не идём
        sleepCheck = TabSleepCheck(savedState: savedState, pendingURL: pendingURL, gatedURL: gatedURL, url: url, title: title,
                                   favicon: favicon, faviconURL: faviconURL)
        nav.committedURL = nil
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        wake()
        Backstage.shared.host(self)
        return true
    }

    /// Страница Telegram поставила число на значок.
    func noteBadge(_ n: Int) {
        if sleepCheck != nil { sleepCheck?.badge = n; return }
        badgeCount = n
        noteUnread()
        notifyOwner()
    }

    struct SleepCheckSample { var loaded: Bool; var failed: Bool; var count: Int }

    /// Что видно сейчас: загрузилась ли страница и какое число в заголовке.
    func sampleSleepCheck() -> SleepCheckSample {
        let count = UnreadTitle.count(in: title), badge = sleepCheck?.badge
        if count > 0 { sleepCheck?.countedTitle = title }
        // Увели на другой сайт (вход слетел, страница сети) — это не ответ мессенджера, прежнее число бережём.
        let home = SiteSettingsStore.normalizedHost((sleepCheck?.url ?? sleepCheck?.pendingURL)?.host)
        let elsewhere = nav.committedURL.map { SiteSettingsStore.normalizedHost($0.host) != home } ?? false
        // Чат, который уже ставил число на значок, поставит его и сейчас: до этого страница ещё не готова.
        return SleepCheckSample(loaded: nav.committedURL != nil && !isLoading && (badgeCount == nil || badge != nil),
                                failed: lastError != nil || isShowingErrorPage || context.gate != nil || needsReloadAfterCrash || elsewhere,
                                count: badge ?? sleepCheck?.countedTitle.map(UnreadTitle.count) ?? 0)
    }

    /// Проверка окончена: страница уходит, вкладка спит, как спала. `trusted` — странице можно верить: берём её число;
    /// иначе (не загрузилась, заперли Kaban) остаётся прежнее.
    func endSleepCheck(trusted: Bool) {
        guard let was = sleepCheck else { return }
        cancelQuestions()
        let fresh = was.countedTitle ?? (title.isEmpty ? was.title : title)
        releaseWebView()
        isHibernated = true
        needsReloadAfterCrash = false
        hasPasswordField = false
        lastError = nil
        errorPage = TabErrorPageState()
        nav = TabNavigationState()
        savedState = was.savedState
        pendingURL = was.pendingURL
        gatedURL = was.gatedURL
        url = was.url
        favicon = was.favicon
        faviconURL = was.faviconURL
        title = trusted ? fresh : was.title
        if trusted, let n = was.badge { badgeCount = n }
        sleepCheck = nil
        noteUnread()
        notifyOwner()
    }

    /// Человек открыл вкладку посреди проверки: она остаётся бодрствовать, как после обычного щелчка.
    func keepAwakeAfterSleepCheck() {
        guard let was = sleepCheck else { return }
        if let n = was.badge { badgeCount = n }
        sleepCheck = nil
        sleptSessionData = nil   // страница жива и ведёт данные сеанса сама
        webViewIfLoaded?.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        noteUnread()
        notifyOwner()
    }
}
