// Команды быстрого поиска ⌘K: название, слова для поиска, где видны.
import AppKit

/// Откуда открыли быстрый поиск: от этого зависят история, закладки и что делает Ввод.
enum QuickOpenScope: Equatable {
    /// Окно браузера (обычный профиль или частное окно).
    case browser(ProfileRef)
    /// Пульт — без истории и закладок: у пульта нет «своего» профиля.
    case controlCenter

    /// Профиль, чьи история и закладки ищутся. У частного окна и пульта — нет.
    var dataProfileID: UUID? { if case .browser(let r) = self { return r.profileID }; return nil }
    var isControlCenter: Bool { self == .controlCenter }
}

/// Команда быстрого поиска — одна строка таблицы `QuickOpenCommand.all`: название, значок, клавиши-подсказка,
/// слова поиска, где доступна и что делает. Свою команду модуль добавляет одной строкой в свою часть таблицы
/// (общие — здесь, профильные — `profileCommands` в `ProfileTransferCommands.swift`).
@MainActor
struct QuickOpenCommand {
    /// Где команда доступна.
    enum Place {
        /// Везде: и в окне браузера, и в пульте.
        case anywhere
        /// Везде, кроме самого пульта («Пульт Kaban»).
        case outsidePult
        /// Только из окна браузера (действие над его страницей или профилем).
        case browser
        /// Только из окна обычного (не частного) профиля.
        case persistentWindow
        /// Только из окна этого профиля (страница панели сайтов «только в этом профиле»).
        case profileWindow(UUID)
    }

    /// Откуда команду выполняют.
    struct Context {
        let scope: QuickOpenScope
        let origin: BrowserWindowController?
        /// Обычный профиль окна-источника (у частного окна и пульта — нет).
        var ref: ProfileRef? { if case .browser(let r) = scope, !r.isPrivate { return r }; return nil }
        var profileID: UUID? { ref?.profileID }

        /// Передать действие окну-источнику (как пункт строки меню).
        /// Вложенный тип не наследует главный поток от `QuickOpenCommand` — помечаем явно.
        @MainActor func send(_ sel: Selector) {
            guard let wc = origin else { AppFocus.beep(); return }
            wc.window?.makeKeyAndOrderFront(nil)
            NSApp.sendAction(sel, to: wc, from: nil)
        }
    }

    let id: String
    let title: String
    let symbol: String
    /// Сочетание клавиш из меню — подсказка справа.
    let shortcut: String?
    /// Синонимы на обоих языках: команда находится и по-русски, и по-английски, как бы ни был переведён интерфейс.
    let keywords: [String]
    let place: Place
    /// Показывать при пустом запросе (самое частое).
    let showWhenEmpty: Bool
    /// Подпись «Профиль: …» — чей профиль откроется (разделы данных).
    let namesProfile: Bool
    let run: (Context) -> Void

    init(_ id: String, _ title: String, _ symbol: String, keys shortcut: String? = nil, _ keywords: [String],
         in place: Place = .anywhere, empty: Bool = false, namesProfile: Bool = false, run: @escaping (Context) -> Void) {
        self.id = id; self.title = title; self.symbol = symbol; self.shortcut = shortcut; self.keywords = keywords
        self.place = place; self.showWhenEmpty = empty; self.namesProfile = namesProfile; self.run = run
    }

    /// Раздел пульта: название и значок — те же, что в его боковом меню.
    static func pane(_ p: ControlPane, keys: String? = nil, _ keywords: [String], empty: Bool = false, namesProfile: Bool = false,
                     run: @escaping (Context) -> Void) -> QuickOpenCommand {
        QuickOpenCommand(p.rawValue, p.title, p.systemImage, keys: keys, keywords, empty: empty, namesProfile: namesProfile, run: run)
    }

    func isAvailable(in scope: QuickOpenScope) -> Bool {
        switch (place, scope) {
        case (.anywhere, _), (.outsidePult, .browser), (.browser, .browser): true
        case (.persistentWindow, .browser(let ref)): !ref.isPrivate
        case (.profileWindow(let id), .browser(let ref)): ref == .persistent(id)
        case (_, .controlCenter): false
        }
    }

