// Печать текста в страницу настоящими нажатиями: клавиша каждого знака в раскладке, включённой на Mac.
import AppKit
@preconcurrency import Carbon.HIToolbox
import WebKit

/// Клавиша, которой этот знак набирается в раскладке, включённой сейчас на Mac.
struct TypedKey: Equatable { let code: UInt16; let shift: Bool }

/// Вставка и набор текста в поле страницы, где стоит курсор. Только родной ввод macOS: страница получает те же события,
/// что от клавиатуры, и ничего в неё не дописывается.
///
/// — `insert` — весь текст сразу (быстрый ответ);
/// — `type` — по знаку, с человеческим темпом («Напечатать из буфера»). Esc, щелчок или своя клавиша останавливают.
///
/// Знак, который есть в нынешней раскладке, набирается нажатием клавиши; остальные (другой язык, эмодзи, перенос строки)
/// приходят вводом текста — раскладка чужой знак не испортит. Перенос строки никогда не нажатие Ввода: чат не отправит
/// недописанное.
@MainActor
final class PageTyper {
    static let shared = PageTyper()

    enum Outcome: Equatable { case done, noField, secret, stopped, focusLost }

    // Подменяется в тестах.
    var pause: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
    var isFront: (BrowserTab) -> Bool = { SiteNotifications.isInFront($0) }
    var keyMap: () -> [Character: TypedKey] = { PageTyper.currentKeys() }

    private(set) var isTyping = false
    private var stopRequested = false
    private var monitor: Any?

    static let maxLength = 5000

    // MARK: - Где курсор

    /// Поле, где стоит курсор (внутрь открытых теневых деревьев). Чужое вложенное окно отвечает «frame»: что внутри —
    /// не видно, но ввод macOS придёт именно туда.
    private static let deepActive = "let a=document.activeElement;while(a&&a.shadowRoot&&a.shadowRoot.activeElement)a=a.shadowRoot.activeElement;"
    /// Поле пароля: сюда Kaban сам не печатает — для паролей есть подстановка с проверкой сайта.
    private static let secretTest = "a.tagName==='INPUT'&&(a.type==='password'||/current-password|new-password/.test(a.autocomplete||''))"
    static let focusScript = deepActive + """
    window.__kabanField=a;if(!a)return 'none';
    if(a.tagName==='IFRAME'||a.tagName==='FRAME')return 'frame';
    if(\(secretTest))return 'secret';
    if(a.isContentEditable)return 'field';
    if(a.disabled||a.readOnly)return 'none';
    if(a.tagName==='TEXTAREA')return 'field';
    if(a.tagName==='INPUT'&&!['button','submit','reset','checkbox','radio','file','image','range','color','hidden'].includes(a.type))return 'field';
    return 'none';
    """
    static let sameFieldScript = deepActive + "return !!a&&a===window.__kabanField&&!(\(secretTest));"

    // Курсор во вложенном кадре. Главный кадр видит только сам кадр, а не поле в нём: страница внутри могла поставить
    // курсор в пароль — и до начала печати, и посреди неё. Поэтому каждый вложенный кадр называется программе сам
    // (`frameScript`), и его спрашивают о его поле отдельно. Кадров не видно или их слишком много — не печатаем.
    static let maxFrames = 64
    static let frameScript = "if(window.top!==window){try{window.webkit.messageHandlers.kaban.postMessage({type:'frame'})}catch(e){}}"
    static let frameFieldScript = deepActive + "window.__kabanField=a;return (!!a&&(\(secretTest)))?'secret':'ok';"
    static let frameSameScript = deepActive + "return a===window.__kabanField&&!(!!a&&(\(secretTest)));"

    private func ask(_ wv: WKWebView, _ script: String, in frame: WKFrameInfo? = nil) async -> Any? {
        try? await wv.callAsyncJavaScript(script, arguments: [:], in: frame, contentWorld: .defaultClient)
    }

    /// `frames` — вложенные кадры, которые нужно сверять перед каждым знаком (пусто — курсор в главном кадре).
    private func field(_ tab: BrowserTab) async -> (wv: KabanWebView?, no: Outcome, frames: [WKFrameInfo]) {
        guard !tab.isClosed, let wv = tab.webViewIfLoaded, wv.window != nil else { return (nil, .noField, []) }
        let kind = await ask(wv, Self.focusScript) as? String
        if kind == "secret" { return (nil, .secret, []) }
        guard kind == "field" || kind == "frame", !tab.isClosed, let w = wv.window else { return (nil, .noField, []) }
        var frames: [WKFrameInfo] = []
        if kind == "frame" {
            frames = tab.typingFrames
            guard !frames.isEmpty, frames.count < Self.maxFrames else { return (nil, .noField, []) }
            for f in frames where await ask(wv, Self.frameFieldScript, in: f) as? String == "secret" { return (nil, .secret, []) }
            guard !tab.isClosed, tab.webViewIfLoaded === wv, wv.window === w else { return (nil, .noField, []) }
        }
        if !Self.hasFocus(wv) { w.makeFirstResponder(wv) }
        return (wv, .noField, frames)
    }

    /// Курсор во вложенных кадрах там же, где был в начале, и не в поле пароля. Кадр, которого уже нет, не отвечает.
    private func framesKeepField(_ wv: WKWebView, _ frames: [WKFrameInfo]) async -> Bool {
        for f in frames where await ask(wv, Self.frameSameScript, in: f) as? Bool == false { return false }
        return true
    }

    private static func hasFocus(_ wv: WKWebView) -> Bool {
        guard let r = wv.window?.firstResponder as? NSView else { return false }
        return r === wv || r.isDescendant(of: wv)
    }

    // MARK: - Сразу

