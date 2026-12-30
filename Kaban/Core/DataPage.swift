import AppKit

/// Встроенная страница «Ваши данные только на этом Mac» (kaban://data): что и где хранится, какие запросы программа
/// делает в сети сама и как передать профиль. Файлы — `Resources/Pages/data.html` и `data-en.html`, отдаёт их
/// `InternalPages`. Открывается из меню «Справка», со страницы справки и из политики приватности.
@MainActor
final class DataPage: NSObject {
    static let shared = DataPage()
    static let url = URL(string: "kaban://data")!

    /// Вкладкой во фронтальном окне браузера (уже открыта — показать её), иначе — новым окном. Как «Справка Kaban».
    @objc func show(_ sender: Any?) {
        let app = BrowserApp.shared
        if let wc = app.windows.frontmost {
            if let t = wc.tabs.first(where: { $0.url?.absoluteString.hasPrefix(Self.url.absoluteString) == true }) { wc.select(t) }
            else { wc.newTab(url: Self.url, select: true) }
            wc.window?.makeKeyAndOrderFront(nil)
        } else {
            app.windows.openWindow(profile: nil, urls: [Self.url])
        }
    }
}
