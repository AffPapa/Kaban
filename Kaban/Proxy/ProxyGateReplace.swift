// Ворота прокси: «Заменить на свободный», подпись о замене и «Вернуть».
import AppKit
import SwiftUI

// MARK: - Замена на свободный рабочий прокси (по нажатию человека) и «Вернуть»

extension ProxyGate {
    /// Что показать в строке «Прокси заменён»: только номера прокси и коды стран — адресов и паролей в журнале нет.
    struct ReplaceShown: Codable, Equatable {
        var from: String?
        var to: String
        var fromCountry = ""
        var toCountry = ""
    }

    /// Что вернуть по «Вернуть»: прежний прокси (его номер).
    struct ReplaceUndo: Codable, Equatable {
        var proxy: String?
    }

    enum ReplaceResult: Equatable {
        case replaced(from: UUID?, to: UUID)
        /// Свободных рабочих прокси нет (или ни один из трёх кандидатов не ответил).
        case noFree
    }

    /// Свободные рабочие прокси для профиля: ни у одного профиля не стоят, последняя проверка успешна.
    /// Сначала той же страны, что прежний прокси профиля, потом быстрые.
    func candidates(for profileID: UUID) -> [ProxyRecord] {
        let app = BrowserApp.shared
        guard let p = app.usableProfile(profileID) else { return [] }
        let usage = ProxyUsage.counts()
        let country = app.proxies.proxy(p.proxyID)?.lastCountryCode ?? lastCountry(profileID)
        return app.proxies.proxies.enumerated()
            .filter { $0.element.lastStatus == "ok" && (usage[$0.element.id] ?? 0) == 0 && $0.element.id != p.proxyID }
            .sorted { a, b in
                let sa = !country.isEmpty && a.element.lastCountryCode == country, sb = !country.isEmpty && b.element.lastCountryCode == country
                if sa != sb { return sa }
                return (a.element.lastLatencyMs ?? Int.max, a.offset) < (b.element.lastLatencyMs ?? Int.max, b.offset)
            }
            .map(\.element)
    }

    /// Страна прошлого прокси профиля, если прокси уже удалён: из последней записи замены (иначе неизвестна).
    private func lastCountry(_ profileID: UUID) -> String {
        let log = AutoActionLog(db: BrowserApp.shared.database.db)
        let shown: ReplaceShown? = log.latest(profileID: profileID, kind: AutoActionKind.proxyReplace)?.params()
        return shown?.toCountry ?? ""
    }

    /// «Заменить на свободный»: до трёх кандидатов; кандидат с несвежей проверкой сначала перепроверяется (через него самого).
    /// Замена записывается в журнал «сделано само» (`proxy.replace`) — по ней карточка показывает строку и «Вернуть».
    /// Зовётся только по нажатию человека: сам автомат прокси профилю не меняет.
    func replace(_ profileID: UUID) async -> ReplaceResult {
        let app = BrowserApp.shared
        guard let start = app.usableProfile(profileID) else { return .noFree }
        let oldID = start.proxyID
        let old = app.proxies.proxy(oldID)
        var tried = 0
        for c in candidates(for: profileID) where tried < 3 {
            // Запись читается заново: пока ждали проверку прежнего кандидата, этот мог отказать, смениться или исчезнуть.
            guard var r = app.proxies.proxy(c.id), r.lastStatus == "ok" else { continue }
            tried += 1
            if !isFresh(r) {
                // Нужен ответ на эту проверку, а не старая отметка: отменённая проверка состояние не меняет, и прокси
                // «работал» бы по записи трёхчасовой давности.
                guard let checked = await app.proxies.check(c.id), isFresh(checked) else { continue }
                r = checked
            }
            // Пока проверяли: профиль удалили, прокси у него сменили или кандидата занял другой профиль.
            guard let p = app.usableProfile(profileID), p.proxyID == oldID else { return .noFree }
            guard app.proxies.proxy(r.id) != nil, app.proxies.isFree(r.id) else { continue }
            // База запись не приняла — замены нет: в журнал она не попадает, окна не перезапускаются.
            guard app.profiles.update(profileID, { $0.proxyID = r.id }) else { return .noFree }   // устройство подберёт автомат маскировки
            _ = AutoActionLog(db: app.database.db).add(profileID: profileID, kind: AutoActionKind.proxyReplace,
                params: ReplaceShown(from: oldID?.uuidString, to: r.id.uuidString, fromCountry: old?.lastCountryCode ?? "", toCountry: r.lastCountryCode),
                undo: ReplaceUndo(proxy: oldID?.uuidString))
            applyProxyChange(profileID)
            return .replaced(from: oldID, to: r.id)
        }
        return .noFree
    }

    /// У профиля сменился прокси: открытые окна пересоздаются (хранилище получает новый прокси), отложенные — открываются.
    private func applyProxyChange(_ profileID: UUID) {
        let app = BrowserApp.shared
        MessengersWindow.suspend(profileID: profileID)
        if app.windows.controllers.contains(where: { $0.ref == .persistent(profileID) }) {
            app.reapplyProfile(profileID)
        } else {
            MessengersWindow.resume(profileID: profileID)
            refresh(profileID)
        }
        NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
    }