    func insert(_ text: String, into tab: BrowserTab) async -> Outcome {
        guard !isTyping else { return .noField }
        let at = await field(tab)
        guard let wv = at.wv else { return at.no }
        return Self.put(text, wv) ? .done : .noField
    }

    @discardableResult
    private static func put(_ text: String, _ wv: WKWebView) -> Bool {
        guard let input = wv as? any NSTextInputClient else { return false }
        input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return true
    }

    // MARK: - Как руками

    func type(_ text: String, into tab: BrowserTab) async -> Outcome {
        guard !isTyping else { return .stopped }
        isTyping = true
        stopRequested = false
        defer {
            isTyping = false
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        let at = await field(tab)
        guard let wv = at.wv else { return at.no }
        watchKeys(wv)
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let chars = Array(clean.prefix(Self.maxLength)), keys = keyMap()
        var rng = SystemRandomNumberGenerator()
        for (i, c) in chars.enumerated() {
            if stopRequested { return .stopped }
            // Человек отошёл в другое окно или программу — ждём его, а не печатаем вслепую.
            while !isFront(tab) {
                if stopRequested || tab.isClosed || wv.window == nil { return .stopped }
                await pause(0.3)
            }
            guard !tab.isClosed, tab.webViewIfLoaded === wv, wv.window != nil, !KabanLock.shared.isLocked, Self.hasFocus(wv),
                  await ask(wv, Self.sameFieldScript) as? Bool == true, await framesKeepField(wv, at.frames),
                  !tab.isClosed, tab.webViewIfLoaded === wv, wv.window != nil, Self.hasFocus(wv) else { return .focusLost }
            if stopRequested { return .stopped }
            if let key = keys[c] { press(c, key, wv) } else { Self.put(String(c), wv) }
            if i + 1 < chars.count { await pause(Self.delay(after: c, next: chars[i + 1], length: chars.count, using: &rng)) }
        }
        return .done
    }

    func stop() { stopRequested = true }

    /// Пауза после знака: быстрее внутри слова, дольше после слова, запятой и конца фразы, изредка — задумался.
    /// Длинный текст печатается живее, но не быстрее 25 знаков в секунду.
    static func delay<R: RandomNumberGenerator>(after c: Character, next: Character, length: Int, using rng: inout R) -> TimeInterval {
        var d = Double.random(in: 0.06...0.17, using: &rng)
        if c == " " { d += .random(in: 0.02...0.12, using: &rng) }
        if ",;:".contains(c) { d += .random(in: 0.08...0.25, using: &rng) }
        if ".!?\n".contains(c) { d += .random(in: 0.2...0.6, using: &rng) }
        if c == next { d *= 0.7 }
        if Int.random(in: 0..<45, using: &rng) == 0 { d += .random(in: 0.3...0.9, using: &rng) }
        return max(0.04, d * (length > 400 ? 0.6 : 1))
    }

    private func press(_ c: Character, _ key: TypedKey, _ wv: KabanWebView) {
        guard let w = wv.window else { return }
        let s = String(c), human = wv.lastUserInput
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: key.shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s,
                                           isARepeat: false, keyCode: key.code) else { continue }
            if type == .keyDown { wv.keyDown(with: e) } else { wv.keyUp(with: e) }
        }
        wv.lastUserInput = human   // набор — не нажатие человека: права скачивать файлы и открывать программы он сайту не даёт
    }

    // MARK: - Остановка

    /// Что делать с нажатием человека, пока идёт печать. Esc — остановить и дальше не передавать; своя клавиша или
    /// щелчок в этом окне — остановить, но действие выполнить; клавиши с ⌘ и другие окна печати не мешают.
    static func reaction(isKey: Bool, keyCode: UInt16, command: Bool, sameWindow: Bool) -> (stop: Bool, swallow: Bool) {
        guard sameWindow else { return (false, false) }
        if isKey, keyCode == UInt16(kVK_Escape) { return (true, true) }
        return (!(isKey && command), false)
    }

    private func watchKeys(_ wv: WKWebView) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self, weak wv] e in
            let isKey = e.type == .keyDown
            let r = Self.reaction(isKey: isKey, keyCode: isKey ? e.keyCode : 0, command: e.modifierFlags.contains(.command),
                                  sameWindow: e.window != nil && e.window === wv?.window)
            if r.stop { self?.stop() }
            return r.swallow ? nil : e
        }
    }

    // MARK: - Раскладка

    /// Знаки нынешней раскладки и их клавиши. Включён способ ввода с подбором (китайский, японский) — пусто:
    /// нажатия ушли бы в окошко подбора.
    static func currentKeys() -> [Character: TypedKey] {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let kind = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
              Unmanaged<CFString>.fromOpaque(kind).takeUnretainedValue() == kTISTypeKeyboardLayout,
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var out: [Character: TypedKey] = [:]
        data.withUnsafeBytes { buf in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in UInt16(0)...50 where ![UInt16(kVK_Return), UInt16(kVK_Tab)].contains(code) {
                for shift in [false, true] {
                    var dead: UInt32 = 0, count = 0, chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) : 0, UInt32(LMGetKbdType()),
                                                0, &dead, chars.count, &count, &chars)
                    guard status == noErr, dead == 0, count > 0 else { continue }
                    let s = String(utf16CodeUnits: chars, count: count)
                    guard s.count == 1, let c = s.first, c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }), out[c] == nil else { continue }
                    out[c] = TypedKey(code: code, shift: shift)
                }
            }
        }
        return out
    }

    func resetForTests() {
        pause = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
        isFront = { SiteNotifications.isInFront($0) }
        keyMap = { PageTyper.currentKeys() }
    }
}
