import AppKit
import WebKit

/// Тема окон Kaban: как в macOS, всегда светлая или всегда тёмная.
///
/// Сайтам тема не видна. Страница узнаёт светлую или тёмную тему из вида своего `WKWebView`, а он берёт её у программы;
/// без закрепления смена темы Kaban разом поменяла бы ответ `prefers-color-scheme` во всех открытых профилях —
/// по одновременной перемене их легко связать. Поэтому страницы закреплены за темой macOS (`SitePagesLook`).
enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "Как в системе")
        case .light: String(localized: "Светлая")
        case .dark: String(localized: "Тёмная")
        }
    }

    var systemImage: String {
        switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" }
    }

    static let key = "look.theme"

    /// Выбор человека; незнакомое значение — «Как в системе».
    @MainActor static var current: AppTheme {
        get { BrowserApp.shared.database.setting(key).flatMap(AppTheme.init(rawValue:)) ?? .system }
        set {
            guard newValue != current else { return }
            BrowserApp.shared.database.setSetting(key, newValue == .system ? nil : newValue.rawValue)
            apply()
        }
    }

    private var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// При запуске (`BrowserApp.start`) и при каждой смене темы.
    /// Порядок важен: страницы закрепляются раньше, чем меняется программа, и отпускаются позже, —
    /// иначе сайт успел бы получить событие «тема сменилась».
    @MainActor static func apply() {
        let theme = current
        SitePagesLook.watchSystem()
        if theme != .system { SitePagesLook.pinAll() }
        NSApp.appearance = theme.appearance
        if theme == .system { SitePagesLook.releaseAll() }
        BrowserLook.reloadStartPages()   // свои страницы рисуются под тему Kaban
    }
}

/// Какую тему видят сайты: всегда ту, что в macOS, какой бы ни была тема Kaban.
@MainActor
enum SitePagesLook {
    private struct Entry { weak var view: WKWebView?; let isPrivate: Bool }
    private static var entries: [ObjectIdentifier: Entry] = [:]
    private static var watching = false
    private static var styleWatch: SystemStyleWatch?
    private static var appWatch: NSKeyValueObservation?

    /// Каждая страница с сайтами проходит здесь при создании: вкладка, прогрев, режим чтения.
    static func register(_ view: WKWebView, isPrivate: Bool) {
        entries = entries.filter { $0.value.view != nil }
        entries[ObjectIdentifier(view)] = Entry(view: view, isPrivate: isPrivate)
        if isPrivate { watchSystem() }
        if isPrivate || AppTheme.current != .system { pin(view) }
    }

    static func pinAll() { for e in entries.values { if let v = e.view { pin(v) } } }
    static func releaseAll() {
        for e in entries.values { if let v = e.view { if e.isPrivate { pin(v) } else { v.appearance = nil } } }
    }

    /// Частное окно тёмное при любой теме, но сайт и в нём видит тему macOS, как в обычном: ответ не зависит от вида окна.
    private static func pin(_ view: WKWebView) {
        let name: NSAppearance.Name = systemIsDark ? .darkAqua : .aqua
        if view.appearance?.name != name { view.appearance = NSAppearance(named: name) }
    }

    /// Тёмная ли сейчас macOS. Пока у программы нет своей темы, это её собственный вид; со своей — запись системы в общих настройках.
    static var systemIsDark: Bool { readSystem() }
    /// Подменяется в тестах: тему Mac проверка не переключает.
    static var readSystem: @MainActor () -> Bool = systemStyle
    static func systemStyle() -> Bool {
        NSApp.appearance == nil ? NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua : styleSaysDark
    }
    static var styleSaysDark: Bool { UserDefaults.standard.string(forKey: SystemStyleWatch.key)?.lowercased() == "dark" }

    /// macOS сменила тему (вручную или по расписанию), а у Kaban своя: страницы должны перейти вслед за macOS.
    static func watchSystem() {
        guard !watching else { return }
        watching = true
        styleWatch = SystemStyleWatch()
        // Без своей темы вид программы меняется позже записи macOS: частные страницы ждут именно его.
        appWatch = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { if AppTheme.current == .system { releaseAll() } } }
        }
        for name in [NSColor.systemColorsDidChangeNotification, NSApplication.didBecomeActiveNotification] { NotificationCenter.watch(name) { systemChanged() } }
    }
    static func systemChanged() { if AppTheme.current == .system { releaseAll() } else { pinAll() } }

    // MARK: Свои страницы

    /// Своя страница (новая вкладка, ошибка, «Что видит сайт», чтение) — под тему Kaban. Вид самого `WKWebView` при этом
    /// не трогаем: в нём же откроется следующий сайт. Меняется только текст стилей нашей страницы, сайту он не виден.
    static func themed(_ html: String, theme: AppTheme? = nil, isPrivate: Bool = false) -> String {
        let theme = isPrivate ? .dark : theme ?? AppTheme.current   // частное окно тёмное всегда
        guard theme != .system else { return html }
        var out = html
        // Только первое вхождение: стили у наших страниц в начале, дальше может идти чужой текст (режим чтения).
        if let r = out.range(of: "color-scheme:light dark") { out.replaceSubrange(r, with: "color-scheme:" + theme.rawValue) }
        if let r = out.range(of: "@media(prefers-color-scheme:dark)") { out.replaceSubrange(r, with: theme == .dark ? "@media all" : "@media not all") }
        return out
    }
}

/// Следит за записью macOS о тёмной теме.
private final class SystemStyleWatch: NSObject {
    static let key = "AppleInterfaceStyle"
    override init() {
        super.init()
        UserDefaults.standard.addObserver(self, forKeyPath: Self.key, options: [], context: nil)
    }
    deinit { UserDefaults.standard.removeObserver(self, forKeyPath: Self.key) }
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { SitePagesLook.systemChanged() } }
    }
}
