import Foundation

/// Слова Telegram сбоку, которые нужны в нескольких местах.
enum WorkChatWords {
    /// Про сон — когда аккаунтов стало несколько: с одним это лишнее.
    @MainActor static var promise: String {
        WorkChatStore.shared.chats.count > 1 ? String(localized: "Сообщения приходят, пока Kaban запущен. Спящий аккаунт проверяется раз в 15 минут.")
            : String(localized: "Сообщения приходят, пока Kaban запущен.")
    }

    static var idle: String { String(localized: "Telegram давно не трогали. Нажмите в любом чате, чтобы вход не пропал") }

    @MainActor static func notifications(_ name: String, showsText: Bool) -> String {
        (showsText ? String(localized: "Уведомления придут с названием аккаунта «\(name)» и текстом сообщения.")
                   : String(localized: "Уведомления придут с названием аккаунта «\(name)», без текста сообщения. Текст включается в настройках Kaban.")) + " " + promise
    }

    /// Строка над чатом: каким путём он ходит в сеть.
    @MainActor static func path(_ c: WorkChat, short: Bool = false) -> String {
        guard let id = c.path.proxyID else {
            if short { return String(localized: "Напрямую") }
            return c.isTelegram ? String(localized: "Напрямую: Telegram видит адрес этого Mac") : String(localized: "Напрямую: сайт видит адрес этого Mac")
        }
        guard let r = BrowserApp.shared.proxies.proxy(id) else { return String(localized: "Прокси удалён") }
        return short ? "\(r.flag) \(r.display)" : String(localized: "Через прокси: \(r.flag) \(r.display)")
    }

    @MainActor static func proxyName(_ c: WorkChat) -> String {
        c.path.proxyID.flatMap(BrowserApp.shared.proxies.proxy).map(\.display) ?? ""
    }

    /// Что даёт «Всегда на связи», а если места нет — у кого его забрать.
    @MainActor static func alwaysOn(canTurnOn: Bool) -> String {
        if canTurnOn { return String(localized: "Сообщения приходят сразу. Без этого аккаунт через полчаса засыпает, и Kaban проверяет его раз в 15 минут.") }
        let names = WorkChatStore.shared.chats.filter(\.alwaysOn).map { "«\($0.title)»" }.formatted(.list(type: .and))
        return String(localized: "Всегда на связи могут быть три аккаунта, сейчас это \(names). Выключите у одного из них.")
    }

    /// Причина под заголовком «Прокси не отвечает»; nil — она говорит то же самое.
    static func reason(_ why: String) -> String? {
        let same = [String(localized: "Прокси не отвечает"), String(localized: "Не отвечает"), String(localized: "Прокси не ответил вовремя"),
                    String(localized: "Не удалось подключиться к прокси")]
        let t = why.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return t.isEmpty || same.contains { $0.caseInsensitiveCompare(t) == .orderedSame } ? nil : why
    }

    /// Прокси, которым ходят и профили: сайты и Telegram увидят один адрес.
    @MainActor static func shared(_ proxyID: UUID) -> String? {
        let n = BrowserApp.shared.proxies.usage(proxyID)
        return n == 0 ? nil : String(localized: "Этот прокси уже у профилей: \(n). Telegram и сайты увидят один и тот же адрес.")
    }
}

/// Слова панели сайтов. У Telegram они свои (аккаунт, вход по коду); сайту слова Telegram не достаются.
@MainActor
enum SidePanelWords {
    /// Страниц уже пятнадцать.
    static var full: String { String(localized: "В панели может быть не больше пятнадцати страниц. Удалите ненужную — и добавляйте новую.") }
    static var telegramFull: String { String(localized: "Аккаунтов Telegram может быть не больше десяти.") }

    static func close(_ c: WorkChat?) -> String {
        c?.isTelegram == true ? String(localized: "Убрать Telegram (⌃⌘M)") : String(localized: "Закрыть колонку")
    }

    static func opening(_ c: WorkChat) -> String {
        c.isTelegram ? String(localized: "Открываем Telegram…") : String(localized: "Открываем «\(c.title)»…")
    }

    /// Строка над страницей, когда в ней несколько дней ничего не нажимали.
    static func idle(_ c: WorkChat) -> String {
        c.isTelegram ? WorkChatWords.idle : String(localized: "На этой странице давно ничего не нажимали. Нажмите в ней что-нибудь, чтобы вход не пропал")
    }

    /// Страница стоит в другом месте: `window` — имя окна, nil — раздел пульта.
    static func elsewhere(_ c: WorkChat, window: String?) -> String {
        guard let window else { return c.isTelegram ? String(localized: "Telegram открыт в пульте") : String(localized: "Страница сейчас не в этом окне") }
        return c.isTelegram ? String(localized: "Telegram открыт сбоку в окне «\(window)»") : String(localized: "«\(c.title)» открыта сбоку в окне «\(window)»")
    }

    /// Подсказка пункта «Всегда на связи». Спящий сайт сам не просыпается: без галочки он молчит, пока его не откроют.
    static func alwaysOn(_ c: WorkChat, canTurnOn: Bool) -> String {
        if c.isTelegram || !canTurnOn { return WorkChatWords.alwaysOn(canTurnOn: canTurnOn) }
        return String(localized: "Страница не засыпает, и уведомления приходят сразу. Без этого она через полчаса засыпает и молчит, пока вы её не откроете.")
    }

