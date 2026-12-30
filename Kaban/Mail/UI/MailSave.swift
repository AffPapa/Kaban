// Почта, экран (ML5): сохранение — письмо в `.eml` как пришло, вложение в файл, несколько писем в папку, список сломанных ящиков.
// Запись вынесена в функции с адресом назначения (их проверяют тесты); системная панель выбора — отдельно, тонкой обёрткой.
import AppKit
import UniformTypeIdentifiers

@MainActor
enum MailSave {
    // MARK: Имена и запись

    /// Имя файла письма: дата и тема, безопасное для диска.
    nonisolated static func emlName(subject: String, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        let title = MimeTree.safeFileName(subject.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = f.string(from: date) + (title.isEmpty ? "" : " " + String(title.prefix(80)))
        return base + ".eml"
    }

    /// Имя, которого в папке ещё нет: «файл.eml», «файл 2.eml»…
    nonisolated static func free(_ name: String, in folder: URL, taken: inout Set<String>) -> URL {
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var candidate = name, n = 1
        while taken.contains(candidate.lowercased()) || FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            n += 1
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
        }
        taken.insert(candidate.lowercased())
        return folder.appendingPathComponent(candidate)
    }

    nonisolated static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    /// Письмо в файл — байт в байт, как пришло с сервера.
    static func saveEml(_ key: MailMessageKey, to url: URL, engine: any MailEngine) async throws {
        try write(try await engine.body(key), to: url)
    }

    /// Вложение из письма в файл. Вложения без байтов (временная почта) сохранить нельзя.
    nonisolated static func saveAttachment(_ attachment: MailAttachment, from eml: Data, to url: URL) throws {
        guard attachment.canSave, let data = MimeTree.parse(eml).data(of: attachment) else { throw MailError(.parseFailed, detail: "attachment") }
        try write(data, to: url)
    }

    /// Несколько писем — в папку, каждое своим файлом `.eml`. Возвращает, сколько записано и сколько не удалось.
    static func saveMany(_ headers: [MailHeader], into folder: URL, engine: any MailEngine) async -> (saved: Int, failed: Int) {
        var taken = Set<String>(), saved = 0, failed = 0
        for h in headers {
            let url = free(emlName(subject: h.subject, date: h.date), in: folder, taken: &taken)
            do { try await saveEml(h.key, to: url, engine: engine); saved += 1 } catch { failed += 1 }
        }
        return (saved, failed)
    }

    /// Список сломанных ящиков для файла: адрес и причина. Паролей, серверов и строк прокси здесь нет.
    nonisolated static func brokenList(_ rows: [(address: String, reason: String)]) -> String {
        func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
        return rows.map { cell($0.address) + ";" + cell($0.reason) }.joined(separator: "\n") + "\n"
    }

    static func exportBroken(_ model: MailModel, to url: URL) throws {
        let text = brokenList(model.broken.map { ($0.address, model.reasonWords($0)) })
        try write(Data(("\u{FEFF}" + text).utf8), to: url)
    }

    // MARK: Системная панель выбора (в тестах не показывается)

    private static var window: NSWindow? { ControlCenter.window }

    private static func place(_ name: String, _ done: @escaping @MainActor (URL) -> Void) {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.canCreateDirectories = true
        run(p) { if let u = p.url { done(u) } }
    }

    private static func run(_ p: NSSavePanel, _ ok: @escaping @MainActor () -> Void) {
        let done: (NSApplication.ModalResponse) -> Void = { r in MainActor.assumeIsolated { if r == .OK { ok() } } }
        if let window { p.beginSheetModal(for: window, completionHandler: done) } else { p.begin(completionHandler: done) }
    }

    private static func say(_ text: String, isError: Bool = false) { Toast.show(verbatim: text, in: window, isError: isError) }

    static func askAndSave(_ model: MailModel, _ header: MailHeader) {
        place(emlName(subject: header.subject, date: header.date)) { url in
            Task {
                do { try await saveEml(header.key, to: url, engine: model.engine); say(MailWords.saved) } catch { say(MailWords.saveFailed, isError: true) }
            }
        }
    }

    static func askAndSaveAttachment(_ attachment: MailAttachment, eml: Data) {
        place(MimeTree.safeFileName(attachment.name)) { url in
            do { try saveAttachment(attachment, from: eml, to: url); say(MailWords.saved) } catch { say(MailWords.saveFailed, isError: true) }
        }
    }

    static func askAndSaveMany(_ model: MailModel, keys headers: [MailHeader]) {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = MailWords.saveHere
        run(p) {
            guard let folder = p.url else { return }
            Task {
                let r = await saveMany(headers, into: folder, engine: model.engine)
                say(MailWords.savedMany(r.saved, failed: r.failed), isError: r.failed > 0)
            }
        }
    }

    static func askAndExportBroken(_ model: MailModel) {
        place(MailWords.brokenFileName + ".csv") { url in
            do { try exportBroken(model, to: url); say(MailWords.saved) } catch { say(MailWords.saveFailed, isError: true) }
        }
    }

    /// Файл со списком ящиков для массового добавления: только чтение текста, сам файл не меняется.
    static func askBulkFile(_ done: @escaping @MainActor (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.plainText, .commaSeparatedText, .text]
        run(p) { if let u = p.url { done(u) } }
    }
}
