// Почта: разбор вставленного списка ящиков. Чистая функция: текст нигде не сохраняется и в журнал не идёт,
// пароль сразу уходит в `MailSecret`.
import Foundation

enum MailBulkParse {
    static let separators: Set<Character> = [":", ";", "|", "\t"]

    /// Что не так со строкой — словами для человека.
    enum Problem: CaseIterable {
        case emptyLine, badAddress, noPassword, duplicate, wrongPort

        var text: String {
            switch self {
            case .emptyLine: String(localized: "Пустая строка")
            case .badAddress: String(localized: "Адрес записан неверно")
            case .noPassword: String(localized: "Нет пароля")
            case .duplicate: String(localized: "Такой адрес уже есть выше")
            case .wrongPort: String(localized: "Порт должен быть 993")
            }
        }
    }

    /// Виды строк: `адрес:пароль`, `адрес:пароль:сервер:порт`, `адрес;пароль;профиль`. Разделитель строки — первый из
    /// `:` `;` `|` или табуляции после адреса; он же делит остальное. Пароль может содержать разделитель:
    /// - хвост «сервер, порт» узнаётся по виду (имя сервера с точкой и число) и отрезается с конца;
    /// - имя профиля — последнее поле, но только при разделителях `;` `|` и табуляции: с двоеточием всё после адреса — пароль.
    /// Пустые строки внутри списка помечаются, по краям — отбрасываются. Повтор адреса помечается у второй и следующих строк.
    static func parse(_ text: String) -> [MailBulkLine] {
        var out: [MailBulkLine] = []
        var blank = Set<Int>()
        var seen = Set<String>()
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (i, raw) in rows.enumerated() {
            var row = String(raw)
            if row.hasPrefix("\u{FEFF}") { row.removeFirst() }
            row = row.trimmingCharacters(in: .whitespaces)
            if row.isEmpty {
                blank.insert(i + 1)
                out.append(MailBulkLine(line: i + 1, address: "", password: MailSecret(""), host: nil, port: nil, profileName: nil, problem: Problem.emptyLine.text))
                continue
            }
            var item = one(row, line: i + 1)
            if item.problem == nil, !seen.insert(item.address.lowercased()).inserted { item.problem = Problem.duplicate.text }
            out.append(item)
        }
        while let last = out.last, blank.contains(last.line) { out.removeLast() }
        while let first = out.first, blank.contains(first.line) { out.removeFirst() }
        return out
    }

    private static func one(_ row: String, line: Int) -> MailBulkLine {
        func trimmed(_ s: some StringProtocol) -> String { s.trimmingCharacters(in: .whitespaces) }
        guard let cut = row.firstIndex(where: separators.contains) else {
            let address = trimmed(row)
            return MailBulkLine(line: line, address: address, password: MailSecret(""), host: nil, port: nil, profileName: nil,
                                problem: (isAddress(address) ? Problem.noPassword : Problem.badAddress).text)
        }
        let sep = row[cut]
        let address = trimmed(row[..<cut])
        var parts = row[row.index(after: cut)...].split(separator: sep, omittingEmptySubsequences: false).map(String.init)
        var host: String?, port: Int?, profile: String?
        if parts.count >= 3, let p = portNumber(trimmed(parts[parts.count - 1])), MailAutoconfig.isHostName(trimmed(parts[parts.count - 2])) {
            port = p
            host = trimmed(parts[parts.count - 2]).lowercased()
            parts.removeLast(2)
        } else if sep != ":", parts.count >= 2 {
            let name = trimmed(parts.removeLast())
            profile = name.isEmpty ? nil : name
        }
        let password = trimmed(parts.joined(separator: String(sep)))
        var problem: Problem?
        if !isAddress(address) { problem = .badAddress }
        else if password.isEmpty { problem = .noPassword }
        else if let port, port != MailRules.port { problem = .wrongPort }
        return MailBulkLine(line: line, address: address, password: MailSecret(password), host: host, port: port, profileName: profile, problem: problem?.text)
    }

    /// Адрес: одна «@», слева не пусто, справа имя с точкой, без пробелов.
    static func isAddress(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !s.contains(where: \.isWhitespace) else { return false }
        return MailAutoconfig.isHostName(String(parts[1]))
    }

    private static func portNumber(_ s: String) -> Int? {
        guard (1...5).contains(s.count), s.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else { return nil }
        return Int(s)
    }
}
