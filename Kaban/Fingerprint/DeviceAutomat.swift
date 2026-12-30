import Foundation

/// Автомат «Маскировка сама». Человек не выбирает параметры устройства руками:
/// у профиля с маскировкой «Авто» часовой пояс и место сами берутся из последней удачной проверки его прокси.
///
/// Что автомат меняет: только часовой пояс и место (широту и долготу).
/// Чего не трогает никогда: модель Mac, экран, плотность, ядра, зерно маскировки, язык, защиту от утечек;
/// профили «Вручную» и «Выключена»; профили с запретом `automation.device == false`; удаляемые профили.
///
/// Когда срабатывает — в одном месте, при записи профиля в `ProfileStore` (`beforeSave`):
/// 1. профиль создан с проверенным прокси;
/// 2. профилю назначили или сменили прокси — любым путём (карточка, меню, раздача, таблица, файл, шаблон);
/// 3. прошла удачная проверка прокси, и её итог другой (`FingerprintGenerator.autoFit` из `ProxyAutoFit`);
/// 4. у профиля сняли прокси — пояс и место становятся «как у этого Mac»;
/// 5. профилю включили «Авто».
///
/// Что сделано — одна запись журнала `AutoActionLog` вида `device.fit` на профиль: по ней карточка показывает
/// одну строку «Устройство подобрано само: …» с одной кнопкой «Вернуть». В журнале — только номер прокси
/// (его id), страна, пояс и координаты; адреса и пароля прокси там нет.
enum DeviceAutomat {
    // MARK: Данные

    /// То, что автомат подбирает: часовой пояс и место. Пусто — «как у этого Mac».
    struct Place: Codable, Equatable, Sendable {
        var timezone = ""
        var lat: Double?
        var lon: Double?

        init() {}
        init(_ c: FingerprintConfig?) {
            timezone = c?.timezone ?? ""; lat = c?.geoLat; lon = c?.geoLon
        }

        var isEmpty: Bool { timezone.isEmpty && lat == nil && lon == nil }

        func apply(to c: inout FingerprintConfig) {
            c.timezone = timezone; c.geoLat = lat; c.geoLon = lon
        }
    }

    /// Что показать в строке (`params_json`): номер прокси, страна и то, что автомат поставил.
    struct Shown: Codable, Equatable, Sendable {
        /// id прокси, под который подобрано; пусто — прокси сняли.
        var proxy = ""
        /// Код страны из проверки («DE»); пусто — страна не определилась.
        var country = ""
        var place = Place()
    }

    /// Что вернуть при отмене (`undo_json`): прежние пояс, место и режим маскировки.
    struct Undo: Codable, Equatable, Sendable {
        var mode = FingerprintMode.protect
        var place = Place()
    }

    // MARK: Правила (без базы)

    /// Есть ли у проверки прокси то, под что подстраиваться.
    static func hasData(_ proxy: ProxyRecord) -> Bool {
        proxy.lastStatus == "ok" && (!proxy.lastTimezone.isEmpty || proxy.lastLat != nil)
    }

    /// Подобрать пояс и место под проверенный прокси. Только «Авто»; непроверенный прокси — ничего.
    /// true — что-то поменялось.
    @discardableResult
    static func fit(_ c: inout FingerprintConfig, to proxy: ProxyRecord) -> Bool {
        guard c.mode == .protect, proxy.lastStatus == "ok" else { return false }
        let before = c
        FingerprintGenerator.fit(&c, to: proxy, language: false)
        return c != before
    }

    /// Пояс и место уже такие, какие поставил бы автомат под этот прокси.
    static func conforms(_ c: FingerprintConfig, to proxy: ProxyRecord) -> Bool {
        guard c.mode == .protect, hasData(proxy) else { return false }
        var probe = c
        FingerprintGenerator.fit(&probe, to: proxy, language: false)
        return probe == c
    }

    /// «Вернуть»: прежние пояс и место. Если до автомата было «Авто» — режим становится «Вручную»,
    /// иначе следующая проверка прокси подобрала бы всё снова; если был другой режим — он и возвращается.
    /// Остальные поля (модель, экран, ручные правки, сделанные позже) не трогаются.
    static func revert(_ c: inout FingerprintConfig, _ undo: Undo) {
        undo.place.apply(to: &c)
        c.mode = undo.mode == .protect ? .custom : undo.mode
    }