    /// Кнопка страницы, полоски и карточки: заменить и сказать, что вышло.
    func replaceFromUI(_ profileID: UUID) {
        guard replacing.insert(profileID).inserted else { return }
        Task { @MainActor in
            let result = await replace(profileID)
            replacing.remove(profileID)
            let window = BrowserApp.shared.windows.controllers.last { $0.ref == .persistent(profileID) }?.window ?? NSApp.keyWindow
            switch result {
            case .replaced:
                if let text = replaceLine(profileID) {
                    Toast.show(verbatim: text, in: window, action: Toast.Action(String(localized: "Вернуть")) { ProxyGate.shared.undoReplaceFromUI(profileID) })
                }
            case .noFree:
                Toast.show(verbatim: String(localized: "Свободных рабочих прокси нет"), in: window,
                           action: Toast.Action(String(localized: "Добавить прокси…")) { ProxiesWindow.show() }, isError: true)
            }
        }
    }

    /// Последняя неотменённая замена прокси профиля, если она всё ещё про его нынешний прокси.
    func lastReplacement(_ profileID: UUID) -> (action: AutoAction, shown: ReplaceShown)? {
        let app = BrowserApp.shared
        guard let a = AutoActionLog(db: app.database.db).latest(profileID: profileID, kind: AutoActionKind.proxyReplace),
              let shown: ReplaceShown = a.params(), app.profiles.profile(profileID)?.proxyID?.uuidString == shown.to else { return nil }
        return (a, shown)
    }

    /// «Прокси заменён: Германия 3 → Германия 7» или, если страна другая, «…: Германия → Нидерланды, устройство подстроено».
    func replaceLine(_ profileID: UUID) -> String? {
        guard let (_, shown) = lastReplacement(profileID) else { return nil }
        let app = BrowserApp.shared
        let to = app.proxies.proxy(UUID(uuidString: shown.to))
        let from = shown.from.flatMap { app.proxies.proxy(UUID(uuidString: $0)) }
        let country: (String) -> String = { code in code.isEmpty ? "" : (Locale.current.localizedString(forRegionCode: code) ?? code) }
        if !shown.fromCountry.isEmpty, !shown.toCountry.isEmpty, shown.fromCountry != shown.toCountry {
            return String(localized: "Прокси заменён: \(country(shown.fromCountry)) → \(country(shown.toCountry)), устройство подобрано заново")
        }
        guard let to else { return nil }
        if let from { return String(localized: "Прокси заменён: \(from.display) → \(to.display)") }
        return String(localized: "Прокси назначен: \(to.display)")
    }

    /// Прежний прокси последней замены уже занят — другим профилем, рабочим чатом или частным окном (та же мерка,
    /// что при замене: `ProxyStore.isFree`): «Вернуть» посадило бы двоих на один прокси.
    func undoBlocked(_ profileID: UUID) -> Bool {
        guard let (action, _) = lastReplacement(profileID), let undo: ReplaceUndo = action.undo(),
              let oldID = undo.proxy.flatMap(UUID.init(uuidString:)) else { return false }
        return !BrowserApp.shared.proxies.isFree(oldID)
    }

    /// «Вернуть» кнопкой: не вышло из-за занятого прокси — сказать об этом.
    func undoReplaceFromUI(_ profileID: UUID) {
        guard !undoReplace(profileID), undoBlocked(profileID) else { return }
        let window = BrowserApp.shared.windows.controllers.last { $0.ref == .persistent(profileID) }?.window ?? NSApp.keyWindow
        Toast.show(verbatim: String(localized: "Прежний прокси уже занят другим профилем — оставлен нынешний"), in: window, isError: true)
    }

    /// «Вернуть» у замены: профилю возвращается прежний прокси (устройство под него подберёт автомат маскировки).
    /// Прежнего прокси уже нет — возвращать нечего, строка уходит. Прежнего не было (прокси был удалён) — профиль
    /// снова без прокси, и прямой выход у него по-прежнему запрещён. Прежний уже занят другим профилем — ничего
    /// не меняется: один прокси — один профиль; запись остаётся (прокси могут освободить).
    @discardableResult
    func undoReplace(_ profileID: UUID) -> Bool {
        let app = BrowserApp.shared
        let log = AutoActionLog(db: app.database.db)
        guard let (action, _) = lastReplacement(profileID), let undo: ReplaceUndo = action.undo() else { return false }
        let oldID = undo.proxy.flatMap(UUID.init(uuidString:))
        if let oldID, app.proxies.proxy(oldID) == nil {
            log.remove(action.id)
            NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
            return false
        }
        if let oldID, !app.proxies.isFree(oldID) {
            NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
            return false
        }
        // Режим «только через прокси» остаётся. База запись не приняла — «Вернуть» остаётся доступным.
        guard app.profiles.update(profileID, { $0.proxyID = oldID }) else { return false }
        log.markUndone(action.id)
        applyProxyChange(profileID)
        return true
    }
}
