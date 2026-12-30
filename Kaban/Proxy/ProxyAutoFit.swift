import AppKit

/// Подстройка отпечатков под прокси после проверки: у прокси сменился выход (пояс другой) —
/// профили с ним получают новый пояс и место сами. В открытом окне профиля — полоска
/// «Прокси сменил страну … · Перезагрузить вкладки · Вернуть», а не вопрос, который выскакивает сам.
@MainActor
enum ProxyAutoFit {
    /// Профили с прокси `r`, у которых пояс отпечатка не совпадает с проверенным. Язык не трогаем.
    /// Только маскировка «Авто» и только профили, которым автомат устройства разрешён: «Вручную», «Выключена»
    /// и профили с запретом автомат не меняет — и полоску «подобрано само» им показывать нельзя.
    static func profilesToFit(proxy r: ProxyRecord, in profiles: [Profile]) -> [UUID] {
        guard r.lastStatus == "ok", !r.lastTimezone.isEmpty else { return [] }
        return profiles.filter { p in
            guard p.proxyID == r.id, p.state != .pendingDeletion,
                  let c = FingerprintConfig.decode(p.fingerprintJSON), c.mode == .protect, p.automation.device else { return false }
            return c.timezone != r.lastTimezone
        }.map(\.id)
    }

    static let barKey = "proxy.exit"

    /// `previous` — запись прокси до проверки: из неё берём прошлую страну для полоски.
    @discardableResult
    static func refit(proxy r: ProxyRecord, previous: ProxyRecord? = nil, moved: Bool = false) -> [UUID] {
        let app = BrowserApp.shared
        guard app.proxies.proxy(r.id) != nil else { return [] }
        let ids = profilesToFit(proxy: r, in: ProxyUsage.users(of: r.id))   // только профили этого прокси
        // Страна другая, а подстраивать нечего (пояс тот же или маскировка «Вручную») — сказать всё равно надо.
        func tellOthers(except told: [UUID]) {
            guard moved else { return }
            for p in ProxyUsage.users(of: r.id) where p.state == .active && !told.contains(p.id) { offerReload(p.id, proxy: r, previous: previous, fitted: false) }
        }
        guard !ids.isEmpty else { tellOthers(except: []); return [] }
        var before: [UUID: String] = [:]
        for id in ids { before[id] = app.profiles.profile(id)?.fingerprintJSON }
        app.profiles.update(ids: ids) { FingerprintGenerator.autoFit(&$0, proxy: r) }
        // Открытые профили молча не перезагружаем (пропадут недописанные формы) — полоска в их окне.
        // Только тем, у кого автомат действительно что-то поменял.
        let fitted = ids.filter { app.profiles.profile($0)?.fingerprintJSON != before[$0] }
        for id in fitted { offerReload(id, proxy: r, previous: previous, fitted: true, moved: moved) }
        tellOthers(except: fitted)
        return fitted
    }

    static func dismissBars(proxy id: UUID) {
        let app = BrowserApp.shared
        for wc in app.windows.controllers where app.proxies.proxy(id) != nil && wc.profile?.proxyID == id { wc.infoBar(barKey)?.dismiss() }
    }

    /// Текст полоски: «Прокси сменил страну: Германия → Нидерланды» или «У прокси сменился адрес: Нидерланды».
    static func message(proxy r: ProxyRecord, previous: ProxyRecord?) -> String {
        let now = r.countryName.isEmpty ? r.lastTimezone : r.countryName
        if let old = previous?.countryName, !old.isEmpty, old != r.countryName, !r.countryName.isEmpty {
            return String(localized: "Прокси сменил страну: \(old) → \(now)")
        }
        return String(localized: "У прокси сменился адрес: \(now)")
    }

    private static func offerReload(_ id: UUID, proxy r: ProxyRecord, previous: ProxyRecord?, fitted: Bool, moved: Bool = true) {
        let app = BrowserApp.shared
        guard !SmokeTest.isActive else { return }
        // Сменилась именно страна и у прокси есть ссылка — первым делом предлагаем вернуть страну другим адресом.
        let rotate = moved && ProxyRotation.canRotate(r.id)
        for wc in app.windows.controllers where wc.ref.profileID == id {
            var actions: [InfoBarAction] = []
            if rotate { actions.append(InfoBarAction(title: String(localized: "Сменить адрес"), primary: true) { ProxyRotation.shared.rotateFromBar(profileID: id) }) }
            if fitted {
                actions.append(InfoBarAction(title: String(localized: "Перезагрузить вкладки"), primary: !rotate) { BrowserApp.shared.reapplyProfile(id) })
                actions.append(InfoBarAction(title: String(localized: "Вернуть")) { revert(id) })
            }
            if moved { actions.append(InfoBarAction(title: String(localized: "Оставить новую страну")) { ProxyNotes.acceptCountry([r.id]) }) }
            let bar = InfoBarView(key: barKey, symbol: "globe.europe.africa.fill", tint: moved ? .systemOrange : .systemTeal,
                                  text: message(proxy: r, previous: previous),
                                  detail: fitted ? String(localized: "Устройство подобрано само") : String(localized: "Сайты увидят вход из другой страны"),
                                  actions: actions)
            if fitted { bar.toolTip = String(localized: "Часовой пояс и место профиля подобраны под новый адрес прокси. Сайты увидят их после перезагрузки вкладок — недописанное на страницах пропадёт.") }
            wc.showInfoBar(bar)
        }
    }

    /// «Вернуть»: прежние пояс и место профиля — через автомат устройства. Маскировка при этом становится «Вручную»
    /// (если до подбора была «Авто»): отказ лежит в базе и переживает перезапуск, следующая проверка прокси
    /// профиль уже не подстроит. Обратно — «Включить Авто» в карточке.
    @discardableResult
    static func revert(_ id: UUID) -> Bool {
        let app = BrowserApp.shared
        guard DeviceAutomat.undo(profileID: id, in: app.profiles) else { return false }
        for wc in app.windows.controllers where wc.ref.profileID == id {
            Toast.show("Пояс и место — как были", in: wc.window)
        }
        return true
    }
}

/// Проверка непроверенных прокси после назначения пачкой (раздача, вставка строк на профили): не больше пяти проверок
/// сразу (`ProxyStore.checkAll`), а не по отдельной задаче на каждый прокси — тысяча назначений не открывает тысячу
/// соединений разом. Назначение перепроверяется после ожидания: прокси, который за это время сняли со всех этих
/// профилей, не проверяется, а устройство подстраивается только у тех, у кого он всё ещё стоит (`ProfileProxyFit.fit`).
@MainActor
enum ProxyFitQueue {
    /// Сколько прокси уходит в `checkAll` за один раз.
    static let portion = 50

    /// `byProxy` — прокси и профили, которым он только что назначен.
    static func run(_ byProxy: [UUID: [UUID]]) async {
        let app = BrowserApp.shared
        let order = app.proxies.proxies.map(\.id).filter { byProxy[$0] != nil }   // порядок списка, а не случайный порядок словаря
        for step in ProxyBulkAdd.portions(order, by: portion) where !step.isEmpty {
            let still = step.filter { pid in
                app.proxies.proxy(pid).map { $0.lastStatus != "ok" } ?? false
                    && (byProxy[pid] ?? []).contains { app.profiles.profile($0)?.proxyID == pid }
            }
            await app.proxies.checkAll(still)
            for pid in step { for id in byProxy[pid] ?? [] { ProfileProxyFit.fit(id, proxyID: pid) } }
        }
    }
}
