import SwiftUI

/// Задержка прокси — одно правило текста и цвета на всё приложение
/// (раздел «Прокси», карточка профиля, выбор прокси, стартовая страница).
enum ProxyLatency {
    /// Насколько быстро отвечает: для домашних прокси 1,5 с — норма, поэтому красный только после 3 с.
    enum Level: Int { case fast = 0, slow = 1, bad = 2 }

    static let slowFrom = 1500
    static let badFrom = 3000

    static func level(_ ms: Int) -> Level {
        ms < slowFrom ? .fast : ms < badFrom ? .slow : .bad
    }

    /// «850 мс», «1,5 с», «2 с», «12 с» — без «1,534 мс», которое читается как полторы миллисекунды.
    static func text(_ ms: Int, locale: Locale = .current) -> String {
        let ms = max(0, ms)
        if ms < 1000 { return String(localized: "\(String(ms)) мс") }
        let seconds = Double(ms) / 1000
        let digits = seconds < 10 ? 0...1 : 0...0
        let s = seconds.formatted(.number.precision(.fractionLength(digits)).locale(locale))
        return String(localized: "\(s) с")
    }

    /// Цвет задержки: зелёный, оранжевый (виден на светлом фоне лучше жёлтого), красный.
    static func color(_ level: Level) -> Color {
        switch level {
        case .fast: .green
        case .slow: .orange
        case .bad: .red
        }
    }

    /// Класс точки на страницах kaban:// (ok — зелёная, warn — жёлтая, bad — красная).
    static func cssClass(_ level: Level) -> String {
        switch level {
        case .fast: "ok"
        case .slow: "warn"
        case .bad: "bad"
        }
    }
}

extension ProxyRecord {
    /// Задержка: «850 мс», «1,6 с»; nil — ещё не проверен или не отвечает (прошлая задержка рядом с красным сбивала бы).
    var latencyText: String? { lastStatus == "fail" ? nil : lastLatencyMs.map { ProxyLatency.text($0) } }


    /// Цвет задержки для таблиц и карточек; без проверки — серый.
    var latencyColor: Color { lastLatencyMs.map { ProxyLatency.color(ProxyLatency.level($0)) } ?? .secondary }
}

/// Подписи про прокси, которые по-английски зависят от числа.
enum ProxyWords {
    /// Один прокси (столбец таблицы, вкладка карточки, поле выбора): по-английски «Proxy», а не «Proxies».
    /// По-русски «Прокси» не меняется; раздел пульта и пункт меню, где прокси много, остаются «Прокси» = «Proxies».
    static var single: String { String(localized: "Прокси (один)", defaultValue: "Прокси") }
}
