import AppKit

/// Команды ⌘K про аккаунты: список аккаунтов и код входа. В общую таблицу (`QuickOpenCommand.all`) входят одной строкой.
extension QuickOpenCommand {
    static var accountCommands: [QuickOpenCommand] {
        typealias W = BrowserWindowController
        return [
            QuickOpenCommand("accountList", String(localized: "Вставить список аккаунтов…"), "list.bullet.rectangle",
                             // Слов «импорт» и «файл» здесь нет нарочно: по ним находится одна команда — «Добавить профили из файла…».
                             ["список аккаунтов", "аккаунты", "логин пароль", "логпасс", "куки", "вставить",
                              "accounts", "account list", "login password", "combo", "paste"]) { _ in
                AccountListSheet.show(groupID: ProfilesWindow.model.currentGroup) },
            QuickOpenCommand("insertSignInCode", String(localized: "Вставить код входа"), "number.circle", keys: "⌃⌘\\",
                             ["код входа", "код", "двухэтапный вход", "двухфакторный", "2fa", "otp", "totp", "sign-in code",
                              "one-time code", "authenticator"], in: .persistentWindow, namesProfile: true) {
                $0.send(#selector(W.insertSignInCode(_:))) },
        ]
    }
}

/// «Вставить код входа» — пункт меню «Правка», ⌃⌘\ и команда ⌘K: тот же путь, что пункт «Код входа» у ключа в адресной
/// строке (`OneTimeCodeFill.fill` — тот же сайт, Touch ID, код считается в момент вставки и нигде не хранится).
@MainActor
enum SignInCodeInsert {
    /// Входы этого сайта с ключом кодов входа — в профиле вкладки.
    static func candidates(_ tab: BrowserTab) -> [LoginItem] {
        guard case .persistent(let pid) = tab.ref, tab.canUsePasswords, let host = tab.url?.host else { return [] }
        return BrowserApp.shared.passwords.find(pid, host: host).filter { $0.hasCode && OneTimeCodeFill.allowed(tab, login: $0) }
    }

    /// Меню выбора, когда входов с ключом несколько (для проверок — отдельно от показа).
    static func menu(_ list: [LoginItem], tab: BrowserTab, window: @escaping @MainActor () -> NSWindow?) -> NSMenu {
        let m = NSMenu()
        let head = NSMenuItem(title: String(localized: "Код входа для \(PasswordStore.normalize(tab.url?.host ?? ""))"), action: nil, keyEquivalent: "")
        head.isEnabled = false
        m.addItem(head)
        OneTimeCodeFill.menuItems(for: list, tab: tab, window: window).forEach(m.addItem)
        return m
    }

    /// Вставить код. Один вход с ключом — сразу; несколько — меню у адресной строки. Возвращает, вставлен ли код.
    @discardableResult
    static func run(tab: BrowserTab, window: NSWindow?) async -> Bool {
        guard tab.canUsePasswords, let host = tab.url?.host else {
            Toast.show("На этой странице код входа не вставляется", in: window)
            return false
        }
        let list = candidates(tab)
        guard let first = list.first else {
            Toast.show("Для \(PasswordStore.normalize(host)) нет входа с ключом кодов входа — добавьте его в «Паролях»", in: window)
            return false
        }
        if list.count > 1, let wc = tab.owner as? BrowserWindowController, wc.window != nil, !AppFocus.isTestRun {
            let bar = wc.addressBar
            menu(list, tab: tab) { [weak wc] in wc?.window }
                .popUp(positioning: nil, at: NSPoint(x: 0, y: bar.bounds.minY - AddressBarStyle.menuDrop), in: bar)
            return false
        }
        return await OneTimeCodeFill.fill(tab: tab, login: first, window: window)
    }
}

extension BrowserWindowController {
    @objc func insertSignInCode(_ sender: Any?) {
        guard let tab = selectedTab else { return }
        if ref.isPrivate { Toast.show("В частном окне пароли и коды входа не хранятся", in: window); return }
        Task { @MainActor in await SignInCodeInsert.run(tab: tab, window: window) }
    }
}
