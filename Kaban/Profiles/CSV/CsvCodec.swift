import Foundation

/// Таблица CSV по RFC 4180: поля в кавычках, "" внутри кавычек, переносы строк внутри поля, CRLF и LF.
/// Разделитель — запятая или точка с запятой (русский Excel сохраняет через «;»), определяется сам.
enum CsvCodec {
    static let bom = "\u{FEFF}"

    /// Текст файла: UTF-8 (с BOM или без), UTF-16 с BOM; иначе Windows-1251 (так сохраняет русский Excel «CSV»).
    static func text(from data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .windowsCP1251)
    }

    /// Разделитель по первой строке (вне кавычек): чего больше — «;», «,» или табуляции.
    static func detectDelimiter(_ text: String) -> Character {
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var quoted = false
        for ch in text.prefix(20_000) {
            if ch == "\"" { quoted.toggle(); continue }
            if quoted { continue }
            if ch == "\n" || ch == "\r\n" || ch == "\r" { break }
            if counts[ch] != nil { counts[ch]! += 1 }
        }
        let best = counts.max { a, b in a.value != b.value ? a.value < b.value : order(a.key) > order(b.key) }
        return (best?.value ?? 0) > 0 ? best!.key : ","
    }
    private static func order(_ c: Character) -> Int { c == "," ? 0 : c == ";" ? 1 : 2 }

    /// Разобрать текст в строки. `delimiter == nil` — определить самому. BOM в начале убирается.
    /// Пустые строки файла пропускаются; короткие строки дополняются пустыми полями до ширины заголовка — это делает импорт.
    static func parse(_ raw: String, delimiter: Character? = nil) -> [[String]] {
        scan(raw, delimiter: delimiter).rows
    }

    /// Кавычка открыта и не закрыта до конца файла: всё, что ниже, стало бы одной ячейкой (заметкой первого профиля),
    /// а строки с прокси и паролями — пропали. `line` — строка файла, где кавычка открыта.
    struct UnclosedQuote: Error, Equatable {
        var line: Int
        var text: String {
            String(localized: "В строке \(line) кавычка открыта и не закрыта: всё, что ниже, прочиталось бы как одна ячейка. Исправьте эту строку в файле и загрузите его снова.")
        }
    }

    /// То же, что `parse`, но незакрытая кавычка — ошибка с номером строки, а не «последняя ячейка до конца файла».
    static func parseChecked(_ raw: String, delimiter: Character? = nil) throws -> [[String]] {
        let out = scan(raw, delimiter: delimiter)
        if let line = out.unclosedAt { throw UnclosedQuote(line: line) }
        return out.rows
    }

    private static func scan(_ raw: String, delimiter: Character?) -> (rows: [[String]], unclosedAt: Int?) {
        var text = Substring(raw)
        if text.hasPrefix(bom) { text = text.dropFirst() }
        let sep = delimiter ?? detectDelimiter(String(text.prefix(20_000)))
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var fieldStarted = false   // поле начиналось с кавычки (тогда пустое "" — тоже значение)
        var line = 1, quoteLine = 1   // строка файла сейчас и строка, где открыта текущая кавычка
        var i = text.startIndex
        func endRow() {
            row.append(field)
            if !(row.count == 1 && row[0].isEmpty && !fieldStarted) { rows.append(row) }
            row = []; field = ""; fieldStarted = false
        }
        while i < text.endIndex {
            let ch = text[i]
            if quoted {
                if ch == "\"" {
                    let next = text.index(after: i)
                    if next < text.endIndex, text[next] == "\"" { field.append("\""); i = text.index(after: next); continue }
                    quoted = false
                } else {
                    if ch == "\n" || ch == "\r\n" || ch == "\r" { line += 1 }
                    field.append(ch)
                }
            } else if ch == "\"" && field.isEmpty && !fieldStarted {
                quoted = true; fieldStarted = true; quoteLine = line
            } else if ch == sep {
                row.append(field); field = ""; fieldStarted = false
            } else if ch == "\n" || ch == "\r\n" || ch == "\r" {
                line += 1
                endRow()
            } else {
                field.append(ch)
            }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty || fieldStarted { endRow() }
        return (rows, quoted ? quoteLine : nil)
    }

    /// С чего начинается формула: обычные и полноширинные знаки, табуляция, возврат каретки.
    private static let formulaStarts = "=+-@＝＋－＠\t\r".unicodeScalars

    /// Одно поле для записи: в кавычках, если есть кавычка, перенос строки или ЛЮБОЙ из разделителей: Excel с русскими
    /// настройками делит по «;», и из «текст;=ФОРМУЛА» без кавычек вышла бы отдельная ячейка с формулой.
    /// Текст, который Excel принял бы за формулу, начинается с апострофа. Знаки сверяются по одному коду, а не «буквой»:
    /// для Swift «\r\n» — одна буква, и ни «\r», ни «\n» в ней не находятся.
    static func escape(_ value: String, delimiter: Character = ",") -> String {
        var v = value
        // Свой апостроф перед знаком формулы («'+А») тоже получает защитный: иначе при чтении он снялся бы как защита.
        if let f = v.unicodeScalars.first, formulaStarts.contains(f) || unescapeFormula(v) != v { v = "'" + v }
        let needsQuotes = v.contains(delimiter) || v.unicodeScalars.contains { ",;\t\"\n\r".unicodeScalars.contains($0) } || v.hasPrefix(" ") || v.hasSuffix(" ")
        return needsQuotes ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }

    /// Убрать апостроф-защиту от формул, поставленный при выгрузке.
    static func unescapeFormula(_ value: String) -> String {
        let u = value.unicodeScalars
        // Защитный апостроф — первый; за ним могут идти свои апострофы значения («''+А» было «'+А»).
        guard u.first == "'", let second = u.drop(while: { $0 == "'" }).first, formulaStarts.contains(second) else { return value }
        return String(u.dropFirst())
    }

    /// Весь файл: с BOM (Excel тогда открывает кириллицу правильно), строки через CRLF.
    static func encode(_ rows: [[String]], delimiter: Character = ",", withBOM: Bool = true) -> String {
        let body = rows.map { $0.map { escape($0, delimiter: delimiter) }.joined(separator: String(delimiter)) }.joined(separator: "\r\n")
        return (withBOM ? bom : "") + body + "\r\n"
    }
}
