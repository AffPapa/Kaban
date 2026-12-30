import AppKit
import AVFoundation
import WebKit

/// Запись вкладки в видео: серия снимков страницы, 8 кадров в секунду, без звука. Права «Запись экрана» не нужно —
/// снимается только сама страница, а не экран.
///
/// Пока идёт запись, в окне стоит красная полоска со временем и кнопкой «Остановить»; закрыли полоску — запись кончилась.
/// Вкладку не видно (открыта другая, окно свёрнуто, Kaban скрыт) — запись стоит на паузе: чужое в видео не попадёт.
@MainActor
final class TabRecorder {
    static let shared = TabRecorder()

    static let framesPerSecond = 8.0
    /// Предел длины записи, секунд.
    static let defaultLimit = 300.0
    /// Сколько запись ждёт на паузе, прежде чем закончиться самой.
    static let defaultPauseLimit = 120.0
    static let barKey = "recording"
    /// Меняются только в тестах.
    var limit = defaultLimit
    var pauseLimit = defaultPauseLimit

    private struct Session {
        let id = UUID()
        let tab: BrowserTab
        weak var controller: BrowserWindowController?
        let file: URL
        let temporary: URL
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let size: CGSize
        var seconds = 0.0
        var frames = 0
        var pausedSince: Date?
    }

    private var session: Session?
    /// Записи, которые уже остановлены, но файл ещё дописывается: выйти из программы в этот миг — не потерять их.
    private var finishing: [UUID: Session] = [:]
    /// Для проверок: запись снята, файл начал дописываться.
    var onFinishing: (() -> Void)?
    private var loop: Task<Void, Never>?
    private var quitObserver: Any?

    var isOn: Bool { session != nil }
    var isPaused: Bool { session?.pausedSince != nil }
    var recordedSeconds: Double { session?.seconds ?? 0 }
    /// Последний готовый файл (для проверок).
    private(set) var lastFile: URL?

    func toggle(_ tab: BrowserTab?, in wc: BrowserWindowController) {
        if isOn { Task { @MainActor in await stop() } } else if let tab { start(tab, in: wc) }
    }

