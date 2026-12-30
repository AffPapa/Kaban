import Foundation

/// Почта: поиск кода подтверждения и ссылки подтверждения в письме — на устройстве, без сети.
/// Код — 4–8 цифр (можно «123 456» и «123-456») или буквы с цифрами, рядом со словами «код», «code», «OTP»,
/// «verification», «подтверждения». Годы, суммы, телефоны, номера заказов, индексы, даты и цвета отсеиваются.
enum MailCodeFinder {
    /// Главный вход: тема, текстовая версия, HTML-версия (любое можно не давать).
    static func find(subject: String, plain: String?, html: String?) -> MailFound {
        let htmlText = html.map { MailHtmlSafe.text(fromHTML: String($0.prefix(maxHtml))) }
        var found = MailFound()
        if let p = plain, !p.isEmpty { found.code = code(subject: subject, body: p) }
        if found.code == nil, let h = htmlText, !h.isEmpty { found.code = code(subject: subject, body: h) }
        if found.code == nil, (plain ?? "").isEmpty, (htmlText ?? "").isEmpty { found.code = code(subject: subject, body: "") }
        found.link = link(plain: plain, html: html)
        return found
    }

    private static let maxHtml = 600_000
    private static let maxBody = 20_000

    // MARK: - Код

    /// Код из темы и простого текста.
    static func code(subject: String, body: String) -> String? {
        var t = normalize(subject)
        let subjectEnd = t.count
        t.append("\n"); t.append("\n")
        t += normalize(body).prefix(maxBody)
        let low = t.map(lower)
        let words = keywords(low)
        let subjectPositive = words.contains { $0.positive && $0.start < subjectEnd }

        var best: (score: Double, at: Int, code: String)?
        func offer(_ score: Double, _ at: Int, _ code: String) {
            if best == nil || score > best!.score { best = (score, at, code) }
        }

        var i = 0
        let n = t.count
        while i < n {
            let c = t[i]
            // Буквы с цифрами: «A1B2C3», «XK7-93F».
            if isUpperOrDigit(c), i == 0 || !isWordChar(t[i - 1]) {
                var j = i
                var letters = 0, digits = 0, hyphens = 0
                while j < n, j - i <= 12 {
                    if isDigit(t[j]) { digits += 1 } else if isUpper(t[j]) { letters += 1 }
                    else if t[j] == "-", hyphens == 0, j + 1 < n, isUpperOrDigit(t[j + 1]), j > i { hyphens += 1 }
                    else { break }
                    j += 1
                }
                let length = j - i - hyphens
                if letters >= 1, digits >= 2, (4...10).contains(length), j >= n || !isWordChar(t[j]),
                   !badBefore(t, i), !badAfter(t, j), !insideAddress(t, i, j) {
                    let ctx = context(t, low, words, i, j, subjectEnd: subjectEnd, subjectPositive: subjectPositive)
                    if ctx.strong, !ctx.negative { offer(ctx.score - 5, i, String(String.UnicodeScalarView(t[i..<j]))) }
                }
            }
            guard isDigit(c), i == 0 || !isDigit(t[i - 1]) else { i += 1; continue }
            var j = i
            while j < n, isDigit(t[j]) { j += 1 }
            let first = j - i
            var end = j
            var code = String(String.UnicodeScalarView(t[i..<j]))
            // «123 456», «123-456», «1234 5678».
            if first == 3 || first == 4, j < n, t[j] == " " || t[j] == "-" {
                var k = j + 1
                while k < n, isDigit(t[k]) { k += 1 }
                if k - (j + 1) == first {
                    let more = k < n && (isDigit(t[k]) || ((t[k] == " " || t[k] == "-") && k + 1 < n && isDigit(t[k + 1])))
                    let second = String(String.UnicodeScalarView(t[(j + 1)..<k]))
                    if !more, !(isYear(code) && isYear(second)) { code += second; end = k }
                }
            }
            defer { i = max(end, i + 1) }
            guard (4...8).contains(code.count) else { continue }
            if badBefore(t, i) || badAfter(t, end) || insideAddress(t, i, end) { continue }
            // Соседние группы цифр через пробел — телефон или номер карты.
            if i >= 2, t[i - 1] == " ", isDigit(t[i - 2]) { continue }
            if end + 1 < n, t[end] == " ", isDigit(t[end + 1]) { continue }
            if let w = nextWord(low, end), units.contains(w) || unitPrefixes.contains(where: { w.hasPrefix($0) }) { continue }
            let ctx = context(t, low, words, i, end, subjectEnd: subjectEnd, subjectPositive: subjectPositive)
            if ctx.negative || ctx.score <= 0 { continue }
            if end - i == 4, isYear(code) {
                // Год принимаем только при явном «код: 2024».
                guard ctx.strong else { continue }
                if let p = previousNonSpace(t, i), p == "," || isDigit(p) || p == "©" { continue }
                if let w = previousWord(low, i), yearWords.contains(w) { continue }
            }
            var score = ctx.score
            if code.count == 6 { score += 8 } else if code.count == 4 || code.count == 5 { score += 4 }
            offer(score, i, code)
        }
        return best?.code
    }

