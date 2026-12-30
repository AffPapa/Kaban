import AppKit
import SwiftUI
import WebKit

// MARK: - Короткое уведомление поверх окна

/// Плашка внизу окна вместо окон «Готово» и вопросов «Вы уверены?». Одна на всё приложение: новая заменяет
/// предыдущую. Можно дать одну кнопку («Вернуть», «Показать в Finder», «Подробнее»). VoiceOver проговаривает текст.
///
/// Исключение — плашка с «Вернуть»: пока возврат ещё можно сделать, следующая плашка (предупреждение «прокси общий»,
/// ошибка в строках списка) её не гасит, а встаёт над ней. Иначе кнопка «Вернуть» пропадала именно тогда, когда
/// что-то пошло не так. Новая плашка с «Вернуть» прежнюю сменяет (прежний возврат остаётся в ⌘Z).
@MainActor
enum Toast {
    struct Action {
        let title: String
        let handler: @MainActor () -> Void
        init(_ title: String, _ handler: @escaping @MainActor () -> Void) { self.title = title; self.handler = handler }
    }

    /// Сколько держится плашка: просто текст — 5 с, с кнопкой — 8 с, ошибка — 10 с.
    static let plainDuration: TimeInterval = 5
    static let actionDuration: TimeInterval = 8
    static let errorDuration: TimeInterval = 10

    /// Плашка, что сейчас на экране (для замены и для тестов).
    private(set) static weak var current: ToastView?
    /// Плашка с «Вернуть», оставшаяся на экране под следующей плашкой (`current`). nil — такой нет.
    private(set) static weak var kept: ToastView?
    /// Последний показанный текст — тестам, когда окна нет.
    private(set) static var lastText: String?

    static func show(_ text: String.LocalizationValue, in window: NSWindow?, action: Action? = nil, isError: Bool = false) {
        show(verbatim: String(localized: text), in: window, action: action, isError: isError)
    }

    /// Текст уже переведён (собран из `String(localized:)`).
    /// `keepWhile` — для плашки с «Вернуть» (`UndoCenter`): пока он отвечает «да», следующая плашка её не гасит.
    static func show(verbatim text: String, in window: NSWindow?, action: Action? = nil, isError: Bool = false,
                     keepWhile: (@MainActor () -> Bool)? = nil) {
        lastText = text
        if keepWhile == nil, let undo = current, undo.keepWhile?() == true {
            // На экране «… · Вернуть», а пришло предупреждение или ошибка: «Вернуть» остаётся, новая плашка — над ней.
            kept?.dismiss(animated: false)
            kept = undo
        } else {
            current?.dismiss(animated: false)
            // Новая «Вернуть» сменяет прежнюю; прежняя, у которой возврат уже сделан или забыт, тоже уходит.
            if keepWhile != nil || kept?.keepWhile?() != true { kept?.dismiss(animated: false) }
        }
        current = nil
        announce(text)
        guard let window else { return }
        let duration = isError ? errorDuration : action != nil ? actionDuration : plainDuration
        let v = ToastView(text: text, action: action, isError: isError, duration: duration)
        v.keepWhile = keepWhile
        // Своё маленькое окно поверх окна (дочернее): так плашка видна и над страницей (WKWebView), и в пульте —
        // SwiftUI-содержимое пульта не раскладывает чужие подвиды, и плашка там была нулевого размера.
        v.attach(to: window, above: kept)
        current = v
        v.onDismiss = { [weak v] in
            if current === v { current = nil }
            if kept === v { kept = nil }
        }
        v.scheduleHide()
    }

    /// Ошибка: короткий текст, подробности — по кнопке «Подробнее» (обычным окном, его можно прочесть и скопировать).
    static func showError(_ title: String, details: String, in window: NSWindow?) {
        guard !details.isEmpty else { show(verbatim: title, in: window, isError: true); return }
        show(verbatim: title, in: window, action: Action(String(localized: "Подробнее")) {
            let a = NSAlert(title, details)
            if let w = window, w.isVisible { a.beginSheetModal(for: w) } else { a.runModal() }
        }, isError: true)
    }

