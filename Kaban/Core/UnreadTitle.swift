import Foundation

/// Число непрочитанного из заголовка страницы. Сайты мессенджеров, почты и соцсетей пишут его в заголовок сами:
/// «(3) WhatsApp», «[5] Чат», «• 2 новых», «3 · Входящие», «Inbox (12) - … - Gmail».
/// Чистая функция: смотрит только на уже известный заголовок вкладки, в страницу ничего не добавляет.
///
/// Что считается числом непрочитанного:
/// 1. число в скобках в самом начале заголовка: «(3) …», «[5] …», «(99+) …»;
/// 2. число без скобок в начале — только если перед ним отметка («• 2 …»), за ним разделитель («3 · Входящие»)
///    или слова о сообщениях («2 новых сообщения», «1 notification»);
/// 3. почта: «Входящие (12) — …», «Spam (2) - … - Gmail» — только если папка называется «Входящие»/«Inbox»
///    или после числа стоит название почты (Gmail, Mail, Почта, Outlook): иначе «Отчёт (1) - Google Документы»
///    давал бы ложную единицу;
/// 4. Slack: кусок «3 new items» между разделителями.
/// Что не считается: ноль, числа больше `limit`, годы 1900–2099 без разделителя разрядов («(2026) Итоги»),
/// версии («(2.1) …»), числа с ведущим нулём, просто число в начале названия («12 стульев», «2048»).
enum UnreadTitle {
    /// Больше этого — уже не счётчик, а номер заявки или заказа.
    static let limit = 9999
    /// Разбираем только начало заголовка: его задаёт сайт, и длина ничем не ограничена, а разбор идёт при каждой
    /// смене заголовка. Счётчик стоит в начале; запас нужен правилам 3 и 4, где название почты или «Slack» — в конце.
    static let scanLimit = 200

    static func count(in title: String) -> Int {
        var s = skipInvisible(Substring(title.prefix(scanLimit)))
        var marked = false
        while let c = s.first, markers.contains(c) {
            marked = true
            s = skipInvisible(s.dropFirst())
        }
        guard let first = s.first else { return 0 }
        if let close = brackets[first] {
            guard let (n, rest) = number(s.dropFirst()), rest.first == close else { return 0 }
            let after = rest.dropFirst()
            return after.first.map(isSpace) ?? true ? n : 0
        }
        if first.isNumber {
            guard let (n, rest) = number(s) else { return 0 }
            guard let next = rest.first else { return marked ? n : 0 }
            guard isSpace(next) else { return 0 }
            if marked { return n }
            let tail = skipInvisible(rest)
            if let c = tail.first, separators.contains(c) { return n }
            return startsWithKeyword(tail) ? n : 0
        }
        return mailCount(s) ?? slackCount(s) ?? 0
    }

    /// Заголовок без счётчика в начале: «(3) Telegram» → «Telegram». Для вкладки, где это число уже показано значком.
    /// Убирается только число в скобках в самом начале (правило 1); остальные заголовки возвращаются как есть.
    static func withoutLeadingCount(_ title: String) -> String {
        // Счётчик ищем только в начале заголовка (`scanLimit`), а хвост заголовка возвращаем целиком.
        let head = title.prefix(scanLimit)
        var s = skipInvisible(head)
        while let c = s.first, markers.contains(c) { s = skipInvisible(s.dropFirst()) }
        guard let first = s.first, let close = brackets[first],
              let (_, rest) = number(s.dropFirst()), rest.first == close,
              let next = rest.dropFirst().first, isSpace(next) else { return title }
        let tail = skipInvisible(title[rest.dropFirst().startIndex...])
        return tail.isEmpty ? title : String(tail)
    }

    // MARK: Разбор