    /// «Включить Авто»: режим «Авто» и подбор под прокси сразу.
    static func enableAuto(_ c: inout FingerprintConfig, proxy: ProxyRecord?) {
        c.mode = .protect
        if let proxy { fit(&c, to: proxy) }
    }

    // MARK: Строка в карточке

    enum LineAction: Equatable, Sendable {
        /// «Вернуть» — отменить последний подбор.
        case undo
        /// «Включить Авто» — у профиля «Вручную».
        case enableAuto
        /// «Подобрать» — «Авто», но пояс не как у прокси (старый профиль).
        case fitNow
        /// «Включить» — у профиля подбор устройства под прокси выключен (запрет пришёл с файлом профиля).
        case allow
        /// «Как у этого Mac» — прокси нет, а пояс и место остались чужие.
        case useMac
        /// «Проверить прокси» — страну прокси определить не удалось.
        case recheck

        /// Кнопка и её подсказка.
        private var words: (title: String, help: String) {
            switch self {
            case .undo: (String(localized: "Вернуть"), String(localized: "Вернуть прежние пояс и место. Маскировка станет «Вручную»"))
            case .enableAuto: (String(localized: "Включить Авто"), String(localized: "Маскировка «Авто»: часовой пояс и место сами подбираются под прокси"))
            case .fitNow: (String(localized: "Подобрать"), String(localized: "Поставить часовой пояс и место как у прокси"))
            case .allow: (String(localized: "Включить"), String(localized: "Разрешить Kaban самому подбирать часовой пояс и место этого профиля под прокси"))
            case .useMac: (String(localized: "Как у этого Mac"), String(localized: "Убрать чужие часовой пояс и место: без прокси они выдают подмену"))
            case .recheck: (String(localized: "Проверить прокси"), String(localized: "Проверить прокси ещё раз и узнать его страну и часовой пояс"))
            }
        }
        var title: String { words.title }
        var help: String { words.help }

        /// Действие делается сразу (запись запрета, проверка прокси), а не правкой маскировки в черновике карточки.
        var isImmediate: Bool { self == .allow || self == .recheck }

    }

    enum LineTone: Equatable, Sendable { case ok, warn, neutral }

    /// Одна строка про устройство: текст и не больше одной кнопки.
    struct Line: Equatable, Sendable {
        var text: String
        var tone: LineTone
        var action: LineAction?
    }

    /// «Германия, Берлин, Europe/Berlin» — страна (по коду, на языке интерфейса), город и пояс.
    static func placeName(countryCode: String, city: String, timezone: String) -> String {
        let country = countryCode.isEmpty ? "" : (Locale.current.localizedString(forRegionCode: countryCode) ?? countryCode)
        return [country, city, timezone].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Текст строки по состоянию профиля. `undo` — есть неотменённая запись журнала о том, что сейчас стоит.
    static func line(_ c: FingerprintConfig?, proxy: ProxyRecord?, allowed: Bool, undo: Bool) -> Line {
        guard let c, c.mode != .real else {
            return Line(text: String(localized: "Маскировка выключена — сайты видят этот Mac как есть"), tone: .neutral, action: nil)
        }
        if c.mode == .custom {
            return Line(text: String(localized: "Маскировка вручную — под прокси не подстраивается"), tone: .neutral, action: .enableAuto)
        }
        guard allowed else {
            return Line(text: String(localized: "Устройство под прокси само не подбирается — у профиля это выключено"), tone: .neutral, action: .allow)
        }
        guard let proxy else {
            if c.timezone.isEmpty {
                return Line(text: String(localized: "Без прокси — устройство как у этого Mac"), tone: .neutral, action: undo ? .undo : nil)
            }
            return Line(text: String(localized: "Прокси нет, а часовой пояс чужой: \(c.timezone)"), tone: .warn, action: .useMac)
        }
        if proxy.lastStatus != "ok" {
            return Line(text: String(localized: "Устройство подберётся само после проверки прокси"), tone: .neutral, action: nil)
        }
        guard hasData(proxy) else {
            return Line(text: String(localized: "Страну прокси определить не удалось — устройство как было"), tone: .warn, action: .recheck)
        }
        if conforms(c, to: proxy) {
            let place = placeName(countryCode: proxy.lastCountryCode, city: proxy.lastCity, timezone: proxy.lastTimezone)
            return Line(text: String(localized: "Устройство подобрано само: \(place)"), tone: .ok, action: undo ? .undo : nil)
        }
        let tz = c.timezone.isEmpty ? TimeZone.current.identifier : c.timezone
        return Line(text: String(localized: "Часовой пояс \(tz) не как у прокси (\(proxy.lastTimezone))"), tone: .warn, action: .fitNow)
    }
}

// MARK: - Работа с базой

@MainActor
extension DeviceAutomat {
    /// Что записать в журнал после удачной записи профиля.
    struct Pending: Equatable {
        var profileID: UUID
        /// Автомат подобрал устройство: строка и данные для отмены.
        var shown: Shown?
        var undo: Undo?
        /// Прежняя строка «подобрано само» больше не про то, что стоит у профиля.
        var stale = false
        /// Пояс и место, с которыми профиль записывается.
        var now = Place()
    }

