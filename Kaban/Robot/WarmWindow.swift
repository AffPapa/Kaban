import AppKit

/// Окно прогрева: страница робота целиком за пределами всех экранов — человеку её не видно ни на рабочем столе,
/// ни в Mission Control, щелчки мыши в окно не попадают.
///
/// Почему не «просто увести за экран»:
/// - окно с заголовком AppKit сам возвращает на экран (оно встало бы позади окон на главном экране и было бы видно
///   на свободном рабочем столе) — поэтому окно без рамки и с выключенным возвратом (`constrainFrameRect`);
/// - окно, у которого на экране нет ни одной точки, macOS считает закрытым: страница получает «скрыта», таймеры идут
///   раз в секунду, анимации стоят (опыт 25.12.2026: 2 срабатывания таймера за 2 секунды вместо 167) — прогрев
///   перестаёт быть похож на человека. Поэтому на экране остаётся прозрачная полоска высотой в одну точку у нижнего
///   края: это пустое место окна над страницей, в нём ничего не нарисовано. С ней страница видима (167 срабатываний
///   и 126 кадров за те же 2 секунды);
/// - полоску не должны закрывать другие окна и Dock, иначе страница снова «скрыта» — уровень окна выше Dock.
final class WarmWindow: NSWindow {
    /// Размер страницы робота — как у прежнего окна.
    static let pageSize = NSSize(width: 1280, height: 800)
    /// Сколько точек окна остаётся на экране (прозрачная полоска).
    static let visibleStrip: CGFloat = 1

    /// Пустое место над страницей — высотой с заголовок обычного окна: внешний размер окна тот же, что был у окна с заголовком.
    static var topPad: CGFloat {
        let content = NSRect(origin: .zero, size: pageSize)
        return max(visibleStrip, NSWindow.frameRect(forContentRect: content, styleMask: [.titled, .closable, .resizable]).height - pageSize.height)
    }

    /// Где стоять окну при таких экранах (чистый расчёт). Окно — под самым нижним экраном: на нём остаётся только
    /// верхняя полоска окна в `strip` точек, страница (нижние `page.height` точек окна) — ниже всех экранов.
    static func frame(screens: [NSRect], page: NSSize = pageSize, pad: CGFloat = topPad, strip: CGFloat = visibleStrip) -> NSRect {
        let size = NSSize(width: page.width, height: page.height + max(pad, strip))
        guard let lowest = screens.min(by: { $0.minY < $1.minY }) else {
            return NSRect(origin: NSPoint(x: 0, y: -size.height + strip), size: size)
        }
        return NSRect(origin: NSPoint(x: lowest.minX, y: lowest.minY - size.height + strip), size: size)
    }

    private var screenObserver: NSObjectProtocol?

    /// Окно со страницей `page` внутри. Показывает его вызывающий (`orderFrontRegardless`).
    @MainActor
    static func make(page: NSView) -> WarmWindow {
        let rect = frame(screens: NSScreen.screens.map(\.frame))
        let w = WarmWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.setAccessibilityElement(false)
        let box = NSView(frame: NSRect(origin: .zero, size: rect.size))
        page.frame = NSRect(origin: .zero, size: pageSize)   // страница — внизу окна, пустое место — над ней
        page.autoresizingMask = []
        box.addSubview(page)
        w.contentView = box
        w.conceal()
        // Экран подключили, отключили или переставили — окно снова встаёт под нижний.
        w.screenObserver = NotificationCenter.watch(NSApplication.didChangeScreenParametersNotification) { [weak w] in if w?.isRevealed == false { w?.place() } }
        return w
    }

    /// Окно показал человек («Показать окно»).
    private(set) var isRevealed = false

    /// Показать человеку: обычное окно с заголовком, его можно подвинуть и закрыть. Закрыть — значит снова убрать
    /// за экран: прогрев идёт дальше.
    func reveal(title: String) {
        isRevealed = true
        styleMask = [.titled, .closable]
        self.title = title
        isExcludedFromWindowsMenu = false
        isOpaque = true
        backgroundColor = .windowBackgroundColor
        hasShadow = true
        ignoresMouseEvents = false
        level = .normal
        collectionBehavior = [.managed]
        setContentSize(Self.pageSize)
        center()
        makeKeyAndOrderFront(nil)
    }

    /// Служебный вид: без рамки, за экраном, щелчки не перехватывает.
    func conceal() {
        isRevealed = false
        styleMask = [.borderless]
        title = ""
        isExcludedFromWindowsMenu = true     // служебное окно робота не показываем в меню «Окно»
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true            // полоска на экране не перехватывает щелчки
        level = .statusBar                   // выше Dock и строки меню: полоску никто не закрывает
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        place()
    }

    override func close() { if isRevealed { conceal() } else { super.close() } }
    override func performClose(_ sender: Any?) { close() }

    /// Поставить окно на место для нынешних экранов.
    func place() {
        setFrame(Self.frame(screens: NSScreen.screens.map(\.frame)), display: false)
    }

    /// Убрать окно совсем (конец прогрева).
    func dismantle() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        orderOut(nil)
        contentView = nil
    }

    /// AppKit не возвращает это окно на экран.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { isRevealed }
    override var canBecomeMain: Bool { isRevealed }

    /// Часть окна, которая приходится на экраны (для проверок): по одной полоске на экран, которого окно касается.
    var onScreenParts: [NSRect] {
        NSScreen.screens.map { $0.frame.intersection(frame) }.filter { !$0.isEmpty }
    }
}
