import AppKit
import SwiftUI

// Что не так с прокси и что нажать: совет к каждой причине отказа, строка «Работает · Германия · проверено…», текст
// для поставщика и меню по щелчку на красном прокси. Зовут: таблица профилей, меню плашки, карточка, раздел «Прокси».

/// Причина отказа прокси. В базе лежит только текст причины (`ProxyRecord.lastError`), поэтому вид узнаётся по нему.
enum ProxyTrouble: CaseIterable {
    case auth, noPassword, passwordMissing, timeout, refused, notFound, dropped, secure, badAnswer, http, other

    static func of(_ r: ProxyRecord) -> ProxyTrouble? { r.lastStatus == "fail" ? of(reason: r.lastError) : nil }

    static func of(reason text: String) -> ProxyTrouble {
        if let known = allCases.first(where: { $0.reason.map { $0 == text } ?? false }) { return known }
        if let old = formerReasons.first(where: { $0.text == text }) { return old.trouble }
        return httpCode(text) == nil ? .other : .http
    }

    /// Причины, как их писали раньше: в базе причина лежит текстом и живёт до следующей проверки прокси.
    private static let formerReasons: [(text: String, trouble: ProxyTrouble)] = [
        (String(localized: "Прокси просит пароль, а он не задан — нажмите «Изменить…» и введите"), .noPassword),
        (String(localized: "Пароль прокси не найден в Связке ключей — введите заново («Изменить…»)"), .passwordMissing),
    ]

    /// Беду чинит правка самого прокси: логин, пароль, тип, порт или адрес. Тогда рядом с причиной стоит «Изменить…».
    var fixedByEditing: Bool {
        switch self {
        case .auth, .noPassword, .passwordMissing, .refused, .notFound, .dropped, .secure: true
        case .timeout, .badAnswer, .http, .other: false
        }
    }

    static var editTitle: String { String(localized: "Изменить…") }

    /// «Изменить…»: раздел «Прокси» с открытым листом правки этого прокси.
    @MainActor static func edit(_ id: UUID) { ProxiesWindow.reveal(id, action: "edit") }

    /// Текст причины, как его пишет проверка (`ProxyChecker`). nil — у причины нет одного постоянного текста.
    private var reason: String? {
        switch self {
        case .auth: ProxyCheckError.auth.errorDescription
        case .noPassword: ProxyCheckError.noPassword.errorDescription
        case .passwordMissing: ProxyCheckError.passwordMissing.errorDescription
        case .badAnswer: ProxyCheckError.badAnswer.errorDescription
        case .timeout: Self.network(NSURLErrorTimedOut)
        case .refused: Self.network(NSURLErrorCannotConnectToHost)
        case .notFound: Self.network(NSURLErrorCannotFindHost)
        case .dropped: Self.network(NSURLErrorNetworkConnectionLost)
        case .secure: Self.network(NSURLErrorSecureConnectionFailed)
        case .http, .other: nil
        }
    }

    private static func network(_ code: Int) -> String { ProxyChecker.humanize(NSError(domain: NSURLErrorDomain, code: code)) }

    private static func httpCode(_ text: String) -> Int? {
        text.split(whereSeparator: { !$0.isNumber }).last.flatMap { Int($0) }
            .flatMap { ProxyCheckError.http($0).errorDescription == text ? $0 : nil }
    }

