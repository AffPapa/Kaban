#if DEBUG
import Foundation

/// Только отладочная сборка: `Kaban -KabanSeed 1` наполняет живую копию демо-профилями
/// и прокси из файла `seed-proxies.txt` в контейнере приложения (файл после чтения удаляется).
@MainActor
enum DemoSeed {
    static var requested: Bool { UserDefaults.standard.string(forKey: "KabanSeed") != nil }

    static func run() async {
        let app = BrowserApp.shared
        let file = AppPaths.support.appendingPathComponent("seed-proxies.txt")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: file)
        let parsed = ProxyParser.parseList(text, defaultProtocol: .socks5).ok
        var proxyIDs: [UUID] = []
        for (i, p) in parsed.enumerated() {
            if var old = app.proxies.proxies.first(where: { $0.host == p.host && $0.port == p.port && $0.username == p.username }) {
                old.lastStatus = ""; app.proxies.save(old, password: p.password)   // уже есть — только обновить пароль
                continue
            }
            proxyIDs.append(app.proxies.add(p, label: "", project: i < parsed.count / 2 ? "Арбитраж" : "Клиенты").id)
        }
        if proxyIDs.isEmpty {   // повторный запуск: перепроверить имеющиеся
            await app.proxies.checkAll(app.proxies.proxies.map(\.id)); return
        }
        await app.proxies.checkAll(app.proxies.proxies.map(\.id))   // и новые, и с обновлённым паролем
        // Подписи по стране после проверки.
        var n: [String: Int] = [:]
        for id in proxyIDs {
            guard var r = app.proxies.proxy(id) else { continue }
            let c = r.lastStatus == "ok" && !r.countryName.isEmpty ? r.countryName : "Прокси"
            n[c, default: 0] += 1
            r.label = "\(c) \(n[c]!)"
            app.proxies.save(r)
        }
        let live = proxyIDs.filter { app.proxies.proxy($0)?.lastStatus == "ok" }

        let groups = ["Арбитраж", "Клиенты", "Соцсети"].map { name in
            app.profiles.groups().first { $0.name == name } ?? app.profiles.addGroup(name)
        }
        let demo: [(String, ProfileColor, String, Int, [String], String)] = [
            ("FB кабинет 1", .blue, "📘", 0, ["прогрев"], "прогрев"), ("FB кабинет 2", .blue, "📘", 0, ["прогрев"], "прогрев"),
            ("FB кабинет 3", .blue, "📘", 0, ["рабочий"], "рабочий"), ("Google Ads", .green, "🟢", 0, ["рабочий"], "рабочий"),
            ("TikTok Ads", .pink, "🎵", 0, ["новый"], ""), ("Клиент Альфа", .purple, "🤝", 1, ["клиент"], "рабочий"),
            ("Клиент Бета", .purple, "🤝", 1, ["клиент"], ""), ("Магазин", .orange, "🛍️", 1, [], ""),
            ("Instagram", .pink, "📸", 2, ["соцсети"], "рабочий"), ("Telegram Web", .teal, "✈️", 2, ["соцсети"], ""),
            ("X / Twitter", .yellow, "🐦", 2, ["соцсети", "бан"], "бан"), ("Почта", .red, "✉️", 2, [], ""),
        ]
        for (i, d) in demo.enumerated() where !app.profiles.active.contains(where: { $0.name == d.0 }) {
            let p = app.profiles.create(name: d.0)
            let pxID: UUID? = live.isEmpty ? nil : live[i % live.count]
            var fp = FingerprintGenerator.make(seed: UInt32(100 + i), proxy: pxID.flatMap { app.proxies.proxy($0) })
            fp.mode = .custom
            app.profiles.update(p.id) {
                $0.color = d.1; $0.icon = d.2; $0.groupID = groups[d.3].id; $0.status = d.5
                $0.proxyID = pxID; $0.fingerprintJSON = fp.json
            }
            if !d.4.isEmpty { app.profiles.setTags(p.id, d.4) }
        }
        NSLog("Kaban seed: proxies \(proxyIDs.count), live \(live.count), profiles \(app.profiles.active.count)")
    }
}
#endif
