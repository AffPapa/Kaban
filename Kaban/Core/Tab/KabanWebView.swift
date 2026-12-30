import AppKit
import WebKit

/// WKWebView, который уничтожается только из цикла событий и никогда — внутри задачи Swift.
///
/// `-[WKWebView dealloc]` снимает своего наблюдателя «Экранного времени» и изредка бросает исключение: настройка, за
/// которой он следит, меняется в чужом потоке (`WKScreenTimeConfigurationObserver.stopObserving`). Цикл событий AppKit
/// такое исключение переживает. Но если оно пролетит сквозь работающую задачу Swift, в главном потоке останется
/// указатель на её мёртвый стек, и программа упадёт позже в любом `@objc`-методе — например, в `TabStripView`
/// при следующем закрытии окна. Поэтому ушедшую с экрана страницу держим до следующего круга цикла событий.
class PageWebView: WKWebView {
    override func removeFromSuperview() {
        super.removeFromSuperview()
        letGoOutsideTask()
    }

    /// Последнюю ссылку отпустит цикл событий. Звать, когда страница больше не нужна, а `removeFromSuperview` не будет.
    func letGoOutsideTask() {
        guard withUnsafeCurrentTask(body: { $0 != nil }) else { return }   // задачи нет — портить нечего, ждать незачем
        RunLoop.main.perform(inModes: [.common]) { withExtendedLifetime(self) {} }
    }
}

/// Страница вкладки: знает свою вкладку (для контекстного меню и синхронизатора).
final class KabanWebView: PageWebView {
    weak var tab: BrowserTab?
    /// Последнее настоящее нажатие мыши или клавиши в странице: без него сайт не может спрашивать про приложения и качать файлы.
    var lastUserInput: Date?

    override func mouseDown(with event: NSEvent) { lastUserInput = Date(); super.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { lastUserInput = Date(); super.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { lastUserInput = Date(); super.otherMouseDown(with: event) }
    override func keyDown(with event: NSEvent) { lastUserInput = Date(); super.keyDown(with: event) }

    /// Клавиатура у этой страницы — в окне с двумя половинами рабочей становится её половина.
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let tab { (tab.owner as? BrowserWindowController)?.split.webViewFocused(tab) }
        return ok
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab else { return }
        (tab.owner as? BrowserWindowController)?.split.focus(tab)   // меню правой кнопки — той половины, где нажали
        ContextMenuCustomizer.customize(menu, tab: tab)
    }
}
