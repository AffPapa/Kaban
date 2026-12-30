// Открытие файла человека: что это на самом деле (по содержимому, а не только по названию), можно ли его открывать,
// копия внутрь и чтение. Файлы, которые при показе сами ходят в сеть, программы и архивы не открываются вовсе:
// системный просмотр обратился бы к чужому серверу мимо прокси, с настоящего адреса человека.
import AppKit
import ImageIO

/// Чтение и запись форматов. Подменяется в проверках.
struct DocFormats {
    var readSheet: @Sendable (Data, String) throws -> (book: DocBook, loss: DocLoss) = { try DocSheetFormats.read($0, ext: $1) }
    /// Часть формул приходит из файла без итога.
    var recalculate: @Sendable (inout DocBook) -> DocFormula.Report = { DocFormula.recalculate(&$0, changed: nil) }
    var writeSheet: @Sendable (DocBook, String) throws -> (data: Data, loss: DocLoss) = { try DocSheetFormats.write($0, ext: $1) }
    var readText: @MainActor (URL) throws -> (text: NSAttributedString, loss: DocLoss) = { try DocTextFormats.read($0) }
    var writeText: @MainActor (NSAttributedString, String) throws -> (data: Data, loss: DocLoss) = { try DocTextFormats.write($0, ext: $1) }
}

/// Почему файл не открылся.
enum DocRefusal: Error, Equatable, Sendable {
    /// Страница, письмо, векторная картинка со ссылками: сами ходят в сеть.
    case web
    case program, archive, unknown
    /// Внутри не то, что обещает название.
    case mismatch
    case tooBig, unreadable, damaged, unsupported, password
    case tooMany, locked, disk
}

enum DocIntake {
    /// Чем открывать; строка — настоящее расширение (по содержимому).
    enum Plan: Equatable, Sendable {
        case sheet(String), text(String), file(String), refused(DocRefusal)
    }

    private static let plain = ["txt", "md", "csv", "tsv"]
    private static let iWork = ["pages", "numbers", "key"]
    private static let web = ["html", "htm", "xhtml", "xht", "shtml", "mht", "mhtml", "webarchive", "svg", "svgz", "eml", "emlx", "msg", "mbox", "url", "webloc", "xml", "rss"]
    private static let archives = ["zip", "rar", "7z", "gz", "tgz", "tar", "bz2", "xz", "zst", "dmg", "iso", "pkg", "xip", "jar"]
    private static let programs = ["app", "exe", "msi", "bat", "cmd", "sh", "command", "tool", "scpt", "workflow", "dylib", "bundle", "apk", "ipa", "js", "vbs", "ps1"]
    /// Картинки, которые показываются: точечные, без ссылок наружу.
    private static let images = ["public.png": "png", "public.jpeg": "jpg", "public.heic": "heic", "public.heif": "heif", "com.compuserve.gif": "gif",
                                 "public.tiff": "tiff", "com.microsoft.bmp": "bmp", "org.webmproject.webp": "webp"]
    private static let imageNames = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp"]
    private static let office = ["xlsx", "ods", "docx", "doc", "rtf", "odt", "xls", "pptx", "pdf"]

    static func ext(_ url: URL) -> String {
        let e = url.pathExtension.lowercased()
        return ["markdown": "md", "text": "txt", "tab": "tsv"][e] ?? e
    }

