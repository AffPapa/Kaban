import Foundation

/// Справочники для условий фильтра, которых нет в самом профиле: страна и состояние прокси по его номеру,
/// непрочитанное. Всё лежит в памяти и пересчитывается, только когда прокси менялись, — проверка профиля
/// по условию не ходит ни в базу, ни в сеть и не перебирает список прокси заново на каждую строку.
@MainActor
final class ProfileFilterData {
    static let shared = ProfileFilterData()

    private var observers: [NSObjectProtocol] = []
    private var proxyStale = true
    private var proxyStoreID: ObjectIdentifier?
    private var byProxy: [UUID: (state: ProfileRow.ProxyState, country: String)] = [:]
    private var _countries: [String] = []
    /// Сколько раз справочник прокси пересобирался (для тестов).
    private(set) var rebuilds = 0

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .kabanProxiesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.proxyStale = true }
        })
        // Число непрочитанного сменилось: таблицу с условием «есть непрочитанное» нужно пересчитать (без условия — нет).
        observers.append(nc.addObserver(forName: .kabanUnreadChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let model = ProfilesWindow.model
                guard model.quickFilter.unread else { return }
                model.invalidateRows()
                if ProfilesModel.pultHidden() { model.markStale() } else { model.redrawNow() }
            }
        })
    }

    private func refresh() {
        let store = BrowserApp.shared.proxies
        let sid = ObjectIdentifier(store)
        guard proxyStale || sid != proxyStoreID else { return }
        proxyStale = false
        proxyStoreID = sid
        byProxy = [:]
        var codes = Set<String>()
        for px in store.proxies {
            let code = px.lastCountryCode.uppercased()
            byProxy[px.id] = (ProfileSearch.rowState(px.lastStatus), code)
            if !code.isEmpty { codes.insert(code) }
        }
        _countries = codes.sorted { Self.countryName($0).localizedStandardCompare(Self.countryName($1)) == .orderedAscending }
        rebuilds += 1
    }

    /// Код страны прокси («DE»); прокси нет, он удалён или ещё не проверен — пустая строка.
    func country(ofProxy id: UUID?) -> String {
        guard let id else { return "" }
        refresh()
        return byProxy[id]?.country ?? ""
    }

    /// Состояние прокси профиля — то же, что в строке таблицы.
    func proxyState(_ id: UUID?) -> ProfileRow.ProxyState {
        guard let id else { return .none }
        refresh()
        return byProxy[id]?.state ?? .none
    }

    /// Страны, которые есть у сохранённых прокси (для меню фильтра), по алфавиту названий.
    var countries: [String] { refresh(); return _countries }

    func unreadCount(_ profile: UUID) -> Int { UnreadCenter.shared.count(forProfile: profile) }

    /// Название страны на языке интерфейса; незнакомый код показывается как есть.
    static func countryName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }
}
