// Устройство профиля: модели Mac, вид маскировки, подбор и проверка значений. В страницу вставляет `FingerprintScript`.
import Foundation

/// Реальные Mac: логический размер экрана (как его видит Safari), плотность, ядра.
struct MacModel: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    var width: Int
    var height: Int
    var menuBar: Int      // сколько съедает строка меню (availHeight = height − menuBar)
    var dpr: Double
    var cores: Int        // WebKit отдаёт 4 или 8

    static let table: [MacModel] = [
        MacModel(id: "mba13-m1", title: "MacBook Air 13″ (M1)", width: 1440, height: 900, menuBar: 25, dpr: 2, cores: 8),
        MacModel(id: "mba13-m2", title: "MacBook Air 13″ (M2/M3)", width: 1470, height: 956, menuBar: 33, dpr: 2, cores: 8),
        MacModel(id: "mba15", title: "MacBook Air 15″", width: 1710, height: 1112, menuBar: 33, dpr: 2, cores: 8),
        MacModel(id: "mbp14", title: "MacBook Pro 14″", width: 1512, height: 982, menuBar: 33, dpr: 2, cores: 8),
        MacModel(id: "mbp16", title: "MacBook Pro 16″", width: 1728, height: 1117, menuBar: 33, dpr: 2, cores: 8),
        MacModel(id: "imac24", title: "iMac 24″", width: 2240, height: 1260, menuBar: 25, dpr: 2, cores: 8),
        MacModel(id: "studio27", title: String(localized: "Mac с монитором 27″ 5K"), width: 2560, height: 1440, menuBar: 25, dpr: 2, cores: 8),
        MacModel(id: "mini-fhd", title: String(localized: "Mac mini с монитором Full HD"), width: 1920, height: 1080, menuBar: 25, dpr: 1, cores: 8),
        MacModel(id: "mini-qhd", title: String(localized: "Mac mini с монитором 2K"), width: 2560, height: 1440, menuBar: 25, dpr: 1, cores: 8),
        MacModel(id: "mbp13-intel", title: "MacBook Pro 13″ (Intel)", width: 1440, height: 900, menuBar: 25, dpr: 2, cores: 4),
    ]

    static func find(_ id: String) -> MacModel? { table.first { $0.id == id } }

    /// Сколько ядер сообщает сайтам сам WebKit на этом Mac (не больше 8).
    static var realCores: Int { min(max(ProcessInfo.processInfo.activeProcessorCount, 1), 8) }
}

enum FingerprintMode: String, Codable, CaseIterable, Sendable {
    case real, protect, custom
    var title: String { switch self { case .real: String(localized: "Выключена"); case .protect: String(localized: "Авто"); case .custom: String(localized: "Вручную") } }
    var help: String {
        switch self {
        case .real: String(localized: "Сайты видят этот Mac как есть, без маскировки.")
        case .protect: String(localized: "Kaban сам подбирает правдоподобный Mac и маскирует рисунки и звук; часовой пояс и место ставит по прокси. Mac у профиля всегда один и тот же.")
        case .custom: String(localized: "Всё задаёте вы.")
        }
    }
}

/// Отпечаток профиля. Хранится JSON-ом в profiles.fingerprint_json. Только поля, которые есть у Safari.
struct FingerprintConfig: Codable, Equatable, Sendable {
    var mode: FingerprintMode = .protect
    var seed: UInt32 = 0
    var modelID = "mba13-m2"
    var screenWidth = 1470
    var screenHeight = 956
    var menuBar = 33
    var dpr: Double = 2
    var cores = 8
    var timezone = ""            // пусто — как в системе
    var language = ""            // пусто — как в системе (заголовок Accept-Language WebKit берёт из системы)
    var geoLat: Double?
    var geoLon: Double?
    var noiseCanvas = true
    var noiseAudio = true
    var noiseWebGL = true

    var isActive: Bool { mode != .real }

