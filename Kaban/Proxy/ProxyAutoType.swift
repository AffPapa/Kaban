// Тип прокси определяется сам: какие прокси ждут подбора типа и в каком порядке типы пробуются.
import Foundation

/// «Определить сам»: тип прокси (HTTP, SOCKS5, HTTPS) находит проверка.
///
/// Правило подбора:
/// - тип в строке не назван и человек его не выбрал (`ProxyParser.Parsed.autoType`) — проверка пробует по очереди
///   HTTP → SOCKS5 → HTTPS и записывает тот, что ответил; пометка «тип не назван» снимается после первой удачи.
///   Все типы подряд идут на первой проверке и по «Проверить» из раздела «Прокси»; автоматические перепроверки
///   (замена неответившего, открытие профиля) — одним записанным типом;
/// - тип назван явно — пробуется только он. Одно исключение: у HTTPS не сложилось защищённое соединение
///   («Ошибка защищённого соединения») — один раз пробуются HTTP и SOCKS5, ответивший записывается;
/// - названный явно HTTP или SOCKS5 другими типами не подменяется никогда.
///
/// Логин и пароль при подборе уходят только тому же серверу и порту, что записаны у прокси, и только в ответ на его
/// собственный вопрос (HTTP «407», выбор входа по паролю у SOCKS5) — то есть серверу, который говорит на этом типе.
/// У HTTP и SOCKS5 они идут без шифрования — так устроены сами эти типы; об исключении для HTTPS сказано в справке.
/// Запросы подбора — те же запросы проверки: только через проверяемый прокси, мимо него ничего.
///
/// Пометки хранятся в настройках (`UserDefaults`), а не в базе: схема базы не меняется.
@MainActor
enum ProxyAutoType {
    static let key = "proxies.autoType"
    /// Выбор в листе «Добавить прокси»: «auto» (определить самому) или название типа. Прежний ключ
    /// `proxyPasteDefaultProtocol` не читается: запомненный в нём HTTPS и записывал строки без типа как HTTPS.
    static let choiceKey = "proxyPasteTypeChoice"
    static let auto = "auto"

    /// Тип для строк без типа, выбранный человеком; nil — «Определить сам» (так по умолчанию).
    static var choice: ProxyProtocol? {
        get { ProxyProtocol(rawValue: UserDefaults.standard.string(forKey: choiceKey) ?? auto) }
        set { UserDefaults.standard.set(newValue?.rawValue ?? auto, forKey: choiceKey) }
    }

    private static var cache: Set<String>?
    private static var ids: Set<String> {
        if let cache { return cache }
        let read = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        cache = read
        return read
    }
    private static func store(_ now: Set<String>) {
        cache = now
        UserDefaults.standard.set(now.sorted(), forKey: key)
    }

    /// Тип этого прокси не назван: проверка подбирает его сама.
    static func isAuto(_ id: UUID) -> Bool { ids.contains(id.uuidString) }
    static func mark(_ list: some Sequence<UUID>) { store(ids.union(list.map(\.uuidString))) }
    /// Тип найден (или человек выбрал его сам в карточке прокси) — больше не подбирается.
    static func clear(_ list: some Sequence<UUID>) {
        let now = ids.subtracting(list.map(\.uuidString))
        if now != ids { store(now) }
    }
    /// Прокси удалён.
    static func forget(_ list: some Sequence<UUID>) {
        clear(list)
        for id in list { found[id] = nil; asked.remove(id) }
    }

    /// Кого человек сам попросил проверить (раздел «Прокси»): у такого прокси без названного типа подбор идёт заново,
    /// даже если прошлая проверка уже была. Отметка снимается первой же проверкой.
    static var asked = Set<UUID>()

    /// Какой тип проверка нашла сама в этом запуске программы — для слов «тип определён: HTTP» в строке прокси.
    static var found: [UUID: ProxyProtocol] = [:]

    /// Порядок подбора для прокси без названного типа.
    nonisolated static let order: [ProxyProtocol] = [.http, .socks5, .https]

    /// С чего начинает проверка: без названного типа — весь порядок, с названным — только он.
    nonisolated static func plan(recorded: ProxyProtocol, auto: Bool) -> [ProxyProtocol] { auto ? order : [recorded] }

    /// Что пробовать после «Ошибки защищённого соединения» у явно названного типа: только у HTTPS.
    nonisolated static func afterSecureFailure(_ recorded: ProxyProtocol) -> [ProxyProtocol] {
        recorded == .https ? [.http, .socks5] : []
    }

    enum Verdict: Equatable {
        /// Сервер говорит на этом типе, но отказал (логин, код ошибки, непонятный ответ): тип найден, другие не нужны.
        case speaks
        /// Дело не в типе (порт закрыт, адрес не найден, нет интернета, нет пароля): другие типы не помогут.
        case dead
        /// Похоже на «не тот тип»: пробовать следующий. `secure` — не сложилось защищённое соединение.
        case tryNext(secure: Bool)
    }

    nonisolated static func verdict(_ error: Error) -> Verdict {
        guard let known = error as? ProxyCheckError else { return .tryNext(secure: false) }
        switch known {
        case .auth, .noPassword, .http, .badAnswer: return .speaks
        case .passwordMissing, .offline, .noProxy: return .dead
        case .network(let text):
            if text == ProxyChecker.authRefused { return .speaks }
            if text == ProxyChecker.cannotConnect || text == ProxyChecker.hostNotFound { return .dead }
            return .tryNext(secure: text == ProxyChecker.secureFailure)
        }
    }

    /// Слова в строке прокси и в итоге проверки.
    static func foundText(_ proto: ProxyProtocol) -> String { String(localized: "тип определён: \(proto.title)") }
}