    @discardableResult
    func start(_ tab: BrowserTab, in wc: BrowserWindowController) -> Bool {
        guard !isOn, let wv = tab.webViewIfLoaded, wv.bounds.width > 16, wv.bounds.height > 16 else { return false }
        let scale = Double(wv.window?.backingScaleFactor ?? 2)
        let full = CGSize(width: wv.bounds.width * scale, height: wv.bounds.height * scale)
        let k = min(1, 1920 / max(full.width, full.height))
        // Видеокодеку нужны чётные стороны.
        let size = CGSize(width: max(2, (full.width * k / 2).rounded(.down) * 2), height: max(2, (full.height * k / 2).rounded(.down) * 2))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("kaban-rec-\(UUID().uuidString).mp4")
        guard let writer = try? AVAssetWriter(outputURL: temporary, fileType: .mp4) else { return failed(wc) }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width * size.height * 2), AVVideoExpectedSourceFrameRateKey: Int(Self.framesPerSecond)],
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        guard writer.canAdd(input) else { return failed(wc) }
        writer.add(input)
        guard writer.startWriting() else { return failed(wc) }
        writer.startSession(atSourceTime: .zero)
        session = Session(tab: tab, controller: wc, file: PageFiles.newFile(title: tab.displayTitle, ext: "mp4"), temporary: temporary,
                          writer: writer, input: input, adaptor: adaptor, size: size)
        showBar(in: wc)
        if quitObserver == nil {
            quitObserver = NotificationCenter.watch(NSApplication.willTerminateNotification) { [weak self] in self?.finishBeforeQuit() }
        }
        loop = Task { @MainActor [weak self] in await self?.run() }
        return true
    }

    private func failed(_ wc: BrowserWindowController) -> Bool {
        Toast.show("Начать запись не вышло", in: wc.window, isError: true)
        return false
    }

    // MARK: Полоска «идёт запись»

    private func showBar(in wc: BrowserWindowController) {
        let bar = InfoBarView(key: Self.barKey, symbol: "record.circle.fill", tint: .systemRed, text: barText,
                              actions: [InfoBarAction(title: String(localized: "Остановить")) { [weak self] in Task { @MainActor in await self?.stop() } }])
        bar.onDismiss = { [weak self] in Task { @MainActor in await self?.stop() } }
        wc.showInfoBar(bar)
    }

    private func follow(_ wc: BrowserWindowController) {
        if let bar = session?.controller?.infoBar(Self.barKey) { bar.onDismiss = nil; bar.dismiss() }
        session?.controller = wc
        showBar(in: wc)
    }

    private var barText: String {
        guard let s = session else { return "" }
        let time = "\(Self.clock(s.seconds)) / \(Self.clock(limit))"
        return s.pausedSince == nil ? String(localized: "Идёт запись вкладки, без звука: \(time)")
                                    : String(localized: "Запись на паузе — вкладку не видно: \(time)")
    }

    static func clock(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }

    private func refreshBar() {
        guard let label = session?.controller?.infoBar(Self.barKey)?.label, label.stringValue != barText else { return }
        label.stringValue = barText
    }

    // MARK: Кадры

    /// Видна ли вкладка человеку: только тогда её и пишем.
    private func isShown(_ tab: BrowserTab) -> Bool {
        guard let wv = PageFiles.shownView(of: tab), wv.superview != nil, let w = wv.window else { return false }
        return w.isVisible && !w.isMiniaturized && !KabanLock.shared.isLocked && !NSApp.isHidden
    }

    private func run() async {
        var previous = Date()
        while !Task.isCancelled, let before = session, !before.tab.isClosed {
            // Вкладку перенесли в другое окно: отметка с «Остановить» переезжает вместе с ней (прежнее окно могло уже закрыться).
            if let now = before.tab.owner as? BrowserWindowController, now !== before.controller { follow(now) }
            guard let s = session, s.controller != nil else { break }
            let began = Date()
            let passed = began.timeIntervalSince(previous)
            previous = began
            if isShown(s.tab), let wv = PageFiles.shownView(of: s.tab), let image = await Self.frame(wv, width: s.size.width) {
                guard session != nil, !Task.isCancelled else { return }
                // Время на паузе в запись не идёт: видео продолжается с того же места.
                // После паузы — следующий кадр, а не тот же миг: два кадра с одним временем портят файл.
                let step = session?.pausedSince == nil ? passed : 1 / Self.framesPerSecond
                if s.frames > 0 { session?.seconds += step }
                session?.pausedSince = nil
                append(image)
            } else {
                guard session != nil else { return }
                if session?.pausedSince == nil { session?.pausedSince = began }
                if let p = session?.pausedSince, Date().timeIntervalSince(p) >= pauseLimit { break }
            }
            refreshBar()
            if recordedSeconds >= limit { break }
            let rest = 1 / Self.framesPerSecond - Date().timeIntervalSince(began)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        }
        if !Task.isCancelled { await stop() }
    }

    /// Снимок видимой части. У страницы, которую только что убрали с экрана, WebKit может не ответить — ждём не дольше секунды.
    private static func frame(_ wv: WKWebView, width: Double) async -> CGImage? {
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = NSNumber(value: width / Double(wv.window?.backingScaleFactor ?? 2))
        cfg.afterScreenUpdates = false
        return await withCheckedContinuation { c in
            var waiting: CheckedContinuation<CGImage?, Never>? = c
            wv.takeSnapshot(with: cfg) { image, _ in
                MainActor.assumeIsolated {
                    waiting?.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                    waiting = nil
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated { waiting?.resume(returning: nil); waiting = nil }
            }
        }
    }

    private func append(_ image: CGImage) {
        guard let s = session, s.input.isReadyForMoreMediaData, let pool = s.adaptor.pixelBufferPool else { return }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(s.size.width), height: Int(s.size.height), bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        if let ctx {
            // Окно изменили посреди записи: кадр вписывается целиком, вокруг — белое.
            ctx.setFillColor(.white)
            ctx.fill(CGRect(origin: .zero, size: s.size))
            let k = min(s.size.width / Double(image.width), s.size.height / Double(image.height))
            let w = Double(image.width) * k, h = Double(image.height) * k
            ctx.draw(image, in: CGRect(x: (s.size.width - w) / 2, y: (s.size.height - h) / 2, width: w, height: h))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        if s.adaptor.append(buffer, withPresentationTime: CMTime(seconds: s.seconds, preferredTimescale: 600)) { session?.frames += 1 }
    }

    // MARK: Конец

    /// Снять с записи всё, что ещё пишет, и вернуть её для закрытия файла.
    private func detach() -> Session? {
        guard let s = session else { return nil }
        session = nil
        loop?.cancel()
        loop = nil
        if let bar = s.controller?.infoBar(Self.barKey) { bar.onDismiss = nil; bar.dismiss() }
        s.input.markAsFinished()
        s.writer.endSession(atSourceTime: CMTime(seconds: s.seconds + 1 / Self.framesPerSecond, preferredTimescale: 600))
        return s
    }

    /// Остановить и сохранить. Возвращает файл; nil — записать было нечего.
    @discardableResult
    func stop() async -> URL? {
        guard let s = detach() else { return nil }
        finishing[s.id] = s
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            s.writer.finishWriting { c.resume() }
            onFinishing?()
        }
        // Пока файл дописывался, программу закрыли: его уже дождался и сохранил `finishBeforeQuit`.
        guard finishing.removeValue(forKey: s.id) != nil else { return lastFile }
        let file = save(s)
        let window = s.controller?.window.flatMap { $0.isVisible ? $0 : nil }   // Kaban скрыт или заперт — ничего не показываем
        if let file, file.deletingLastPathComponent() == Self.rescueFolder {
            Toast.showSaved(String(localized: "В «Загрузки» сохранить не вышло. Запись цела — перенесите её из Finder."), files: [file], in: window)
        } else if let file {
            Toast.showSaved(String(localized: "Запись вкладки (\(Self.clock(s.seconds))) — в «Загрузках»."), files: [file], in: window)
        } else {
            Toast.show("Запись не сохранилась", in: window, isError: true)
        }
        return file
    }

    private func save(_ s: Session) -> URL? {
        let fm = FileManager.default
        guard s.frames > 0, s.writer.status == .completed else { try? fm.removeItem(at: s.temporary); return nil }
        // «Загрузки» недоступны или диск другой и полон — готовое видео не выбрасываем: кладём в папку программы.
        let rescue = Self.rescueFolder.appendingPathComponent(s.file.lastPathComponent)
        for target in [s.file, rescue] {
            if target == rescue { try? fm.createDirectory(at: Self.rescueFolder, withIntermediateDirectories: true) }
            if (try? fm.moveItem(at: s.temporary, to: target)) != nil { lastFile = target; return target }
        }
        return nil   // временный файл остаётся: удалить его значило бы потерять запись
    }

    /// Куда попадает запись, которую не приняли «Загрузки».
    static var rescueFolder: URL {
        AppPaths.support.appendingPathComponent("Recordings", isDirectory: true)
    }

    /// Программу закрывают посреди записи: дописать файл до выхода. И запись, которую остановили мгновением раньше
    /// (её файл ещё дописывается, а `stop` ждёт на главном потоке, который сейчас занят выходом), — тоже.
    func finishBeforeQuit() {
        if let s = detach() {
            let done = DispatchSemaphore(value: 0)
            s.writer.finishWriting { done.signal() }
            if done.wait(timeout: .now() + 3) == .success { _ = save(s) }
        }
        let deadline = Date().addingTimeInterval(3)
        for (id, s) in finishing {
            while s.writer.status == .writing, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            guard s.writer.status != .writing else { continue }
            finishing[id] = nil
            _ = save(s)
        }
    }
}