    static func plan(_ url: URL) -> Plan {
        let e = ext(url)
        if web.contains(e) { return .refused(.web) }
        if programs.contains(e) { return .refused(.program) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .refused(.unreadable) }
        guard let size = weigh(url, folder: isDir.boolValue) else { return .refused(.mismatch) }
        guard size <= DocLimit.fileBytes else { return .refused(.tooBig) }
        if isDir.boolValue { return package(url, e) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .refused(.unreadable) }
        if let p = byContent(data, e) { return p }
        if archives.contains(e) { return .refused(.archive) }
        guard plain.contains(e) else { return .refused((imageNames + office + iWork).contains(e) ? .mismatch : .unknown) }
        // Текст с нулевыми байтами — не текст (кроме UTF-16 с меткой порядка).
        let head = data.prefix(4096)
        // UTF-16 без метки узнаёт сам разбор текста (`plainText`): спрашиваем его по началу файла, а не отказываем заранее.
        let utf16 = e != "csv" && e != "tsv" && data.count % 2 == 0 && DocTextFormats.plainText(Data(data.prefix(4096))) != nil
        guard head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) || !head.contains(0) || utf16 else { return .refused(.mismatch) }
        return e == "csv" || e == "tsv" ? .sheet(e) : .text(e)
    }

    /// Вес файла или папки-документа; nil — внутри ссылка на чужое место, такое не берётся.
    private static func weigh(_ url: URL, folder: Bool) -> Int? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isSymbolicLinkKey]
        guard folder else { return (try? url.resourceValues(forKeys: keys))?.fileSize ?? 0 }
        var sum = 0
        for case let f as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) ?? .init() {
            guard let v = try? f.resourceValues(forKeys: keys), v.isSymbolicLink != true else { return nil }
            sum += v.fileSize ?? 0
            if sum > DocLimit.fileBytes { break }
        }
        return sum
    }

    /// Документы-папки: .rtfd и старые файлы iWork.
    private static func package(_ url: URL, _ e: String) -> Plan {
        func has(_ n: String) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(n).path) }
        if has("Contents/MacOS") { return .refused(.program) }
        var isDir: ObjCBool = false   // «TXT.rtf» обязан быть файлом, а не папкой
        if e == "rtfd" { return FileManager.default.fileExists(atPath: url.appendingPathComponent("TXT.rtf").path, isDirectory: &isDir) && !isDir.boolValue ? .text("rtfd") : .refused(.mismatch) }
        if iWork.contains(e) { return has("Index") || has("Index.zip") || has("QuickLook") ? .file(e) : .refused(.mismatch) }
        return .refused(.unknown)
    }

    /// Опознать по первым байтам. nil — особых примет нет.
    private static func byContent(_ data: Data, _ e: String) -> Plan? {
        let head = Data(data.prefix(4096))
        func starts(_ b: [UInt8]) -> Bool { head.starts(with: b) }
        func starts(_ s: String) -> Bool { starts(Array(s.utf8)) }
        if [[0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xCA, 0xFE, 0xBA, 0xBE], [0x7F, 0x45, 0x4C, 0x46]].contains(where: starts)
            || (starts("MZ") && head.contains(0)) { return .refused(.program) }
        if starts("%PDF") { return .file("pdf") }
        if starts("{\\rtf") { return .text("rtf") }
        if XlsxZip.isZip(data) { return zip(data, e) }
        if XlsxZip.isCompoundDocument(data) { return compound(data) }
        if [[0x1F, 0x8B], [0x42, 0x5A, 0x68], [0xFD, 0x37, 0x7A, 0x58], [0x37, 0x7A, 0xBC, 0xAF]].contains(where: starts) || starts("Rar!") || starts("xar!") { return .refused(.archive) }
        if plain.contains(e) { return nil }   // код страницы в .txt — просто текст: показывается буквами, не страницей
        if let s = CGImageSourceCreateWithData(data as CFData, nil), let t = CGImageSourceGetType(s) as String?, let real = images[t] { return .file(real) }
        if isWeb(head) { return .refused(.web) }
        return nil
    }

    private static func zip(_ data: Data, _ e: String) -> Plan {
        var limits = XlsxLimits.standard
        limits.fileBytes = DocLimit.fileBytes
        guard let z = try? XlsxZip(data, limits: limits), !z.repeated else { return .refused(office.contains(e) || iWork.contains(e) ? .damaged : .archive) }
        if z.has("xl/workbook.xml") { return .sheet("xlsx") }
        if z.has("word/document.xml") { return .text("docx") }
        if z.has("ppt/presentation.xml") { return .file("pptx") }
        if let m = try? z.read("mimetype") {
            let type = String(decoding: m.prefix(100), as: UTF8.self)
            if type.hasPrefix("application/vnd.oasis.opendocument.spreadsheet") { return .sheet("ods") }
            if type.hasPrefix("application/vnd.oasis.opendocument.text") { return .text("odt") }
        }
        if iWork.contains(e), z.entries.keys.contains(where: { $0.hasSuffix(".iwa") || $0 == "index.zip" }) { return .file(e) }
        return .refused(office.contains(e) || iWork.contains(e) ? .mismatch : .archive)
    }

    /// Старые файлы Office и файлы под паролем: различаются по именам частей внутри (UTF-16).
    private static func compound(_ data: Data) -> Plan {
        func has(_ name: String) -> Bool { name.data(using: .utf16LittleEndian).map { data.range(of: $0) != nil } ?? false }
        if has("EncryptedPackage") { return .refused(.password) }
        if has("WordDocument") { return .text("doc") }
        if has("Workbook") { return .file("xls") }
        return .refused(.unknown)
    }

    /// Страница, письмо или векторная картинка, как бы файл ни назывался («отчёт.xls» из кабинетов часто страница).
    private static func isWeb(_ head: Data) -> Bool {
        let utf16 = head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF])
        let s = ((utf16 ? String(data: head.prefix(head.count & ~1), encoding: .utf16) : nil) ?? String(decoding: head, as: UTF8.self)).lowercased()
        return ["<html", "<!doctype", "<svg", "<head", "<body", "<script", "<table", "<meta", "<?xml", "mime-version:", "webmainresource"].contains { s.contains($0) }
    }

    /// Файлы, которые можно хотя бы посмотреть, если прочитать их для правки не вышло: просмотр проверен на обращения к сети.
    static func canPreview(_ p: Plan) -> Bool { p == .text("docx") || p == .sheet("xlsx") }
}