    /// Что сделать — одна строка.
    var advice: String {
        switch self {
        case .auth: String(localized: "Сверьте логин и пароль с кабинетом поставщика. Всё верно — спросите, оплачен ли прокси и разрешён ли ваш адрес.")
        case .noPassword, .passwordMissing: String(localized: "Нажмите «Изменить…» и введите пароль.")
        case .timeout: String(localized: "Проверьте ещё раз через минуту. Не помогло — сверьте порт и тип (HTTP или SOCKS5) или спросите поставщика.")
        case .refused: String(localized: "Сверьте порт и тип (HTTP или SOCKS5). Всё верно — прокси выключен у поставщика или срок вышел.")
        case .notFound: String(localized: "Сверьте адрес: в нём опечатка, или поставщик его убрал.")
        case .dropped, .secure: String(localized: "Чаще всего неверно указан тип: попробуйте SOCKS5 вместо HTTP или наоборот.")
        case .badAnswer: String(localized: "Прокси отвечает, но проверка не удалась. Проверьте ещё раз через минуту.")
        case .http: String(localized: "Это ответ самого поставщика: проверьте в его кабинете оплату и остаток трафика.")
        case .other: String(localized: "Проверьте ещё раз. Не помогло — скопируйте отчёт и отправьте поставщику.")
        }
    }

    /// Отчёт для поставщика: время, причина, адрес. Логина и пароля в нём нет. Незнакомая причина (текст системы)
    /// не копируется: что в ней написано, заранее неизвестно.
    static func report(_ r: ProxyRecord) -> String? {
        guard let trouble = of(r) else { return nil }
        let host = r.openHost   // строка подключения, вписанная в поле адреса, в отчёт не попадает
        var lines = [String(localized: "Прокси не работает: \(r.proto.title) \(host):\(String(r.port))")]
        if let at = r.lastCheckedAt {
            lines.append(String(localized: "Когда проверяли: \(at.formatted(Date.FormatStyle(date: .numeric, time: .standard).timeZone(.localizedGMT(.short))))"))
        }
        lines.append(String(localized: "Причина: \(trouble == .other ? String(localized: "Прокси не отвечает") : r.lastError)"))
        return lines.joined(separator: "\n")
    }

    /// Куда ложится отчёт; в тестах подменяется — общий буфер обмена они не трогают.
    @MainActor static var copy: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    static var copyTitle: String { String(localized: "Скопировать для поставщика") }

    @MainActor static func copyReport(_ id: UUID, in window: NSWindow? = nil) {
        guard let r = BrowserApp.shared.proxies.proxy(id), let text = report(r) else { return }
        copy(text)
        Toast.show("Отчёт скопирован: время, причина и адрес, без логина и пароля", in: window ?? Toast.controlCenterWindow)
    }
}

extension ProxyRecord {
    /// Совет к отказу; nil — прокси не отказывал.
    var advice: String? { ProxyTrouble.of(self)?.advice }

