import AppKit

/// «В Telegram»: ссылка или снимок страницы — в буфер обмена, Telegram — на экран: в колонку, если она открыта, иначе в пульт. Вставляет и отправляет человек.
@MainActor
enum WorkChatActions {
    static func sendLink(_ tab: BrowserTab, pasteboard: NSPasteboard = .general) {
        guard let u = tab.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { AppFocus.beep(); return }
        pasteboard.clearContents()
        pasteboard.setString(u.absoluteString, forType: .string)
        open(String(localized: "Ссылка скопирована. Вставьте её в чат: ⌘V"), from: tab.owner?.tabWindow(tab))
    }

    static func sendShot(_ tab: BrowserTab, pasteboard: NSPasteboard = .general) async {
        let window = tab.owner?.tabWindow(tab), copied = pasteboard.changeCount
        let shot: PageCapture.Shot
        do { shot = try await PageCapture.capture(tab) } catch {
            switch error {
            case PageCapture.Failure.busy: break   // второе нажатие, пока идёт первый снимок: он и скопируется
            case PageCapture.Failure.loading: Toast.show("Страница ещё загружается — снимите её, когда загрузится", in: window, isError: true)
            case PageCapture.Failure.interrupted: Toast.show("Снимок прерван: страница сменилась или её прокрутили", in: window, isError: true)
            default: Toast.show("Не удалось снять страницу. Откройте вкладку и повторите.", in: window, isError: true)
            }
            return
        }
        guard let png = await PageCapture.png(shot.image) else {
            Toast.show("Страница слишком большая для снимка. Снимите её частями.", in: window, isError: true)
            return
        }
        // Пока снимок кодировался: Kaban заперли, вкладку закрыли или человек скопировал что-то новее — не затираем.
        guard mayPaste(tab, since: copied, to: pasteboard) else { return }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        open(String(localized: "Снимок скопирован. Вставьте его в чат: ⌘V"), from: window)
    }

    /// Поздний снимок в буфер не идёт: Kaban заперт, вкладка закрыта или буфер с начала снимка уже меняли.
    static func mayPaste(_ tab: BrowserTab, since count: Int, to pasteboard: NSPasteboard, locked: Bool = KabanLock.shared.isLocked) -> Bool {
        !locked && !tab.isClosed && pasteboard.changeCount == count
    }

    /// Telegram для вставки: тот, что на деле стоит в колонке окна исходной вкладки; иначе в колонке другого видимого
    /// окна; иначе выбранный в пульте. Запись о колонке без самой страницы (её унесли в пульт) не в счёт.
    static func target(from source: NSWindow?) -> UUID? {
        let model = WorkChatsModel.shared, chats = WorkChatStore.shared
        let beside = model.columns.values.filter { c in
            guard let wc = c.window.value, chats.chat(c.page)?.isTelegram == true, wc.window?.isVisible == true else { return false }
            return model.place(c.page) === wc
        }
        return (beside.first { source != nil && $0.window.value?.window === source } ?? beside.first)?.page ?? model.pultTelegram
    }

    private static func open(_ text: String, from source: NSWindow?) {
        // Только Telegram. Сайты панели сюда не идут.
        let model = WorkChatsModel.shared
        let id = target(from: source)
        if let id { model.reveal(id) } else { ControlCenter.show(.workChats()) }
        Toast.show(verbatim: text, in: model.window(of: id))
    }

    static func menuItem(for tab: BrowserTab) -> NSMenuItem {
        let sub = NSMenu()
        sub.addItem(ClosureMenuItem(plain: String(localized: "Ссылка на страницу")) { [weak tab] in if let tab { sendLink(tab) } })
        sub.addItem(ClosureMenuItem(plain: String(localized: "Снимок страницы")) { [weak tab] in
            if let tab { Task { await sendShot(tab) } }
        })
        let it = NSMenuItem(title: String(localized: "В Telegram"), action: nil, keyEquivalent: "")
        it.submenu = sub
        return it
    }
}
