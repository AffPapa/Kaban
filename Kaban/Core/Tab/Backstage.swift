import AppKit
import WebKit

/// Место за краем экрана для страниц, которые грузятся без окна: чат «Всегда на связи» после запуска Kaban и вкладка,
/// ненадолго разбуженная «Сном с пробуждением». Без окна страница считает себя скрытой и нулевой ширины: веб-версия
/// Telegram в таком виде не дорисовывается вовсе (опыт 25.12.2026: пусто и через 35 секунд). Окно — то же, что у прогрева.
@MainActor
final class Backstage {
    static let shared = Backstage()
    /// Сколько страница стоит за краем: загрузиться и связаться хватает, дальше она живёт как обычная фоновая вкладка.
    static let stay: TimeInterval = 60

    private(set) var window: WarmWindow?
    private final class Stage: NSView {
        override func willRemoveSubview(_ v: NSView) {
            super.willRemoveSubview(v)
            DispatchQueue.main.async { Backstage.shared.tidy() }
        }
    }
    private var stage: NSView?

    /// Номер последней постановки каждой страницы: снимает её только последнее отложенное снятие, а первое — нет
    /// (страницу поставили, она ушла в окно и вернулась, её поставили снова: вторая стоянка не укорачивается первой).
    private let lastStay = NSMapTable<WKWebView, Stay>.weakToStrongObjects()
    private var stayCounter = 0
    private final class Stay { let number: Int, until: Date; init(_ n: Int, _ u: Date) { number = n; until = u } }

    /// Поставить страницу за край экрана. Страницу, которая уже стоит в чьём-то окне, не трогаем.
    /// Страница, которая уже стоит за краем, остаётся и стоит ещё `seconds` с этого вызова.
    func host(_ tab: BrowserTab, for seconds: TimeInterval = stay) {
        guard !tab.isHibernated, let page = tab.webViewIfLoaded else { return }
        let already = stage != nil && page.superview === stage
        guard page.superview == nil || already else { return }
        let until = Date().addingTimeInterval(seconds)
        // Повторный вызов продлевает стоянку, но не укорачивает: страница, что стоит уже, остаётся до позднейшего срока.
        if already, let prev = lastStay.object(forKey: page), prev.until >= until { return }
        if !already {
            let stage = self.stage ?? Stage(frame: NSRect(origin: .zero, size: WarmWindow.pageSize))
            if window == nil {
                self.stage = stage
                window = WarmWindow.make(page: stage)
                window?.orderFrontRegardless()
            }
            page.translatesAutoresizingMaskIntoConstraints = true
            page.frame = stage.bounds
            stage.addSubview(page)
        }
        stayCounter += 1
        let mine = stayCounter
        lastStay.setObject(Stay(mine, until), forKey: page)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak page] in
            MainActor.assumeIsolated {
                let shared = Backstage.shared
                guard let page, shared.lastStay.object(forKey: page)?.number == mine, page.superview === shared.stage else { return }
                page.removeFromSuperview()
            }
        }
    }

    func hosts(_ tab: BrowserTab) -> Bool { stage != nil && tab.webViewIfLoaded?.superview === stage }

    /// Все разошлись — окна нет.
    private func tidy() {
        guard let stage, stage.subviews.isEmpty else { return }
        window?.dismantle()
        window?.close()
        window = nil
        self.stage = nil
    }
}
