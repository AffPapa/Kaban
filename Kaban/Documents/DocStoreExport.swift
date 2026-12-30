// Документ наружу: «Сохранить как…» в другом формате, исходный файл как есть, «Выгрузить все» папкой.
// Пишется только туда, куда указал человек; существующие файлы при выгрузке не затираются.
import AppKit
import UniformTypeIdentifiers

/// Во что сохранить: исходник без изменений или рабочая копия в формате с этим расширением.
enum DocOutput: Hashable {
    case original
    case format(String)
}

/// О чём спросить перед записью в файл: чего не умеет сам вид файла и чего Kaban не перенёс ещё при открытии.
struct DocSaveQuestion: Equatable, Sendable {
    /// Не сохранится в этом виде файла.
    var write: [String] = []
    /// Не перенеслось из исходного файла при открытии: в новом файле этого тоже не будет.
    var read: [String] = []
    var isEmpty: Bool { write.isEmpty && read.isEmpty }
    /// Всё, чего не будет в новом файле, одним списком.
    var items: [String] { read + write }
}

extension DocStore {
    /// Что спросить перед записью. Потери чтения называются, когда файл пишется в том же виде, из которого документ
    /// пришёл: именно так человек заменяет свой файл урезанным. «Понятно» на полосе этот вопрос не отменяет.
    func question(_ c: DocCard, as ext: String, write: DocLoss) -> DocSaveQuestion {
        DocSaveQuestion(write: write.items, read: ext == c.ext ? c.fileLoss.filter { !write.items.contains($0) } : [])
    }

    /// Имя в окне сохранения. Рабочая копия документа из файла — «название (Kaban)»: исходный файл случайно не затрётся.
    func suggestedName(_ c: DocCard, _ o: DocOutput) -> String {
        let base = Self.fileBase(c.title)
        guard case .format = o, !c.ext.isEmpty else { return base }
        return base + " (Kaban)"
    }

    /// Во что сохранять по ⌥⇧⌘S: в тот вид, из которого документ пришёл; свой — .xlsx или .docx; просмотр — исходник.
    func defaultOutput(_ c: DocCard) -> DocOutput? {
        let all = outputs(c)
        return all.first { $0 == .format(c.ext) } ?? all.first
    }

    /// Чем можно сохранить этот документ.
    func outputs(_ c: DocCard) -> [DocOutput] {
        let formats: [String] = switch c.kind {
        case .sheet: DocSheetFormats.writable
        case .text: DocTextFormats.writable
        case .file: []
        }
        return formats.map(DocOutput.format) + (c.ext.isEmpty ? [] : [.original])
    }

    func fileExtension(_ o: DocOutput, _ c: DocCard) -> String { if case .format(let e) = o { e } else { c.ext } }

    /// Байты документа в формате `ext` и что в нём не сохранится. Берётся то, что на экране, а не последняя запись.
    func render(_ c: DocCard, as ext: String) async throws -> (data: Data, loss: DocLoss) {
        guard !isLocked() else { throw DocStoreError.locked }
        let work = workFile(c.id, kind: c.kind)
        switch c.kind {
        case .file: throw DocFileError.unsupported
        case .text:
            let text: NSAttributedString
            if case .text(let m)? = existing(c.id)?.content { text = NSAttributedString(attributedString: m.storage) } else { text = try DocDisk.decodeText(Data(contentsOf: work)) }
            return try formats.writeText(text, ext)
        case .sheet:
            var live: DocBook?, shown = 0
            if case .sheet(let m)? = existing(c.id)?.content { 
                m.finishEditing()   // набранное, но не введённое в ячейку — тоже то, что на экране
                // Живые столбцы сетка освежает с задержкой, а у закрытой с несохранённой правкой — никогда: в файл идут свежие.
                (live, shown) = (DocLive.refreshed(m.book, recalculate: false), (m.editor as? DocSheetController)?.index ?? 0)
            }
            let write = formats.writeSheet, recalculate = formats.recalculate
            let got = try await Task.detached(priority: .userInitiated) { [live, shown] in
                // Таблицу не открывали — живые столбцы освежаются перед записью в файл.
                var book = if let live { live } else { try await DocLive.refreshed(DocDisk.decodeBook(Data(contentsOf: work)), recalculate: false) }
                // Большие таблицы считаются в стороне: в файл идут итоги, а не то, что успело посчитаться.
                // Расчёту не хватило предела работы — прежние итоги называются среди потерь, до записи.
                let report = recalculate(&book)
                guard ext == "csv", book.sheets.count > 1 else { return DocSheetFormats.noting(report, sheet: ext == "csv" ? 0 : nil, in: try write(book, ext)) }
                // В .csv помещается один лист: берётся тот, что на экране, и об этом сказано словами.
                let at = book.sheets.indices.contains(shown) ? shown : 0, one = book.sheets[at]
                var got = DocSheetFormats.noting(report, sheet: at, in: try write(DocBook(sheets: [one]), ext))
                got.loss.items.insert(String(localized: "другие листы, кроме «\(one.name)»"), at: 0)
                return got
            }.value
            // Пока файл собирался в стороне, Kaban могли запереть: готовое наружу не отдаётся.
            guard !isLocked() else { throw DocStoreError.locked }
            return got
        }
    }

