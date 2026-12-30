import AppKit
import SwiftUI

// Столбцы и меню строки таблицы «Прокси» (`ProxiesView`); сама таблица — `PieceTable`.

@MainActor
enum ProxyColumns {
    /// `users` — профили по прокси, `checking` — какие прокси проверяются сейчас.
    /// `narrow` — раздел узкий (окно 980): столбца «Пояс» нет — он повторяет страну, а его место нужнее столбцу «Где»
    /// (иначе на английском заголовок пояса и города обрезаются).
    static func all(users: [UUID: [Profile]], checking: Set<UUID>, spins: ((ProxyRecord) -> Bool)? = nil, narrow: Bool = false) -> [PieceColumn<ProxyRecord>] {
        // Значок ожидания — пока у прокси нет своего итога, а не до конца всей порции (`ProxiesModel.spins`).
        let waits: (ProxyRecord) -> Bool = { p in spins?(p) ?? checking.contains(p.id) }
        let columns: [PieceColumn<ProxyRecord>] = [
            .init(id: "status", title: "", min: 18, ideal: 18, max: 18) { p in
                PieceFill(lines: waits(p) ? [] : [[dot(p)]], spinner: waits(p), tip: { statusHelp(p) })
            },
            .init(id: "name", title: ProxyWords.single, min: 180, ideal: 260, fill: name),
            .init(id: "ip", title: "IP", min: 90, ideal: 130) { PieceFill(selectable: $0.lastIP.isEmpty ? "—" : $0.lastIP) },
            .init(id: "place", title: String(localized: "Где"), min: 120, ideal: 160) {
                .text([$0.countryName, $0.lastCity].filter { !$0.isEmpty }.joined(separator: ", "), nil, .secondary)
            },
            .init(id: "timezone", title: String(localized: "Пояс"), min: ProfileGridColumn.defaultMin, ideal: 120) { .text($0.lastTimezone, nil, .secondary) },
            .init(id: "latency", title: String(localized: "Задержка"), min: 70, ideal: 80) { p in
                .text(p.latencyText ?? "—", GridPaint.digits, p.latencyText == nil ? .secondary : .tint(NSColor(p.latencyColor)))
            },
            .init(id: "users", title: String(localized: "Профили"), min: 90, ideal: 170) { profiles(users[$0.id] ?? []) },
        ]
        return narrow ? columns.filter { $0.id != "timezone" } : columns
    }

    private static func dot(_ p: ProxyRecord) -> GridPiece {
        let ok = p.lastStatus == "ok", fail = p.lastStatus == "fail"
        return GridPiece(kind: .dot(ok ? .systemGreen : fail ? .systemRed : .systemGray, 9, ok || fail ? 1 : 0.4), natural: 9, height: 9)
    }

    /// Название с флагом, под ним — адрес и причина, если прокси не отвечает.
    private static func name(_ p: ProxyRecord) -> PieceFill {
        let address = "\(p.proto.title) · \(p.host):\(String(p.port))\(p.username.isEmpty ? "" : " · \(p.username)")\(p.project.isEmpty ? "" : " · \(p.project)")"
        var second = [GridPiece.text(address, GridPaint.caption, .secondary)]
        second[0].gap = 6
        if p.lastStatus == "fail", !p.lastError.isEmpty {
            var error = GridPiece.text(p.lastError, GridPaint.caption, .tint(.systemRed))
            error.tip = p.troubleHelp
            error.gap = 6
            second.insert(error, at: 0)   // причина — перед адресом: конец строки обрезается, а она нужнее
        }
        if p.lastStatus != "unchecked", let found = ProxyAutoType.found[p.id], found == p.proto {
            var piece = GridPiece.text(ProxyAutoType.foundText(found), GridPaint.caption, .secondary)
            piece.gap = 6
            second.append(piece)
        }
        if let due = ProxyNotes.due(p.id) {
            let today = ProxyDay(Date()), over = due < today, soon = !over && due <= today.adding(days: ProxyNotes.warnDays)
            var piece = GridPiece.text(over ? String(localized: "оплата кончилась \(due.shown)") : String(localized: "оплачен до \(due.shown)"), GridPaint.caption,
                                       over ? .tint(.systemRed) : soon ? .tint(.systemOrange) : .secondary)
            piece.gap = 6
            // Срочное — перед адресом: в узком столбце обрезается конец строки, а дата нужнее.
            second.insert(piece, at: over || soon ? 0 : second.count)
        }
        let money = [ProxyNotes.price(p.id)?.shown, ProxyNotes.supplier(p.id)].compactMap { $0 }
        if !money.isEmpty {
            var piece = GridPiece.text(money.joined(separator: " · "), GridPaint.caption, .secondary)
            piece.gap = 6
            second.append(piece)
        }
        return PieceFill(lines: [[.text("\(p.flag) \(p.display)", GridPaint.medium)], second])
    }

