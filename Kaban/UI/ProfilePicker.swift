import AppKit

/// Окно выбора профиля (внешняя ссылка, «открыть в профиле»).
@MainActor
enum ProfilePicker {
    static func ask(title: String, detail: String, rememberSite: String? = nil, marksDirect: Bool = false,
                    completion: @escaping @MainActor (UUID?) -> Void) {
        let profiles = BrowserApp.shared.profiles.active
        let a = NSAlert(title, detail, buttons: [String(localized: "Открыть"), String(localized: "Отмена")])
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        // Пункты ставятся по одному: `addItem(withTitle:)` убирает прежний пункт с тем же названием, и из двух профилей-тёзок
        // в списке оставался один, а отметка съезжала на чужой профиль. Тёзки отличаются номером.
        var seen: [String: Int] = [:]
        for p in profiles { seen[ProfileNameMask.title(p), default: 0] += 1 }
        for p in profiles {
            // Ссылка пришла из места с прокси: у профиля, который покажет сайту адрес Mac, это написано прямо в списке.
            let name = ProfileNameMask.title(p), number = seen[name, default: 0] > 1 ? WindowIdentity.of(.persistent(p.id)).numberText : ""
            let item = NSMenuItem(title: name + (number.isEmpty ? "" : " " + number) + (marksDirect && !p.proxyOnly ? " — " + String(localized: "без прокси") : ""),
                                  action: nil, keyEquivalent: "")
            item.representedObject = p.id
            popup.menu?.addItem(item)
        }
        let safe = profiles.indices.filter { !marksDirect || profiles[$0].proxyOnly }
        let last = BrowserApp.shared.windows.lastActiveProfileID
        if let i = safe.first(where: { profiles[$0].id == last }) ?? (marksDirect ? safe.first : nil) { popup.selectItem(at: i) }
        // «Всегда открывать vk.com в этом профиле» — правило для ссылок этого сайта (`LinkRules`).
        let always = rememberSite.map { NSButton(checkboxWithTitle: String(localized: "Всегда открывать \($0) в этом профиле"), target: nil, action: nil) }
        a.accessoryView = accessory(popup, always)
        AppFocus.activate()
        let chosen = a.confirmed() ? popup.selectedItem?.representedObject as? UUID : nil
        if let chosen, let rememberSite, always?.state == .on { LinkRules.shared.set(site: rememberSite, profile: chosen) }
        completion(chosen)
    }

    /// Список профилей и галочка под ним.
    static func accessory(_ popup: NSPopUpButton, _ always: NSButton?) -> NSView {
        guard let always else { return popup }
        always.lineBreakMode = .byTruncatingTail
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        popup.frame = NSRect(x: 0, y: 30, width: 300, height: 26)
        always.frame = NSRect(x: 0, y: 2, width: 300, height: 20)
        box.addSubview(popup)
        box.addSubview(always)
        return box
    }
}
