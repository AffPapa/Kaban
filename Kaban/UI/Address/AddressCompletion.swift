import Foundation

/// Дописывание адреса прямо в строке: «goo» → «google.com» (хвост выделен). Чистая логика — проверяется тестами.
enum AddressCompletion {
    /// Адрес без схемы и «www.» — так его набирают.
    static func bare(_ url: String) -> String {
        var s = url
        for p in ["https://", "http://"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        return SiteHost.withoutWWW(s, ignoringCase: true)
    }

    /// Что дописать к набранному. Без «/» — только до домена, как в Safari; с «/» — до полного адреса.
    /// Набранное сохраняется как есть (регистр не меняем), дописывается только хвост.
    static func complete(_ typed: String, candidates: [String]) -> String? {
        let t = typed
        guard t.count >= 1, !t.contains(" "), !t.hasPrefix("kaban") else { return nil }
        let needle = bare(t).lowercased()
        guard !needle.isEmpty else { return nil }
        for c in candidates {
            var b = bare(c)
            if !needle.contains("/") { b = String(b.prefix { $0 != "/" && $0 != "?" && $0 != "#" }) }
            else if b.hasSuffix("/") { b.removeLast() }
            guard b.count > needle.count, b.lowercased().hasPrefix(needle) else { continue }
            let full = t + String(b.dropFirst(needle.count))
            // Путь и параметры дописываем только тому же серверу: «example.test/pa» не получит хвост, сохранённый
            // от «www.example.test» (или от другой схемы, другого порта) — тот адрес остаётся отдельной строкой списка.
            if needle.contains("/"), !sameServer(full, c) { continue }
            return full
        }
        return nil
    }

    /// Дописанное откроется на том же сервере, что и сохранённый адрес: схема, полное имя и порт совпадают.
    static func sameServer(_ completed: String, _ saved: String) -> Bool {
        guard case .url(let a)? = AddressParser.parse(completed), let b = URL(string: saved) else { return false }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && a.port == b.port
    }
}