    /// Прокси по номеру — из базы (а не из `BrowserApp`: хранилище профилей создаётся раньше хранилища прокси).
    static func proxy(_ id: UUID?, db: SQLiteDatabase) -> ProxyRecord? {
        guard let id else { return nil }
        return ((try? db.query("SELECT * FROM proxies WHERE id=?", [id])) ?? []).first.flatMap(ProxyStore.decode)
    }

    /// Перед записью профиля. `old` — что лежит в хранилище сейчас (nil — профиль новый).
    /// Может поправить пояс и место в `new`; возвращает, что дописать в журнал после удачной записи.
    static func beforeSave(old: Profile?, new: inout Profile, db: SQLiteDatabase) -> Pending? {
        if let old, old.fingerprintJSON == new.fingerprintJSON, old.proxyID == new.proxyID { return nil }
        guard new.state != .pendingDeletion, var c = FingerprintConfig.decode(new.fingerprintJSON) else { return nil }
        let oldC = old.flatMap { FingerprintConfig.decode($0.fingerprintJSON) }
        let before = Place(oldC)
        guard c.mode == .protect, new.automation.device else {
            // «Вручную», «Выключена» или запрет профиля: не трогаем ни байта. Прежняя строка о подборе устарела.
            return old == nil ? nil : Pending(profileID: new.id, stale: true, now: Place(c))
        }
        let incoming = Place(c)
        let trigger = old == nil || old?.proxyID != new.proxyID || oldC?.mode != .protect
        var px: ProxyRecord?
        var removed = false
        if trigger {
            px = proxy(new.proxyID, db: db)
            if let px {
                fit(&c, to: px)
            } else if new.proxyID == nil, old?.proxyID != nil {
                // Прокси сняли: чужой пояс без прокси выдаёт подмену — «как у этого Mac».
                Place().apply(to: &c)
                removed = true
            }
        }
        let after = Place(c)
        if after != incoming { new.fingerprintJSON = c.json }
        if old == nil ? after.isEmpty : after == before { return nil }
        if !removed, px == nil { px = proxy(new.proxyID, db: db) }
        if removed {
            return Pending(profileID: new.id, shown: Shown(proxy: "", country: "", place: after),
                           undo: Undo(mode: oldC?.mode ?? .real, place: before), now: after)
        }
        if let px, conforms(c, to: px) {
            let prior: FingerprintMode = old == nil ? .protect : (oldC?.mode ?? .real)
            return Pending(profileID: new.id, shown: Shown(proxy: px.id.uuidString, country: px.lastCountryCode, place: after),
                           undo: Undo(mode: prior, place: before), now: after)
        }
        // Пояс поменял не автомат (например, «Вернуть» в полоске окна) — прежняя строка устарела.
        return Pending(profileID: new.id, stale: true, now: after)
    }

    /// После удачной записи профилей: одна запись журнала на профиль (новая заменяет прежнюю).
    static func afterSave(_ list: [Pending], db: SQLiteDatabase) {
        guard !list.isEmpty else { return }
        let log = AutoActionLog(db: db)
        _ = try? db.transaction {
            for p in list {
                if let shown = p.shown, let undo = p.undo {
                    log.add(profileID: p.profileID, kind: AutoActionKind.deviceFit, params: shown, undo: undo)
                } else if p.stale, let a = log.latest(profileID: p.profileID, kind: AutoActionKind.deviceFit) {
                    // Вернулись к прежним значениям — отмечаем «отменено»; поменяли на что-то своё — запись не нужна.
                    if let u: Undo = a.undo(), u.place == p.now { log.markUndone(a.id) }
                    else { log.remove(profileID: p.profileID, kind: AutoActionKind.deviceFit) }
                }
            }
        }
    }

