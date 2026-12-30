#if DEBUG
import AppKit
import WebKit
import ObjectiveC

/// Автотесты не идут в контейнере настоящего браузера. Прогоны проверок собираются видом сборки `Test` со своим
/// идентификатором (`project.yml`) и живут в своём контейнере. Если тесты запустили в копии с идентификатором
/// настоящего браузера (голый `xcodebuild test -configuration Debug`), программа выходит первой же строкой запуска —
/// до базы, настроек и хранилищ WebKit, ничего не тронув.
enum TestContainer {
    static func refuseOwnerData(environment: [String: String] = ProcessInfo.processInfo.environment, bundleID: String = AppPaths.bundleID) {
        guard mustRefuse(environment: environment, bundleID: bundleID) else { return }
        FileHandle.standardError.write(Data("""
            Kaban: автотесты запущены в копии с идентификатором настоящего браузера (\(bundleID)) — так нельзя: \
            пострадают данные владельца. Запускайте проверки через ./scripts/verify.sh (вид сборки Test).

            """.utf8))
        exit(78)
    }

    static func mustRefuse(environment: [String: String], bundleID: String) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil && bundleID == AppPaths.ownerBundleID
    }
}

/// Тихий режим проверок: автотесты и проверочный запуск не показывают человеку за компьютером ни одного окна
/// и не забирают у него клавиатуру. Есть только в отладочной сборке; в сборке для людей этого файла нет.
///
/// Включён под XCTest и при `KABAN_QUIET=1` (проверочный запуск `verify.sh smoke`). Выключатель для отладки глазами —
/// `KABAN_TEST_LOUD=1` (в `verify.sh` он же передаётся тестам): окна видны.
///
/// Как устроено (опыты — в `docs/redesign/записки/T-тихие-проверки.md`):
/// 1. Программа запускается фоновой (`.prohibited`): нет значка в Dock, активной её не сделать ничем.
/// 2. Любое окно программы (свои окна, листы, плашки, всплывающие окна, меню — всё, что наследует `NSWindow`)
///    с рождения полностью прозрачно (`alphaValue` = 0 и остаётся 0, что бы в него ни писали) и не ловит мышь человека.
///    Размер, место, порядок и уровень окна не меняются — окно для программы «показано», человек его не видит.
/// 3. WebKit считает страницу скрытой, если окно закрыто другими окнами, и тогда замедляет таймеры и останавливает
///    анимации. Здесь окна тестов могут оказаться под окнами человека, поэтому у каждого `WKWebView` учёт перекрытия
///    выключен: страница в показанном окне живёт как на виду (60 кадров в секунду, таймеры без замедления).
/// 4. macOS усыпляет программы без видимых окон (App Nap) — на время прогона это запрещено, иначе поплывут таймеры.
enum TestQuiet {
    static let isOn: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["KABAN_TEST_LOUD"] == "1" { return false }
        return env["XCTestConfigurationFilePath"] != nil || env["KABAN_QUIET"] == "1"
    }()

    /// Вызывается первой строкой запуска, до создания `NSApplication` и любых окон.
    @MainActor
    static func install() {
        TestContainer.refuseOwnerData()
        guard isOn, !installed else { return }
        installed = true
        hideEveryWindow()
        keepPagesAwake()
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Kaban: тихий прогон проверок")
    }

    @MainActor private static var installed = false
    @MainActor private static var awake: NSObjectProtocol?

    @MainActor private static var writeAlpha: ((NSWindow, CGFloat) -> Void)?

    /// Снимок для магазина: окно целиком за краем всех экранов на время `body` становится непрозрачным — снять его
    /// можно, а человек ничего не видит. Окно, которое хоть краем на экране, не показывается: возвращает false.
    @MainActor
    static func showOffscreen(_ window: NSWindow, _ body: () async throws -> Void) async rethrows -> Bool {
        guard let writeAlpha, isOffscreen(window) else { return false }
        writeAlpha(window, 1)
        defer { writeAlpha(window, 0) }
        try await body()
        return true
    }

    @MainActor static func isOffscreen(_ window: NSWindow) -> Bool {
        !NSScreen.screens.contains { $0.frame.insetBy(dx: -200, dy: -200).intersects(window.frame) }
    }

    // MARK: Окна

    @MainActor
    private static func hideEveryWindow() {
        typealias AlphaSetter = @convention(c) (NSWindow, Selector, CGFloat) -> Void
        let setSel = #selector(setter: NSWindow.alphaValue)
        guard let setM = class_getInstanceMethod(NSWindow.self, setSel) else { return }
        let setOrig = unsafeBitCast(method_getImplementation(setM), to: AlphaSetter.self)
        writeAlpha = { setOrig($0, setSel, $1) }

        // Запись непрозрачности: что бы ни записал код программы или AppKit (появление, исчезание), окно остаётся прозрачным.
        // Чтение не подменяется: AppKit сам читает `alphaValue`, когда отдаёт окно системе окон (опыт: с подменой чтения
        // окна показывались). Поэтому в тихом режиме `alphaValue` любого окна — 0.
        let setBlock: @convention(block) (NSWindow, CGFloat) -> Void = { window, _ in setOrig(window, setSel, 0) }
        method_setImplementation(setM, imp_implementationWithBlock(setBlock))
        // То же с мышью: AppKit сам возвращает ловлю мыши некоторым окнам (всплывающим) — прозрачное окно тестов
        // не должно перехватывать щелчки человека.
        typealias MouseSetter = @convention(c) (NSWindow, Selector, Bool) -> Void
        let mouseSel = #selector(setter: NSWindow.ignoresMouseEvents)
        guard let mouseM = class_getInstanceMethod(NSWindow.self, mouseSel) else { return }
        let mouseOrig = unsafeBitCast(method_getImplementation(mouseM), to: MouseSetter.self)
        let mouseBlock: @convention(block) (NSWindow, Bool) -> Void = { window, _ in mouseOrig(window, mouseSel, true) }
        method_setImplementation(mouseM, imp_implementationWithBlock(mouseBlock))

        // Рождение окна: прозрачно и не ловит мышь ещё до первого показа. Указатели вместо объектов — чтобы Swift
        // не вмешивался в счёт ссылок у init (он забирает self и возвращает объект во владение).
        typealias Init = @convention(c) (UnsafeMutableRawPointer, Selector, NSRect, UInt, UInt, Bool) -> UnsafeMutableRawPointer?
        typealias InitOnScreen = @convention(c) (UnsafeMutableRawPointer, Selector, NSRect, UInt, UInt, Bool, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
        let mute: @Sendable (UnsafeMutableRawPointer) -> Void = { raw in
            let window = Unmanaged<NSWindow>.fromOpaque(raw).takeUnretainedValue()
            setOrig(window, setSel, 0)
            mouseOrig(window, mouseSel, true)
        }
        let initSel = #selector(NSWindow.init(contentRect:styleMask:backing:defer:))
        if let m = class_getInstanceMethod(NSWindow.self, initSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: Init.self)
            let block: @convention(block) (UnsafeMutableRawPointer, NSRect, UInt, UInt, Bool) -> UnsafeMutableRawPointer? = { me, rect, style, backing, deferred in
                guard let made = orig(me, initSel, rect, style, backing, deferred) else { return nil }
                mute(made)
                return made
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        let initScreenSel = #selector(NSWindow.init(contentRect:styleMask:backing:defer:screen:))
        if let m = class_getInstanceMethod(NSWindow.self, initScreenSel) {
            let orig = unsafeBitCast(method_getImplementation(m), to: InitOnScreen.self)
            let block: @convention(block) (UnsafeMutableRawPointer, NSRect, UInt, UInt, Bool, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? = { me, rect, style, backing, deferred, screen in
                guard let made = orig(me, initScreenSel, rect, style, backing, deferred, screen) else { return nil }
                mute(made)
                return made
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }

    // MARK: Страницы

    /// У каждого нового `WKWebView` выключает учёт перекрытия окна (служебная настройка WebKit, ею пользуются его же тесты).
    /// Страница в показанном окне считает себя видимой, даже если окно закрыто окнами человека или стоит за краем экрана.
    @MainActor
    private static func keepPagesAwake() {
        typealias Init = @convention(c) (UnsafeMutableRawPointer, Selector, NSRect, UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
        typealias SetFlag = @convention(c) (UnsafeMutableRawPointer, Selector, Bool) -> Void
        let initSel = #selector(WKWebView.init(frame:configuration:))
        let flagSel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard let m = class_getInstanceMethod(WKWebView.self, initSel), let flagM = class_getInstanceMethod(WKWebView.self, flagSel) else { return }
        let orig = unsafeBitCast(method_getImplementation(m), to: Init.self)
        let setFlag = unsafeBitCast(method_getImplementation(flagM), to: SetFlag.self)
        let block: @convention(block) (UnsafeMutableRawPointer, NSRect, UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? = { me, frame, configuration in
            guard let made = orig(me, initSel, frame, configuration) else { return nil }
            setFlag(made, flagSel, false)
            return made
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }
}
#endif
