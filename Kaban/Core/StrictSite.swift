import Foundation
import WebKit

/// «Строгий режим» сайта и сигнал «не продавать мои данные» — настройки движка на один переход главной страницы
/// (`WKWebpagePreferences`), а не скрипт: сайт не может их обойти своими правилами безопасности или заранее испорченным окном.
///
/// Включаются только человеком и только на сайт. Сами не включаются никогда, даже там, где маскировка неполная:
/// без звонков, WebGL, WebAssembly и ещё сотни имён посетитель виден как «Mac в режиме блокировки», а таких мало —
/// автомат сделал бы профиль заметнее (замер — `docs/redesign/записки/V6.md`).
///
/// Хранятся в настройках сайта профиля: уходят с профилем и по «Стереть данные этого сайта», частное окно держит их в памяти.
@MainActor
enum StrictSite {
    static let strictKey = "strict"
    static let signalKey = "gpc"

    /// Есть ли режим в этой macOS (26.4 и новее). Нет — строки в окошке щита нет.
    static var isAvailable: Bool { if #available(macOS 26.4, *) { true } else { false } }
    /// Есть ли сигнал в этой macOS (27 и новее).
    static var isSignalAvailable: Bool { if #available(macOS 27.0, *) { true } else { false } }

    static func isOn(_ ref: ProfileRef, host: String?) -> Bool { flag(ref, host, strictKey) }
    static func setOn(_ ref: ProfileRef, host: String?, _ on: Bool) { set(ref, host, strictKey, on) }
    static func isSignalOn(_ ref: ProfileRef, host: String?) -> Bool { flag(ref, host, signalKey) }
    static func setSignalOn(_ ref: ProfileRef, host: String?, _ on: Bool) { set(ref, host, signalKey, on) }

    /// Настройки перехода главной страницы на `url`. Не ослабляет ничего: выключено у нас — остаётся как решила система
    /// (в «Режиме блокировки» macOS строгим будет всё). Встроенные страницы и `about:` не трогаем.
    static func apply(to preferences: WKWebpagePreferences, ref: ProfileRef, url: URL) {
        guard let host = url.host, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        if #available(macOS 26.4, *), isOn(ref, host: host) { preferences.securityRestrictionMode = .lockdown }
        if #available(macOS 27.0, *), isSignalOn(ref, host: host) { preferences.globalPrivacyControlEnabled = true }
    }

    private static func flag(_ ref: ProfileRef, _ host: String?, _ key: String) -> Bool {
        host?.isEmpty == false && BrowserApp.shared.siteSettings.value(ref, host: host, key: key) == "1"
    }

    private static func set(_ ref: ProfileRef, _ host: String?, _ key: String, _ on: Bool) {
        guard host?.isEmpty == false else { return }
        BrowserApp.shared.siteSettings.set(ref, host: host, key: key, on ? "1" : nil)
    }
}
