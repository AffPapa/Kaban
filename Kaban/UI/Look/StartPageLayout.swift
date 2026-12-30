import Foundation

/// Блоки страницы новой вкладки сверху вниз.
enum StartPageBlock: String, CaseIterable, Codable, Identifiable {
    case proxy, favorites, bookmarks, top
    var id: String { rawValue }

    var title: String {
        switch self {
        case .proxy: String(localized: "Состояние прокси")
        case .favorites: String(localized: "Избранное")
        case .bookmarks: String(localized: "Закладки")
        case .top: String(localized: "Часто посещаемые")
        }
    }

    /// Закладки по умолчанию выключены: страница у тех, кто ничего не настраивал, остаётся прежней.
    var shownByDefault: Bool { self != .bookmarks }
}

/// Что показывать в новой вкладке — одно на все профили. Запись терпит мусор: чужие имена пропускаются,
/// новый блок следующей версии получает своё значение по умолчанию.
struct StartPageLayout: Codable, Equatable {
    /// Пустая страница: ни одного блока, даже «С чего начать».
    var blank = false
    /// Только то, что человек поменял: имя блока → показывать ли.
    var changed: [String: Bool] = [:]
    static let key = "look.startPage"

    init(blank: Bool = false, changed: [String: Bool] = [:]) { (self.blank, self.changed) = (blank, changed) }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(blank: (try? c.decodeIfPresent(Bool.self, forKey: .blank)) ?? false,
                  changed: (try? c.decodeIfPresent([String: Bool].self, forKey: .changed)) ?? [:])
    }

    @MainActor static var current: StartPageLayout {
        get { BrowserApp.shared.database.json(key) ?? StartPageLayout() }
        set {
            guard newValue != current else { return }
            BrowserApp.shared.database.setJSON(key, newValue == StartPageLayout() ? nil : newValue)
            BrowserLook.reloadStartPages()
        }
    }

    func shows(_ b: StartPageBlock) -> Bool { !blank && (changed[b.rawValue] ?? b.shownByDefault) }

    mutating func set(_ b: StartPageBlock, shown: Bool) { changed[b.rawValue] = shown == b.shownByDefault ? nil : shown }
}
