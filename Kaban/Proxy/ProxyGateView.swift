// Ворота прокси глазами человека: страница «Прокси не отвечает» и её кнопки.
import AppKit
import SwiftUI

// Что человек видит от ворот прокси (`ProxyGate`): страница состояния во вкладке, полоска в окне профиля,
// строка в карточке профиля и строка над таблицей профилей. Одна строка — одна кнопка (Р6 раздел 7);
// в окне профиля, где нужно решение человека, — полоска с действиями.

// MARK: - Тексты

extension ProxyGate {
    struct Texts: Equatable {
        var title: String
        var message: String
        /// Причина от проверки («Прокси не ответил вовремя») — без адреса и пароля прокси.
        var reason = ""
    }

    /// Текст страницы состояния во вкладке.
    static func texts(_ block: ProxyGateBlock) -> Texts {
        let never = String(localized: "Напрямую, мимо прокси, профиль не ходит.")
        switch block {
        case .checking:
            return Texts(title: String(localized: "Проверяем прокси…"),
                         message: String(localized: "Страницы откроются, как только прокси ответит.") + " " + never)
        case .slow:
            return Texts(title: String(localized: "Прокси отвечает медленно, ждём…"),
                         message: String(localized: "Страницы откроются, как только прокси ответит.") + " " + never)
        case .noProxy:
            return Texts(title: String(localized: "У профиля нет прокси"),
                         message: String(localized: "Прокси этого профиля удалён. Назначьте другой прокси — страницы откроются.") + " " + never)
        case .down(let reason):
            return Texts(title: String(localized: "Прокси не работает"),
                         message: String(localized: "Сайт напрямую не открыт: мимо прокси профиль не ходит. Проверьте прокси или замените его — страницы откроются."),
                         reason: reason)
        case .offline:
            return Texts(title: String(localized: "Нет интернета"),
                         message: String(localized: "Проверить прокси не удалось. Профили с прокси не открывают страницы, пока прокси не проверен."))
        }
    }

    /// Текст полоски в окне профиля. nil — полоска не нужна (идёт проверка).
    static func barText(_ block: ProxyGateBlock, hasLiveTabs: Bool) -> String? {
        switch block {
        case .checking, .slow: nil
        case .noProxy: String(localized: "У профиля нет прокси — напрямую он не ходит")
        case .down: hasLiveTabs ? String(localized: "Прокси перестал отвечать — страницы не откроются")
                                : String(localized: "Прокси не отвечает — страницы не открываются")
        case .offline: String(localized: "Нет интернета — профили с прокси не открываются")
        }
    }

    /// Почему частное окно не открыто.
    static func privateRefusal(_ block: ProxyGateBlock) -> String {
        switch block {
        case .noProxy: String(localized: "Частное окно не открыто: у профиля нет прокси, а напрямую он не ходит")
        case .checking, .slow: String(localized: "Частное окно не открыто: прокси профиля ещё проверяется")
        case .down, .offline: String(localized: "Частное окно не открыто: прокси профиля не отвечает")
        }
    }
}

// MARK: - Полоска в окне профиля

extension ProxyGate {
    /// Окно открыто (или восстановлено): если ворота профиля закрыты — показать полоску с действиями.
    func windowOpened(_ wc: BrowserWindowController) {
        guard case .persistent(let id) = wc.ref, let p = BrowserApp.shared.usableProfile(id) else { return }
        if let block = windowBlock(p) {
            showBar(wc, block: block, hasLiveTabs: wc.tabs.contains { $0.context.gate == nil })
        }
        NotificationCenter.default.post(name: .kabanProxyGateChanged, object: id)
    }