    // MARK: Окружение кандидата

    private struct Hit { var start: Int; var end: Int; var positive: Bool }

    private static let positiveWords: Set<String> = [
        "код", "кода", "коду", "кодом", "коде", "коды", "code", "codes", "otp", "pin", "пин", "passcode", "verification",
        "verify", "verifying", "authentication", "authenticator", "пинкод", "пароль", "пароля",
    ]
    private static let positivePrefixes = ["подтверждени", "одноразов", "верификац", "аутентификац"]
    /// Слово перед «код/code», которое делает его не тем кодом.
    private static let spoilBefore: Set<String> = [
        "promo", "coupon", "discount", "zip", "postal", "area", "voucher", "referral", "country", "product", "error", "status",
        "source", "qr", "промо", "почтовый", "реферальный", "штрих", "qr", "invite", "gift", "tracking", "order",
    ]
    /// Слово после «код», которое делает его не тем кодом.
    private static let spoilAfter: Set<String> = [
        "товара", "заказа", "купона", "скидки", "региона", "ошибки", "страны", "отслеживания", "города", "приглашения",
        "бронирования", "брони", "отправления", "посылки", "клиента",
    ]
    private static let negativeWords: Set<String> = [
        "order", "orders", "invoice", "zip", "postal", "tracking", "тел", "phone", "tel", "mobile", "инн", "кпп", "огрн", "ticket",
        "id", "uid", "amount", "total", "итого", "balance", "price", "payment", "paid", "год", "года", "году", "year", "copyright",
        "ref", "reference", "account", "card", "ending", "contract", "version", "версия", "build", "port", "порт", "ip", "usd",
        "eur", "rub", "руб", "fax", "факс", "sku", "booking", "reservation", "flight", "рейс", "case", "request", "transaction",
        "receipt", "чек", "чека", "лицевой", "бик", "подъезд", "домофон", "дом", "кв", "офис", "office", "room", "suite", "apt",
    ]
    private static let negativePrefixes = [
        "заказ", "счет", "счёт", "индекс", "трек", "телефон", "артикул", "тикет", "заявк", "обращени", "сумм", "баланс", "цен",
        "оплат", "карт", "оканчива", "договор", "сборк", "промокод", "promocode", "брон", "транзакц", "платеж", "платёж", "квитанц",
    ]
    private static let units: Set<String> = [
        "usd", "eur", "rub", "px", "шт", "кг", "мб", "гб", "mb", "gb", "kb", "г", "years", "year", "points", "р", "тг", "грн",
        "usdt", "btc", "km", "км", "kg", "ms", "мс", "days", "hours", "minutes", "seconds", "items", "rpm", "тыс", "млн", "k",
    ]
    private static let unitPrefixes = ["минут", "секунд", "час", "дн", "руб", "год", "балл", "бонус", "доллар", "евро", "тенге", "гривен", "штук", "человек", "подписчик"]
    private static let yearWords: Set<String> = [
        "в", "от", "до", "за", "с", "к", "на", "in", "since", "of", "by", "until", "from", "c",
        "января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря",
        "январь", "февраль", "март", "апрель", "май", "июнь", "июль", "август", "сентябрь", "октябрь", "ноябрь", "декабрь",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]

