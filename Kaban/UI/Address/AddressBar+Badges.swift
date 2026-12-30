import AppKit

/// Плашка профиля, значок прокси, ключ паролей и щит в адресной строке; подписи для VoiceOver.
extension AddressBar {
    // MARK: - Ключ и щит справа в строке

    /// Сохранённые входы для страницы вкладки (пусто — ключа нет: kaban://, ошибка, частное окно, http-страница).
    static func logins(for tab: BrowserTab) -> [LoginItem] {
        guard case .persistent(let pid) = tab.ref, tab.canUsePasswords, let host = tab.url?.host else { return [] }
        return BrowserApp.shared.passwords.find(pid, host: host)
    }

    /// Входы, сохранённые для другого адреса того же сайта (поддомен или наоборот). Сами не подставляются:
    /// в меню ключа они идут отдельным списком с адресом записи, перед подстановкой — вопрос во вкладке.
    static func relatedLogins(for tab: BrowserTab) -> [LoginItem] {
        guard case .persistent(let pid) = tab.ref, tab.canUsePasswords, let host = tab.url?.host else { return [] }
        return BrowserApp.shared.passwords.findRelated(pid, host: host)
    }

    func refreshKey(for tab: BrowserTab) {
        let host = tab.canUsePasswords ? tab.url?.host : nil
        let id = host.map { "\(tab.ref.profileID?.uuidString ?? "-")|\($0)" }
        guard id != keyHost || id == nil else { return }
        keyHost = id
        let n = host == nil ? 0 : Self.logins(for: tab).count
        let other = host == nil ? 0 : Self.relatedLogins(for: tab).count
        keyButton.isHidden = n + other == 0
        keyButton.toolTip = n == 0 && other > 0 ? String(localized: "Есть входы от другого адреса этого сайта — выбрать (⌘\\)")
            : n + other > 1 ? String(localized: "Входов для сайта: \(n + other) — выбрать и заполнить (⌘\\)")
            : String(localized: "Заполнить логин и пароль (⌘\\)")
    }

    /// Виден ли ключ (для проверок).
    var keyVisible: Bool { !keyButton.isHidden }

