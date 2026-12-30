import Foundation

/// «+» и ⌘N создают профиль «как прошлый»: если у прошлого был прокси, новому сам берётся свободный рабочий прокси
/// той же страны (`ProfileCreator.quickProfile`). Прокси — расходник, поэтому об этом одна строка в карточке:
/// «Прокси подобран сам: … · Вернуть». В журнале — только номер прокси, без адреса и пароля.
struct ProxyPickShown: Codable, Equatable, Sendable {
    /// Подобранный прокси (строка UUID).
    var to: String
}

extension AutoActionKind {
    static let proxyPick = "proxy.pick"
}

@MainActor
extension ProxyGate {
    /// Записать в журнал «сделано само»: профилю при создании прокси подобран автоматом.
    func notePicked(profileID: UUID, proxyID: UUID) {
        _ = AutoActionLog(db: BrowserApp.shared.database.db).add(profileID: profileID, kind: AutoActionKind.proxyPick,
                                                                 params: ProxyPickShown(to: proxyID.uuidString), undo: [String: String]())
    }

    /// Неотменённая запись о подборе, если у профиля всё ещё стоит тот самый прокси.
    func lastPick(_ profileID: UUID) -> AutoAction? {
        let app = BrowserApp.shared
        guard let a = AutoActionLog(db: app.database.db).latest(profileID: profileID, kind: AutoActionKind.proxyPick),
              let shown: ProxyPickShown = a.params(), let now = app.profiles.profile(profileID)?.proxyID,
              now.uuidString == shown.to, app.proxies.proxy(now) != nil else { return nil }
        return a
    }

    /// «Прокси подобран сам: Германия 7».
    func pickLine(_ profileID: UUID) -> String? {
        let app = BrowserApp.shared
        guard lastPick(profileID) != nil, let r = app.proxies.proxy(app.profiles.profile(profileID)?.proxyID) else { return nil }
        return String(localized: "Прокси подобран сам: \(r.display)")
    }

    /// «Вернуть» у подбора: прокси снимается и снова свободен, профиль — как если бы свободного не нашлось: ждёт прокси и
    /// напрямую не ходит. Прямой выход человек разрешает сам: «Без прокси» или «Открыть без прокси».
    @discardableResult
    func undoPick(_ profileID: UUID) -> Bool {
        guard let a = lastPick(profileID) else { return false }
        let app = BrowserApp.shared
        // Режим сети остаётся. База запись не приняла — отмены не было: отметка в журнале не ставится, «Вернуть» остаётся.
        guard app.profiles.update(profileID, { $0.proxyID = nil; FingerprintGenerator.autoFit(&$0, proxy: nil) }) else { return false }
        AutoActionLog(db: app.database.db).markUndone(a.id)
        app.reapplyProfile(profileID)
        NotificationCenter.default.post(name: .kabanProxyGateChanged, object: profileID)
        return true
    }
}