    /// Все слова-признаки в тексте с их местом.
    private static func keywords(_ low: [Unicode.Scalar]) -> [Hit] {
        var list = [(start: Int, end: Int, word: String)]()
        var i = 0
        while i < low.count {
            guard isLetter(low[i]) else { i += 1; continue }
            var j = i
            while j < low.count, isLetter(low[j]) { j += 1 }
            if j - i <= 24 { list.append((i, j, String(String.UnicodeScalarView(low[i..<j])))) }
            i = j
        }
        var hits = [Hit]()
        for (k, w) in list.enumerated() {
            let word = w.word
            let prev = k > 0 && w.start - list[k - 1].end <= 2 ? list[k - 1].word : ""
            let next = k + 1 < list.count && list[k + 1].start - w.end <= 2 ? list[k + 1].word : ""
            var positive = positiveWords.contains(word) || positivePrefixes.contains { word.hasPrefix($0) }
            if word == "time", prev == "one" { positive = true }
            var negative = negativeWords.contains(word) || negativePrefixes.contains { word.hasPrefix($0) }
            if positive, spoilBefore.contains(prev) || spoilAfter.contains(next) { positive = false; negative = true }
            if positive { hits.append(Hit(start: w.start, end: w.end, positive: true)) }
            else if negative { hits.append(Hit(start: w.start, end: w.end, positive: false)) }
        }
        return hits
    }

    private static func context(_ t: [Unicode.Scalar], _ low: [Unicode.Scalar], _ words: [Hit], _ start: Int, _ end: Int,
                                subjectEnd: Int, subjectPositive: Bool) -> (score: Double, strong: Bool, negative: Bool) {
        var lineStart = start
        while lineStart > 0, t[lineStart - 1] != "\n" { lineStart -= 1 }
        var lineEnd = end
        while lineEnd < t.count, t[lineEnd] != "\n" { lineEnd += 1 }
        let alone = isBlank(t, lineStart, start) && isBlank(t, end, lineEnd)
        let inSubject = start < subjectEnd

        // Ближайшее слово-признак слева в той же строке.
        var negative = false
        if let near = words.last(where: { $0.end <= start && $0.start >= lineStart }), !near.positive, start - near.end <= 25 {
            negative = !t[near.end..<start].contains(where: isDigit)
        }
        var score = 0.0
        var strong = false
        for w in words where w.positive {
            if w.end <= start {
                let dist = start - w.end
                if w.start >= lineStart {
                    if dist <= 60 { score = max(score, 100 - Double(dist)) }
                    if dist <= 30 { strong = true }
                    if inSubject { score = max(score, 70) }
                } else if dist <= 220, lines(t, w.end, start) <= 3 {
                    score = max(score, 60 - Double(dist) / 5)
                    if alone, dist <= 150 { strong = true }
                }
            } else if w.start >= end {
                let dist = w.start - end
                if w.end <= lineEnd {
                    if dist <= 40 { score = max(score, 70 - Double(dist)) }
                    if inSubject { score = max(score, 60) }
                } else if alone, dist <= 80, lines(t, end, w.start) <= 2 {
                    score = max(score, 30)
                }
            }
        }
        if score == 0, subjectPositive, alone, !inSubject { score = 20 }
        if score > 0 {
            if alone, !inSubject { score += 10 }
            if inSubject { score += 5 }
        }
        return (score, strong, negative)
    }

    private static func lines(_ t: [Unicode.Scalar], _ a: Int, _ b: Int) -> Int {
        var count = 0
        var previousBreak = false
        for k in a..<b {
            if t[k] == "\n" { if !previousBreak { count += 1 }; previousBreak = true }
            else if t[k] != " " { previousBreak = false }
        }
        return count
    }

    private static func isBlank(_ t: [Unicode.Scalar], _ a: Int, _ b: Int) -> Bool {
        guard a < b else { return true }
        return !t[a..<b].contains { $0 != " " && $0 != "\t" && $0 != "*" && $0 != "_" && $0 != "|" }
    }

    private static let badBeforeSet: Set<Unicode.Scalar> = ["#", "№", "$", "€", "£", "₽", "₸", "₴", "+", "/", "=", "&", "?", ".", ",", "@", "%", "*", "•", "_", "~", "\\", "^"]
    private static let badAfterSet: Set<Unicode.Scalar> = ["%", "$", "€", "₽", "£", "₸", "₴", "@", "/", "=", "_", "°", "\\", "+"]
    private static let currency: Set<Unicode.Scalar> = ["$", "€", "£", "₽", "₸", "₴", "%", "№", "#"]