    func refreshShield(for tab: BrowserTab) {
        guard let c = controller else { return }
        let host = tab.isStartPage || tab.url?.scheme == "kaban" ? nil : tab.host
        shieldButton.isHidden = host == nil
        guard host != nil else { return }
        let s = BrowserToolbar.shieldState(ref: c.ref, host: host)
        shieldButton.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: s.label)?
            .withSymbolConfiguration(AddressBarStyle.shieldSymbol)
        shieldButton.toolTip = s.tip
        shieldButton.setAccessibilityLabel(s.label)
    }

    @objc func shieldClicked() {
        guard let c = controller else { return }
        SiteShield.show(for: c, relativeTo: shieldButton)
    }

    @objc func keyClicked() {
        guard let t = controller?.selectedTab else { return }
        let list = Self.logins(for: t), other = Self.relatedLogins(for: t)
        if list.count == 1, other.isEmpty {
            Task { @MainActor [weak self] in await PasswordFill.fill(tab: t, login: list[0], window: self?.window) }
        } else if !list.isEmpty || !other.isEmpty {
            showLoginsMenu(list, for: t)   // входы другого адреса — только выбором из меню, где адрес записи написан
        }
    }

    /// Меню входов сайта у ключа: щелчок по имени — заполнить (с Touch ID, если он включён в настройках).
    func showLoginsMenu(_ list: [LoginItem], for tab: BrowserTab) {
        let menu = loginsMenu(list, for: tab)
        let anchor: NSView = keyButton.isHidden ? field : keyButton
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY - AddressBarStyle.menuDrop), in: anchor)
    }

    /// Пункты меню входов (для проверок).
    func loginsMenu(_ list: [LoginItem], for tab: BrowserTab) -> NSMenu {
        let m = NSMenu()
        if !list.isEmpty { m.addItem(.header(String(localized: "Заполнить вход для \(PasswordStore.normalize(tab.url?.host ?? ""))"))) }
        func add(_ title: String, _ symbol: String, _ fill: @escaping @MainActor (BrowserTab, NSWindow?) async -> Void) {
            let it = ClosureMenuItem(plain: title) { [weak self, weak tab] in
                guard let tab else { return }
                Task { @MainActor in await fill(tab, self?.window) }
            }
            it.image = .symbol(symbol)
            m.addItem(it)
        }
        for l in list { add(Self.menuName(l), "person.crop.circle") { _ = await PasswordFill.fill(tab: $0, login: l, window: $1) } }
        OneTimeCodeFill.menuItems(for: list, tab: tab) { [weak self] in self?.window }.forEach(m.addItem)
        // Входы другого адреса того же сайта: адрес записи написан в каждом пункте, перед подстановкой — вопрос во вкладке.
        let other = Self.relatedLogins(for: tab)
        if !other.isEmpty {
            if !list.isEmpty { m.addItem(.separator()) }
            m.addItem(.header(String(localized: "Сохранено для другого адреса этого сайта")))
            for l in other {
                add("\(Self.menuName(l)) — \(l.host)", "person.crop.circle.badge.questionmark") { _ = await PasswordFill.fill(tab: $0, login: l, window: $1) }
            }
            for l in other where l.hasCode {
                add(String(localized: "Код входа: \(Self.menuName(l)) — \(l.host)"), "number.circle") { _ = await OneTimeCodeFill.fill(tab: $0, login: l, window: $1) }
            }
        }
        if let pid = tab.ref.profileID {
            m.addItem(.separator())
            m.addItem(ClosureMenuItem(title: "Пароли профиля…") { ControlCenter.show(.passwords(profile: pid)) })
        }
        return m
    }

    /// Имя входа для меню ключа. При включённом «Скрывать логины» — «a•••@mail.com»: меню открывается поверх страницы
    /// и попадает на показ экрана так же, как таблица профилей.
    static func menuName(_ l: LoginItem) -> String {
        l.username.isEmpty ? String(localized: "(без имени)") : (LoginMask.isOn ? LoginMask.login(l.username) : l.username)
    }

    // MARK: - Плашка профиля и значок прокси слева

    func refreshChip() {
        guard let c = controller else { return }
        switch c.ref {
        case .privateSession:
            // Значок, а не эмодзи: чёрные очки эмодзи на тёмной панели не видны, а этот красится под тему.
            profileChip.image = .symbol("eyeglasses")
            profileChip.imagePosition = .imageLeading
            profileChip.title = String(localized: "Частный")
            profileChip.content = nil
        case .workChat: break   // у рабочего чата своего окна нет
        case .persistent(let id):
            let p = BrowserApp.shared.profiles.profile(id)
            let who = WindowIdentity.of(c.ref)
            var head = ProfileNameMask.isOn ? who.name : "\(p?.icon ?? "🐗") \(p?.name ?? "")"
            if c.syncRole == .leader { head = "◉ " + head } else if c.syncRole == .follower { head = "◎ " + head }
            let flag = BrowserApp.shared.proxies.proxy(p?.proxyID).map { " \($0.flag)" } ?? ""
            // Рабочий профиль — цветная плашка с номером («🦊 Магазин А · #37 🇩🇪»); «Личный» — без заливки и номера.
            let tail = (who.number == nil ? "" : " · \(who.numberText)") + flag
            profileChip.title = head + (who.color == nil ? flag : tail)
            // Точка состояния прокси — тот же светофор, что в строке профиля в пульте.
            profileChip.content = who.color.map { ProfileChipButton.Content(head: head, tail: tail, color: $0, dot: ProfileChipButton.dot(for: id)) }
            if profileChip.onProxiesChanged == nil { profileChip.onProxiesChanged = { [weak self] in self?.refreshChip() } }
        }
        profileChip.contentTintColor = ProfileColorPalette.color(controller?.profile?.color ?? .gray)
        let a = Self.chipAccessibility(for: c)
        profileChip.toolTip = a.tip
        profileChip.setAccessibilityLabel(a.label)
        refreshProxyBadge(Self.directBadge(for: c.selectedTab) ?? Self.proxyState(for: c.ref))
    }

    /// Значок состояния прокси у плашки профиля (чистая логика — проверяется тестами).
    struct ProxyBadge: Equatable {
        /// noProxy — рабочий профиль без прокси (оранжевый); direct — «Личный» или частное окно без прокси (серый:
        /// так и задумано, это обычный браузер); proxyDown — прокси не ответил (красный).
        enum Kind { case noProxy, direct, proxyDown }
        let kind: Kind
        let symbol: String
        let label: String
        let tip: String
    }

    /// nil — прокси есть и не помечен нерабочим: значок не нужен, флаг страны уже на плашке.
    static func proxyState(for ref: ProfileRef) -> ProxyBadge? {
        let app = BrowserApp.shared
        let proxyID: UUID? = switch ref {
        case .privateSession(let sid): app.privateProxies[sid]
        case .persistent(let id): app.profiles.profile(id)?.proxyID
        case .workChat: nil
        }
        guard let px = app.proxies.proxy(proxyID) else {
            // Прокси был, но его удалили: сеть такого окна закрыта заглушкой (`ProxyEndpoint.blackhole`), а не идёт напрямую —
            // писать «сайты видят настоящий IP» было бы неправдой.
            if Self.isCutOff(ref, proxyID: proxyID) {
                return ProxyBadge(kind: .proxyDown, symbol: "exclamationmark.triangle.fill", label: String(localized: "Прокси удалён"),
                                  tip: String(localized: "Прокси этого окна удалён: сайты не открываются, настоящий IP-адрес этого Mac им не виден.\nДайте профилю другой прокси — в карточке профиля."))
            }
            switch ref {
            case .workChat: return nil
            case .privateSession:
                return ProxyBadge(kind: .direct, symbol: "network.slash", label: String(localized: "Без прокси"),
                                  tip: String(localized: "Частное окно без прокси: сайты видят настоящий IP-адрес этого Mac.\nЧастное окно берёт прокси профиля, из окна которого его открыли, — откройте его из окна профиля с прокси."))
            case .persistent(let id) where id == app.defaultProfile.id:
                return ProxyBadge(kind: .direct, symbol: "network.slash", label: String(localized: "Без прокси"),
                                  tip: String(localized: "«\(ProfileNameMask.name(ref))» — основной профиль, работает без прокси, как обычный браузер: сайты видят настоящий IP-адрес этого Mac.\nДля рабочих аккаунтов заведите отдельные профили с прокси."))
            case .persistent:
                return ProxyBadge(kind: .noProxy, symbol: "network.slash", label: String(localized: "Без прокси"),
                                  tip: String(localized: "Без прокси: сайты видят настоящий IP-адрес этого Mac.\nПрокси задаётся в карточке профиля — щёлкните, чтобы открыть меню профиля."))
            }
        }
        guard px.lastStatus == "fail" else { return nil }
        // Адрес прокси в подсказку не выводим — только его название или страну.
        let name = px.label.isEmpty ? px.countryName : px.label
        let first = name.isEmpty ? String(localized: "Прокси не ответил при последней проверке — страницы могут не открываться.")
                                 : String(localized: "Прокси «\(name)» не ответил при последней проверке — страницы могут не открываться.")
        return ProxyBadge(kind: .proxyDown, symbol: "exclamationmark.triangle.fill", label: String(localized: "Прокси не отвечает"),
                          tip: first + "\n" + String(localized: "Проверить или сменить прокси — в карточке профиля."))
    }

    /// Прокси нет, и сеть окна закрыта: профиль «только через прокси» или частное окно, чей унаследованный прокси удалили.
    static func isCutOff(_ ref: ProfileRef, proxyID: UUID?) -> Bool {
        switch ref {
        case .privateSession: proxyID != nil
        case .persistent(let id): BrowserApp.shared.profiles.profile(id)?.proxyOnly == true
        case .workChat: false
        }
    }

    private func refreshProxyBadge(_ b: ProxyBadge?) {
        // refreshChip зовётся на каждом шаге загрузки — значок перерисовываем, только когда он сменился.
        if let shown = shownBadge, shown == b { return }
        shownBadge = .some(b)
        proxyBadge.isHidden = b == nil
        proxyBadgeWidth.constant = b == nil ? 0 : AddressBarStyle.proxyBadgeWidth
        guard let b else { proxyBadge.image = nil; proxyBadge.toolTip = nil; return }
        proxyBadge.image = NSImage(systemSymbolName: b.symbol, accessibilityDescription: b.label)?
            .withSymbolConfiguration(AddressBarStyle.proxyBadgeSymbol.applying(.init(paletteColors: [AddressBarStyle.proxyBadgeColor(b.kind)])))
        proxyBadge.toolTip = b.tip
        proxyBadge.setAccessibilityLabel(b.label)
    }

    /// Виден ли значок «без прокси / прокси не отвечает» (для проверок).
    var proxyBadgeKind: ProxyBadge.Kind? {
        proxyBadge.isHidden ? nil : Self.proxyState(for: controller?.ref ?? .privateSession(UUID()))?.kind
    }

    /// Подпись плашки профиля для VoiceOver и подсказка с расшифровкой ◉/◎.
    static func chipAccessibility(for c: BrowserWindowController) -> (label: String, tip: String) {
        let app = BrowserApp.shared
        var label: String
        var tip = String(localized: "Профиль этого окна — щёлкните, чтобы открыть меню профиля")
        switch c.ref {
        case .workChat: label = WindowIdentity.of(c.ref).name
        case .privateSession(let sid):
            label = String(localized: "Частное окно")
            if app.proxies.proxy(app.privateProxies[sid]) == nil { label += ", " + String(localized: "без прокси") }
        case .persistent(let id):
            let p = app.profiles.profile(id)
            label = ProfileNameMask.isOn ? WindowIdentity.of(c.ref).name : String(localized: "Профиль \(p?.name ?? "")")
            // Номер — как на плашке, без разделителя разрядов («номер 1234», не «номер 1 234»).
            if let n = WindowIdentity.of(c.ref).number { label += ", " + String(localized: "номер \(String(n))") }
            if let px = app.proxies.proxy(p?.proxyID) {
                let place = px.countryName.isEmpty ? px.display : px.countryName
                label += ", " + String(localized: "прокси \(place)")
            } else {
                label += ", " + String(localized: "без прокси")
            }
            // Точка на плашке — словами: что с профилем не так (или что всё в порядке).
            if let h = ProfileChipButton.dotHealth(for: id) {
                label += ", " + String(localized: "состояние: \(h.spoken)")
                tip += "\n" + String(localized: "Точка на плашке — состояние профиля.") + " " + h.help
            }
        }
        switch c.syncRole {
        case .leader:
            label += ", " + String(localized: "главное окно синхронизатора")
            tip += "\n" + String(localized: "◉ — главное окно синхронизатора: его действия повторяются в других окнах")
        case .follower:
            label += ", " + String(localized: "повторяющее окно синхронизатора")
            tip += "\n" + String(localized: "◎ — повторяющее окно синхронизатора: повторяет действия главного")
        default: break
        }
        return (label, tip)
    }

    @objc func profileChipClicked() {
        guard let c = controller else { return }
        let menu = ProfileMenu.build(for: c)
        menu.popUp(positioning: nil, at: NSPoint(x: profileChip.frame.minX, y: profileChip.frame.minY - AddressBarStyle.menuDrop), in: self)
    }
}