    static func decode(_ json: String) -> FingerprintConfig? {
        guard !json.isEmpty, let c = try? JSONDecoder().decode(FingerprintConfig.self, from: Data(json.utf8)) else { return nil }
        return c
    }

    var json: String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    mutating func apply(model m: MacModel) {
        modelID = m.id; screenWidth = m.width; screenHeight = m.height; menuBar = m.menuBar; dpr = m.dpr
        cores = MacModel.realCores   // ядра — как у этого Mac: их же видят фоновые скрипты там, где подмены нет
    }
}

/// Генератор: одно зерно → один и тот же отпечаток.
enum FingerprintGenerator {
    static func make(seed: UInt32, proxy: ProxyRecord? = nil, languageFromProxy: Bool = false) -> FingerprintConfig {
        var c = FingerprintConfig()
        c.mode = .protect
        c.seed = seed
        var rng = SeededRandom(seed: seed)
        // Чаще встречающиеся модели — с большим весом.
        let weighted = ["mba13-m2", "mba13-m2", "mba13-m1", "mba13-m1", "mbp14", "mbp14", "mba15", "mbp16", "imac24", "studio27", "mini-fhd", "mini-qhd"]
        c.apply(model: MacModel.find(weighted[Int((rng.next() as UInt32) % UInt32(weighted.count))]) ?? MacModel.table[0])
        // Только проверенный прокси: нет удачной проверки — нет подстройки.
        if let proxy, proxy.lastStatus == "ok" { fit(&c, to: proxy, language: languageFromProxy) }
        return c
    }

    static func randomSeed() -> UInt32 { UInt32.random(in: 1...UInt32.max) }

    @MainActor static func newDefaultJSON(proxy: ProxyRecord?) -> String { make(seed: randomSeed(), proxy: proxy).json }

    /// Подстроить под прокси: часовой пояс и место — по последней проверке прокси. Только «Авто»:
    /// «Вручную» и «Выключена» не переписывает никто (решение владельца) — правило стоит здесь, в одном месте.
    /// Язык профиля автомат не меняет: в запросах сайт всё равно получает язык macOS. `language: true`
    /// остаётся только для частного окна, у которого свой одноразовый набор.
    static func fit(_ c: inout FingerprintConfig, to proxy: ProxyRecord, language: Bool) {
        guard c.mode == .protect else { return }
        if !proxy.lastTimezone.isEmpty { c.timezone = proxy.lastTimezone }
        if !proxy.lastTimezone.isEmpty || proxy.lastLat != nil {
            // Нет координат у новой проверки — не оставляем место от прежнего прокси рядом с новым поясом.
            c.geoLat = proxy.lastLat; c.geoLon = proxy.lastLon
        }
        if language, let l = languageFor(country: proxy.lastCountryCode) { c.language = l }
    }

    /// Автомат «Маскировка сама» для одного профиля: пояс и место — под проверенный прокси (см. `DeviceAutomat`).
    /// Ничего не делает у профилей «Вручную» и «Выключена», при запрете `automation.device`, у удаляемых
    /// и пока прокси не проверен. Запись в журнал «сделано само» идёт при сохранении профиля в `ProfileStore`.
    static func autoFit(_ p: inout Profile, proxy: ProxyRecord?) {
        guard p.automation.device, p.state != .pendingDeletion, let proxy,
              var c = FingerprintConfig.decode(p.fingerprintJSON), DeviceAutomat.fit(&c, to: proxy) else { return }
        p.fingerprintJSON = c.json
    }

