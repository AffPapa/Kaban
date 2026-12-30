// Снимок всей страницы: сшить, сохранить в «Загрузки» или скопировать; пункты меню снимка и записи вкладки.
import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Куда ложатся снимки и записи страниц: «Загрузки», как всё скачанное из профилей.
@MainActor
enum PageFiles {
    /// Для тестов: своя папка вместо «Загрузок».
    static var folderOverride: URL?
    static var folder: URL { folderOverride ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    /// Имена, выданные в этом запуске. Файл по такому имени мог ещё не появиться: снимок пишется в стороне, запись
    /// вкладки — в конце. Без этого два снимка вкладок с одним заголовком в одну секунду получали одно имя,
    /// и второй затирал первый.
    private static var promised: Set<String> = []

    /// «Заголовок страницы 2026-12-25 14.30.05.png»; занятое или уже выданное имя получает номер.
    static func newFile(title: String, ext: String, date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = String((title.isEmpty ? String(localized: "Страница") : title).prefix(80))
        let file = DownloadManager.uniqueURL(in: folder, name: DownloadManager.safeName("\(base) \(f.string(from: date)).\(ext)"), taken: promised)
        promised.insert(file.path)
        return file
    }

    /// Что человек видит во вкладке: страница режима чтения, если она открыта поверх (`ReaderMode` кладёт её в ту же
    /// область, с пометкой «reader»), иначе сама страница. Снимок и запись берут это, а не страницу под слоем чтения:
    /// там остались меню кабинета, имя и формы, которых человек сейчас не видит.
    static func shownView(of tab: BrowserTab) -> WKWebView? {
        guard let page = tab.webViewIfLoaded else { return nil }
        let reader = page.superview?.subviews.last { $0 !== page && ($0 as? WKWebView)?.accessibilityIdentifier() == "reader" }
        return (reader as? WKWebView) ?? page
    }
}

/// Снимок всей страницы, а не только видимой части: страница прокручивается по экрану, части складываются в одну картинку.
@MainActor
enum PageCapture {
    struct Shot {
        let image: CGImage
        /// Страница длиннее предела — снято только начало.
        let cut: Bool
    }

    enum Failure: Error { case unavailable, loading, busy, interrupted, tooBig }

    /// Дальше этого (в точках страницы) не снимаем: бесконечная лента не кончится никогда.
    static let maxHeight = 30_000.0
    /// Предел размера картинки в памяти: 64 млн точек — 256 МБ. Не помещается в чёткости Retina — снимаем в обычной.
    static let maxPixels = 64_000_000.0
    /// Вкладки, которые снимаются сейчас: второй снимок той же страницы сбил бы прокрутку первого.
    private static var busy: Set<UUID> = []

    static func capture(_ tab: BrowserTab) async throws -> Shot {
        guard let wv = PageFiles.shownView(of: tab), wv.window != nil else { throw Failure.unavailable }
        guard !tab.isLoading, !wv.isLoading else { throw Failure.loading }
        guard busy.insert(tab.id).inserted else { throw Failure.busy }
        let magnification = wv.magnification, address = wv.url
        if magnification != 1 { wv.magnification = 1 }   // без нужды не трогаем: присваивание сбивает прокрутку
        defer { busy.remove(tab.id); if magnification != 1 { wv.magnification = magnification } }
        do {
            let shot = try await stitch(wv) { PageFiles.shownView(of: tab) === wv && wv.window != nil && wv.url == address }
            _ = try? await run(wv, CaptureScript.end)
            return shot
        } catch {
            _ = try? await run(wv, CaptureScript.end)
            throw error
        }
    }

    private static func run(_ wv: WKWebView, _ script: String, _ args: [String: Any] = [:]) async throws -> Any? {
        try await wv.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .defaultClient)
    }

    private struct Place {
        /// Снимаемая часть в точках окна.
        let rect: CGRect
        /// Точек окна в одной точке страницы (масштаб страницы).
        let zoom, top, all: Double