    /// Неотменённая запись о подборе, которая описывает то, что стоит у профиля сейчас.
    static func undoable(profileID: UUID, config c: FingerprintConfig?, db: SQLiteDatabase) -> Undo? {
        guard let c, c.mode == .protect,
              let a = AutoActionLog(db: db).latest(profileID: profileID, kind: AutoActionKind.deviceFit),
              let shown: Shown = a.params(), shown.place == Place(c) else { return nil }
        return a.undo()
    }

    /// Строка про устройство для карточки: `profile` — то, что карточка показывает (черновик).
    static func line(for profile: Profile, db: SQLiteDatabase) -> Line {
        let c = FingerprintConfig.decode(profile.fingerprintJSON)
        return line(c, proxy: proxy(profile.proxyID, db: db), allowed: profile.automation.device,
                    undo: undoable(profileID: profile.id, config: c, db: db) != nil)
    }

    /// Нажали кнопку строки в карточке: новое значение `fingerprintJSON` для черновика (nil — менять нечего).
    /// В базу пишет сама карточка, как любую правку маскировки (у открытого профиля — после перезапуска окна).
    static func perform(_ action: LineAction, on profile: Profile, db: SQLiteDatabase) -> String? {
        guard var c = FingerprintConfig.decode(profile.fingerprintJSON) else { return nil }
        let before = c
        switch action {
        case .undo:
            guard let u = undoable(profileID: profile.id, config: c, db: db) else { return nil }
            revert(&c, u)
        case .enableAuto:
            enableAuto(&c, proxy: proxy(profile.proxyID, db: db))
        case .fitNow:
            guard let px = proxy(profile.proxyID, db: db) else { return nil }
            fit(&c, to: px)
        case .useMac:
            Place().apply(to: &c)
        case .allow, .recheck:
            return nil   // делаются сразу, см. `performNow`
        }
        return c == before ? nil : c.json
    }

    /// Проверка прокси по кнопке строки. Подменяется в тестах (в сеть они не ходят).
    static var recheckProxy: @MainActor (UUID) -> Void = { ProxiesWindow.model.check([$0]) }

    /// Кнопки строки, которые не правят маскировку в черновике: «Включить» (снять запрет автомата у профиля)
    /// и «Проверить прокси». false — делать нечего.
    /// `proxyID` — прокси из открытой карточки: пока её не сохранили, у профиля в базе записан прежний, а строка
    /// и её кнопка говорят уже про выбранный.
    @discardableResult
    static func performNow(_ action: LineAction, profileID: UUID, proxyID: UUID? = nil, in profiles: ProfileStore) -> Bool {
        guard let p = profiles.profile(profileID) else { return false }
        switch action {
        case .allow:
            guard !p.automation.device else { return false }
            profiles.update(profileID) { $0.automation.device = true }
            return profiles.profile(profileID)?.automation.device == true
        case .recheck:
            guard let pid = proxyID ?? p.proxyID else { return false }
            recheckProxy(pid)
            return true
        default:
            return false
        }
    }

    /// «Вернуть» без карточки (меню, полоска окна, тесты): записывает сразу. false — отменять нечего.
    @discardableResult
    static func undo(profileID: UUID, in profiles: ProfileStore) -> Bool { write(.undo, profileID, profiles) }

    /// «Включить Авто» без карточки. false — профиля нет или он уже «Авто».
    @discardableResult
    static func enableAuto(profileID: UUID, in profiles: ProfileStore) -> Bool { write(.enableAuto, profileID, profiles) }

    private static func write(_ action: LineAction, _ id: UUID, _ profiles: ProfileStore) -> Bool {
        guard let p = profiles.profile(id), let json = perform(action, on: p, db: profiles.dbHandle) else { return false }
        profiles.update(id) { $0.fingerprintJSON = json }
        return profiles.profile(id)?.fingerprintJSON == json
    }
}