    /// Обычный язык страны (по коду страны прокси). Словарь один на программу: светофор спрашивает его на каждую
    /// строку таблицы с проверенным прокси.
    private static let languageByCountry: [String: String] = [
        "US": "en-US", "GB": "en-GB", "CA": "en-CA", "AU": "en-AU", "IE": "en-IE", "NZ": "en-NZ", "IN": "en-IN", "SG": "en-SG",
        "DE": "de-DE", "AT": "de-AT", "CH": "de-CH", "FR": "fr-FR", "BE": "fr-BE", "NL": "nl-NL", "ES": "es-ES", "MX": "es-MX",
        "AR": "es-AR", "IT": "it-IT", "PT": "pt-PT", "BR": "pt-BR", "PL": "pl-PL", "CZ": "cs-CZ", "SE": "sv-SE", "NO": "nb-NO",
        "DK": "da-DK", "FI": "fi-FI", "RU": "ru-RU", "UA": "uk-UA", "BY": "ru-BY", "KZ": "ru-KZ", "TR": "tr-TR", "JP": "ja-JP",
        "KR": "ko-KR", "CN": "zh-CN", "TW": "zh-TW", "HK": "zh-HK", "RO": "ro-RO", "HU": "hu-HU", "GR": "el-GR", "IL": "he-IL",
        "AE": "ar-AE", "TH": "th-TH", "VN": "vi-VN", "ID": "id-ID", "GE": "ka-GE", "AM": "hy-AM", "LT": "lt-LT", "LV": "lv-LV", "EE": "et-EE",
    ]

    static func languageFor(country: String) -> String? { languageByCountry[country.uppercased()] }

    /// Проверка согласованности: что сайт может заметить.
    static func warnings(_ c: FingerprintConfig, proxy: ProxyRecord?, leak: LeakSettings) -> [String] {
        guard c.isActive else {
            var w: [String] = []
            if let p = proxy, !p.lastTimezone.isEmpty, p.lastTimezone != TimeZone.current.identifier {
                w.append(String(localized: "Часовой пояс Mac (\(TimeZone.current.identifier)) не совпадает с прокси (\(p.lastTimezone))"))
            }
            return w
        }
        var w: [String] = []
        if let p = proxy {
            if p.lastStatus != "ok" { w.append(String(localized: "Прокси ещё не проверен — нечем сверить пояс и страну")) }
            let tz = c.timezone.isEmpty ? TimeZone.current.identifier : c.timezone
            if !p.lastTimezone.isEmpty, tz != p.lastTimezone { w.append(String(localized: "Часовой пояс (\(tz)) не совпадает с прокси (\(p.lastTimezone))")) }
            if !c.language.isEmpty, let expected = languageFor(country: p.lastCountryCode), !c.language.hasPrefix(String(expected.prefix(2))) {
                w.append(String(localized: "Язык \(c.language) необычен для страны прокси (\(p.countryName))"))
            }
            if !leak.blockWebRTC { w.append(String(localized: "Звонки из браузера включены — могут выдать настоящий адрес")) }
        } else if !c.timezone.isEmpty, c.timezone != TimeZone.current.identifier {
            w.append(String(localized: "Часовой пояс чужой, а прокси нет — сайт заметит несовпадение"))
        }
        if !c.language.isEmpty { w.append(String(localized: "Язык меняется только для скриптов страниц; в запросах сайтам браузер сообщает язык macOS")) }
        if c.screenWidth < 1024 || c.screenHeight < 640 { w.append(String(localized: "Слишком маленький экран для Mac")) }
        if ![4, 8].contains(c.cores) { w.append(String(localized: "Safari сообщает только 4 или 8 ядер")) }
        if TimeZone(identifier: c.timezone) == nil, !c.timezone.isEmpty { w.append(String(localized: "Неизвестный часовой пояс: \(c.timezone)")) }
        return w
    }
}

/// Простой воспроизводимый генератор (тот же алгоритм, что в скрипте страницы).
struct SeededRandom {
    private var state: UInt32
    init(seed: UInt32) { state = seed }
    mutating func next() -> UInt32 {
        state = state &+ 0x6D2B79F5
        var t = state
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return t ^ (t >> 14)
    }
}

extension SeededRandom: RandomNumberGenerator {
    mutating func next() -> UInt64 { UInt64(next() as UInt32) << 32 | UInt64(next() as UInt32) }
}
