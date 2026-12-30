import AppKit

/// Папка материалов: одна на все профили — картинки и тексты для публикаций. Лежит в «Загрузках»: туда у Kaban уже
/// есть доступ, поэтому он не теряется после перезапуска и нового права не нужно.
///
/// Папка появляется, когда её открыли первый раз. Пока её нет или она пуста, окно выбора файла на сайте
/// открывается обычным порядком.
@MainActor
enum MaterialsFolder {
    /// Имя созданной папки: сменили язык программы — папка остаётся прежней.
    static let nameKey = "materialsFolder"
    // Подменяются в тестах.
    static var parent: () -> URL = {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
    }
    static var reveal: (URL) -> Void = { NSWorkspace.shared.open($0) }

    static var url: URL {
        let saved = BrowserApp.shared.database.setting(nameKey) ?? ""
        let ok = !saved.isEmpty && !saved.hasPrefix(".") && !saved.contains("/")
        return parent().appendingPathComponent(ok ? saved : String(localized: "Материалы Kaban"), isDirectory: true)
    }

    private static func isFolder(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// Папка; нет её — создаётся.
    static func prepare() throws -> URL {
        let u = url
        if !isFolder(u) { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        BrowserApp.shared.database.setSetting(nameKey, u.lastPathComponent)
        return u
    }

    /// Где открыть окно выбора файла; nil — там, где решит система.
    static func panelDirectory() -> URL? {
        let u = url
        guard isFolder(u), let list = try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
              !list.isEmpty else { return nil }
        return u
    }

    static func open() {
        do { reveal(try prepare()) } catch {
            AppFocus.beep()
            Toast.show("Не удалось создать папку материалов в «Загрузках»", in: BrowserApp.shared.windows.frontmost?.window, isError: true)
        }
    }
}

extension AppActions {
    @objc func openMaterials(_ sender: Any?) { MaterialsFolder.open() }
}