    /// Полоска окна: что случилось и что можно сделать. Для частного окна — без действий (его остаётся закрыть).
    func showBar(_ wc: BrowserWindowController, block: ProxyGateBlock, hasLiveTabs: Bool) {
        guard !SmokeTest.isActive else { return }
        guard let text = Self.barText(block, hasLiveTabs: hasLiveTabs) else { wc.infoBar(Self.barKey)?.dismiss(); return }
        if let old = wc.infoBar(Self.barKey), old.text == text { return }
        var actions: [InfoBarAction] = []
        if case .persistent(let id) = wc.ref {
            let free = !candidates(for: id).isEmpty
            switch block {
            case .down:
                // Мобильный прокси со ссылкой смены адреса чинится ею — эта кнопка первая и главная.
                let proxyID = BrowserApp.shared.usableProfile(id)?.proxyID
                let rotate = ProxyRotation.canRotate(proxyID)
                // Причина в логине, пароле, типе или адресе — чинит правка прокси, остальные кнопки её не заменят.
                var edit = false
                if case .down(let reason) = block, let proxyID, ProxyTrouble.of(reason: reason).fixedByEditing {
                    edit = true
                    actions.append(InfoBarAction(title: ProxyTrouble.editTitle, primary: true) { ProxyTrouble.edit(proxyID) })
                }
                if rotate {
                    actions.append(InfoBarAction(title: String(localized: "Сменить адрес"), primary: !edit) { ProxyRotation.shared.rotateFromBar(profileID: id) })
                }
                if free {
                    actions.append(InfoBarAction(title: String(localized: "Заменить на свободный"), primary: !rotate && !edit) { ProxyGate.shared.replaceFromUI(id) })
                }
                actions.append(InfoBarAction(title: String(localized: "Проверить ещё раз"), primary: !free && !rotate && !edit) { ProxyGate.shared.retry(id) })
            case .noProxy:
                if free {
                    actions.append(InfoBarAction(title: String(localized: "Дать свободный рабочий прокси"), primary: true) { ProxyGate.shared.replaceFromUI(id) })
                }
            case .offline:
                actions.append(InfoBarAction(title: String(localized: "Проверить ещё раз"), primary: true) { ProxyGate.shared.retry(id) })
            case .checking, .slow: break
            }
            if block != .offline {
                actions.append(InfoBarAction(title: String(localized: "Выбрать другой…")) { ProxyGate.shared.chooseAnother(id) })
                actions.append(InfoBarAction(title: String(localized: "Открыть без прокси…")) { ProxyGate.shared.openDirect(id) })
            }
        }
        let bar = InfoBarView(key: Self.barKey, symbol: "network.slash", tint: .systemOrange, text: text, actions: actions)
        bar.toolTip = String(localized: "Профиль ходит только через прокси. Пока прокси нет или он не отвечает, страницы не открываются — напрямую, с адреса этого Mac, профиль не выходит.")
        wc.showInfoBar(bar)
    }
}

// MARK: - Страница состояния во вкладке

enum ProxyGatePage {
    /// Кнопка страницы. Все — ссылки с номером страницы: сайт их нажать не может (`ErrorPage.proxyLink`).
    enum Button: Equatable {
        /// «Проверить ещё раз» — та же ссылка, что «Попробовать снова» у страницы ошибки: вкладка перепроверит прокси.
        case retry
        case rotate, replace, choose
        /// «Изменить…» — правка этого прокси (логин, пароль, тип): та же ссылка `edit`, что у страницы ошибки сайта.
        case edit
        /// Прокси у профиля нет вовсе — не «заменить», а «дать».
        case give

        func link(token: String) -> String {
            switch self {
            case .retry: ErrorPage.retryLink(token: token)
            case .rotate: ErrorPage.proxyLink(action: "rotate", token: token)
            case .replace, .give: ErrorPage.proxyLink(action: "replace", token: token)
            case .choose: ErrorPage.proxyLink(action: "choose", token: token)
            case .edit: ErrorPage.proxyLink(action: "edit", token: token)
            }
        }

        var title: String {
            switch self {
            case .retry: String(localized: "Проверить ещё раз")
            case .rotate: String(localized: "Сменить адрес и повторить")
            case .replace: String(localized: "Заменить на свободный")
            case .give: String(localized: "Дать свободный рабочий прокси")
            case .choose: String(localized: "Выбрать другой…")
            case .edit: ProxyTrouble.editTitle
            }
        }
    }

    /// Какие кнопки на странице; первая — главная. «Открыть без прокси» здесь нет: она выдаёт настоящий адрес и стоит
    /// только в полоске окна. `free` — есть свободный рабочий прокси, `rotate` — у прокси есть ссылка смены адреса,
    /// `target` — есть что открыть после проверки, `fixable` — профиль обычный (в частном окне прокси не меняют).
    /// Причина в логине, пароле, типе или адресе прокси (`ProxyTrouble.fixedByEditing`) — первой стоит «Изменить…».
    static func buttons(_ block: ProxyGateBlock, free: Bool, rotate: Bool, target: Bool, fixable: Bool) -> [Button] {
        let retry: [Button] = target ? [.retry] : [], choose: [Button] = fixable ? [.choose] : []
        switch block {
        case .checking, .slow: return []
        case .offline: return retry
        case .noProxy: return (fixable && free ? [.give] : []) + choose
        case .down(let reason):
            let edit: [Button] = fixable && ProxyTrouble.of(reason: reason).fixedByEditing ? [.edit] : []
            let first: [Button] = edit + (rotate ? [.rotate] : []) + (fixable && free ? [.replace] : [])
            return first.isEmpty ? retry + choose : first + choose + retry
        }
    }