    // MARK: Вопросы

    static func renameTitle(_ c: WorkChat) -> String { c.isTelegram ? String(localized: "Название аккаунта") : String(localized: "Название страницы") }

    /// Строка о записи, которая не открывается, и вопрос перед тем, как её убрать.
    static var broken: String { String(localized: "Страница не открывается: запись повреждена") }
    static func brokenTitle(_ p: BrokenPage) -> String {
        p.name.isEmpty ? String(localized: "Убрать повреждённую запись?") : String(localized: "Убрать повреждённую запись «\(p.name)»?")
    }
    /// Пункт меню «+» полосы: какую запись убрать (название — из записи, оно может быть пустым).
    static func removeBroken(_ p: BrokenPage) -> String {
        p.name.isEmpty ? String(localized: "Убрать запись…") : String(localized: "Убрать запись «\(p.name)»…")
    }
    static var brokenText: String {
        // Как есть (`AutoUpkeep`): сам Kaban данные без владельца не стирает — через неделю предлагает кнопку в настройках.
        String(localized: "Из списка страниц уйдёт только эта запись. Данные сайта остаются на этом Mac. Если они больше ничьи, через неделю в настройках («Дополнительно») появится строка «Данные без владельца» с кнопкой «Удалить…» — сам Kaban их не стирает.")
    }

    static func deleteTitle(_ c: WorkChat) -> String {
        c.isTelegram ? String(localized: "Удалить аккаунт «\(c.title)»?") : String(localized: "Удалить страницу «\(c.title)» из панели?")
    }

    static func deleteText(_ c: WorkChat) -> String {
        c.isTelegram ? String(localized: "Kaban сотрёт вход и данные этого аккаунта на этом Mac, вернуть их нельзя. Переписка в Telegram останется. Чтобы вход пропал и из списка устройств Telegram, сначала выйдите из аккаунта в настройках самого Telegram.")
                     : String(localized: "Kaban сотрёт вход и данные этой страницы на этом Mac, вернуть их нельзя. На самом сайте ничего не изменится: чтобы вход пропал и там, сначала выйдите на сайте.")
    }

    /// Смена пути до замеченного входа, а в хранилище уже есть данные сайта: решает человек.
    static func keepTitle(_ c: WorkChat?) -> String {
        c?.isTelegram == false ? String(localized: "На этой странице уже есть данные входа") : String(localized: "В этом Telegram уже есть данные входа")
    }

    static func keepText(_ c: WorkChat?) -> String {
        c?.isTelegram == false
            ? String(localized: "«Оставить вход» — вход сохранится, но сайт увидит, что тот же вход пришёл с нового адреса. «Начать заново» — Kaban сотрёт данные страницы, входить придётся снова, зато прежний адрес с новым не свяжется.")
            : String(localized: "«Оставить вход» — вход сохранится, но Telegram увидит, что тот же аккаунт пришёл с нового адреса. «Начать заново» — Kaban сотрёт данные этого аккаунта на Mac, входить придётся снова, зато прежний адрес с новым не свяжется.")
    }

    /// Строки листа «Путь в сеть»: что увидит другая сторона.
    enum PathNote { case choose, direct, proxyDown, keeps, fresh, asks }

    static func note(_ n: PathNote, telegram: Bool) -> String {
        switch (n, telegram) {
        case (.choose, true): String(localized: "Выберите до входа: Telegram запоминает, с какого адреса вошли.")
        case (.choose, false): String(localized: "Выберите до входа: сайт запоминает, с какого адреса вошли.")
        case (.direct, true): String(localized: "Telegram увидит настоящий адрес этого Mac.")
        case (.direct, false): String(localized: "Сайт увидит настоящий адрес этого Mac.")
        case (.proxyDown, true): String(localized: "Прокси перестанет отвечать — Telegram закроется, а не пойдёт напрямую.")
        case (.proxyDown, false): String(localized: "Прокси перестанет отвечать — страница закроется, а не пойдёт напрямую.")
        case (.keeps, true): String(localized: "Вход останется, но Telegram увидит новый адрес.")
        case (.keeps, false): String(localized: "Вход останется, но сайт увидит новый адрес.")
        case (.fresh, true): String(localized: "Telegram откроется заново, с чистого листа: прежний адрес с аккаунтом не свяжется.")
        case (.fresh, false): String(localized: "Страница откроется заново, с чистого листа: прежний адрес со входом не свяжется.")
        case (.asks, _): String(localized: "Здесь уже есть данные входа: при сохранении Kaban спросит, оставить их или начать заново.")
        }
    }

    /// Прокси, которым ходят и профили: сайты профилей и эта страница увидят один адрес.
    static func shared(_ proxyID: UUID, telegram: Bool) -> String? {
        if telegram { return WorkChatWords.shared(proxyID) }
        let n = BrowserApp.shared.proxies.usage(proxyID)
        return n == 0 ? nil : String(localized: "Этот прокси уже у профилей: \(n). Их сайты и эта страница увидят один и тот же адрес.")
    }
}