    /// Один профиль — ссылка на него; несколько — «Анна, Борис +3» и список по щелчку.
    private static func profiles(_ list: [Profile]) -> PieceFill {
        guard let p = list.first else { return .text("—", nil, .secondary) }
        var piece = GridPiece.text(list.count == 1 ? "\(p.icon) \(p.name)" : ProxyUsage.summary(list.map(\.name)), nil, list.count == 1 ? .tint(.linkColor) : .primary)
        piece.tip = String(localized: "Показать профиль")
        guard list.count > 1 else {
            piece.press = { ProfilesWindow.show(select: p.id) }
            return PieceFill(lines: [[piece]])
        }
        return PieceFill(lines: [[piece]], menu: { NSHostingMenu(rootView: ProxyUsersMenu(profiles: list)) })
    }

    private static func statusHelp(_ p: ProxyRecord) -> String {
        switch p.lastStatus {
        case "ok": String(localized: "Работает · \(p.checkedText.lowercased())")
        case "fail": String(localized: "Не отвечает · \(p.checkedText.lowercased())")
        default: p.checkedText
        }
    }
}

struct ProxyUsersMenu: View {
    let profiles: [Profile]
    var body: some View { ForEach(profiles) { p in Button("\(p.icon) \(p.name)") { ProfilesWindow.show(select: p.id) } } }
}

struct ProxyRowMenu: View {
    let model: ProxiesModel
    let ids: [UUID]
    let profiles: [UUID: [Profile]]

    var body: some View {
        let proxies = BrowserApp.shared.proxies
        Button("Проверить") { model.check(ids) }
        Button("Раздать профилям…") { ProxyAssignSheet.show(profileIDs: [], proxyIDs: ids) }
        Button("Оплачен до…") { ProxyDueSheet.show(ids) }
        Button("Цена и поставщик…") { ProxyPriceSheet.show(ids) }
        if ids.count > 1 {
            let records = ids.compactMap(proxies.proxy)
            if records.contains(where: { !$0.changeIPURL.isEmpty }) { Button("Сменить адрес") { model.changeIPs(ids) } }
            if records.contains(where: { $0.lastStatus == "fail" }) { Button(ProxyTrouble.copyTitle) { ProxyBatch.copyReport(ids) } }
            Button("Скопировать строки") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ProxyBatch.lines(ids), forType: .string)
            }
        }
        Button("Сохранить список…") { ProxyListExport.run(ids, users: profiles) }
        if ids.count == 1, let r = proxies.proxy(ids[0]) {
            Button("Изменить…") { model.editing = r }
            if !r.changeIPURL.isEmpty { Button("Сменить адрес") { model.changeIP(r.id) } }
            if r.lastStatus == "fail" { Button(ProxyTrouble.copyTitle) { ProxyTrouble.copyReport(r.id) } }
            Button("Скопировать строку") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(proxies.line(r, withPassword: false), forType: .string)
            }
            Button("Скопировать строку с паролем") { NSPasteboard.general.putConcealed(proxies.line(r, withPassword: true)) }
            let used = profiles[r.id] ?? []
            if used.count == 1 {
                Button("Показать профиль «\(used[0].name)»") { ProfilesWindow.show(select: used[0].id) }
            } else if used.count > 1 {
                Menu("Показать профиль") { ProxyUsersMenu(profiles: used) }
            }
        }
        Divider()
        Button("Удалить", role: .destructive) { model.delete(ids) }
    }
}