    /// Страница состояния ворот. Отдаётся схемой kaban://error (своё происхождение, без скриптов и без сети).
    /// `token` — одноразовый номер этой страницы в адресах её кнопок.
    static func html(_ t: ProxyGate.Texts, url: String, buttons: [Button], token: String = "") -> String {
        let e = ErrorPage.esc
        let reason = t.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasonLine = reason.isEmpty ? "" : "<p class=tech>\(e(reason))</p>"
        func link(_ b: Button, _ kind: String) -> String { "<a class=\"\(kind)\" href=\"\(e(b.link(token: token)))\">\(e(b.title))</a>" }
        let main = buttons.first.map { "<div class=row>\(link($0, "btn"))</div>" } ?? ""
        let rest = buttons.count > 1 ? "<div class=\"row more\">\(buttons.dropFirst().map { link($0, "btn alt") }.joined())</div>" : ""
        return """
        <!doctype html><html><head><meta charset=utf-8><title>\(e(t.title))</title>
        <style>\(ErrorPage.palette)
        body{margin:0;background:var(--bg);color:var(--fg);font:14px -apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;min-height:90vh}
        .b{max-width:480px;padding:32px 28px;text-align:center}h1{font-size:22px;font-weight:600;margin:0 0 10px}
        p{color:var(--mut);margin:8px 0;line-height:1.45}.u{word-break:break-all;font-size:12px}.tech{font-size:12px}
        .row{display:flex;flex-direction:column;gap:12px;align-items:center;margin-top:20px}
        .more{flex-flow:row wrap;justify-content:center;margin-top:12px}
        .btn{display:inline-flex;align-items:center;height:30px;padding:0 18px;border-radius:999px;background:var(--acc);color:#fff;
        font-weight:500;text-decoration:none}.btn:active{opacity:.85}\(ErrorPage.alternateButtonStyle)</style></head>
        <body><div class=b><h1>\(e(t.title))</h1><p>\(e(t.message))</p>\(reasonLine)<p class=u>\(e(url))</p>\(main)\(rest)</div></body></html>
        """
    }
}

extension BrowserTab {
    /// Показать во вкладке состояние ворот прокси. В сеть вкладка при этом не ходит: страница своя, без скриптов.
    /// `note` — чем кончилась смена адреса прокси (вместо причины от проверки).
    func showProxyGate(note: String? = nil) {
        guard let block = context.gate else { return }
        let dest = pendingURL ?? gatedURL
        gatedURL = dest
        let target = dest.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        // Идёт смена адреса прокси — страница говорит об этом, кнопок нет.
        let proxyID = context.proxy?.proxyID
        let rotating = proxyID.map(ProxyRotation.shared.isRunning) ?? false
        var t = rotating ? ProxyRotation.waitTexts : ProxyGate.texts(block)
        if let note, !rotating { t.reason = note } else if case .down(let reason) = block, !rotating {
            t.reason = [reason, ProxyTrouble.of(reason: reason).advice].filter { !$0.isEmpty }.joined(separator: ". ")
        }
        var canRotate = false
        if case .down = block, !rotating { canRotate = ProxyRotation.canRotate(proxyID) }
        lastError = t.title
        let token = UUID().uuidString
        errorPage.token = token
        errorPage.failingURL = target
        errorPage.html = ProxyGatePage.html(t, url: target?.absoluteString ?? "",
                                            buttons: rotating ? [] : gateButtons(block, rotate: canRotate, target: target != nil), token: token)
        let page = ErrorPage.pageURL(token: token, failing: target)
        nav.appURL = page
        GatePageLook.dress(webView)
        webView.load(URLRequest(url: page))
        if let target { url = target }
        notifyOwner()
    }

    private func gateButtons(_ block: ProxyGateBlock, rotate: Bool, target: Bool) -> [ProxyGatePage.Button] {
        guard case .persistent(let id) = ref else {
            return ProxyGatePage.buttons(block, free: false, rotate: rotate, target: target, fixable: false)
        }
        return ProxyGatePage.buttons(block, free: !ProxyGate.shared.candidates(for: id).isEmpty, rotate: rotate, target: target, fixable: true)
    }

    /// Кнопки страницы ворот «Заменить на свободный» и «Выбрать другой…». Ворота уже открылись — делать нечего.
    func fixProxy(replace: Bool) {
        guard case .persistent(let id) = ref, context.gate != nil else { return }
        if replace { ProxyGate.shared.replaceFromUI(id) } else { ProxyGate.shared.chooseAnother(id) }
    }

    /// Загрузка при закрытых воротах: адрес запоминается (откроется, когда ворота откроются), в сеть не идём.
    /// Адрес ввёл человек (или нажал «Проверить ещё раз») — прокси перепроверяется.
    func loadBehindGate(_ url: URL, byUser: Bool) {
        if url != (gatedURL ?? pendingURL) { savedState = nil }
        gatedURL = url
        isHibernated = false
        pendingURL = url
        showProxyGate()
        guard byUser, context.gate?.isWaiting == false else { return }
        if case .persistent(let id) = ref { ProxyGate.shared.retry(id) }
        if case .privateSession(let sid) = ref, context.gate != .noProxy { ProxyGate.shared.retry(sid) }
    }
}