    /// Итог сохранения файлов: «Сохранено … · Показать в Finder».
    static func showSaved(_ text: String, files: [URL], in window: NSWindow?) {
        show(verbatim: text, in: window, action: files.isEmpty ? nil : Action(String(localized: "Показать в Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        })
    }

    static func dismiss() {
        current?.dismiss(animated: true)
        kept?.dismiss(animated: true)
    }

    /// Окно для плашки из пульта: окно пульта или главное окно браузера — никогда не всплывающее окошко, лист
    /// или панель (там плашка выходила узкой, щелчок по «Вернуть» закрывал всплывающее, ⌘Z не работал).
    /// Переднее окно — лист или всплывающее поверх пульта — поднимаемся к его родителю.
    static var controlCenterWindow: NSWindow? {
        var w = NSApp.keyWindow
        while let x = w, let up = x.sheetParent ?? x.parent { w = up }
        if let w, w.isVisible, isHost(w) { return w }
        if let cc = ControlCenter.window, cc.isVisible { return cc }
        return BrowserApp.shared.windows.keyBrowser?.window ?? BrowserApp.shared.windows.controllers.last?.window
    }

    /// Может ли окно нести плашку: пульт или окно браузера.
    static func isHost(_ w: NSWindow) -> Bool {
        w === ControlCenter.window || w.windowController is BrowserWindowController
    }

    private static func announce(_ text: String) { VoiceNote.say(text) }
}

/// Объявление для VoiceOver. Kaban скрыт или заперт — молчим: в тексте бывают имя сайта и логин,
/// а окна, к которому оно относится, на экране нет.
@MainActor
enum VoiceNote {
    /// Включён ли VoiceOver. Подменяется в тестах.
    static var isOn: @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    /// Отправка объявления. Подменяется в тестах.
    static var post: @MainActor (String) -> Void = { text in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    static func say(_ text: String) {
        guard isOn(), KabanLock.shared.isOpen else { return }
        post(text)
    }
}

// MARK: - Меню профиля (кнопка в адресной строке и меню «Профили»)

@MainActor
enum ProfileMenu {
    private static func proxyID(of wc: BrowserWindowController) -> UUID? {
        if case .privateSession(let sid) = wc.ref { return BrowserApp.shared.privateProxies[sid] }
        return wc.profile?.proxyID
    }

    /// Шапка: значок и имя профиля, под ним прокси (флаг и адрес) или «Без прокси».
    static func header(for wc: BrowserWindowController) -> NSMenuItem {
        let app = BrowserApp.shared
        let name: String
        var proxyLine = app.proxies.proxy(proxyID(of: wc)).map { "\($0.flag) \($0.display)" + (wc.ref.isPrivate || $0.lastIP.isEmpty ? "" : " · IP \($0.lastIP)") }
        if wc.ref.isPrivate {
            name = String(localized: "Частное окно")
            proxyLine = proxyLine ?? String(localized: "Без прокси — виден настоящий адрес")
        } else {
            name = wc.profile.map(ProfileNameMask.title) ?? "🐗 \(app.profileName(wc.ref))"
            proxyLine = proxyLine ?? String(localized: "Без прокси")
        }
        let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        text.append(NSAttributedString(string: "\n" + (proxyLine ?? ""), attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        let it = NSMenuItem.header(name)
        it.attributedTitle = text
        if wc.ref.isPrivate { it.image = .symbol("eyeglasses") }
        return it
    }

    static func build(for wc: BrowserWindowController) -> NSMenu {
        let m = NSMenu()
        let app = BrowserApp.shared
        m.addItem(header(for: wc))
        if let px = app.proxies.proxy(proxyID(of: wc)) {
            // Последний известный итог; сама проверка — только по нажатию.
            ProxyStateMenu.items(px, profile: wc.ref.profileID, window: wc.window).forEach(m.addItem)
        }
        m.addItem(.separator())
        if let pid = wc.ref.profileID {
            let r = wc.ref
            m.addItem(ClosureMenuItem(title: "Карточка профиля") { ControlCenter.show(.profiles(select: pid)) })
            m.addItem(ClosureMenuItem(title: "Куки") { ControlCenter.show(.cookies(profile: r)) })
            m.addItem(ClosureMenuItem(title: "Пароли") { ControlCenter.show(.passwords(profile: pid)) })
            if MessengerStore.hasAny(pid) { m.addItem(ClosureMenuItem(title: "Мессенджеры") { MessengersWindow.show(profileID: pid) }) }
            m.addItem(ClosureMenuItem(title: "Прогреть") { ControlCenter.show(.robot(profiles: [pid])) })
            m.addItem(.separator())
        }
        let all = ProfilesMenuDelegate.pinnedFirst(app.profiles.active)
        m.addItem(profilesItem(String(localized: "Новое окно профиля"), all, current: wc.ref.profileID,
                               action: #selector(BrowserWindowController.newProfileWindow(_:))) { ControlCenter.show(.profiles()) })
        let others = all.filter { $0.id != wc.ref.profileID }
        if !others.isEmpty {
            m.addItem(profilesItem(String(localized: "Открыть эту страницу в профиле"), others, current: nil,
                                   action: #selector(BrowserWindowController.openPageInProfile(_:))) { [weak wc] in openPageAsking(wc) })
        }
        m.addItem(ClosureMenuItem(title: "Что видит сайт") { [weak wc] in _ = wc?.newTab(url: URL(string: "kaban://leaktest"), select: true) })
        m.addItem(.separator())
        // Следующий профиль — прямо из окна: пульт с листом «Новый профиль».
        m.addItem(ClosureMenuItem(title: "Новый профиль с прокси…") { ProfileCreator.show() })
        let cc = ClosureMenuItem(title: "Пульт Kaban") { [weak wc] in
            if let wc { wc.showControlCenter(nil) } else { ControlCenter.showForFrontWindow() }
        }
        cc.toolTip = String(localized: "Пульт Kaban — ⇧⌘P")
        cc.image = .symbol(BrowserToolbar.controlCenterSymbol)
        m.addItem(cc)
        return m
    }

    /// Подменю с профилями: при сотнях — первые (`ProfilesMenuDelegate.shown`) и «Все профили (N)».
    private static func profilesItem(_ title: String, _ all: [Profile], current: UUID?, action: Selector, more: @escaping @MainActor () -> Void) -> NSMenuItem {
        let sub = NSMenu()
        let shown = ProfilesMenuDelegate.shown(all, open: Set(BrowserApp.shared.windows.controllers.compactMap(\.ref.profileID)))
        for p in shown {
            let it = NSMenuItem(title: ProfileNameMask.title(p), action: action, keyEquivalent: "")
            it.representedObject = p.id
            if p.id == current { it.state = .on }
            sub.addItem(it)
        }
        if shown.count < all.count {
            sub.addItem(.separator())
            sub.addItem(ClosureMenuItem(title: "Все профили (\(all.count))", action: more))
        }
        return .parent(title, sub)
    }

    /// Профиля нет среди первых — выбор из всех: список с набором первых букв.
    private static func openPageAsking(_ wc: BrowserWindowController?) {
        guard let wc, let url = wc.selectedTab?.url else { return AppFocus.beep() }
        ProfilePicker.ask(title: String(localized: "Открыть эту страницу в профиле"), detail: url.host() ?? "") { id in
            if let id { BrowserApp.shared.windows.open(urls: [CleanLink.clean(url)], in: .persistent(id)) }
        }
    }

    /// Названия пунктов (для проверок).
    static func titles(for wc: BrowserWindowController) -> [String] {
        build(for: wc).items.filter { !$0.isSeparatorItem }.map(\.title)
    }
}

// MARK: - Изменить закладку

@MainActor
enum BookmarkEditor {
    /// Изменить название и адрес закладки (меню правого щелчка в панели избранного).
    static func edit(_ bm: Bookmark, window: NSWindow?) {
        let a = NSAlert(String(localized: "Изменить закладку"), "", buttons: [String(localized: "Сохранить"), String(localized: "Отмена")])
        let titleField = NSTextField(string: bm.title)
        titleField.placeholderString = String(localized: "Название")
        let urlField = NSTextField(string: bm.url)
        urlField.placeholderString = String(localized: "Адрес")
        let box = NSStackView.column([titleField, urlField])
        box.frame = NSRect(x: 0, y: 0, width: 300, height: 54)
        for f in [titleField, urlField] { f.fix(width: 300) }
        a.accessoryView = box
        a.whenConfirmed(in: window) {
            var b = bm
            let t = titleField.stringValue.trimmingCharacters(in: .whitespaces)
            let u = urlField.stringValue.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { b.title = t }
            if !u.isEmpty, URL(string: u) != nil { b.url = u }
            BrowserApp.shared.bookmarks.save(b)
            if !QuickBookmark.isStored(b) { Toast.showError(QuickBookmark.notSaved, details: b.title, in: window) }
        }
    }
}

// MARK: - Код страницы

@MainActor
enum SourceWindow {
    /// Одно окно кода страницы на всё приложение: повторный вызов меняет содержимое, а не плодит окна.
    private(set) static var window: NSWindow?
    private static var textView: NSTextView?

    static func show(html: String, title: String, parent: NSWindow?) {
        let w: NSWindow
        if let existing = window, let tv = textView {
            w = existing
            tv.string = html
            tv.scrollToBeginningOfDocument(nil)
        } else {
            w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.tabbingMode = .disallowed
            let sv = NSTextView.scrollableTextView()
            let tv = sv.documentView as! NSTextView
            tv.isEditable = false
            tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.string = html
            w.contentView = sv
            if !w.setFrameUsingName("KabanSource") { w.center() }
            w.setFrameAutosaveName("KabanSource")
            window = w
            textView = tv
        }
        w.title = String(localized: "Код страницы — \(title)")
        KabanLock.shared.front(w, key: true)   // код страницы запертый Kaban не показывает
    }
}

/// Окно с SwiftUI-содержимым.
@MainActor
func makeHostingWindow<V: View>(_ title: String.LocalizationValue, size: NSSize, @ViewBuilder content: () -> V) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = String(localized: title)
    w.isReleasedWhenClosed = false
    w.contentViewController = NSHostingController(rootView: content())
    w.setContentSize(size)
    w.center()
    return w
}