    private static func badBefore(_ t: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        let p = t[i - 1]
        if isLetter(p) || isDigit(p) || badBeforeSet.contains(p) { return true }
        if p == "-" {
            // «G-123456» — можно; «2026-1234», «ORDER-12345» — нет.
            var k = i - 2
            var letters = 0
            while k >= 0, isLetter(t[k]) { letters += 1; k -= 1 }
            if letters == 0 { return i >= 2 && (isDigit(t[i - 2]) || t[i - 2] == "-") }
            return letters > 2 || (k >= 0 && (isDigit(t[k]) || t[k] == "-"))
        }
        if let s = previousNonSpace(t, i), p == " ", currency.contains(s) { return true }
        return false
    }

    private static func badAfter(_ t: [Unicode.Scalar], _ j: Int) -> Bool {
        guard j < t.count else { return false }
        let a = t[j]
        if isLetter(a) || badAfterSet.contains(a) { return true }
        if a == "." || a == "," || a == "-" || a == ":" || a == "×" { return j + 1 < t.count && isDigit(t[j + 1]) }
        if a == " " {
            var k = j
            while k < t.count, t[k] == " " { k += 1 }
            if k < t.count, ["$", "€", "£", "₽", "₸", "₴", "%"].contains(t[k]) { return true }
        }
        return false
    }

    /// Кандидат — кусок адреса сайта или почты.
    private static func insideAddress(_ t: [Unicode.Scalar], _ i: Int, _ j: Int) -> Bool {
        var a = i
        while a > 0, i - a < 300, !isSpace(t[a - 1]) { a -= 1 }
        var b = j
        while b < t.count, b - j < 300, !isSpace(t[b]) { b += 1 }
        let token = t[a..<b]
        if token.contains("@") { return true }
        var k = a
        while k + 2 < b {
            if t[k] == ":", t[k + 1] == "/", t[k + 2] == "/" { return true }
            k += 1
        }
        return false
    }

    private static func previousNonSpace(_ t: [Unicode.Scalar], _ i: Int) -> Unicode.Scalar? {
        var k = i - 1
        while k >= 0, t[k] == " " { k -= 1 }
        return k >= 0 && t[k] != "\n" ? t[k] : nil
    }

    private static func previousWord(_ low: [Unicode.Scalar], _ i: Int) -> String? {
        var k = i - 1
        while k >= 0, low[k] == " " || low[k] == "(" { k -= 1 }
        let end = k + 1
        while k >= 0, isLetter(low[k]) { k -= 1 }
        return end > k + 1 ? String(String.UnicodeScalarView(low[(k + 1)..<end])) : nil
    }

    private static func nextWord(_ low: [Unicode.Scalar], _ j: Int) -> String? {
        var k = j
        while k < low.count, low[k] == " " { k += 1 }
        let start = k
        while k < low.count, isLetter(low[k]) { k += 1 }
        return k > start ? String(String.UnicodeScalarView(low[start..<k])) : nil
    }

    private static func isYear(_ s: String) -> Bool {
        guard s.count == 4, let v = Int(s) else { return false }
        return (1900...2099).contains(v)
    }

