import AppKit

/// Умная адресная строка как в Safari: в покое — домен по центру и замок, при вводе — полный адрес,
/// подсказки из закладок, истории и поисковика; полоска загрузки снизу.
///
/// Раскладка файлов: здесь — состав, раскладка, обновление от вкладки и замок; `AddressBar+Badges` — плашка профиля,
/// значок прокси, ключ и щит; `AddressBar+Typing` — ввод, клавиши и подсказки; `AddressSuggestions` — сборка списка
/// подсказок; `SuggestionsPopup` — сам список. Все размеры, отступы и цвета — в `UI/Design/AddressBarStyle.swift`.
/// Свойства без `private` нужны расширениям в соседних файлах, снаружи ими не пользуются.
@MainActor
final class AddressBar: NSView {
    weak var controller: BrowserWindowController?
    let field = AddressTextField()
    /// Замок — кнопка: щелчок открывает «Защиту на этом сайте» со строкой о сертификате.
    let lock = HitAreaButton()
    private let progressLayer = CALayer()
    private let focusRing = CALayer()
    let profileChip = ProfileChipButton()
    /// Значок рядом с плашкой профиля: «без прокси» (оранжевый) или «прокси не отвечает» (красный).
    let proxyBadge = HitAreaButton()
    var proxyBadgeWidth: NSLayoutConstraint!
    var shownBadge: ProxyBadge??
    var isEditing = false { didSet { if isEditing != oldValue { updateFocusRing() } } }
    /// Недописанный ввод вкладок, с которых ушли: возвращается, когда вкладку откроют снова (как в Safari).
    private var drafts = NSMapTable<BrowserTab, NSString>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    /// Справа в строке: ключ (для сайта есть сохранённые входы — щелчок заполняет) и щит защиты сайта (как в Safari).
    let keyButton = HitAreaButton()
    let shieldButton = HitAreaButton()
    /// «На этом сайте маскировка неполная» — виден только на таких сайтах в профиле с маскировкой; щелчок объясняет.
    let maskingButton = HitAreaButton()
    let trailingIcons = HitAreaStack()
    /// Для какого сайта посчитан ключ: find() ходит в базу, а update зовётся на каждом шаге загрузки.
    var keyHost: String?
    private var passwordsObserver: NotificationWatch?
    let suggestions = SuggestionsPopup()
    var suggestTask: Task<Void, Never>?
    /// Что пользователь набрал сам (без дописанного выделенного хвоста).
    var typedText = ""
    /// После ⌫/⌦ хвост не дописываем — иначе стереть его было бы нельзя.
    var suppressCompletion = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // На macOS 26+ капсулу и стекло вокруг строки рисует сама панель: свой фон дал бы «коробку в капсуле».
        if !AddressBarStyle.systemCapsule {
            layer?.cornerRadius = AddressBarStyle.cornerRadius
            layer?.backgroundColor = AddressBarStyle.background.cgColor
        }

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = AddressBarStyle.font
        field.placeholderString = Self.longPlaceholder
        field.alignment = .center
        field.delegate = self
        field.cell?.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.onFocus = { [weak self] in self?.beginEditing() }

