import AppKit
import WebKit

/// Разогрев WebKit после запуска (PP3-3): пустая страница без адреса в несохраняемом хранилище один раз поднимает WebKit
/// и его общие процессы, пока человек смотрит на пульт. В сеть не ходит (адреса и содержимого нет), хранилищ профилей,
/// их прокси и их процессов страниц не касается: хранилище своё, временное и без прокси, процесс страниц — свой.
/// Страница никуда не вставляется и отпускается сама через `life` секунд. В тестах и проверочном запуске не работает
/// (`force` — только для замера и сторожа). Сам вызов занимает главный поток на 60–80 мс; зовётся первым делом при запуске,
/// до чтения базы и возврата окон (`AppDelegate`, KK40): первое окно профиля за запуск без разогрева — 429–1303 мс, следующие — 181.
@MainActor
enum WebKitWarmup {
    private(set) static var page: WKWebView?
    /// Сколько страница живёт, если загрузка пустого текста так и не закончилась.
    static var life: TimeInterval = 3

    static var isRunning: Bool { page != nil }

    static func start(force: Bool = false) {
        guard page == nil, force || (NSClassFromString("XCTestCase") == nil && SmokeTest.requestedURL() == nil) else { return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        view.loadHTMLString("", baseURL: nil)
        page = view
        DispatchQueue.main.asyncAfter(deadline: .now() + life) { page = nil }
    }
}