    @inline(__always) private static func isDigit(_ s: Unicode.Scalar) -> Bool { s.value >= 0x30 && s.value <= 0x39 }
    @inline(__always) private static func isUpper(_ s: Unicode.Scalar) -> Bool { s.value >= 0x41 && s.value <= 0x5A }
    @inline(__always) private static func isUpperOrDigit(_ s: Unicode.Scalar) -> Bool { isDigit(s) || isUpper(s) }
    @inline(__always) private static func isSpace(_ s: Unicode.Scalar) -> Bool { s == " " || s == "\n" || s == "\t" }
    private static func isLetter(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        if v < 0x80 { return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) }
        if v >= 0x400, v <= 0x4FF { return true }
        return s.properties.isAlphabetic
    }
    private static func isWordChar(_ s: Unicode.Scalar) -> Bool { isLetter(s) || isDigit(s) || s == "_" }

    private static func lower(_ s: Unicode.Scalar) -> Unicode.Scalar {
        let v = s.value
        if v < 0x80 { return (v >= 0x41 && v <= 0x5A) ? Unicode.Scalar(UInt8(v + 0x20)) : s }
        if v >= 0x410, v <= 0x42F { return Unicode.Scalar(v + 0x20) ?? s }
        if v == 0x401 { return "ё" }
        if v >= 0x430, v <= 0x451 { return s }
        let m = s.properties.lowercaseMapping.unicodeScalars
        return m.count == 1 ? m.first! : s
    }

    /// Пробелы всех видов — в обычный, невидимые знаки — долой, переносы — в «\n».
    private static func normalize(_ text: String) -> [Unicode.Scalar] {
        var out = [Unicode.Scalar]()
        out.reserveCapacity(min(text.utf8.count, 80_000))
        for s in text.unicodeScalars {
            let v = s.value
            switch v {
            case 0x0D, 0x200B...0x200F, 0x2060, 0xFEFF, 0xAD, 0x202A...0x202E: continue
            case 0x09, 0xA0, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: out.append(" ")
            case 0x2010...0x2015, 0x2212: out.append(v >= 0x2013 && v != 0x2212 ? "—" : "-")
            case 0xFF10...0xFF19: out.append(Unicode.Scalar(v - 0xFF10 + 0x30) ?? s)
            default: out.append(s)
            }
            if out.count >= 80_000 { break }
        }
        return out
    }

    // MARK: - Ссылка

    private static let linkWords = ["verify", "verif", "confirm", "activat", "validat", "подтверд", "подтвержд", "активир", "активац"]
    private static let linkStopText = [
        "unsubscribe", "отпис", "privacy", "terms", "help", "support", "поддержк", "preferences", "настройк", "не вы", "wasn't you",
        "not you", "cancel", "отмен", "decline", "report", "пожаловат", "конфиденциальн", "условия", "политик", "справк",
    ]
    private static let linkStopAddress = ["unsubscribe", "unsub", "optout", "opt-out", "cancel", "decline", "report", "abuse"]

    /// Ссылка подтверждения: по словам в тексте ссылки и в самом адресе. Только http и https.
    static func link(plain: String?, html: String?) -> URL? {
        var best: (score: Double, url: URL)?
        func offer(_ score: Double, _ address: String) {
            guard score >= 2, best == nil || score > best!.score, let url = webURL(address) else { return }
            best = (score, url)
        }
        func addressScore(_ address: String) -> Double? {
            let low = (address.removingPercentEncoding ?? address).lowercased()
            if linkStopAddress.contains(where: { low.contains($0) }) { return nil }
            guard let scheme = low.range(of: "://") else { return nil }
            let rest = low[scheme.upperBound...]
            let slash = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
            if linkWords.contains(where: { rest[slash...].contains($0) }) { return 2 }
            if linkWords.contains(where: { rest[..<slash].contains($0) }) { return 1 }
            return 0
        }
        if let html {
            for (href, text) in MailHtmlSafe.links(inHTML: String(html.prefix(maxHtml))) {
                let label = text.lowercased()
                if linkStopText.contains(where: { label.contains($0) }) { continue }
                guard var score = addressScore(href) else { continue }
                // Текст ссылки, который сам является адресом, словом-признаком не считается.
                if !label.contains("://"), linkWords.contains(where: { label.contains($0) }) { score += 3 }
                offer(score, href)
            }
        }
        if let plain {
            let t = Array(plain.unicodeScalars.prefix(maxBody * 4))
            var i = 0
            while i + 7 < t.count {
                guard t[i] == "h" || t[i] == "H", (i == 0 || !isWordChar(t[i - 1])) else { i += 1; continue }
                let head = String(String.UnicodeScalarView(t[i..<min(t.count, i + 8)])).lowercased()
                guard head.hasPrefix("http://") || head.hasPrefix("https://") else { i += 1; continue }
                var j = i
                while j < t.count, j - i < 4096, !t[j].properties.isWhitespace, t[j] != "<", t[j] != ">", t[j] != "\"" { j += 1 }
                while j > i, [".", ",", ";", ":", "!", "?", ")", "]", "}", "'", "»"].contains(t[j - 1]) { j -= 1 }
                let address = String(String.UnicodeScalarView(t[i..<j]))
                let before = String(String.UnicodeScalarView(t[max(0, i - 160)..<i])).lowercased()
                if var score = addressScore(address) {
                    let near = before.split(separator: "\n", omittingEmptySubsequences: true).suffix(2).joined(separator: " ")
                    if linkWords.contains(where: { near.contains($0) }), !linkStopText.contains(where: { near.contains($0) }) { score += 2 }
                    offer(score, address)
                }
                i = max(j, i + 1)
            }
        }
        return best?.url
    }

    /// Адрес сайта из строки; nil — не http/https или без имени сайта.
    static func webURL(_ address: String) -> URL? {
        let cleaned = MailHtmlSafe.cleanURL(address)
        guard cleaned.utf8.count <= 4096, let url = URL(string: cleaned), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