/// Файл, который не открылся: имя, причина и где лежит.
struct DocRefused: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let why: DocRefusal
    /// Есть смысл предложить «Только посмотреть».
    var preview = false
}

extension DocStore {
    struct Report { var added: [UUID] = []; var refused: [DocRefused] = []; var skipped = 0 }

    /// Открыть файлы: каждый — копией внутрь. `previewOnly` — без правки, даже если формат читается.
    func importFiles(_ urls: [URL], previewOnly: Bool = false) async -> Report {
        var r = Report(skipped: max(0, urls.count - DocLimit.importFiles))
        for url in urls.prefix(DocLimit.importFiles) {
            if Task.isCancelled { break }
            do { r.added.append(try await importFile(url, previewOnly: previewOnly)) } catch is CancellationError { break } catch {
                let f = error as? DocRefusedFile
                r.refused.append(DocRefused(url: url, why: f?.why ?? .disk, preview: f?.preview ?? false))
            }
        }
        return r
    }

    private struct DocRefusedFile: Error { var why: DocRefusal; var preview = false }

    private func importFile(_ url: URL, previewOnly: Bool) async throws -> UUID {
        let id = UUID(), dir: URL
        do { dir = try stage(id) } catch {
            throw DocRefusedFile(why: error as? DocStoreError == .locked ? .locked : error as? DocStoreError == .tooMany ? .tooMany : .disk)
        }
        do {
            let plan = await Task.detached(priority: .userInitiated) { Self.take(url, into: dir) }.value
            var card = DocCard(id: id, title: String(url.deletingPathExtension().lastPathComponent.prefix(DocLimit.title)), kind: .file)
            if card.title.isEmpty { card.title = String(localized: "Без названия") }
            try Task.checkCancellation()
            switch plan {
            case .refused(let why): throw DocRefusedFile(why: why)
            case .file(let e): card.ext = e
            case .sheet(let e), .text(let e):
                card.ext = e
                if previewOnly, DocIntake.canPreview(plan) { break }
                let copy = dir.appendingPathComponent("original." + e)
                do {
                    if case .sheet = plan {
                        let read = formats.readSheet, recalculate = formats.recalculate, work = dir.appendingPathComponent(Self.workName(.sheet))
                        let job = Task.detached(priority: .userInitiated) {
                            var got = try read(Data(contentsOf: copy), e)
                            try Task.checkCancellation()
                            _ = recalculate(&got.book)
                            try Task.checkCancellation()
                            try DocDisk.replace(DocDisk.encode(got.book), at: work)
                            return got.loss.items
                        }
                        // Отмена доходит и до разбора: он сам останавливается посреди файла.
                        card.loss = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                        card.fileLoss = card.loss
                        card.kind = .sheet
                    } else {
                        let got = try formats.readText(copy)
                        try DocDisk.replace(DocDisk.encode(got.text), at: dir.appendingPathComponent(Self.workName(.text)))
                        (card.kind, card.loss, card.fileLoss) = (.text, got.loss.items, got.loss.items)
                    }
                } catch is CancellationError { throw CancellationError() } catch {
                    throw DocRefusedFile(why: Self.why(error), preview: DocIntake.canPreview(plan))
                }
            }
            try Task.checkCancellation()
            if isLocked() { throw DocRefusedFile(why: .locked) }   // заперли, пока файл читался
            try shelve(card, from: dir)
            return id
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    private nonisolated static func why(_ e: Error) -> DocRefusal {
        switch e {
        case DocFileError.unsupported: .unsupported
        case DocFileError.tooBig: .tooBig
        case DocFileError.locked: .password
        case is DocStoreError: .disk
        default: .damaged
        }
    }

    /// Скопировать файл человека внутрь и опознать копию (а не оригинал: он мог бы смениться между проверкой и копией).
    nonisolated static func take(_ url: URL, into dir: URL) -> DocIntake.Plan {
        let fm = FileManager.default
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let real = url.resolvingSymlinksInPath()
        // Сначала — по самому файлу: гигабайтный архив копировать незачем.
        let first = DocIntake.plan(real)
        if case .refused = first { return first }
        let copy = dir.appendingPathComponent("incoming." + real.pathExtension)
        guard (try? fm.copyItem(at: real, to: copy)) != nil else { return .refused(.unreadable) }
        let plan = DocIntake.plan(copy)
        switch plan {
        case .refused: return plan
        case .sheet(let e), .text(let e), .file(let e):
            let place = dir.appendingPathComponent("original." + e)
            guard (try? fm.moveItem(at: copy, to: place)) != nil else { return .refused(.disk) }
            tighten(place)
            return plan
        }
    }

    /// Права — только владельцу, запускать нельзя.
    private nonisolated static func tighten(_ url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        try? fm.setAttributes([.posixPermissions: isDir.boolValue ? 0o700 : 0o600], ofItemAtPath: url.path)
        if isDir.boolValue { for n in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] { tighten(url.appendingPathComponent(n)) } }
    }
}
