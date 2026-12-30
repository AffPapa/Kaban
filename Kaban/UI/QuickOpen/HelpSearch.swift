import Foundation

/// Справка в ⌘K: разделы страницы kaban://help. Находятся по заголовку и по словам внутри, открываются сразу на нужном месте.
@MainActor
enum HelpSearch {
    struct Section: Equatable {
        let id: String
        let title: String
        let text: String
    }

    /// Короче — под запрос подходит половина справки.
    nonisolated static let minQuery = 3

    /// Страница лежит в программе и не меняется — разбирается один раз за запуск.
    static let sections: [Section] = InternalPages.pageFile("help").flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(parse) ?? []

    static let items: [QuickOpenItem] = sections.map { s in
        // Каждое слово раздела — по разу: искать в целом тексте на каждую букву в разы дороже.
        let words = Set(s.text.split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= minQuery }.map { QuickOpenText.fold(String($0)) })
        return QuickOpenItem(id: "help:\(s.id)", group: .help, symbol: "questionmark.circle", title: s.title, action: .help(s.id), keywords: words.sorted())
    }

    /// Разделы — от заголовка `<h2 id=…>` до следующего `<h2`.
    nonisolated static func parse(_ html: String) -> [Section] {
        html.components(separatedBy: "<h2").dropFirst().compactMap { part in
            guard let m = part.firstMatch(of: /^ id=([a-z]+)>(.*?)<\/h2>/) else { return nil }
            return Section(id: String(m.1), title: plain(String(m.2)), text: plain(String(part[m.range.upperBound...])))
        }
    }

    nonisolated private static func plain(_ html: String) -> String {
        var s = html.replacing(/<[^>]*>/, with: " ")
        for (code, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&nbsp;", " "), ("&amp;", "&")] { s = s.replacingOccurrences(of: code, with: char) }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Справка — в открытой вкладке справки, иначе новой вкладкой переднего окна (любого профиля), иначе новым окном.
    static func open(_ section: String? = nil) {
        let app = BrowserApp.shared
        let url = URL(string: "kaban://help" + (section.map { "#" + $0 } ?? ""))!
        guard let wc = app.windows.frontmost else { app.windows.openWindow(profile: nil, urls: [url]); return }
        if let t = wc.tabs.first(where: { $0.url?.absoluteString.hasPrefix("kaban://help") == true }) {
            wc.select(t)
            if section != nil { t.load(url) }
        } else {
            wc.newTab(url: url, select: true)
        }
        wc.window?.makeKeyAndOrderFront(nil)
    }
}
