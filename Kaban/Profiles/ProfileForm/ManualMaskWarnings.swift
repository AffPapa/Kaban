import AppKit

/// Предупреждения маскировки «Вручную»: то, что человек выставил руками и что сайт может заметить как нестыковку.
/// В режимах «Авто» и «Выключена» их нет: там программа подбирает устройство сама или ничего не подменяет.
/// Показываются в карточке профиля вместе с остальными, в разделе «Что может заметить сайт».
enum ManualMask {
    /// Окно браузера по умолчанию, пока своё окно профиля ни разу не открывали (`BrowserWindowController`).
    static let defaultWindow = NSSize(width: 1280, height: 820)

    /// Первый язык системы — его WebKit шлёт сайтам в заголовке запроса. Подменяется в тестах.
    nonisolated(unsafe) static var systemLanguage: () -> String = { Locale.preferredLanguages.first ?? "" }

    /// Основная часть кода языка: «de-DE» → «de», «pt_BR» → «pt».
    static func primary(_ language: String) -> String {
        String(language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }

    /// Экран, который маскировка на самом деле сообщит сайту при таком окне: не меньше окна по ширине и не меньше
    /// окна вместе со строкой меню по высоте (то же правило, что в `ShieldScript`: `Math.max(C.w, outerWidth)` и
    /// `Math.max(C.h, outerHeight + C.mb)`).
    static func reportedScreen(_ c: FingerprintConfig, window: NSSize) -> NSSize {
        NSSize(width: max(CGFloat(c.screenWidth), window.width.rounded()),
               height: max(CGFloat(c.screenHeight), window.height.rounded() + CGFloat(c.menuBar)))
    }

    /// `seen` — экран, который увидит сайт вместо заданного (`reportedScreen`).
    static func screenText(screen: NSSize, window: NSSize, seen: NSSize) -> String {
        // Числа — как их пишут в размерах экрана, без разделителя разрядов («1280», не «1 280»).
        let s = "\(Int(screen.width))×\(Int(screen.height))", w = "\(Int(window.width))×\(Int(window.height))"
        let r = "\(Int(seen.width))×\(Int(seen.height))"
        return String(localized: "Экран устройства (\(s)) меньше окна профиля (\(w)) — сайт увидит не заданный экран, а экран по размеру окна: \(r), и он будет меняться вместе с окном. Уменьшите окно или задайте экран больше")
    }

    static func languageText(device: String, system: String) -> String {
        String(localized: "Язык устройства (\(device)) разойдётся с заголовком запроса (\(system)): скрипты страниц увидят один язык, а сервер сайта — другой")
    }

    /// Общий текст про язык из `FingerprintGenerator.warnings` — точное предупреждение его заменяет.
    static var generalLanguageText: String {
        String(localized: "Язык меняется только для скриптов страниц; в запросах сайтам браузер сообщает язык macOS")
    }

    /// Экран устройства меньше окна профиля (по высоте — окна вместе со строкой меню): окно не может быть больше
    /// экрана, на котором стоит, и маскировка сообщит сайту экран по размеру окна, а не заданный.
    static func screenSmaller(_ c: FingerprintConfig, window: NSSize) -> Bool {
        reportedScreen(c, window: window) != NSSize(width: c.screenWidth, height: c.screenHeight)
    }

    /// Язык устройства и язык системы — разные языки («de-DE» и «de-AT» — один).
    static func languageDiffers(_ c: FingerprintConfig, systemLanguage: String) -> Bool {
        let device = primary(c.language), system = primary(systemLanguage)
        return !device.isEmpty && !system.isEmpty && device != system
    }

    /// Предупреждения режима «Вручную» (чистая функция). В других режимах — пусто.
    static func warnings(_ c: FingerprintConfig, window: NSSize, systemLanguage: String) -> [String] {
        guard c.mode == .custom else { return [] }
        var w: [String] = []
        if screenSmaller(c, window: window) {
            w.append(screenText(screen: NSSize(width: c.screenWidth, height: c.screenHeight), window: window,
                                seen: reportedScreen(c, window: window)))
        }
        if languageDiffers(c, systemLanguage: systemLanguage) {
            w.append(languageText(device: c.language, system: systemLanguage))
        }
        return w
    }

    /// Размер окна профиля: открытое окно — его настоящий размер (и на весь экран тоже: сайт видит именно его);
    /// нет — каким окно оставили в прошлый раз; нет — окно по умолчанию.
    @MainActor
    static func windowSize(for profileID: UUID) -> NSSize {
        if let w = BrowserApp.shared.windows.topWindow(of: profileID)?.window { return w.frame.size }
        return WindowFrameMemory.stored(profileID)?.size ?? defaultWindow
    }

    /// Общие предупреждения маскировки вместе с предупреждениями режима «Вручную». Точное предупреждение про язык
    /// заменяет общее («язык меняется только для скриптов»): об одном и том же дважды не говорим.
    @MainActor
    static func merged(_ base: [String], config c: FingerprintConfig, profileID: UUID) -> [String] {
        let own = warnings(c, window: windowSize(for: profileID), systemLanguage: systemLanguage())
        guard !own.isEmpty else { return base }
        var out = base
        if languageDiffers(c, systemLanguage: systemLanguage()) { out.removeAll { $0 == generalLanguageText } }
        return out + own
    }
}
