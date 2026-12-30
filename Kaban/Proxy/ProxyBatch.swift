import AppKit

// Окно «Прокси» на нескольких выделенных: «Скопировать строки», «Отчёт поставщику» одним текстом, «Сменить адрес»
// по очереди с общим вопросом и итогом, список в файл. Логины и пароли в файл и отчёт не попадают.

/// Список прокси в файл «для человека» (не для приёма обратно): адрес без логина и пароля, страна, поставщик, цена,
/// оплачен до, число профилей. Ссылка смены адреса — тоже ключ к прокси, её в файле нет.
enum ProxyListExport {
    struct Row: Equatable {
        var address = "", country = "", supplier = "", price = "", due = ""
        var profiles = 0
    }

    /// «socks5://192.0.2.10:1080»: тип, адрес и порт. Строка подключения, вписанная в поле адреса, в файл не попадает
    /// (`ProxyRecord.openHost`).
    static func address(_ r: ProxyRecord) -> String { "\(r.proto.rawValue)://\(ProxyParser.withBrackets(r.openHost)):\(r.port)" }

    static var header: [String] {
        [String(localized: "Адрес"), String(localized: "Страна"), String(localized: "Поставщик"), String(localized: "Цена за месяц"),
         String(localized: "Оплачен до"), String(localized: "Профилей")]
    }

    static func csv(_ rows: [Row]) -> String {
        CsvCodec.encode([header] + rows.map { [$0.address, $0.country, $0.supplier, $0.price, $0.due, String($0.profiles)] })
    }

    @MainActor static func rows(_ ids: [UUID], users: [UUID: [Profile]]) -> [Row] {
        let store = BrowserApp.shared.proxies
        return ids.compactMap(store.proxy).map { r in
            Row(address: address(r), country: r.countryName, supplier: ProxyNotes.supplier(r.id) ?? "", price: ProxyNotes.price(r.id)?.shown ?? "",
                due: ProxyNotes.due(r.id)?.text ?? "", profiles: users[r.id]?.count ?? 0)
        }
    }

    /// Окно сохранения → файл с правами 0600. Возвращает число прокси (nil — отказались или не записалось).
    @MainActor static func run(_ ids: [UUID], users: [UUID: [Profile]]) {
        let rows = rows(ids, users: users)
        guard !rows.isEmpty, let window = ControlCenter.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "Список прокси") + ".csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.message = String(localized: "В файле нет логинов и паролей. Это список для просмотра, а не для загрузки обратно.")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try SecureFile.write(csv(rows), to: url)
                Toast.show(verbatim: String(localized: "Список сохранён: прокси — \(rows.count), без логинов и паролей"), in: window)
            } catch {
                Toast.showError(String(localized: "Не удалось сохранить список"), details: error.localizedDescription, in: window)
            }
        }
    }
}

/// Действия над несколькими прокси сразу.
@MainActor
enum ProxyBatch {
    /// Строки выделенных списком, без паролей.
    static func lines(_ ids: [UUID]) -> String {
        let store = BrowserApp.shared.proxies
        return ids.compactMap(store.proxy).map { store.line($0, withPassword: false) }.joined(separator: "\n")
    }

    /// Один отчёт на все неотвечающие из выделенных: у каждого время, причина и адрес, без логина и пароля.
    /// Ни у одного нет отказа — nil.
    static func supplierReport(_ records: [ProxyRecord]) -> String? {
        let parts = records.compactMap(ProxyTrouble.report)
        guard !parts.isEmpty else { return nil }
        guard parts.count > 1 else { return parts[0] }
        return ([String(localized: "Не работают прокси: \(parts.count)")] + parts).joined(separator: "\n\n")
    }

    static func copyReport(_ ids: [UUID], in window: NSWindow? = nil) {
        let records = ids.compactMap(BrowserApp.shared.proxies.proxy)
        guard let text = supplierReport(records) else { return }
        ProxyTrouble.copy(text)
        let n = records.filter { ProxyTrouble.report($0) != nil }.count
        Toast.show(verbatim: n == 1 ? String(localized: "Отчёт скопирован: время, причина и адрес, без логина и пароля")
                   : String(localized: "Отчёт скопирован: прокси — \(n), без логинов и паролей"), in: window ?? Toast.controlCenterWindow)
    }

    // MARK: Сменить адрес у выделенных

    /// Общий вопрос перед сменой. Подменяется в тестах (окно владельцу не показывается).
    static var confirmChange: @MainActor (_ count: Int, _ withoutLink: Int, _ openProfiles: Int) -> Bool = { n, skipped, open in
        let a = NSAlert()
        a.messageText = String(localized: "Сменить адрес у прокси: \(n)?")
        var info = String(localized: "Адреса меняются по одному, с паузой. В конце — общий итог.")
        if skipped > 0 { info += "\n" + String(localized: "Без ссылки смены адреса, пропущены: \(skipped).") }
        if open > 0 { info += "\n" + String(localized: "Открытых профилей с этими прокси: \(open) — их страницы на время смены потеряют связь.") }
        a.informativeText = info
        a.addButton(withTitle: String(localized: "Сменить"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Пауза между прокси: поставщики не любят частых запросов.
    static var pause: Duration = .seconds(2)

    /// Итог пачки: «Адрес сменён: 3 из 5. Не удалось: 2».
    static func summary(done: Int, total: Int) -> String {
        done == total ? String(localized: "Адрес сменён у всех: \(total)")
            : String(localized: "Адрес сменён: \(done) из \(total). Не удалось: \(total - done)")
    }
}

extension ProxiesModel {
    /// «Сменить адрес» у выделенных. Один прокси — как раньше, без вопроса. Несколько — один общий вопрос, смена по одному
    /// с паузой, один итог. `rotate` подменяется в тестах (сети нет).
    func changeIPs(_ ids: [UUID],
                   rotate: @escaping @MainActor (UUID) async -> (ok: Bool, text: String) = { await BrowserApp.shared.proxies.changeIPReport($0) }) {
        let store = BrowserApp.shared.proxies
        let withLink = ids.filter { store.proxy($0).map { !$0.changeIPURL.isEmpty } ?? false }
        guard !withLink.isEmpty else { return }
        if withLink.count == 1 { changeIP(withLink[0]); return }
        let linked = Set(withLink)   // множество: 5000 профилей × 5000 прокси списком — секунды на главном потоке
        let open = Set(BrowserApp.shared.profiles.profiles.filter { p in p.proxyID.map(linked.contains) ?? false && Self.isLive(p.id) }.map(\.id)).count
        guard ProxyBatch.confirmChange(withLink.count, ids.count - withLink.count, open) else { return }
        // Сайты ссылок, которым ещё не разрешён прямой запрос, — одним вопросом на всю пачку, со списком сайтов.
        guard ProxyRotation.shared.agree(withLink) else { return }
        checking.formUnion(withLink)
        Task { @MainActor in
            var done = 0
            for (i, id) in withLink.enumerated() {
                notice = String(localized: "Смена адреса: \(i + 1) из \(withLink.count)…")
                if await rotate(id).ok { done += 1 }
                checking.remove(id)
                if i < withLink.count - 1 { try? await Task.sleep(for: ProxyBatch.pause) }
            }
            notice = ProxyBatch.summary(done: done, total: withLink.count)
        }
    }
}
