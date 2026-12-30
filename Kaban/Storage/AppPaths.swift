// Папки программы в песочнице: база, копии, временные файлы.
import Foundation

enum AppPaths {
    /// Идентификатор настоящего браузера: сборка для людей и ручной запуск отладочной сборки. Его контейнер —
    /// `~/Library/Containers/com.github.affpapa.kaban` — это данные владельца.
    static let ownerBundleID = "com.github.affpapa.kaban"
    /// Идентификатор этой копии программы. У сборки для прогонов проверок он свой (`project.yml`, вид сборки `Test`),
    /// поэтому у неё свой контейнер, свои настройки и свои записи Связки ключей — данных владельца она не касается.
    static let bundleID = Bundle.main.bundleIdentifier ?? ownerBundleID
    /// Эта копия работает с данными владельца (а не в отдельном контейнере для проверок).
    static var usesOwnerData: Bool { bundleID == ownerBundleID }

    /// ~/Library/Containers/<id>/Data/Library/Application Support/Kaban (в песочнице)
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Kaban", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            // Дальше база не откроется и человек увидит окно «Повторить / Выйти» с причиной.
            NSLog("Kaban: не удалось создать папку данных %@: %@", dir.path, String(describing: error))
        }
        return dir
    }()

    static var database: URL { support.appendingPathComponent("kaban.sqlite") }
}