    /// Отметки «есть новое» перед числом (Discord, Slack и другие).
    private static let markers: Set<Character> = ["•", "●", "∙", "·", "*", "🔴", "🔵", "🔔"]
    private static let brackets: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    /// Разделитель сразу после числа без скобок: «3 · Входящие».
    private static let separators: Set<Character> = ["·", "•", "∙", "|"]
    /// Слова после числа без скобок (в нижнем регистре, по началу).
    private static let keywords = ["new message", "new item", "new notification", "notification", "unread",
                                   "новое сообщени", "новых сообщени", "новые сообщени", "непрочитанн", "уведомлени"]
    /// Слова, по которым узнаём почту (правило 3): название сервиса после числа или название папки перед ним.
    private static let mailWords = ["mail", "почта", "outlook"]
    private static let inboxWords = ["inbox", "входящие"]
    /// Невидимые знаки направления письма и неразрывные пробелы, которые сайты ставят в начало заголовка.
    private static let invisible: Set<Unicode.Scalar> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
                                                         "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{FEFF}", "\u{200B}", "\u{00A0}", "\u{202F}"]

    private static func isSpace(_ c: Character) -> Bool {
        c.isWhitespace || c.unicodeScalars.allSatisfy(invisible.contains)
    }

    private static func skipInvisible(_ s: Substring) -> Substring { s.drop(while: isSpace) }

    private static func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }

    /// Число в начале строки: цифры, разряды по три через запятую, точку, пробел или апостроф, в конце можно «+».
    /// nil — не число непрочитанного (ноль, ведущий ноль, год, больше предела).
    private static func number(_ s: Substring) -> (Int, Substring)? {
        var rest = s
        var digits = String(rest.prefix(while: isDigit))
        guard !digits.isEmpty, digits.count <= 6 else { return nil }
        rest = rest.dropFirst(digits.count)
        var grouped = false
        if digits.count <= 3 {
            // «1 234», «1,234», «1.234» — только полными тройками, иначе это версия («2.1») или текст.
            while let sep = rest.first, sep == "," || sep == "." || sep == "'" || sep == "’" || sep == " " || sep == "\u{00A0}" || sep == "\u{202F}" {
                let group = rest.dropFirst().prefix(while: isDigit)
                guard group.count == 3 else { break }
                digits += group
                grouped = true
                rest = rest.dropFirst(4)
            }
        }
        if digits.count > 1, digits.first == "0" { return nil }
        guard let n = Int(digits), n > 0, n <= limit else { return nil }
        if !grouped, digits.count == 4, (1900...2099).contains(n) { return nil }   // год, а не счётчик
        if rest.first == "+" { rest = rest.dropFirst() }
        return (n, rest)
    }

    private static func startsWithKeyword(_ s: Substring) -> Bool {
        let low = s.prefix(24).lowercased()
        return keywords.contains { low.hasPrefix($0) }
    }

    /// «Входящие (12) — user@example.com — Gmail»: короткое название папки без цифр, число в скобках, дальше разделитель.
    private static func mailCount(_ s: Substring) -> Int? {
        guard let open = s.firstIndex(of: "(") else { return nil }
        let label = s[..<open]
        guard let last = label.last, isSpace(last), label.count <= 40,
              !label.contains(where: { $0.isNumber || brackets[$0] != nil || $0 == ")" }),
              label.contains(where: \.isLetter) else { return nil }
        guard let (n, rest) = number(s[s.index(after: open)...]), rest.first == ")" else { return nil }
        let after = rest.dropFirst()
        guard after.first.map(isSpace) ?? true else { return nil }
        // Почту узнаём по названию папки («Входящие», «Inbox») или по названию сервиса ПОСЛЕ числа:
        // слово «mail» в названии документа («Письмо по email (1) - Документы») почтой его не делает.
        let folder = label.lowercased(), service = after.lowercased()
        let isMail = inboxWords.contains(where: folder.hasPrefix) || mailWords.contains(where: service.contains)
        return isMail ? n : nil
    }

    /// Slack: «general (Channel) - Acme - 3 new items - Slack».
    private static func slackCount(_ s: Substring) -> Int? {
        let low = s.lowercased()
        guard low.contains("slack") else { return nil }
        for part in low.replacingOccurrences(of: " | ", with: " - ").components(separatedBy: " - ") {
            let p = skipInvisible(Substring(part))
            guard let (n, rest) = number(p), let sp = rest.first, isSpace(sp), startsWithKeyword(skipInvisible(rest)) else { continue }
            return n
        }
        return nil
    }
}
