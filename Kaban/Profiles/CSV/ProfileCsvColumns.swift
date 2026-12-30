// Столбцы таблиц Kaban, AdsPower, Dolphin и других: какой заголовок что значит.
import Foundation

/// Что лежит в столбце таблицы профилей. Узнаётся по заголовку (наши, AdsPower, Dolphin Anty; русские и английские),
/// человек может поправить сопоставление в листе импорта.
enum ProfileCsvField: String, CaseIterable, Identifiable, Sendable {
    case ignore, name, group, tags, status, note, toNote, reminders, startURL
    case proxy, proxyType, proxyHost, proxyPort, proxyUser, proxyPassword, proxyChangeURL
    case cookies
    case number, country, created, accounts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ignore: String(localized: "— не загружать —")
        case .name: String(localized: "Имя")
        case .group: String(localized: "Группа")
        case .tags: String(localized: "Теги")
        case .status: String(localized: "Этап")
        case .note: String(localized: "Заметка")
        case .toNote: String(localized: "В заметку")
        case .reminders: String(localized: "Напоминания")
        case .startURL: String(localized: "Стартовая страница")
        case .proxy: String(localized: "Прокси (строкой)")
        case .proxyType: String(localized: "Тип прокси")
        case .proxyHost: String(localized: "Адрес прокси")
        case .proxyPort: String(localized: "Порт прокси")
        case .proxyUser: String(localized: "Логин прокси")
        case .proxyPassword: String(localized: "Пароль прокси")
        case .proxyChangeURL: String(localized: "Ссылка смены адреса")
        case .cookies: String(localized: "Куки (JSON)")
        case .number: String(localized: "№")
        case .country: String(localized: "Страна прокси")
        case .created: String(localized: "Создан")
        case .accounts: String(localized: "Аккаунты")
        }
    }

    /// Поля, которые импорт только показывает, но не загружает (номер, страна и дата считаются заново;
    /// «Аккаунты» — справка «сколько и на каких сайтах», самих входов в таблице нет).
    var informational: Bool { self == .number || self == .country || self == .created || self == .accounts }

    /// Заголовки, по которым узнаём поле (после `normalize`: строчные буквы и цифры без пробелов и знаков).
    /// Нарочно НЕТ общих «username», «password», «login», «ip»: в AdsPower это логин и пароль аккаунта, а не прокси.
    private static let aliases: [ProfileCsvField: [String]] = [
        .number: ["№", "#", "no", "номер", "number", "serialnumber", "serial", "seq"],
        .name: ["name", "profilename", "profile", "browsername", "title", "envname", "имя", "название", "имяпрофиля", "названиепрофиля", "профиль"],
        .group: ["group", "groupname", "folder", "группа", "папка", "названиегруппы"],
        .tags: ["tags", "tag", "labels", "profiletags", "теги", "тег", "метки"],
        .status: ["status", "статус", "stage", "этап"],
        .note: ["note", "notes", "remark", "remarks", "comment", "comments", "description", "profilenotes", "envremark", "заметка", "заметки", "примечание",
                "примечания", "комментарий", "описание"],
        .toNote: ["tonote", "addtonote", "appendtonote", "взаметку", "дописатьвзаметку", "добавитьвзаметку"],
        .reminders: ["reminders", "reminder", "напоминания", "напоминание"],
        .startURL: ["starturl", "startpage", "homepage", "tab", "tabs", "openurl", "openurls", "startpages", "url", "urls",
                    "стартоваястраница", "домашняястраница", "стартоваяссылка", "сайт"],
        // «Адрес прокси» / «Proxy address» — только у `.proxyHost`: один синоним у двух полей давал случайный выбор.
        .proxy: ["proxy", "proxystring", "proxyline", "прокси", "строкапрокси"],
        .proxyType: ["proxytype", "proxymode", "proxyprotocol", "protocol", "типпрокси", "протокол", "протоколпрокси"],
        .proxyHost: ["proxyhost", "proxyaddress", "proxyserver", "host", "хост", "хостпрокси", "адреспрокси", "серверпрокси"],
        .proxyPort: ["proxyport", "port", "порт", "портпрокси"],
        .proxyUser: ["proxyuser", "proxyusername", "proxylogin", "логинпрокси", "пользовательпрокси"],
        .proxyPassword: ["proxypassword", "proxypass", "парольпрокси"],
        .proxyChangeURL: ["proxyurl", "changeipurl", "refreshurl", "rotationurl", "ссылкасменыip", "ссылкасменыадреса", "addresschangelink", "ipchangelink", "сменаip", "ссылкасмены"],
        .cookies: ["cookie", "cookies", "cookiesjson", "cookiejson", "куки", "кукиjson", "кукисы", "кукифайл"],
        .country: ["country", "proxycountry", "страна", "странапрокси"],
        .created: ["created", "createdat", "createtime", "datecreated", "создан", "датасоздания", "создано"],
        .accounts: ["accounts", "аккаунты"],
    ]

    private static let lookup: [String: ProfileCsvField] = {
        var m: [String: ProfileCsvField] = [:]
        for (f, list) in aliases { for a in list { m[a] = f } }
        return m
    }()

    static func normalize(_ header: String) -> String {
        let t = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "№" || t == "#" { return t }
        return String(t.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Заголовок без пояснения в скобках: шаблоны пишут «Proxy (host:port:login:password)», «Название (обязательно)».
    private static func withoutHint(_ header: String) -> String {
        guard let i = header.firstIndex(where: { $0 == "(" || $0 == "[" || $0 == "（" }), i != header.startIndex else { return header }
        return String(header[..<i])
    }

    /// Поле по заголовку; не узнали — `.ignore`.
    static func detect(_ header: String) -> ProfileCsvField {
        lookup[normalize(header)] ?? lookup[normalize(withoutHint(header))] ?? .ignore
    }

    /// Сопоставление для всех заголовков: одно поле — один столбец (повтор того же поля не загружается).
    /// Исключение — «В заметку»: таких столбцов может быть сколько угодно, все дописываются в заметку.
    static func detectAll(_ headers: [String]) -> [ProfileCsvField] {
        var used = Set<ProfileCsvField>()
        // Vision сама складывает лишние столбцы своей таблицы в заметку «ключ: значение» — у нас так же.
        let extraToNote = ProfileCsvSource.detect(headers) == .vision
        return headers.map { h in
            let f = detect(h)
            if f == .toNote { return f }
            // Заметка хранится открыто и уходит в обычную выгрузку: столбец, похожий на пароль или ключ, сам туда
            // не переносится — только если человек выберет «В заметку» своей рукой.
            if f == .ignore, extraToNote, !normalize(h).isEmpty, !isNotCarried(h), !looksSecret(h) { return .toNote }
            guard f != .ignore, used.insert(f).inserted else { return .ignore }
            return f
        }
    }

    /// Куски названий столбцов, за которыми обычно лежит секрет: пароль, ключ кодов входа, токен, запасные коды,
    /// данные карты. Сверяются с заголовком после `normalize` (строчные буквы и цифры без пробелов и знаков).
    private static let secretWords = ["pass", "pwd", "парол", "secret", "секрет", "token", "токен", "otp", "2fa", "twofa", "mfa", "key", "ключ",
                                      "seed", "mnemonic", "recovery", "backup", "резерв", "cvv", "cvc", "credential", "private",
                                      "кодвхода", "кодывхода", "pincode", "пинкод", "cardnumber", "номеркарты", "sessionid"]
    /// Короткие слова — только целиком: «pin» есть в «shipping», «code» — в «countrycode».
    private static let secretNames: Set<String> = ["pin", "пин", "код", "коды", "code", "codes", "auth", "card", "карта", "sid", "session", "сессия", "pw"]

    /// Заголовок похож на столбец с секретом («login_password», «TOTP», «Пароль почты», «Account Password»).
    static func looksSecret(_ header: String) -> Bool {
        let n = normalize(header)
        return !n.isEmpty && (secretNames.contains(n) || secretWords.contains { n.contains($0) })
    }

    /// Столбцы AdsPower и Dolphin Anty, которым в профиле Kaban нет места: устройство (User-Agent, экран) Kaban
    /// подбирает сам, прокси по номеру из чужого списка взять неоткуда, логин и пароль сайта — это не прокси.
    private static let notCarriedHeaders: Set<String> = [
        "ua", "useragent", "юзерагент", "resolution", "screenresolution", "разрешение", "разрешениеэкрана",
        "platform", "os", "operatingsystem", "операционнаясистема", "username", "password", "fakey", "2fa", "2fakey", "ipchecker", "ip", "countrycode", "regioncode", "citycode", "proxyid",
    ]

    /// Заголовки известных столбцов чужих выгрузок, которые при этом сопоставлении не загружаются.
    static func notCarried(headers: [String], mapping: [ProfileCsvField]) -> [String] {
        zip(headers, mapping).filter { h, f in
            f == .ignore && isNotCarried(h)
        }.map(\.0)
    }

    private static func isNotCarried(_ h: String) -> Bool {
        notCarriedHeaders.contains(normalize(h)) || notCarriedHeaders.contains(normalize(withoutHint(h)))
    }
}

/// Откуда, похоже, таблица — для подписи в листе импорта.
enum ProfileCsvSource: Equatable, Sendable {
    case kaban, adsPower, dolphin, goLogin, octo, vision, moreLogin, other

    var title: String {
        switch self {
        case .kaban: String(localized: "таблица Kaban")
        case .adsPower: String(localized: "похоже на AdsPower")
        case .dolphin: String(localized: "похоже на Dolphin Anty")
        case .goLogin: String(localized: "похоже на GoLogin")
        case .octo: String(localized: "похоже на Octo Browser")
        case .vision: String(localized: "похоже на Vision")
        case .moreLogin: String(localized: "похоже на MoreLogin")
        case .other: String(localized: "свой формат")
        }
    }

    static func detect(_ headers: [String]) -> ProfileCsvSource {
        let n = Set(headers.map(ProfileCsvField.normalize))
        if (n.contains("№") || n.contains("#") || n.contains("no")) && (n.contains("адреспрокси") || n.contains("хостпрокси") || n.contains("proxyaddress") || n.contains("proxyhost")) { return .kaban }
        if n.contains("proxytype") && (n.contains("ipchecker") || n.contains("proxyurl") || n.contains("remark") || n.contains("fakey") || n.contains("proxyid")) { return .adsPower }
        // Шаблон Octo: Profile name, Description, Proxy, Cookie, User Agent, Folder. Шаблон Vision: Profile name, Proxy, Cookies, User-Agent, Notes.
        if n.isSuperset(of: ["profilename", "description", "proxy", "cookie", "useragent"]), !n.contains("proxytype") { return .octo }
        if n.isSuperset(of: ["profilename", "proxy", "cookies", "useragent", "notes"]), !n.contains("proxytype") { return .vision }
        if n.contains("useragent") || n.contains("юзерагент") || (n.contains("proxytype") && n.contains("notes")) { return .dolphin }
        return .other
    }
}
