import AppKit

/// «Проверить прокси» у выделенных профилей (меню «Прокси» полосы выделенных и строки таблицы). Саму проверку делает
/// `ProxyStore.checkAll` — очередь, не больше пяти сразу; здесь — что проверять и как сказать итог человеку.
extension ProfilesModel {
    /// Итог проверки по профилям: у кого прокси работает, у кого нет.
    struct ProxyCheckReport: Equatable {
        var working: [UUID] = []
        var dead: [UUID] = []
        /// Проверка не состоялась (нет интернета) или прокси за это время убрали: состояние прежнее.
        var unknown: [UUID] = []

        var text: String {
            if working.isEmpty, dead.isEmpty { return String(localized: "Проверить не удалось. Проверьте интернет и попробуйте ещё раз") }
            var t = dead.isEmpty ? String(localized: "Прокси работает у всех: \(working.count)")
                                 : String(localized: "Прокси работает: \(working.count), не отвечает: \(dead.count)")
            if !unknown.isEmpty { t += " · " + String(localized: "не проверено: \(unknown.count)") }
            return t
        }
    }

    /// Сама проверка списка прокси. Подменяется в тестах: в сеть они не ходят.
    static var proxyChecker: @MainActor ([UUID]) async -> Void = { await BrowserApp.shared.proxies.checkAll($0) }

    /// Есть ли у кого-то из профилей прокси (иначе проверять нечего).
    func hasProxy(_ ids: [UUID]) -> Bool {
        let app = BrowserApp.shared
        return ids.contains { app.proxies.proxy(app.profiles.profile($0)?.proxyID) != nil }
    }

    /// Проверить прокси выбранных профилей. Итог — плашкой: сколько работает и сколько нет; «Показать» выделяет
    /// профили с неотвечающим прокси — дальше их можно разом заменить из того же меню.
    @discardableResult
    func checkProxies(of ids: [UUID]) -> Task<ProxyCheckReport, Never>? {
        let app = BrowserApp.shared
        var seen = Set<UUID>()
        let pairs: [(profile: UUID, proxy: UUID)] = ids.compactMap { id in
            guard seen.insert(id).inserted, let r = app.proxies.proxy(app.profiles.profile(id)?.proxyID) else { return nil }
            return (id, r.id)
        }
        guard !pairs.isEmpty else { AppFocus.beep(); return nil }
        var checkedAt: [UUID: Date?] = [:]
        for p in pairs where checkedAt[p.proxy] == nil { checkedAt[p.proxy] = .some(app.proxies.proxy(p.proxy)?.lastCheckedAt) }
        let proxies = Array(checkedAt.keys)
        if proxies.count > 1 { Toast.show(verbatim: String(localized: "Проверяем прокси: \(proxies.count)…"), in: Toast.controlCenterWindow) }
        return Task { @MainActor [weak self] in
            await Self.proxyChecker(proxies)
            var report = ProxyCheckReport()
            for p in pairs {
                // Прокси у профиля за время проверки могли сменить — итог только о тех, у кого он прежний.
                guard app.profiles.profile(p.profile)?.proxyID == p.proxy, let r = app.proxies.proxy(p.proxy),
                      r.lastCheckedAt != checkedAt[p.proxy] ?? nil else { report.unknown.append(p.profile); continue }
                switch r.lastStatus {
                case "ok": report.working.append(p.profile)
                case "fail": report.dead.append(p.profile)
                default: report.unknown.append(p.profile)
                }
            }
            let dead = report.dead
            let show = dead.isEmpty ? nil : Toast.Action(String(localized: "Показать")) { [weak self] in self?.reveal(dead) }
            Toast.show(verbatim: report.text, in: Toast.controlCenterWindow, action: show, isError: report.working.isEmpty || !dead.isEmpty)
            return report
        }
    }
}
