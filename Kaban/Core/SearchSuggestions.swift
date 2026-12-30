import Foundation

/// Подсказки поисковика: одна сессия на профиль (одно соединение через прокси, а не новое на каждую букву),
/// заголовок как у Safari (без «Kaban/… CFNetwork/… Darwin/…»), язык профиля.
@MainActor
final class SearchSuggestions {
    static let shared = SearchSuggestions()
    /// Пауза после последней буквы, прежде чем спросить поисковик.
    static let typingDelay: UInt64 = 250_000_000
    /// Сколько сессий держим: подсказки нужны в паре профилей сразу, старые (смена прокси, закрытые профили) закрываем.
    static let maxSessions = 6
    private var sessions: [String: URLSession] = [:]
    /// Порядок использования ключей: последний — самый свежий.
    private var order: [String] = []
    var sessionCount: Int { sessions.count }

    func session(for ctx: TabContext?) -> URLSession {
        let key = (ctx.map { "\($0.ref)" } ?? "none") + "|" + (ctx?.proxy?.cacheKey ?? "direct") + "|" + (ctx?.language ?? "")
        order.removeAll { $0 == key }
        order.append(key)
        if let s = sessions[key] { return s }
        let s = URLSession(configuration: AppRequests.configuration(proxy: ctx?.proxy, language: ctx?.language, timeout: 3),
                           delegate: ProxyAuthDelegate(proxy: ctx?.proxy), delegateQueue: nil)
        sessions[key] = s
        while order.count > Self.maxSessions {
            sessions.removeValue(forKey: order.removeFirst())?.finishTasksAndInvalidate()
        }
        return s
    }

    /// Похожее на адрес (кабинеты, ссылки со входом) поисковику не отправляем.
    static func shouldQuery(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        if t.contains("://") || AddressParser.carriesParameters(t) { return false }
        guard case .search? = AddressParser.parse(t) else { return false }   // адрес и «data:…» — не запрос
        return true
    }

    func fetch(_ url: URL, context: TabContext?) async -> [String]? {
        // Вкладка без сети (профиль удалён или ворота прокси закрыты): подсказки — тоже запрос от имени профиля.
        // Без вкладки неизвестно, чей это запрос и через какой прокси ему идти: набранный текст никуда не отправляем.
        guard let context, !context.isUnavailable else { return nil }
        guard let (data, _) = try? await session(for: context).data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count > 1 else { return nil }
        if let arr = json[1] as? [String] { return arr }
        if let arr = json[1] as? [[Any]] { return arr.compactMap { $0.first as? String } }
        return nil
    }
}
