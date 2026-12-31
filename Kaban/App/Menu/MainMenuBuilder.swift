import AppKit

/// Главное меню с теми же клавишами, что в Safari.
@MainActor
enum MainMenuBuilder {
    typealias W = BrowserWindowController

    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(sub("Kaban", appMenu()))
        main.addItem(sub(String(localized: "Файл"), fileMenu()))
        main.addItem(sub(String(localized: "Правка"), editMenu()))
        main.addItem(sub(String(localized: "Вид"), viewMenu()))
        main.addItem(sub(String(localized: "История"), historyMenu()))
        main.addItem(sub(String(localized: "Закладки"), bookmarksMenu()))
        main.addItem(sub(String(localized: "Профили"), ProfilesMenuDelegate.shared.menu))
        main.addItem(sub(String(localized: "Инструменты"), toolsMenu()))
        let window = windowMenu()
        main.addItem(sub(String(localized: "Окно"), window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: String(localized: "Справка"))
        help.addItem(item("Справка Kaban", #selector(AppActions.showHelp(_:)), "?"))
        help.addItem(item("Что нового в Kaban", #selector(AppActions.showWhatsNew(_:)), target: AppActions.shared))
        help.addItem(item("Ваши данные только на этом Mac", #selector(DataPage.show(_:)), target: DataPage.shared))
        main.addItem(sub(String(localized: "Справка"), help))
        NSApp.helpMenu = help
        return main
    }

    private static func sub(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        menu.title = title
        return .parent(title, menu)
    }

    static func item(_ title: String.LocalizationValue, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: key)
        it.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        it.tag = tag
        it.target = target
        return it
    }

    private static func appMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("О программе Kaban", #selector(AppActions.showAbout(_:)), target: AppActions.shared))
        m.addItem(.separator())
        m.addItem(item("Настройки…", #selector(AppActions.showSettings(_:)), ",", target: AppActions.shared))
        let apart = item("Настройки отдельным окном…", #selector(AppActions.showSettingsWindow(_:)), ",", [.command, .option], target: AppActions.shared)
        apart.isAlternate = true   // запасной путь: с зажатым ⌥ пункт «Настройки…» открывает окно, как до вкладки
        m.addItem(apart)
        m.addItem(.separator())
        let services = NSMenu()
        m.addItem(sub(String(localized: "Службы"), services))
        NSApp.servicesMenu = services
        m.addItem(.separator())
        m.addItem(item("Скрыть Kaban", #selector(NSApplication.hide(_:)), "h"))
        m.addItem(item("Скрыть остальные", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        m.addItem(item("Показать все", #selector(NSApplication.unhideAllApplications(_:))))
        LockActions.addItems(to: m)   // «Скрыть все окна» ⌃⌘H, «Запереть Kaban» ⌃⌘L
        m.addItem(.separator())
        m.addItem(item("Завершить Kaban", #selector(NSApplication.terminate(_:)), "q"))
        return m
    }

    private static func fileMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Новое окно", #selector(AppActions.newWindow(_:)), "n", target: AppActions.shared))
        m.addItem(item("Новое частное окно", #selector(AppActions.newPrivateWindow(_:)), "n", [.command, .shift], target: AppActions.shared))
        m.addItem(item("Новая вкладка", #selector(AppActions.newTab(_:)), "t", target: AppActions.shared))
        m.addItem(item("Открыть адрес…", #selector(W.focusAddressBar(_:)), "l"))
        m.addItem(item("Открыть файл…", #selector(AppActions.openFile(_:)), "o", target: AppActions.shared))
        m.addItem(item("Открыть ссылку в профиле…", #selector(AppActions.openLinkInProfile(_:)), target: AppActions.shared))
        m.addItem(item("Открыть папку материалов", #selector(AppActions.openMaterials(_:)), target: AppActions.shared))
        m.addItem(.separator())
        m.addItem(item("Закрыть вкладку", #selector(W.closeTabAction(_:)), "w"))
        m.addItem(item("Закрыть окно", #selector(W.closeWindowAction(_:)), "w", [.command, .shift]))
        m.addItem(.separator())
        DocMenuActions.fileItems.forEach(m.addItem)   // ⌘S и ⌥⇧⌘S — для открытого документа; в окне профиля погашены
        m.addItem(.separator())
        m.addItem(item("Поделиться…", #selector(W.sharePage(_:))))
        m.addItem(item("Экспортировать как PDF…", #selector(W.exportPDF(_:))))
        PageCaptureMenu.items.forEach(m.addItem)
        m.addItem(item("Импорт закладок из HTML…", #selector(W.importBookmarks(_:))))
        m.addItem(item("Экспорт закладок в HTML…", #selector(W.exportBookmarks(_:))))
        m.addItem(.separator())
        m.addItem(item("Напечатать…", #selector(W.printPage(_:)), "p"))
        return m
    }

    private static func editMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Отменить", #selector(DocGridPane.undo(_:)), "z"))
        m.addItem(item("Повторить", #selector(DocGridPane.redo(_:)), "z", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("Вырезать", #selector(NSText.cut(_:)), "x"))
        m.addItem(item("Скопировать", #selector(NSText.copy(_:)), "c"))
        m.addItem(item("Вставить", #selector(NSText.paste(_:)), "v"))
        m.addItem(item("Вставить и согласовать стиль", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]))
        m.addItem(item("Выбрать все", #selector(NSText.selectAll(_:)), "a"))
        QuickReplyActions.addItems(to: m)   // «Напечатать из буфера» ⌃⌥⌘V, «Быстрый ответ…» ⌃⌘R
        m.addItem(.separator())
        m.addItem(item("Скопировать адрес страницы", #selector(W.copyPageURL(_:)), "c", [.command, .shift]))
        let asIs = item("Скопировать адрес как есть", #selector(W.copyPageURLAsIs(_:)), "c", [.command, .shift, .option])
        asIs.isAlternate = true   // с ⌥: вместе с меткой того, кто поделился ссылкой
        m.addItem(asIs)
        m.addItem(.separator())
        m.addItem(item("Заполнить логин и пароль", #selector(W.fillPassword(_:)), "\\"))
        m.addItem(item("Вставить код входа", #selector(W.insertSignInCode(_:)), "\\", [.command, .control]))
        m.addItem(item("Вставить новый надёжный пароль", #selector(W.insertGeneratedPassword(_:)), "\\", [.command, .option]))
        m.addItem(item("Пароли", #selector(AppActions.showPasswords(_:)), target: AppActions.shared))
        m.addItem(.separator())
        m.addItem(item("Найти…", #selector(W.showFind(_:)), "f"))
        m.addItem(item("Найти далее", #selector(W.findNextAction(_:)), "g"))
        m.addItem(item("Найти ранее", #selector(W.findPreviousAction(_:)), "g", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("Эмодзи и символы", #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control]))
        return m
    }

    private static func viewMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Показать панель избранного", #selector(W.toggleBookmarksBar(_:)), "b", [.command, .shift]))
        m.addItem(item("Боковая панель вкладок", #selector(W.toggleTabSidebar(_:)), "l", [.command, .shift]))
        m.addItem(item("Сжать вкладки до значков", #selector(W.toggleTabRail(_:)), "l", [.command, .shift, .option]))
        let states = NSMenu()
        for st in TabSidebarState.allCases {
            let it = item(.init(stringLiteral: st.title), #selector(W.setTabSidebarState(_:)))
            it.representedObject = st.rawValue
            states.addItem(it)
        }
        m.addItem(sub(String(localized: "Левое меню вкладок"), states))
        m.addItem(item("Настроить меню пульта…", #selector(AppActions.customizeSidebar(_:)), target: AppActions.shared))   // N1: порядок, глазки, разделы
        let layout = NSMenu()
        for l in TabLayout.offered {
            let it = item(.init(stringLiteral: l.title), #selector(W.setTabLayout(_:)))
            it.representedObject = l.rawValue
            layout.addItem(it)
        }
        m.addItem(sub(String(localized: "Раскладка вкладок"), layout))
        m.addItem(.separator())
        m.addItem(item("Настроить панель инструментов…", #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        m.addItem(item("Обзор вкладок", #selector(W.showTabOverview(_:)), "\\", [.command, .shift]))
        m.addItem(item("Быстрый поиск…", #selector(AppActions.showQuickOpen(_:)), "k", target: AppActions.shared))
        m.addItem(.separator())
        m.addItem(item("Остановить", #selector(W.stopPageLoading(_:)), "."))
        m.addItem(item("Обновить страницу", #selector(W.reloadPage(_:)), "r"))
        m.addItem(item("Обновить без кэша", #selector(W.reloadWithoutCache(_:)), "r", [.command, .option]))
        m.addItem(.separator())
        m.addItem(item("Реальный размер", #selector(W.zoomResetAction(_:)), "0"))
        m.addItem(item("Увеличить", #selector(W.zoomInAction(_:)), "+"))
        m.addItem(item("Уменьшить", #selector(W.zoomOutAction(_:)), "-"))
        m.addItem(.separator())
        m.addItem(item("Режим чтения", #selector(W.toggleReader(_:)), "r", [.command, .shift]))
        if let it = PageTranslation.menuItem { m.addItem(it) }   // на macOS 14 переводчика нет
        m.addItem(item("Видео в отдельном окне", #selector(VideoWindows.toggleFromMenu(_:)), "v", [.command, .control], target: VideoWindows.shared))
        // Четыре пункта про половины — отдельным подменю: «Вид» и без них длинный, а нужны они не всем. Клавиши работают и так.
        let split = NSMenu()
        BrowserWindowController.splitMenuItems().forEach(split.addItem)
        m.addItem(sub(SplitText.menu, split))
        m.addItem(.separator())
        m.addItem(item("Панель сайтов", #selector(W.toggleSidePanelStrip(_:)), "s", [.command, .control]))
        // ⌥⌘I — карточка профиля в пульте (UK1): клавиша была только у кнопки панели, в меню её не было. В окне профиля пункт погашен.
        m.addItem(item("Карточка профиля", #selector(ControlCenterWindow.toggleProfileCard(_:)), "i", [.command, .option]))
        m.addItem(item("Заметки", #selector(W.toggleNotes(_:))))
        m.addItem(item("Новая заметка", #selector(W.quickNote(_:)), "n", [.command, .control]))
        m.addItem(item("Код страницы", #selector(W.viewSource(_:)), "u", [.command, .option]))
        m.addItem(.separator())
        m.addItem(item("Войти в полноэкранный режим", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return m
    }

    private static func historyMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = HistoryMenuDelegate.shared   // остальное (страницы, избранное) — при открытии меню
        historyStaticItems().forEach(m.addItem)
        return m
    }

    /// Постоянная часть меню «История» (дальше — недавно закрытые и последние страницы).
    static func historyStaticItems() -> [NSMenuItem] {
        [item("Назад", #selector(W.goBackAction(_:)), "["),
         item("Вперёд", #selector(W.goForwardAction(_:)), "]"),
         item("Домой", #selector(W.goHome(_:)), "h", [.command, .shift]),
         .separator(),
         item("Показать всю историю", #selector(AppActions.showHistory(_:)), "y", target: AppActions.shared),
         .separator(),
         item("Открыть последнюю закрытую вкладку", #selector(AppActions.reopenClosedTab(_:)), "t", [.command, .shift], target: AppActions.shared)]
    }

    private static func bookmarksMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = BookmarksMenuDelegate.shared   // остальное (страницы, избранное) — при открытии меню
        bookmarksStaticItems().forEach(m.addItem)
        return m
    }

    /// Постоянная часть меню «Закладки» (дальше — избранное и папки профиля окна).
    static func bookmarksStaticItems() -> [NSMenuItem] {
        let groups = NSMenu()
        groups.delegate = TabGroupsMenuDelegate.shared
        return [item("Добавить в закладки", #selector(W.addBookmark(_:)), "d"),
                item("Показать закладки", #selector(AppActions.showBookmarks(_:)), "b", [.command, .option], target: AppActions.shared),
                .separator(),
                item("Сохранить вкладки окна как группу…", #selector(W.saveWindowAsTabGroup(_:))),
                sub(String(localized: "Группы вкладок"), groups)]
    }

    /// Раздел пульта в строке меню: название — то же, что в боковом меню.
    static func paneItem(_ p: ControlPane) -> NSMenuItem {
        let (action, key): (Selector, String) = switch p {
        case .today: (#selector(AppActions.showHome(_:)), "0")   // рядом с профилями: они — ⌥⌘1…9
        case .inbox: (#selector(AppActions.showInbox(_:)), "")
        case .workChats: (#selector(AppActions.showWorkChats(_:)), "t")
        case .profiles: (#selector(AppActions.showProfiles(_:)), "")
        case .proxies: (#selector(AppActions.showProxies(_:)), "p")
        case .cookies: (#selector(AppActions.showCookies(_:)), "")
        case .passwords: (#selector(AppActions.showPasswords(_:)), "")
        case .library: (#selector(AppActions.showLibrary(_:)), "")
        case .downloads: (#selector(AppActions.showDownloads(_:)), "l")
        case .documents: (#selector(AppActions.showDocuments(_:)), "")
        case .sheets: (#selector(AppActions.showSheets(_:)), "")
        case .notes: (#selector(AppActions.showNotes(_:)), "")
        case .mail: (#selector(AppActions.showMail(_:)), "")
        case .tempMail: (#selector(AppActions.showTempMail(_:)), "")
        case .robot: (#selector(AppActions.showRobot(_:)), "")
        case .scenarios: (#selector(AppActions.showScenarios(_:)), "")
        case .sync: (#selector(AppActions.showSync(_:)), "")
        case .settings: (#selector(AppActions.showSettings(_:)), "")   // в меню «Инструменты» не ставится: «Настройки…» есть в меню Kaban
        }
        let it = NSMenuItem(title: p.title, action: action, keyEquivalent: key)
        it.keyEquivalentModifierMask = key.isEmpty ? [] : [.command, .option]
        it.target = AppActions.shared
        return it
    }

    private static func toolsMenu() -> NSMenu {
        let m = NSMenu()
        // Все разделы пульта, в порядке бокового меню. Просто открывают раздел — без многоточия (правило Apple: «…» только если дальше вопрос).
        SidebarLayout.menuOrder.filter { $0 != .settings }.map(paneItem).forEach(m.addItem)
        m.addItem(.separator())
        m.addItem(item("Записать сценарий", #selector(AppActions.recordScenario(_:)), target: AppActions.shared))
        // ⌃⌘. — «стоп» для сценариев, прогрева и синхронизатора разом; ⌘. занят остановкой загрузки страницы.
        m.addItem(item("Остановить всю автоматику", #selector(AppActions.stopAutomation(_:)), ".", [.control, .command], target: AppActions.shared))
        m.addItem(.separator())   // ниже — про открытую страницу
        m.addItem(item("Защита на этом сайте", #selector(W.showSiteShield(_:))))
        m.addItem(item("Стереть данные этого сайта…", #selector(W.clearSiteData(_:))))
        m.addItem(item("Открыть страницу в Safari", #selector(W.openInSafari(_:))))
        m.addItem(.separator())
        m.addItem(item("Режим разработчика", #selector(W.toggleWebInspector(_:))))
        return m
    }

    private static func windowMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("Свернуть", #selector(NSWindow.performMiniaturize(_:)), "m"))
        m.addItem(item("Изменить масштаб", #selector(NSWindow.performZoom(_:))))
        m.addItem(.separator())
        m.addItem(item("Мессенджеры профиля", #selector(W.showMessengers(_:))))
        QuietMenuDelegate.addItems(to: m)   // «Не беспокоить»: на час, до утра, по часам
        m.addItem(.separator())
        m.addItem(item("Синхронизатор", #selector(AppActions.showSync(_:)), target: AppActions.shared))
        // ⌃⇧⌘S: ⇧⌘S в Safari и на сайтах — «Сохранить как», его не перехватываем.
        m.addItem(item("Остановить синхронизацию", #selector(AppActions.stopSync(_:)), "s", [.control, .shift, .command], target: AppActions.shared))
        m.addItem(.separator())
        WorkSetActions.addItems(to: m)   // «Открыть все и разложить», «Разложить окна сеткой», «Закрыть все окна профилей»
        // Как в Safari: «Показать предыдущую/следующую вкладку», ⌘{ ⌘} работают, но в меню не дублируются.
        m.addItem(item("Показать предыдущую вкладку", #selector(W.showPreviousTab(_:)), "\t", [.control, .shift]))
        m.addItem(item("Показать следующую вкладку", #selector(W.showNextTab(_:)), "\t", [.control]))
        for (key, sel) in [("{", #selector(W.showPreviousTab(_:))), ("}", #selector(W.showNextTab(_:)))] {
            let it = item(key == "{" ? "Показать предыдущую вкладку" : "Показать следующую вкладку", sel, key, [.command])
            it.isHidden = true
            it.allowsKeyEquivalentWhenHidden = true
            m.addItem(it)
        }
        for i in 1...9 {
            let it = item(i == 9 ? "Последняя вкладка" : "Вкладка \(i)" as String.LocalizationValue, #selector(W.selectTabByNumber(_:)), "\(i)", tag: i)
            it.isHidden = true
            it.allowsKeyEquivalentWhenHidden = true
            m.addItem(it)
        }
        m.addItem(item("Закрепить вкладку", #selector(W.togglePinTab(_:))))
        m.addItem(item("Выключить звук вкладки", #selector(W.toggleMuteTab(_:))))
        m.addItem(.separator())
        m.addItem(item("Все окна — вперёд", #selector(NSApplication.arrangeInFront(_:))))
        // Ниже система сама дописывает список окон; делегат даёт окнам профилей цветной значок, имя и номер профиля.
        m.delegate = WindowMenuDelegate.shared
        return m
    }
}