        Self.dressIcon(lock, self, #selector(lockClicked))
        lock.contentTintColor = AddressBarStyle.iconTint
        lock.isHidden = true

        profileChip.bezelStyle = .inline
        profileChip.font = AddressBarStyle.chipFont
        profileChip.on(self, #selector(profileChipClicked))
        profileChip.toolTip = String(localized: "Профиль этого окна")
        profileChip.imagePosition = .imageTrailing
        profileChip.image = .symbol("chevron.down", nil, AddressBarStyle.chipChevron)
        profileChip.setAccessibilityRole(.popUpButton)
        // Длинное имя профиля обрезается, а не распирает строку в узком окне.
        profileChip.lineBreakMode = .byTruncatingTail
        // Ниже 50: панель меряет наименьшую ширину строки с этим приоритетом — длинное имя не должно её раздувать.
        profileChip.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(49), for: .horizontal)

        Self.dressIcon(proxyBadge, self, #selector(profileChipClicked))
        proxyBadge.isHidden = true

        for (b, sel) in [(maskingButton, #selector(maskingClicked)), (keyButton, #selector(keyClicked)), (shieldButton, #selector(shieldClicked))] {
            Self.dressTrailing(b, self, sel)
            b.contentTintColor = AddressBarStyle.iconTint
            b.isHidden = true
        }
        keyButton.image = .symbol("key.fill", String(localized: "Заполнить логин и пароль"), AddressBarStyle.keySymbol)
        keyButton.toolTip = String(localized: "Заполнить логин и пароль (⌘\\)")
        keyButton.setAccessibilityLabel(String(localized: "Заполнить логин и пароль"))
        trailingIcons.orientation = .horizontal
        trailingIcons.spacing = AddressBarStyle.trailingIconSpacing
        maskingButton.image = .symbol(AddressBarStyle.maskingSymbolName, Self.maskingPartialTitle, AddressBarStyle.maskingSymbol)
        maskingButton.contentTintColor = AddressBarStyle.maskingTint
        maskingButton.name(Self.maskingPartialTitle)
        trailingIcons.addArrangedSubview(maskingButton)
        trailingIcons.addArrangedSubview(keyButton)
        trailingIcons.addArrangedSubview(shieldButton)
        trailingIcons.setHuggingPriority(.required, for: .horizontal)

        place(lock, centerY: 0, width: AddressBarStyle.lockWidth)
        place(field, centerY: 0)
        place(trailingIcons, trailing: AddressBarStyle.trailingInset, centerY: 0)
        place(profileChip, leading: AddressBarStyle.leadingInset, centerY: 0)
        place(proxyBadge, centerY: 0)
        proxyBadgeWidth = proxyBadge.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            profileChip.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: AddressBarStyle.chipMaxWidthShare),
            proxyBadge.leadingAnchor.constraint(equalTo: profileChip.trailingAnchor, constant: AddressBarStyle.chipToBadge),
            proxyBadgeWidth,
            lock.leadingAnchor.constraint(equalTo: proxyBadge.trailingAnchor, constant: AddressBarStyle.badgeToLock),
            field.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: AddressBarStyle.lockToField),
            field.trailingAnchor.constraint(equalTo: trailingIcons.leadingAnchor, constant: -AddressBarStyle.fieldToIcons),
        ])
        progressLayer.backgroundColor = AddressBarStyle.progressColor.cgColor
        progressLayer.cornerRadius = AddressBarStyle.progressHeight / 2
        progressLayer.opacity = 0
        layer?.addSublayer(progressLayer)
        focusRing.borderWidth = AddressBarStyle.focusRingWidth
        focusRing.isHidden = true
        layer?.addSublayer(focusRing)
        suggestions.onPick = { [weak self] item in self?.commit(item.value) }
        passwordsObserver = NotificationWatch(.kabanPasswordsChanged) { [weak self] in
            guard let self, let t = self.controller?.selectedTab else { return }
            self.keyHost = nil
            self.refreshKey(for: t)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Кнопка-значок строки: без рамки, только рисунок.
    static func dressIcon(_ b: NSButton, _ target: AnyObject, _ action: Selector) {
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.imageScaling = .scaleProportionallyDown
        b.on(target, action)
    }

    /// То же для ряда значков справа: все одной ширины.
    static func dressTrailing(_ b: NSButton, _ target: AnyObject, _ action: Selector) {
        dressIcon(b, target, action)
        b.fix(width: AddressBarStyle.trailingIconWidth)
    }

    /// Своей ширины нет: её задаёт панель (от BrowserToolbar.addressMinWidth до желаемой).
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: AddressBarStyle.height) }

    override func layout() {
        refreshHitAreas()   // до раскладки: рамки значков сразу встают с новыми полями
        super.layout()
        updateProgressFrame()
        updatePlaceholder()
        updateFocusRing()
    }

    /// Области нажатия значков строки: во всю её высоту; соседние значки делят промежуток пополам, крайним достаётся
    /// поле до поля адреса или до края строки. Рисунки стоят где стояли (`HitAreaButton`), раскладка не меняется.
    /// Значок прокси открывает то же меню, что плашка профиля, поэтому промежуток между ними целиком его.
    func refreshHitAreas() {
        let s = AddressBarStyle.self
        func set(_ b: HitAreaButton, left: CGFloat, right: CGFloat) {
            guard !HitArea.isOff else { b.hitOutset = NSEdgeInsets(); return }
            let v = max(0, (bounds.height - b.naturalSize.height) / 2)
            b.hitOutset = NSEdgeInsets(top: v, left: left, bottom: v, right: right)
        }
        set(proxyBadge, left: s.chipToBadge, right: s.badgeToLock / 2)
        set(lock, left: s.badgeToLock / 2, right: s.lockToField)
        let icons = trailingIcons.arrangedSubviews.compactMap { $0 as? HitAreaButton }.filter { !$0.isHidden }
        let half = s.trailingIconSpacing / 2
        for (i, b) in icons.enumerated() {
            set(b, left: i == 0 ? s.fieldToIcons : half, right: i == icons.count - 1 ? s.trailingInset : half)
        }
        // Ряд значков шире и выше своей раскладки — иначе его рамка обрезала бы области нажатия.
        trailingIcons.hitOutset = HitArea.isOff ? NSEdgeInsets()
            : NSEdgeInsets(top: bounds.height / 2, left: s.fieldToIcons, bottom: bounds.height / 2, right: s.trailingInset)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFocusRing()
    }

    /// Кольцо фокуса по форме строки, пока в ней курсор (как у адресной строки Safari).
    private func updateFocusRing() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds.insetBy(dx: -AddressBarStyle.focusRingOutset.width, dy: -AddressBarStyle.focusRingOutset.height)
        focusRing.frame = r
        focusRing.cornerRadius = AddressBarStyle.systemCapsule ? r.height / 2 : AddressBarStyle.cornerRadius + AddressBarStyle.focusRingOutset.height
        effectiveAppearance.performAsCurrentDrawingAppearance { focusRing.borderColor = AddressBarStyle.focusRingColor.cgColor }
        focusRing.isHidden = !isEditing
        CATransaction.commit()
    }

    /// Правая кнопка по строке мимо самого поля.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(TabClipboard.pasteItem(newTab: false) { [weak self] in self?.controller })
        return m
    }

    static let longPlaceholder = String(localized: "Поиск или имя сайта")
    static let shortPlaceholder = String(localized: "Поиск или адрес")

    /// В узком окне длинная подсказка обрезалась бы («Поиск или имя сай…») — берём короткую.
    private func updatePlaceholder() {
        // Ширина длинной подсказки вместе с отступами — по копии ячейки самого поля.
        guard let cell = field.cell?.copy() as? NSTextFieldCell else { return }
        cell.stringValue = ""
        cell.placeholderString = Self.longPlaceholder
        let want = field.frame.width >= cell.cellSize.width + AddressBarStyle.placeholderSlack ? Self.longPlaceholder : Self.shortPlaceholder
        if field.placeholderString != want { field.placeholderString = want }
    }

    private var progress = 0.0
    private var progressShown = false
    /// Полоска загрузки: скруглённая, с отступом от краёв (в форму строки вписана); растёт плавно,
    /// в конце дотягивается до края и растворяется.
    private func updateProgressFrame() {
        let inset = AddressBarStyle.progressInset
        let full = max(0, bounds.width - 2 * inset)
        let loading = progress > 0 && progress < 1
        if loading {
            CATransaction.begin()
            CATransaction.setDisableActions(!progressShown)   // первое появление — без «выезда» из нуля
            progressLayer.frame = NSRect(x: inset, y: 0, width: full * progress, height: AddressBarStyle.progressHeight)
            progressLayer.opacity = 1
            CATransaction.commit()
            progressShown = true
        } else if progressShown {
            progressShown = false
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.reduced ? 0 : Motion.fade + 0.1)
            progressLayer.frame = NSRect(x: inset, y: 0, width: full, height: AddressBarStyle.progressHeight)
            progressLayer.opacity = 0
            CATransaction.commit()
        } else if progressLayer.opacity != 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progressLayer.opacity = 0
            CATransaction.commit()
        }
    }

    func update(from tab: BrowserTab) {
        progress = tab.isLoading ? max(AddressBarStyle.progressFloor, tab.progress) : 0
        updateProgressFrame()
        // Правка числится, а редактора в поле нет (фокус ставили в окне, которое ещё не показано, или поле вне окна):
        // иначе строка навсегда застряла бы на старом тексте и не показывала адрес страницы.
        if isEditing, field.currentEditor() == nil { isEditing = false; suggestions.close() }
        refreshChip()
        let editable = !tab.isSettings
        if field.isEditable != editable { field.isEditable = editable; field.isSelectable = editable }   // у «Настроек» адреса нет — только название
        // Идёт правка адреса: набранное не трогаем, а замок и значки сайта обязаны говорить о нынешней странице —
        // вкладка могла сама уйти на другой адрес или показать ошибку.
        guard !isEditing else { refreshMarks(for: tab); if tab.isSettings { showSettingsMarks(tab) }; return }
        if tab.isStartPage {
            field.stringValue = ""
        } else if tab.url?.scheme == "kaban" {
            // Служебные страницы: в покое — заголовок («Справка Kaban»), при правке — полный адрес.
            field.stringValue = tab.displayTitle
        } else {
            field.stringValue = AddressParser.displayHost(tab.url)
        }
        field.alignment = .center
        refreshMarks(for: tab)
        if tab.isSettings { showSettingsTitle(tab) }
    }

    /// Замок и значки сайта (ключ, щит, маскировка, трафик, перевод) — по нынешнему состоянию страницы; текст строки не трогает.
    private func refreshMarks(for tab: BrowserTab) {
        let sec = (tab.isStartPage || tab.lastError != nil) ? .none : Self.security(scheme: tab.url?.scheme, onlySecure: tab.webViewIfLoaded?.hasOnlySecureContent ?? false)
        lock.image = sec.symbol.map { .symbol($0, sec.label) }
        lock.isHidden = lock.image == nil
        lock.toolTip = sec.label
        lock.setAccessibilityLabel(sec.label)
        refreshKey(for: tab)
        refreshShield(for: tab)
        refreshMasking(for: tab)
        refreshTraffic(for: tab)
        refreshTranslation(for: tab)
    }

    /// Виден ли замок и какая у него подпись (для проверок).
    var lockLabel: String? { lock.isHidden ? nil : lock.toolTip }

    /// Вкладка «Настройки»: название со значком шестерёнки вместо замка; ключа, щита и прочих значков сайта нет.
    private func showSettingsTitle(_ tab: BrowserTab) {
        field.stringValue = tab.displayTitle
        showSettingsMarks(tab)
    }

    private func showSettingsMarks(_ tab: BrowserTab) {
        lock.image = .symbol(SettingsTabInfo.symbol, tab.displayTitle)
        lock.isHidden = false
        lock.toolTip = String(localized: "Настройки общие для всех профилей")
        lock.setAccessibilityLabel(tab.displayTitle)
        for b in [keyButton, shieldButton, maskingButton] { b.isHidden = true }
    }

    // MARK: - Смена вкладки

    /// Уходим с вкладки (или её закрыли — тогда `tab` nil): правка адреса заканчивается, набранное остаётся за своей вкладкой.
    /// Без этого строка после смены вкладки показывала бы чужой недописанный текст вместо адреса страницы.
    func tabWillSwitch(from tab: BrowserTab?) {
        guard isEditing else { return }
        let typed = Self.draftText(editor: field.currentEditor()?.string ?? field.stringValue, typed: typedText,
                                   selection: field.currentEditor()?.selectedRange)
        if let tab {
            let untouched = typedText.isEmpty && (typed.isEmpty || typed == tab.url?.absoluteString)
            if untouched { drafts.removeObject(forKey: tab) } else { drafts.setObject(typed as NSString, forKey: tab) }
        }
        suggestTask?.cancel()
        suggestions.close()
        isEditing = false
        if field.currentEditor() != nil { window?.makeFirstResponder(nil) }
    }

    /// Пришли на вкладку, где остался недописанный адрес, — возвращаем его в строку вместе с курсором.
    func restoreDraft(for tab: BrowserTab) {
        guard let text = drafts.object(forKey: tab) as String? else { return }
        drafts.removeObject(forKey: tab)
        guard let window, window.makeFirstResponder(field), let editor = field.currentEditor() else { return }
        beginEditing()
        editor.string = text
        editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        typedText = text
    }

    /// Что запомнить за вкладкой: набранное человеком без предложенного хвоста. Хвост автодополнения выделен и ещё не
    /// принят — сохранить строку целиком значило бы молча принять его (после возврата буквы дописывались бы за ним).
    static func draftText(editor: String, typed: String, selection: NSRange?) -> String {
        let all = editor as NSString, own = (typed as NSString).length
        guard let selection, own > 0, selection.length > 0, selection.location == own, NSMaxRange(selection) == all.length,
              editor.hasPrefix(typed) else { return editor }
        return typed
    }

    /// Недописанный адрес уезжает с вкладкой в другое окно (`BrowserWindowController.move`): здесь его больше нет.
    func handDraft(of tab: BrowserTab, to other: AddressBar) {
        guard other !== self, let text = drafts.object(forKey: tab) else { return }
        drafts.removeObject(forKey: tab)
        other.drafts.setObject(text, forKey: tab)
    }

    /// Есть ли у вкладки недописанный адрес (для проверок).
    func draft(for tab: BrowserTab) -> String? { drafts.object(forKey: tab) as String? }

    // MARK: - Замок

    /// Защищённость страницы для замка в строке.
    enum Security: Equatable {
        case none, secure, mixed, insecure
        var symbol: String? {
            switch self { case .none: nil; case .secure: "lock.fill"; case .mixed: "lock.trianglebadge.exclamationmark"; case .insecure: "exclamationmark.triangle" }
        }
        var label: String? {
            switch self {
            case .none: nil
            case .secure: String(localized: "Соединение защищено")
            case .mixed: String(localized: "Часть содержимого не защищена")
            case .insecure: String(localized: "Соединение не защищено")
            }
        }
    }

    static func security(scheme: String?, onlySecure: Bool) -> Security {
        switch scheme {
        case "https": onlySecure ? .secure : .mixed
        case "http": .insecure
        default: .none
        }
    }

    @objc func lockClicked() {
        guard let c = controller, c.selectedTab?.isSettings != true else { return }   // у «Настроек» это значок, а не замок сайта
        SiteShield.show(for: c, relativeTo: lock)
    }
}