        init?(_ any: Any?, view: CGRect) {
            guard let d = any as? [String: Any] else { return nil }
            func n(_ k: String) -> Double { (d[k] as? NSNumber)?.doubleValue ?? 0 }
            guard n("iw") > 0, n("w") > 0, n("h") > 0 else { return nil }
            let zoom = view.width / n("iw")
            self.zoom = zoom
            rect = CGRect(x: n("x") * zoom, y: n("y") * zoom, width: n("w") * zoom, height: n("h") * zoom).intersection(view)
            top = n("top"); all = n("all")
        }
    }

    private static func stitch(_ wv: WKWebView, alive: () -> Bool) async throws -> Shot {
        func place() async throws -> Place {
            guard alive(), let p = Place(try await run(wv, CaptureScript.place), view: wv.bounds), !p.rect.isEmpty else { throw Failure.interrupted }
            return p
        }
        _ = try await run(wv, CaptureScript.begin)
        let zoom = try await place().zoom
        let limit = maxHeight / zoom
        _ = try await run(wv, CaptureScript.warm, ["limit": limit, "seconds": 20])
        let area = try await place()
        let height = min(area.all, limit), step = area.rect.height / zoom   // в точках страницы
        guard step > 8 else { throw Failure.unavailable }

        let size = CGSize(width: area.rect.width, height: height * zoom)
        let backing = Double(wv.window?.backingScaleFactor ?? 2)
        let scale = size.width * size.height * backing * backing <= maxPixels ? backing
            : min(1, (maxPixels / (size.width * size.height)).squareRoot())
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.tooBig }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high

        let cfg = WKSnapshotConfiguration()
        cfg.rect = area.rect
        cfg.snapshotWidth = NSNumber(value: area.rect.width * scale / backing)
        cfg.afterScreenUpdates = true

        var covered = 0.0   // до какой строки страницы снято без пропусков
        var stuck = false   // прокрутка дальше не пошла
        while covered < height - 0.5 {
            let want = covered == 0 ? 0 : max(0, covered - 2)   // нахлёст: между частями не остаётся щели
            let last = want + step >= height - 0.5
            var tile: CGImage?, top = 0.0
            // Человек мог прокрутить страницу во время снимка — такую часть переснимаем.
            for _ in 0..<4 where tile == nil {
                guard alive() else { throw Failure.interrupted }
                top = (try await run(wv, CaptureScript.go, ["y": want, "first": covered == 0, "last": last]) as? NSNumber)?.doubleValue ?? -1
                guard top >= 0, top <= covered + 0.5 else { continue }
                let image = try await wv.takeSnapshot(configuration: cfg)
                if abs(try await place().top - top) < 0.5 { tile = image.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            }
            guard let tile else { throw Failure.interrupted }
            let y = top * zoom * scale, th = area.rect.height * scale
            ctx.draw(tile, in: CGRect(x: 0, y: Double(h) - y - th, width: Double(w), height: th))
            guard top + step > covered + 0.5 else { stuck = true; break }   // страница стала короче, чем была, — или не даёт прокрутить
            covered = min(height, top + step)
        }
        guard var image = ctx.makeImage() else { throw Failure.tooBig }
        let real = Int((covered * zoom * scale).rounded())
        if real < h, let shorter = image.cropping(to: CGRect(x: 0, y: 0, width: w, height: max(1, real))) { image = shorter }
        // Прокрутка остановилась, а страница ниже продолжается (сайт сам возвращает её к разделу) — снимок не весь.
        let below = stuck ? Self.leftBelow(covered: covered, all: min(try await place().all, limit)) : false
        return Shot(image: image, cut: area.all > limit + 1 || below)
    }

    /// Осталось ли неснятое ниже строки `covered` при высоте страницы `all` (в точках страницы).
    nonisolated static func leftBelow(covered: Double, all: Double) -> Bool { all > covered + 1 }

