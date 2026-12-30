// Имя программы. Короткое — в строке меню и заголовках окон (CFBundleName; у строки меню предел около 16 знаков).
// Полное — как в App Store: подпись в Dock, Finder и Launchpad (CFBundleDisplayName), окно «О программе», лист приветствия.
// Полное имя под значком живёт в переводах пакета (`InfoPlist.strings`); в самом `Info.plist` оно равно имени файла
// `Kaban.app` — иначе система переводы не берёт. Идентификатор, имя файла и папки данных от имени не зависят.
import AppKit
import SwiftUI

enum AppName {
    static let short = "Kaban"
    static let full = "Kaban: Browser & Workspace"

    /// Окно «О программе» с полным именем (системное показало бы короткое из пакета).
    @MainActor static func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: aboutOptions)
    }

    @MainActor static var aboutOptions: [NSApplication.AboutPanelOptionKey: Any] { [.applicationName: full, .applicationIcon: AppLogo.image] }
}

/// Логотип внутри программы: лист приветствия, экран замка, окно «О программе» (из шапки левого меню убран 29.12.2026).
/// Своя картинка из `Assets.xcassets` (светлая и тёмная), а не значок программы от системы: macOS хранит значки
/// в своей памяти и после смены значка может ещё долго отдавать прежний. Картинки делает `scripts/make-logo.swift`.
enum AppLogo {
    static let assetName = "AppLogo"

    /// Для AppKit: картинка сама выбирает светлый или тёмный вариант по теме окна, в котором рисуется.
    @MainActor static var image: NSImage { NSImage(named: assetName) ?? NSImage() }

    /// Для SwiftUI: квадрат со стороной `side`.
    static func view(_ side: CGFloat) -> some View {
        Image(assetName).resizable().interpolation(.high).frame(width: side, height: side).accessibilityHidden(true)
    }
}
