import AppKit
import ImageIO

/// Значки сайтов: грузим тем же прокси, что и профиль (иначе утечка IP), с языком профиля и заголовком Safari; кэш в памяти с пределом.
/// Адрес значка задаёт страница, а запрос делает программа — мимо защиты страницы (`LocalNetGuard`). Поэтому свои правила:
/// только `http`/`https`; на адреса этого Mac и местной сети — только если сама страница открыта с местного адреса.
@MainActor
final class FaviconLoader {
    static let shared = FaviconLoader()
    /// Не больше 500 значков в памяти — за день с сотнями профилей словарь рос без конца.
    static let cacheLimit = 500
    /// Сессий (по одной на прокси) держим не больше 16; самые давние закрываем.
    static let sessionLimit = 16

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = FaviconLoader.cacheLimit
        return c
    }()
    private var sessions: [String: (session: URLSession, used: Date)] = [:]
    /// Один и тот же значок, запрошенный несколькими вкладками сразу, грузим один раз.
    private var waiting: [String: [@MainActor (NSImage?) -> Void]] = [:]
    /// Что лежит в кэше от частных окон: закрылось окно — его значки забываются.
    private var privateKeys: [ProfileRef: Set<String>] = [:]
    /// Больше этого не скачиваем и не разбираем: адрес значка назначает страница, там может лежать что угодно.
    nonisolated static let byteLimit = 2_000_000, sideLimit = 4096, side = 128

    var sessionCount: Int { sessions.count }

    /// Можно ли запрашивать значок по адресу, который назвала страница `page`.
    nonisolated static func allowed(_ icon: URL, page: URL?) -> Bool {
        guard isWeb(icon) else { return false }
        if LocalNetGuard.isLocal(icon) { return page.map(LocalNetGuard.isLocal) ?? false }
        return true
    }

    /// Можно ли идти по перенаправлению: сервер значка не должен увести запрос на местный адрес или на другую схему.
    /// С местного адреса на местный — можно (туда запрос попал только со страницы, открытой с местного адреса).
    nonisolated static func redirectAllowed(from original: URL?, to target: URL?) -> Bool {
        guard let target, isWeb(target) else { return false }
        if LocalNetGuard.isLocal(target) { return original.map(LocalNetGuard.isLocal) ?? false }
        return true
    }

    private nonisolated static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host else { return false }
        return !host.isEmpty
    }

    /// `ref` — чей это значок: профили друг у друга готовых значков не берут, иначе один видел бы ответ, полученный через чужой прокси.
    func load(_ url: URL, ref: ProfileRef, proxy: ProxyEndpoint?, language: String? = nil, completion: @escaping @MainActor (NSImage?) -> Void) {
        guard Self.isWeb(url) else { completion(nil); return }   // `file:`, `data:` и прочее не запрашиваем никогда
        let key = "\(ref)|\(proxy?.cacheKey ?? "direct")|\(language ?? "")|\(url.absoluteString)"
        if let img = cache.object(forKey: key as NSString) { completion(img); return }
        if waiting[key] != nil { waiting[key]?.append(completion); return }
        waiting[key] = [completion]
        let session = session(proxy: proxy, language: language)
        Task {
            let img = await Self.fetch(url, session: session).flatMap(Self.image)
            let done = self.waiting.removeValue(forKey: key) ?? []
            if let img, !done.isEmpty {
                self.cache.setObject(img, forKey: key as NSString)
                if ref.isPrivate { self.privateKeys[ref, default: []].insert(key) }
            }
            done.forEach { $0(img) }
        }
    }

    /// Частное окно закрыто: его значки — тоже след посещённых сайтов.
    func forget(_ ref: ProfileRef) {
        privateKeys.removeValue(forKey: ref)?.forEach { cache.removeObject(forKey: $0 as NSString) }
        for key in waiting.keys where key.hasPrefix("\(ref)|") { waiting.removeValue(forKey: key) }
    }

    /// Готовый рисунок: растровый уже уменьшен, векторный (SVG) рисует система.
    enum Picture: Sendable { case bitmap(CGImage), vector(Data) }

    private static func image(_ p: Picture) -> NSImage? {
        switch p {
        case .bitmap(let cg): NSImage(cgImage: cg, size: .zero)
        case .vector(let data): NSImage(data: data)
        }
    }

    /// Скачать и разобрать не на главном потоке.
    private nonisolated static func fetch(_ url: URL, session: URLSession) async -> Picture? {
        await Task.detached(priority: .utility) {
            guard let (bytes, resp) = try? await session.bytes(from: url) else { return nil }
            guard (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400, resp.expectedContentLength <= Int64(byteLimit) else { bytes.task.cancel(); return nil }
            var data = Data()
            do {
                for try await b in bytes {
                    data.append(b)
                    if data.count > byteLimit { bytes.task.cancel(); return nil }
                }
            } catch { return nil }
            return picture(data)
        }.value
    }

    /// Уменьшить до размера значка. В файле `.ico` несколько картинок — берём самую подходящую; огромную не разбираем вовсе.
    nonisolated static func picture(_ data: Data) -> Picture? {
        guard data.count <= byteLimit else { return nil }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            return data.prefix(1000).range(of: Data("<svg".utf8)) != nil ? .vector(data) : nil
        }
        let sizes = (0..<min(CGImageSourceGetCount(src), 32)).compactMap { i -> (index: Int, side: Int)? in
            guard let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
                  (1...sideLimit).contains(w), (1...sideLimit).contains(h) else { return nil }
            return (i, max(w, h))
        }
        guard let best = sizes.filter({ $0.side >= 64 }).min(by: { $0.side < $1.side }) ?? sizes.max(by: { $0.side < $1.side }) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(src, best.index, options as CFDictionary).map(Picture.bitmap)
    }

    /// Сессия на пару «прокси + язык»: значок с адреса прокси не должен идти с языком системы. Лишние давние сессии закрываются.
    func session(proxy: ProxyEndpoint?, language: String?) -> URLSession {
        let key = (proxy?.cacheKey ?? "direct") + "|" + (language ?? "")
        if let s = sessions[key] {
            sessions[key]?.used = Date()
            return s.session
        }
        let s = URLSession(configuration: AppRequests.configuration(proxy: proxy, language: language, timeout: 10),
                           delegate: ProxyAuthDelegate(proxy: proxy, redirectAllowed: Self.redirectAllowed),   // без системного окна пароля прокси
                           delegateQueue: nil)
        sessions[key] = (s, Date())
        while sessions.count > Self.sessionLimit, let old = sessions.filter({ $0.key != key }).min(by: { $0.value.used < $1.value.used }) {
            old.value.session.finishTasksAndInvalidate()   // начатые загрузки доходят до конца
            sessions.removeValue(forKey: old.key)
        }
        return s
    }
}