    /// Исходник как есть. На месте уже есть файл — человек согласился на замену в окне сохранения.
    func copyOriginal(_ c: DocCard, to url: URL) throws {
        guard !isLocked() else { throw DocStoreError.locked }
        guard let from = original(c) else { throw DocStoreError.failed }
        do {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: from.path, isDirectory: &isDir), !isDir.boolValue {
                try Data(contentsOf: from, options: .mappedIfSafe).write(to: url, options: .atomic)
                return
            }
            // Документ-папка: сначала копия во временном месте, потом подмена — сбой не оставит человека без обоих файлов.
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else { return try fm.copyItem(at: from, to: url) }
            let side = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? fm.removeItem(at: side) }
            let copy = side.appendingPathComponent(url.lastPathComponent)
            try fm.copyItem(at: from, to: copy)
            _ = try fm.replaceItemAt(url, withItemAt: copy)
        } catch { throw DocStoreError.failed }
    }

    /// Сохранить в файл. `ask` спрашивают, если в новом файле чего-то не будет; false — человек передумал, файла нет.
    func export(_ c: DocCard, _ o: DocOutput, to url: URL, ask: @MainActor (DocSaveQuestion) -> Bool) async throws -> Bool {
        guard case .format(let ext) = o else { try copyOriginal(c, to: url); return true }
        let got = try await render(c, as: ext)
        guard let now = card(c.id) else { throw DocStoreError.locked }
        let q = question(now, as: ext, write: got.loss)
        guard q.isEmpty || ask(q) else { return false }
        guard !isLocked() else { throw DocStoreError.locked }   // заперли, пока висел вопрос
        do { try got.data.write(to: url, options: .atomic) } catch { throw DocStoreError.failed }
        return true
    }

    struct ExportReport {
        var folder: URL
        var count = 0
        /// Названия документов, которые не выгрузились.
        var failed: [String] = []
        /// «Название: графики, макросы» — выгрузилось, но не всё.
        var lost: [String] = []
    }

    /// Все документы новой папкой внутри выбранной. Исходник лежит всегда; рабочая копия — если её правили или
    /// документ создан в Kaban (таблица — .xlsx, текст — .docx).
    func exportAll(into parent: URL) async throws -> ExportReport {
        guard !isLocked() else { throw DocStoreError.locked }
        let fm = FileManager.default, name = String(localized: "Документы Kaban")
        var dir = parent.appendingPathComponent(name, isDirectory: true), n = 2
        while fm.fileExists(atPath: dir.path) { dir = parent.appendingPathComponent("\(name) \(n)", isDirectory: true); n += 1 }
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: false) } catch { throw DocStoreError.failed }
        var r = ExportReport(folder: dir), taken: Set<String> = []
        for c in list() {
            guard !isLocked() else { throw DocStoreError.locked }   // заперли посреди выгрузки: дальше ничего не пишется
            let base = Self.fileBase(c.title)
            let changed = c.edited || existing(c.id)?.isDirty == true
            var ok = true
            if c.kind != .file, changed || c.ext.isEmpty {
                let ext = c.kind == .text ? "docx" : "xlsx"
                do {
                    let got = try await render(c, as: ext)
                    try got.data.write(to: Self.free(base, ext, in: dir, &taken), options: .atomic)
                    if !got.loss.isEmpty { r.lost.append("\(c.title): " + got.loss.items.joined(separator: ", ")) }
                } catch DocStoreError.locked { throw DocStoreError.locked } catch { ok = false }
            }
            if !c.ext.isEmpty {
                let title = changed && c.kind != .file ? base + " " + String(localized: "(исходный)") : base
                do { try copyOriginal(c, to: Self.free(title, c.ext, in: dir, &taken)) } catch { ok = false }
            }
            if ok { r.count += 1 } else { r.failed.append(c.title) }
        }
        return r
    }

    /// Имя файла из названия документа. Название из одних недопустимых знаков — «Документ» (общий разбор дал бы «Заметка»).
    static func fileBase(_ title: String) -> String {
        let base = NoteTransfer.fileBase(title)
        return base == NoteTransfer.fileBase("") && NoteTransfer.fileBase(title + "x") == "x" ? String(localized: "Документ") : base
    }

    private static func free(_ base: String, _ ext: String, in dir: URL, _ taken: inout Set<String>) -> URL {
        var n = 1, name = "\(base).\(ext)"
        while !taken.insert(name.lowercased()).inserted { n += 1; name = "\(base) \(n).\(ext)" }
        return dir.appendingPathComponent(name)
    }
}