// MARK: - «Маскировка на этом сайте неполная»

/// Отметки вкладок, где сам сайт своими правилами безопасности не пускает маскировку в фоновые скрипты
/// (`MaskingLimits.isPartial` по заголовкам ответа главной страницы). Живёт рядом со значком: вкладке своё поле не нужно.
@MainActor
enum MaskingMarks {
    private static let marks = NSHashTable<BrowserTab>.weakObjects()

    static func isPartial(_ tab: BrowserTab) -> Bool { marks.contains(tab) }

    /// Пришёл ответ главной страницы: запомнить, полная ли на ней маскировка. Возвращает true, если отметка сменилась.
    @discardableResult
    static func set(_ tab: BrowserTab, partial: Bool) -> Bool {
        guard marks.contains(tab) != partial else { return false }
        if partial { marks.add(tab) } else { marks.remove(tab) }
        return true
    }

    /// Ответ главной страницы → отметка. Маскировка выключена — отметки нет: скрывать нечего.
    static func note(_ tab: BrowserTab, responseHeaders: [AnyHashable: Any]) -> Bool {
        set(tab, partial: tab.context.fingerprintScript != nil && MaskingLimits.isPartial(responseHeaders: responseHeaders))
    }
}

extension AddressBar {
    static let maskingPartialTitle = String(localized: "Маскировка на этом сайте неполная")
    static let maskingPartialText = String(localized: "На этом сайте маскировка неполная: его фоновые скрипты видят настоящие часовой пояс и язык Mac.")
    static let maskingPartialHint = String(localized: "Так устроены правила безопасности самого сайта — закрыть это нельзя. Прокси и остальная маскировка работают как обычно.")