    /// Картинка в PNG — не на главном потоке: длинная страница кодируется секунды.
    nonisolated static func png(_ image: CGImage) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let data = NSMutableData()
            guard let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(d, image, nil)
            return CGImageDestinationFinalize(d) ? data as Data : nil
        }.value
    }

    /// Команда целиком: снять и сохранить в «Загрузки» или положить в буфер (`pasteboard`).
    static func perform(_ tab: BrowserTab, in window: NSWindow?, pasteboard: NSPasteboard? = nil) async {
        if !busy.contains(tab.id) { Toast.show("Снимаю страницу целиком — не прокручивайте её…", in: window) }
        do {
            let title = tab.displayTitle
            let shot = try await capture(tab)
            guard let data = await png(shot.image) else { throw Failure.tooBig }
            let cut = shot.cut ? " " + String(localized: "Страница очень длинная — снято только начало.") : ""
            if let pasteboard {
                pasteboard.clearContents()
                pasteboard.setData(data, forType: .png)
                Toast.show(verbatim: String(localized: "Снимок всей страницы скопирован.") + cut, in: window)
            } else {
                let file = PageFiles.newFile(title: title, ext: "png")
                try await Task.detached { try data.write(to: file, options: .atomic) }.value
                Toast.showSaved(String(localized: "Снимок всей страницы — в «Загрузках».") + cut, files: [file], in: window)
            }
        } catch Failure.busy {
            // Второе нажатие, пока идёт первый снимок: он и сохранится.
        } catch Failure.loading {
            Toast.show("Страница ещё загружается — снимите её, когда загрузится", in: window, isError: true)
        } catch Failure.interrupted {
            Toast.show("Снимок прерван: страница сменилась или её прокрутили", in: window, isError: true)
        } catch {
            Toast.show("Эту страницу целиком снять не вышло", in: window, isError: true)
        }
    }
}

extension BrowserWindowController {
    @objc func savePageShot(_ sender: Any?) {
        guard let t = selectedTab else { return }
        Task { @MainActor in await PageCapture.perform(t, in: window) }
    }
    @objc func copyPageShot(_ sender: Any?) {
        guard let t = selectedTab else { return }
        Task { @MainActor in await PageCapture.perform(t, in: window, pasteboard: .general) }
    }
    @objc func toggleTabRecording(_ sender: Any?) { TabRecorder.shared.toggle(selectedTab, in: self) }
}

/// Пункты меню «Файл» и команды быстрого поиска: снимок и запись страницы.
@MainActor
enum PageCaptureMenu {
    typealias W = BrowserWindowController

    static func recordTitle(on: Bool) -> String {
        on ? String(localized: "Остановить запись вкладки") : String(localized: "Записать вкладку в видео")
    }

    static var items: [NSMenuItem] {
        [MainMenuBuilder.item("Сохранить снимок всей страницы", #selector(W.savePageShot(_:)), "s", [.command, .option]),
         MainMenuBuilder.item("Скопировать снимок всей страницы", #selector(W.copyPageShot(_:))),
         MainMenuBuilder.item("Записать вкладку в видео", #selector(W.toggleTabRecording(_:)))]
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("savePageShot", String(localized: "Сохранить снимок всей страницы"), "camera.viewfinder", keys: "⌥⌘S",
                          ["снимок", "скриншот", "screenshot", "capture"], in: .browser) { $0.send(#selector(W.savePageShot(_:))) },
         QuickOpenCommand("copyPageShot", String(localized: "Скопировать снимок всей страницы"), "doc.on.clipboard",
                          ["снимок", "скриншот", "буфер", "screenshot", "copy"], in: .browser) { $0.send(#selector(W.copyPageShot(_:))) },
         QuickOpenCommand("recordTab", recordTitle(on: TabRecorder.shared.isOn), "record.circle",
                          ["запись", "видео", "записать", "record", "video"], in: .browser) { $0.send(#selector(W.toggleTabRecording(_:))) }]
    }
}