    // MARK: Таблица

    static var all: [QuickOpenCommand] { general + profileCommands + workSetCommands + accountCommands + BackupFlow.quickOpenCommands + LockActions.quickOpenCommands
        + SettingsTab.quickOpenCommands + SettingsRow.quickOpenCommands + QuickReplyActions.quickOpenCommands + SplitPages.quickOpenCommands + SidePanelStrip.quickOpenCommands + NotesPlace.quickOpenCommands + PageTranslation.quickOpenCommands + PageCaptureMenu.quickOpenCommands + BrowserLook.quickOpenCommands + SiteSound.quickOpenCommands + TabClipboard.quickOpenCommands + SiteCache.quickOpenCommands }

    static func named(_ id: String) -> QuickOpenCommand? { all.first { $0.id == id } }

    static func run(_ id: String, scope: QuickOpenScope, origin: BrowserWindowController?) {
        if QuickReplyActions.run(id, origin: origin) { return }   // быстрый ответ — не из таблицы команд
        if NotesPlace.run(id, origin: origin) { return }   // заметка — тоже
        if DocQuickOpen.run(id) { return }   // и документ
        guard let c = named(id) else { AppFocus.beep(); return }
        c.run(Context(scope: scope, origin: origin))
    }

    private static var general: [QuickOpenCommand] {
        typealias W = BrowserWindowController
        let rows: [QuickOpenCommand] = [
            QuickOpenCommand("controlCenter", String(localized: "Пульт Kaban"), BrowserToolbar.controlCenterSymbol, keys: "⇧⌘P",
                             ["пульт", "hub", "control center", "dashboard", "kaban"], in: .outsidePult, empty: true) { c in
                if let o = c.origin { o.showControlCenter(nil) } else { ControlCenter.showForFrontWindow() } },
            .pane(.profiles, ["профили", "все профили", "profiles", "all profiles", "аккаунты", "accounts"]) { ControlCenter.show(.profiles(select: $0.profileID)) },
            .pane(.proxies, keys: "⌥⌘P", ["прокси", "proxy", "proxies", "ip"], empty: true) { _ in ControlCenter.show(.proxies) },
            .pane(.cookies, ["куки", "cookies", "данные сайтов", "website data"], namesProfile: true) { ControlCenter.show(.cookies(profile: $0.ref)) },
            .pane(.passwords, ["пароли", "passwords", "password", "логины", "logins", "входы"], namesProfile: true) { ControlCenter.show(.passwords(profile: $0.profileID)) },
            .pane(.robot, ["куки-робот", "робот", "robot", "прогрев", "warm up", "warmup", "warm-up", "cookie robot"], namesProfile: true) { c in
                ControlCenter.show(.robot(profiles: c.profileID.map { [$0] } ?? [])) },
            .pane(.scenarios, ["сценарии", "повтор", "записать", "действия", "макрос", "автоматизация", "scenarios", "record", "repeat", "macro", "automation"], namesProfile: true) { c in
                ControlCenter.show(.scenarios(profiles: c.profileID.map { [$0] } ?? [])) },
            QuickOpenCommand("recordScenario", String(localized: "Записать сценарий"), "record.circle",
                             ["записать сценарий", "запись действий", "record scenario"], in: .persistentWindow, namesProfile: true) { ScenarioPaneModel.shared.record(in: $0.origin) },
            QuickOpenCommand("stopAutomation", String(localized: "Остановить всю автоматику"), "stop.circle", keys: "⌃⌘.",
                             ["остановить", "стоп", "автоматика", "прогрев", "сценарий", "синхронизатор", "stop", "automation", "halt", "warm up", "sync"]) { c in
                AutomationStop.byHand(in: c.origin?.window) },
            .pane(.sync, ["синхронизатор", "синхронизация", "зеркало", "sync", "synchronizer", "window sync", "mirror", "окна", "windows"]) { _ in ControlCenter.show(.sync) },
            .pane(.inbox, ["входящие", "непрочитанное", "новое", "сообщения", "уведомления", "inbox", "unread", "messages", "notifications"]) { _ in
                ControlCenter.show(.inbox) },
            .pane(.today, ["главная", "сегодня", "дела", "недавние", "закреплённые", "home", "today", "start", "recent"]) { _ in ControlCenter.show(.today) },
            QuickOpenCommand("reminders", String(localized: "Все напоминания"), "bell", ["напоминания", "дела", "сегодня", "reminders", "tasks"]) { _ in
                PultHistory.shared.step { ControlCenter.show(.today); ControlCenter.model.remindersShown = true } },
            QuickOpenCommand("runningProfiles", String(localized: "Открытые профили"), "play.circle", ["открытые", "запущенные", "open", "running"]) { _ in
                ControlCenter.show(); ControlCenter.model.sidebarSelection = .profiles(.running) },
            QuickOpenCommand("archive", String(localized: "Архив"), "archivebox", ["архив", "archive"]) { _ in
                ControlCenter.show(); ControlCenter.model.sidebarSelection = .profiles(.archived) },
            QuickOpenCommand("customizeSidebar", String(localized: "Настроить меню…"), "sidebar.left", ["боковое меню", "скрыть раздел", "sidebar", "customize"]) { _ in
                ControlCenter.show(); ControlCenter.model.customizing = true },
            .pane(.workChats, ["telegram", "телеграм", "тг", "tg", "рабочие чаты", "чат", "чаты", "chats", "work chats", "мессенджер", "messenger"]) { _ in ControlCenter.show(.workChats()) },
            QuickOpenCommand("workChatLink", String(localized: "Ссылку — в Telegram"), "link", ["в рабочий чат", "отправить ссылку", "поделиться", "send link", "share"], in: .browser) {
                if let t = $0.origin?.selectedTab { WorkChatActions.sendLink(t) } },
            QuickOpenCommand("workChatShot", String(localized: "Снимок страницы — в Telegram"), "camera.viewfinder", ["в рабочий чат", "снимок", "скриншот", "screenshot", "share"], in: .browser) {
                if let t = $0.origin?.selectedTab { Task { await WorkChatActions.sendShot(t) } } },
            .pane(.library, keys: "⌥⌘B", ["закладки", "история", "избранное", "bookmarks", "history", "favorites"], namesProfile: true) { ControlCenter.show(.bookmarks(profile: $0.ref)) },
            .pane(.downloads, keys: "⌥⌘L", ["загрузки", "downloads", "скачанное", "download", "файлы"]) { c in
                if let o = c.origin { o.showDownloads(nil) } else { ControlCenter.show(.downloads) } },
            .pane(.documents, ["документы", "текст", "файл", "word", "documents", "docx", "pdf"]) { _ in
                ControlCenter.show(.documents) },
            .pane(.sheets, ["таблица", "таблицы", "excel", "sheet", "sheets", "spreadsheet", "spreadsheets", "tables", "xlsx", "csv"]) { _ in
                ControlCenter.show(.sheets) },
            .pane(.mail, ["почта", "письма", "письмо", "ящики", "ящик", "коды", "mail", "email", "e-mail", "mailbox", "mailboxes", "letters", "imap", "gmail"]) { _ in
                ControlCenter.show(.mail) },
            .pane(.tempMail, ["временная почта", "временный адрес", "одноразовая почта", "temp mail", "tempmail", "temporary mail", "temporary email", "disposable"]) { _ in
                ControlCenter.show(.tempMail) },
            QuickOpenCommand("settings", String(localized: "Настройки"), "gearshape", keys: "⌘,", ["настройки", "settings", "preferences", "prefs", "options", "параметры", "опции"], empty: true) { _ in SettingsWindow.show() },
            QuickOpenCommand("materials", String(localized: "Открыть папку материалов"), "folder",
                             ["материалы", "папка", "картинки", "файлы", "materials", "folder"]) { _ in MaterialsFolder.open() },
            QuickOpenCommand("newProfile", String(localized: "Новый профиль с прокси…"), "person.crop.circle.badge.plus",
                             ["новый профиль", "создать профиль", "добавить профиль", "new profile", "create"], empty: true) { _ in ProfileCreator.show() },
            QuickOpenCommand("batchCreate", String(localized: "Создать несколько профилей…"), "plus.square.on.square",
                             ["несколько", "пачка", "массово", "batch", "many", "create multiple"]) { _ in ProfileBatchCreator.show(groupID: nil) },
            QuickOpenCommand("whatSiteSees", String(localized: "Что видит сайт"), "eye",
                             ["что видит сайт", "отпечаток", "устройство", "маскировка", "утечки", "fingerprint", "leak test", "what sites see"],
                             in: .browser, empty: true, namesProfile: true) { c in
                guard let o = c.origin else { AppFocus.beep(); return }
                o.newTab(url: URL(string: "kaban://leaktest"), select: true)
                o.window?.makeKeyAndOrderFront(nil) },
            QuickOpenCommand("openLinkInProfile", String(localized: "Открыть ссылку в профиле…"), "link.badge.plus",
                             ["ссылка", "открыть ссылку", "в профиле", "адрес из буфера", "open link", "link in profile", "paste link"]) { c in
                LinkInProfile.start(scope: c.scope, origin: c.origin, anchor: c.origin?.window ?? ControlCenter.window) },
            QuickOpenCommand("newWindow", String(localized: "Новое окно"), "macwindow.badge.plus", keys: "⌘N",
                             ["новое окно", "new window"]) { _ in AppActions.shared.newWindow(nil) },
            QuickOpenCommand("newPrivateWindow", String(localized: "Новое частное окно"), "eyeglasses", keys: "⇧⌘N",
                             ["частное", "инкогнито", "private", "incognito"], empty: true) { _ in AppActions.shared.newPrivateWindow(nil) },
            QuickOpenCommand("newTab", String(localized: "Новая вкладка"), "plus.square", keys: "⌘T",
                             ["новая вкладка", "new tab"], in: .browser) { $0.send(#selector(W.newTabAction(_:))) },
            QuickOpenCommand("tabOverview", String(localized: "Обзор вкладок"), "square.grid.2x2", keys: "⇧⌘\\",
                             ["обзор", "вкладки", "overview", "tabs"], in: .browser) { $0.send(#selector(W.showTabOverview(_:))) },
            QuickOpenCommand("addBookmark", String(localized: "Добавить в закладки"), "star", keys: "⌘D",
                             ["закладка", "bookmark", "add"], in: .browser) { $0.send(#selector(W.addBookmark(_:))) },
            QuickOpenCommand("reader", String(localized: "Режим чтения"), "doc.plaintext", keys: "⇧⌘R",
                             ["чтение", "reader"], in: .browser) { $0.send(#selector(W.toggleReader(_:))) },
            QuickOpenCommand("siteShield", String(localized: "Защита на этом сайте"), "shield.lefthalf.filled",
                             ["защита", "блокировщик", "реклама", "shield", "blocker", "ads"], in: .browser) { $0.send(#selector(W.showSiteShield(_:))) },
            QuickOpenCommand("messengers", String(localized: "Мессенджеры профиля"), "bubble.left.and.bubble.right",
                             ["мессенджеры", "telegram", "whatsapp", "messengers"], in: .persistentWindow, namesProfile: true) {
                $0.send(#selector(W.showMessengers(_:))) },
            QuickOpenCommand("clearSiteData", String(localized: "Стереть данные этого сайта…"), "trash",
                             ["стереть", "удалить данные", "clear", "site data"], in: .browser) { $0.send(#selector(W.clearSiteData(_:))) },
            QuickOpenCommand("openInSafari", String(localized: "Открыть страницу в Safari"), "safari",
                             ["safari", "сафари", "apple pay"], in: .browser) { $0.send(#selector(W.openInSafari(_:))) },
            // UK1: главные команды меню, которых не было в ⌘K. Названия и клавиши — те же, что в строке меню.
            QuickOpenCommand("profileCard", String(localized: "Карточка профиля"), "sidebar.right", keys: "⌥⌘I",
                             ["карточка", "настройки профиля", "инспектор", "profile card", "inspector", "details"]) { c in
                ControlCenter.show(.profiles(select: c.profileID)); ProfilesWindow.model.inspectorShown = true },
            QuickOpenCommand("showHistory", String(localized: "Показать всю историю"), "clock", keys: "⌘Y",
                             ["история", "посещённые", "history", "visited"], namesProfile: true) { _ in AppActions.shared.showHistory(nil) },
            QuickOpenCommand("reopenClosedTab", String(localized: "Открыть последнюю закрытую вкладку"), "arrow.uturn.backward", keys: "⇧⌘T",
                             ["вернуть вкладку", "закрытая", "reopen", "closed tab", "restore tab"], in: .browser) { _ in AppActions.shared.reopenClosedTab(nil) },
            QuickOpenCommand("reloadPage", String(localized: "Обновить страницу"), "arrow.clockwise", keys: "⌘R",
                             ["обновить", "перезагрузить", "reload", "refresh"], in: .browser) { $0.send(#selector(W.reloadPage(_:))) },
            QuickOpenCommand("findOnPage", String(localized: "Найти на странице"), "text.magnifyingglass", keys: "⌘F",
                             ["найти", "поиск на странице", "find", "search page"], in: .browser) { $0.send(#selector(W.showFind(_:))) },
            QuickOpenCommand("copyPageURL", String(localized: "Скопировать адрес страницы"), "doc.on.doc", keys: "⇧⌘C",
                             ["скопировать адрес", "ссылка", "copy url", "copy link", "address"], in: .browser) { $0.send(#selector(W.copyPageURL(_:))) },
            QuickOpenCommand("printPage", String(localized: "Напечатать…"), "printer", keys: "⌘P",
                             ["печать", "принтер", "print"], in: .browser) { $0.send(#selector(W.printPage(_:))) },
            QuickOpenCommand("exportPDF", String(localized: "Экспортировать как PDF…"), "arrow.down.doc",
                             ["pdf", "сохранить страницу", "экспорт", "export", "save page"], in: .browser) { $0.send(#selector(W.exportPDF(_:))) },
            QuickOpenCommand("tabSidebar", String(localized: "Боковая панель вкладок"), "sidebar.left", keys: "⇧⌘L",
                             ["боковая панель", "вкладки слева", "левое меню", "sidebar", "vertical tabs"], in: .browser) { $0.send(#selector(W.toggleTabSidebar(_:))) },
            QuickOpenCommand("viewSource", String(localized: "Код страницы"), "chevron.left.forwardslash.chevron.right", keys: "⌥⌘U",
                             ["код", "исходник", "html", "source", "view source"], in: .browser) { $0.send(#selector(W.viewSource(_:))) },
            QuickOpenCommand("webInspector", String(localized: "Режим разработчика"), "hammer",
                             ["разработчик", "инспектор", "консоль", "developer", "inspector", "devtools", "console"], in: .browser) { $0.send(#selector(W.toggleWebInspector(_:))) },
            QuickOpenCommand("help", String(localized: "Справка Kaban"), "questionmark.circle", keys: "⌘?",
                             ["справка", "помощь", "help"]) { _ in AppActions.shared.showHelp(nil) },
            QuickOpenCommand("whatsNew", String(localized: "Что нового в Kaban"), "sparkles",
                             ["что нового", "обновление", "версия", "what's new", "release notes", "update"]) { _ in WhatsNew.show() },
            QuickOpenCommand("dataPage", String(localized: "Ваши данные только на этом Mac"), "lock.shield",
                             ["данные", "приватность", "что хранится", "сеть", "privacy", "data"]) { _ in DataPage.shared.show(nil) },
        ]
        return rows
    }
}