    /// Что ещё можно сделать: режим движка закрывает на таком сайте связь мимо прокси, но пояс и язык не прячет.
    static let maskingStrictHint = String(localized: "Не доверяете сайту — включите «Строгий режим»: щит в адресной строке → «Дополнительная защита». Пояс и язык он не скроет, но связь мимо прокси закроет.")

    /// Виден ли значок (для проверок).
    var maskingBadgeVisible: Bool { !maskingButton.isHidden }

    func refreshMasking(for tab: BrowserTab) {
        let show = MaskingMarks.isPartial(tab) && tab.context.fingerprintScript != nil && !tab.isStartPage && tab.lastError == nil
        if maskingButton.isHidden == show { maskingButton.isHidden = !show }
    }

    /// Окошко с объяснением человеческими словами.
    static func maskingNote() -> NSViewController {
        let small = NSFont.systemFont(ofSize: 11)
        let text = NSTextField.label(maskingPartialText, wraps: true)
        let hints = (StrictSite.isAvailable ? [maskingPartialHint, maskingStrictHint] : [maskingPartialHint])
            .map { NSTextField.label($0, small, .secondaryLabelColor, wraps: true) }
        for l in [text] + hints { l.preferredMaxLayoutWidth = AddressBarStyle.maskingNoteWidth - 28 }
        let stack = NSStackView.column([.label(maskingPartialTitle, .systemFont(ofSize: 13, weight: .semibold)), text] + hints, spacing: 6,
                                       insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        stack.fix(width: AddressBarStyle.maskingNoteWidth)
        let vc = NSViewController()
        vc.view = NSView()
        vc.view.fill(with: stack)
        return vc
    }

    @objc func maskingClicked() {
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = Self.maskingNote()
        p.show(relativeTo: maskingButton.bounds, of: maskingButton, preferredEdge: .maxY)
    }
}