    /// Причина и совет для подсказки у красного прокси.
    var troubleHelp: String { [lastError, advice ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }

    /// «Работает · Германия · проверено 2 минуты назад». Последний известный итог, сама строка ничего не проверяет.
    var stateLine: String {
        let when = lastCheckedAt.map { String(localized: "проверено \(ProfileHealth.ago($0))") }
        switch lastStatus {
        case "ok": return [String(localized: "Работает"), countryName, when ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case "fail": return [String(localized: "Не отвечает"), when ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        default: return String(localized: "Ещё не проверен")
        }
    }
}

/// Пункты меню о прокси: состояние, причина и что нажать. Общие у плашки окна и щелчка по прокси в таблице.
@MainActor
enum ProxyStateMenu {
    /// `profile` — кому менять прокси (nil — частное окно: проверить можно, заменить нельзя).
    static func items(_ r: ProxyRecord, profile: UUID?, window: NSWindow?) -> [NSMenuItem] {
        let id = r.id
        let checking = BrowserApp.shared.proxies.checking[id] != nil || ProxiesWindow.model.checking.contains(id)
        var out = [note(checking ? String(localized: "Проверяется…") : r.stateLine)]
        if !checking, r.lastStatus == "fail" {
            if !r.lastError.isEmpty { out.append(note(r.lastError)) }
            if let advice = r.advice { out.append(note(advice)) }
        }
        // Имён у проверки два на всю программу: «Проверить прокси» и, после отказа, «Проверить ещё раз».
        if !checking { out.append(ClosureMenuItem(plain: checkTitle(r)) { checkNow(id, in: window) }) }
        if r.lastStatus == "fail" {
            if ProxyTrouble.of(r)?.fixedByEditing == true { out.append(ClosureMenuItem(plain: ProxyTrouble.editTitle) { ProxyTrouble.edit(id) }) }
            if let profile {
                out.append(ClosureMenuItem(title: "Заменить на свободный") { ProfilesWindow.model.replaceDeadProxy(profile) })
            }
            out.append(ClosureMenuItem(plain: ProxyTrouble.copyTitle) { ProxyTrouble.copyReport(id, in: window) })
        }
        return out
    }

    static func checkTitle(_ r: ProxyRecord) -> String {
        r.lastStatus == "fail" ? String(localized: "Проверить ещё раз") : String(localized: "Проверить прокси")
    }

    /// Щелчок по красному прокси в таблице профилей.
    static func menu(profile: UUID) -> NSMenu? {
        let app = BrowserApp.shared
        guard let r = app.proxies.proxy(app.profiles.profile(profile)?.proxyID) else {
            // «Нет прокси»: прокси удалён или не назначен, напрямую профилю нельзя.
            guard app.profiles.profile(profile)?.proxyOnly == true else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            m.addItem(note(String(localized: "Нет прокси: удалён или не назначен. Напрямую профиль не ходит и не откроется, пока не получит прокси")))
            m.addItem(ClosureMenuItem(title: "Дать свободный рабочий прокси") { ProfilesWindow.model.assignFreeWorking([profile]) })
            m.addItem(ClosureMenuItem(title: "Выбрать прокси…") { ProfilesWindow.model.assignProxies([profile]) })
            return m
        }
        let m = NSMenu()
        m.autoenablesItems = false
        items(r, profile: profile, window: ControlCenter.window).forEach(m.addItem)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Показать прокси") { ProxiesWindow.reveal(r.id, action: "show") })
        return m
    }

    static func popUp(profile: UUID) { menu(profile: profile)?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    /// Строка без нажатия; длинный совет переносится, чтобы меню не растягивалось на весь экран.
    private static func note(_ text: String) -> NSMenuItem {
        let it = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        let font = NSFont.systemFont(ofSize: 11)
        it.attributedTitle = NSAttributedString(string: wrap(text, font), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        it.isEnabled = false
        return it
    }

    static func wrap(_ text: String, _ font: NSFont, width: CGFloat = 320) -> String {
        var lines: [String] = []
        for word in text.split(separator: " ") {
            let next = (lines.last.map { $0 + " " } ?? "") + word
            if let last = lines.last, !last.isEmpty, (next as NSString).size(withAttributes: [.font: font]).width > width { lines.append(String(word)) }
            else if lines.isEmpty { lines = [String(word)] } else { lines[lines.count - 1] = next }
        }
        return lines.joined(separator: "\n")
    }

    /// Проверить по нажатию и сказать итог: меню к этому времени закрыто, таблицы может не быть на экране.
    static func checkNow(_ id: UUID, in window: NSWindow?) {
        let store = BrowserApp.shared.proxies
        let before = store.proxy(id)?.lastCheckedAt
        ProxiesWindow.model.check([id])   // крутилка в пульте; ниже — та же самая проверка, а не вторая
        Task { @MainActor [weak window] in
            guard let r = await store.check(id) else { return }
            let known = r.lastCheckedAt != before
            let text = !known ? String(localized: "Проверить не удалось: нет интернета")
                : r.lastStatus == "fail" && !r.lastError.isEmpty ? String(localized: "Прокси не отвечает: \(r.lastError)")
                : "\(r.display): \(r.stateLine)"
            Toast.show(verbatim: text, in: window ?? Toast.controlCenterWindow, isError: r.lastStatus == "fail" || !known)
        }
    }
}
