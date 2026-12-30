import AppKit

/// Ввод в адресной строке: фокус, дописывание адреса, клавиши (Ввод, Esc, стрелки, ⌫), подсказки под строкой.
extension AddressBar: NSTextFieldDelegate {
    func focus() {
        // Правка числится, а редактора нет — начинаем заново, иначе полный адрес страницы в строку не подставился бы.
        if isEditing, field.currentEditor() == nil { isEditing = false }
        // Строка ещё не в окне (или окно фокус не отдало) — править нечего: правку не числим.
        guard let window, window.makeFirstResponder(field), field.currentEditor() != nil else { return }
        beginEditing()
    }

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        typedText = ""
        field.alignment = .left
        (field.currentEditor() as? NSTextView)?.alignment = .left   // у живого редактора выравнивание своё
        if let t = controller?.selectedTab, let text = Self.editingText(url: t.url, isStartPage: t.isStartPage) { field.stringValue = text }
        field.currentEditor()?.selectAll(nil)
    }

    /// Что подставить в строку в начале правки: полный адрес страницы. `nil` — строку не трогать (начальная страница).
    /// Своя служебная страница (ошибка, ожидание прокси) показывает адрес сайта, который за ней стоит, а если сайта нет
    /// (новая вкладка ждёт проверки прокси) — пусто: служебный адрес `kaban://error?id=…` человеку не показываем.
    static func editingText(url: URL?, isStartPage: Bool) -> String? {
        guard !isStartPage, let url else { return nil }
        if let page = ErrorPage.parsePage(url) { return page.failing?.absoluteString ?? "" }
        return url.absoluteString
    }

    private func endEditing() {
        isEditing = false
        suggestTask?.cancel()
        suggestions.close()
        if let t = controller?.selectedTab { update(from: t) }
    }

    func controlTextDidEndEditing(_ obj: Notification) { endEditing() }

    func controlTextDidChange(_ obj: Notification) {
        let text = field.currentEditor()?.string ?? field.stringValue
        typedText = text
        var completion: String?
        let found = AddressSuggestions.matches(text, profileID: controller?.ref.profileID)
        if !suppressCompletion, let c = controller {
            completion = AddressCompletion.complete(text, candidates: AddressSuggestions.completionCandidates(for: text, profileID: c.ref.profileID, matches: found))
            // Пока идёт составной ввод (иероглифы, долгое нажатие клавиши), текст не подменяем: набор бы сбросился.
            if let completion, let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
                editor.string = completion
                editor.setSelectedRange(NSRange(location: (text as NSString).length, length: (completion as NSString).length - (text as NSString).length))
            }
        }
        suppressCompletion = false
        refreshSuggestions(completion: completion, matches: found)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if let item = suggestions.selected { commit(item.value) } else { commit(field.stringValue) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            suggestTask?.cancel()   // ответ поисковика, который ещё в пути, закрытый список не откроет
            if suggestions.isVisible { suggestions.close(); return true }
            field.stringValue = controller?.selectedTab?.url?.absoluteString ?? ""
            if let wv = controller?.selectedTab?.webView { window?.makeFirstResponder(wv) }
            return true
        case #selector(NSResponder.moveDown(_:)):
            suggestions.move(1); return suggestions.isVisible
        case #selector(NSResponder.moveUp(_:)):
            suggestions.move(-1); return suggestions.isVisible
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
             #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)):
            // После ⌫/⌦ хвост не дописываем — иначе стереть его было бы нельзя.
            suppressCompletion = true
            return false
        default:
            return false
        }
    }

    func commit(_ text: String) {
        suggestions.close()
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        isEditing = false
        // Адрес не принят (`data:…`, строка прокси с паролем): набранное остаётся в поле, и правка продолжается —
        // иначе текст пропал бы при первой же смене вкладки.
        if controller?.navigate(input: t) == false, field.currentEditor() != nil { isEditing = true; typedText = t }
    }

    /// Список под строкой: сразу — местные подсказки, чуть позже — ответ поисковика (если включён и окно не частное).
    private func refreshSuggestions(completion: String? = nil, matches: AddressSuggestions.Matches) {
        let q = typedText.trimmingCharacters(in: .whitespaces)
        suggestTask?.cancel()
        guard !q.isEmpty, let c = controller else { suggestions.close(); return }
        let app = BrowserApp.shared
        let items = AddressSuggestions.local(query: q, completion: completion, profileID: c.ref.profileID,
                                             openTabs: c.tabs.filter { $0 !== c.selectedTab }, matches: matches)
        // Дописанный или набранный адрес — первой строкой и сразу выбран: Ввод откроет его, как в Safari.
        let preselect = completion != nil || items.first?.kind == .url
        suggestions.show(items, below: self, select: preselect ? 0 : nil)

        // Подсказки поисковика — тем же прокси, что и профиль; в частном окне не запрашиваем.
        let engine = app.settings.searchEngine
        guard app.settings.searchSuggestions, !c.ref.isPrivate, SearchSuggestions.shouldQuery(q), let url = engine.suggestURL(q) else { return }
        suggestTask = Task { [weak self, weak tab = c.selectedTab] in
            try? await Task.sleep(nanoseconds: SearchSuggestions.typingDelay)
            // Пока ждали, прокси могли убрать, профиль — удалить, Kaban — запереть: контекст берём у живой вкладки заново.
            guard !Task.isCancelled, let ctx = Self.suggestContext(tab: tab, controller: self?.controller) else { return }
            guard let remote = await SearchSuggestions.shared.fetch(url, context: ctx), !Task.isCancelled, let self else { return }
            guard self.typedText.trimmingCharacters(in: .whitespaces) == q, self.isEditing, !KabanLock.shared.isLocked else { return }   // ответ пришёл запертому Kaban
            self.suggestions.show(AddressSuggestions.adding(remote: remote, to: items, engine: engine), below: self, select: self.suggestions.selectedIndex)
        }
    }

    /// От чьего имени спросить поисковик прямо сейчас. `nil` — не спрашивать: вкладка закрыта или уже не выбрана,
    /// доступ в сеть у неё закрыт, подсказки выключены, окно частное или Kaban заперт.
    static func suggestContext(tab: BrowserTab?, controller: BrowserWindowController?, app: BrowserApp = .shared) -> TabContext? {
        guard let tab, let controller, controller.selectedTab === tab, !tab.isClosed else { return nil }
        guard app.settings.searchSuggestions, !controller.ref.isPrivate, !KabanLock.shared.isLocked else { return nil }
        let ctx = tab.context
        return ctx.isUnavailable ? nil : ctx
    }
}

/// Поле, сообщающее о получении фокуса (NSTextField сам не говорит).
final class AddressTextField: NSTextField {
    var onFocus: (() -> Void)?

    /// Меню правой кнопки: у поля в правке его строит редактор и спрашивает поле как своего помощника.
    @objc(textView:menu:forEvent:atIndex:)
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        // Своё — сразу под обычной «Вставить», а если её нет — первым.
        let at = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }.map { $0 + 1 } ?? 0
        menu.insertItem(TabClipboard.pasteItem(newTab: false) { [weak self] in self?.window?.windowController as? BrowserWindowController }, at: at)
        return menu
    }
    override func becomeFirstResponder() -> Bool {
        // При вводе текст стоит слева (как в Safari). Выравнивание меняем до появления редактора:
        // редактор берёт его в момент создания, позже на живом поле оно не меняется.
        let was = alignment
        alignment = .left
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() } else { alignment = was }
        return ok
    }
}
