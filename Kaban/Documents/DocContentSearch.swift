// Поиск ⌘K по рабочим копиям. Никаких исходников, удалённых версий, экспорта или расчёта формул.
// В очередь уходит список карточек и путей. Тексты после прохода не хранятся.
import AppKit

actor DocContentSearch {
    struct Source: Sendable {
        let card: DocCard
        let file: URL
        var openBook: DocBook?
        var openText: String?
    }

    struct Match: Sendable {
        let id: UUID
        let hint: String
    }

    @MainActor static func sources(linkedOnly: Bool) -> [Source] {
        let store = DocStore.shared
        return store.list().compactMap { card in
            guard card.kind != .file, !linkedOnly || card.kind == .sheet else { return nil }
            var source = Source(card: card, file: store.workFile(card.id, kind: card.kind))
            if let open = store.existing(card.id) {
                switch open.content {
                case .sheet(let model): source.openBook = model.book
                case .text(let model): source.openText = model.storage.string
                case .broken, .file: return nil
                case .loading: break
                }
            }
            if linkedOnly && !card.linked && source.openBook == nil { return nil }
            return source
        }.sorted { $0.card.modified > $1.card.modified }
    }

    func find(_ sources: [Source], words: [String], profiles: Set<UUID>?, limit: Int) -> [Match] {
        guard limit > 0, !words.isEmpty || profiles != nil else { return [] }
        var results: [Match] = []
        for source in sources {
            if Task.isCancelled { return [] }
            if let hit = autoreleasepool(invoking: { Self.match(source, words: words, profiles: profiles) }) {
                results.append(hit)
                if results.count == limit { break }
            }
        }
        return results
    }

    private static func read(_ file: URL) -> Data? {
        // Допускаем системные ссылки в пути к контейнеру (например, /var), но не подмену папки документа или файла.
        let folder = file.deletingLastPathComponent()
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= DocLimit.fileBytes else { return nil }
        return try? Data(contentsOf: file, options: .mappedIfSafe)
    }

    private static func text(_ file: URL) -> String? {
        guard let data = read(file), !Task.isCancelled, let body = DocDisk.unwrap(data),
              DocDisk.isWholeRTFD(body), !Task.isCancelled else { return nil }
        return try? NSAttributedString(data: body, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil).string
    }

    private static func match(_ source: Source, words: [String], profiles: Set<UUID>?) -> Match? {
        let title = QuickOpenText.fold(source.card.title)
        let missing = words.filter { !title.contains($0) }
        let id = source.card.id
        switch source.card.kind {
        case .file: return nil
        case .text:
            guard profiles == nil, !missing.isEmpty, let body = source.openText ?? text(source.file),
                  !Task.isCancelled else { return nil }
            let folded = QuickOpenText.fold(body)
            guard missing.allSatisfy({ !Task.isCancelled && folded.contains($0) }) else { return nil }
            return Match(id: id, hint: String(localized: "В тексте документа"))
        case .sheet:
            guard let book = source.openBook ?? read(source.file).flatMap({ try? DocDisk.decodeBook($0) }) else { return nil }
            var needed = missing
            var hint: String?
            for sheet in book.sheets {
                guard !Task.isCancelled else { return nil }
                if let profiles, !sheet.profiles.values.contains(where: profiles.contains) { continue }
                let name = QuickOpenText.fold(sheet.name)
                needed.removeAll { name.contains($0) }
                if needed.isEmpty { return Match(id: id, hint: hint ?? sheet.name) }
                for (ref, cell) in sheet.cells {
                    if Task.isCancelled { return nil }
                    if let profiles, sheet.profiles[ref.row].map(profiles.contains) != true { continue }
                    // Живые столбцы могут содержать устаревшее значение профиля. Не показываем его по ошибке.
                    if sheet.isLive(ref) { continue }
                    let value: String = switch cell.value {
                    case .empty: ""
                    case .text(let s), .error(let s): s
                    case .bool(let b): b ? "true да" : "false нет"
                    case .number(let n): String(n) + " " + String(n).replacingOccurrences(of: ".", with: ",")
                    }
                    let content = QuickOpenText.fold(value + " " + (cell.formula ?? ""))
                    let before = needed.count
                    needed.removeAll { content.contains($0) }
                    if needed.count < before { hint = sheet.name }
                    if needed.isEmpty { return Match(id: id, hint: sheet.name) }
                }
            }
            return nil
        }
    }
}
