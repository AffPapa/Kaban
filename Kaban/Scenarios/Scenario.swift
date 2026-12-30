// Сценарий: шаги, приметы элементов страницы и хранение в базе.
import Foundation

/// Приметы элемента страницы: по ним его находят в другом профиле. Место на странице — последняя, самая слабая примета.
struct ScenarioTarget: Codable, Equatable, Sendable {
    var tag = "", role = "", label = "", name = "", test = "", dom = "", place = ""
    /// Который по счёту среди одинаковых и сколько их было.
    var nth = 0, count = 0
    /// Путь от ближайшего `id` — только у синхронизатора (окна-близнецы); сценарий его не пишет и по нему не ищет.
    var sel: String?
    /// Смысл элемента для окон-близнецов: отпечаток чисел подписи, сколько таких подписей на странице, язык страницы и
    /// состояние (`aria-pressed` и подобные). Только у синхронизатора и только в памяти: отпечаток обратим перебором,
    /// поэтому в запись сценария (а с ней в базу и её копию) поле не пишется и из записи не читается — его нет в `CodingKeys`.
    var twin: [String: String]?

    /// Отпечаток скрытой части подписи (числа от четырёх цифр), закрытый секретом установки, — см. `ScenarioSeal`.
    /// Его ставит запись сценария сама; из сообщения страницы поле не берётся. nil — скрытого нет или шаг записан раньше.
    var seal: String?

    /// Видимый текст элемента, когда он отличается от названия в `label` (кнопка «Оплатить 500 ₽» с `aria-label`
    /// «Оплатить заказ»); пусто — отличий нет, nil — шаг записан раньше и видимый текст не сверяется.
    var text: String?

    /// Состояние нажимаемого при записи (`aria-pressed|aria-checked|aria-selected|aria-expanded`): при повторе уже
    /// включённое или раскрытое не нажимается второй раз. nil — состояния нет или шаг записан раньше.
    var state: String?

    private enum CodingKeys: String, CodingKey { case tag, role, label, name, test, dom, place, nth, count, sel, seal, text, state }

    init(label: String = "", role: String = "") { self.label = label; self.role = role }

    /// Приметы из сообщения скрипта страницы. `twin` — брать ли приметы близнецов: их берёт только синхронизатор.
    init?(_ m: Any?, twin takesTwin: Bool = false) {
        guard let m = m as? [String: Any], let tag = m["tag"] as? String, !tag.isEmpty else { return nil }
        func s(_ k: String) -> String { String((m[k] as? String ?? "").prefix(600)) }
        self.tag = tag
        role = s("role"); label = s("label"); name = s("name"); test = s("test"); dom = s("dom"); place = s("place")
        nth = m["nth"] as? Int ?? 0
        count = m["count"] as? Int ?? 0
        sel = (m["sel"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(600)) }
        text = (m["text"] as? String).map { String($0.prefix(600)) }
        state = (m["state"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        if takesTwin { twin = (m["twin"] as? [String: String])?.mapValues { String($0.prefix(80)) } }
    }

    /// Для скрипта страницы. `seal` — открытый на время шага отпечаток скрытой части подписи (`ScenarioSeal.open`).
    var js: [String: Any] { js(seal: nil) }

    func js(seal: [String: String]?) -> [String: Any] {
        ["tag": tag, "role": role, "label": label, "name": name, "test": test, "dom": dom, "place": place, "nth": nth, "count": count, "sel": sel ?? "",
         "twin": twin ?? NSNull(), "seal": seal ?? NSNull(), "text": text ?? NSNull(), "state": state ?? NSNull()]
    }

    /// Тот же элемент (число одинаковых и место могли измениться, пока человек печатал).
    func isSame(_ o: ScenarioTarget) -> Bool {
        tag == o.tag && role == o.role && label == o.label && name == o.name && test == o.test && dom == o.dom && place == o.place
    }

    /// Как назвать элемент человеку: «кнопка «Далее»».
    var title: String {
        let what = switch role {
        case "button": String(localized: "кнопка")
        case "link": String(localized: "ссылка")
        case "textbox": String(localized: "поле")
        case "combobox": String(localized: "выпадающий список")
        case "checkbox", "radio", "switch": String(localized: "галочка")
        default: String(localized: "место на странице")
        }
        let own = [label, name].first { !$0.isEmpty } ?? ""
        return own.isEmpty ? what : String(localized: "\(what) «\(own)»")
    }
}

/// Один шаг сценария. Поля общие для всех видов; какие нужны — решает вид.
struct ScenarioStep: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case open, click, input, choose, check, key, scroll, pause, wait
        /// «Остановиться и ждать человека»: пароль, код, оплата — и любой шаг, которого эта версия не знает.
        case human
    }

    var id = UUID()
    var kind: Kind
    var target: ScenarioTarget?
    /// Адрес, текст для поля (с вариантами и подстановками), вариант списка, клавиша или текст, которого ждать.
    var text = ""
    var value = ""
    var on = false
    var y = 0.0
    var seconds = 3
    /// Сайт, на котором записан шаг. На чужом сайте шаг сам не делается: поле с той же подписью может стоять где угодно.
    var site = ""
    /// «Если нет — пропустить»: элемент не нашёлся (текст не появился) — профиль идёт дальше, а не встаёт.
    var canSkip = false
    /// «Ждать дольше»: медленный сайт или прокси — ожидания этого шага втрое длиннее.
    var patient = false

    /// Шаг ищет что-то на странице — только такой можно пропустить.
    var allowsSkip: Bool { [.click, .input, .choose, .check, .wait].contains(kind) || (kind == .key && target != nil) }
    /// Шаг чего-то ждёт: страницу, элемент или текст.
    var allowsPatience: Bool { kind == .open || allowsSkip }

    init(_ kind: Kind, target: ScenarioTarget? = nil, text: String = "", value: String = "", on: Bool = false, y: Double = 0, seconds: Int = 3) {
        self.kind = kind; self.target = target; self.text = text; self.value = value; self.on = on; self.y = y; self.seconds = seconds
    }

    private enum Keys: String, CodingKey { case id, kind, target, text, value, on, y, seconds, site, skip, slow }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        // Незнакомый шаг не выбрасываем молча: вместо него — остановка и человек.
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .human
        target = try? c.decode(ScenarioTarget.self, forKey: .target)
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        value = (try? c.decode(String.self, forKey: .value)) ?? ""
        on = (try? c.decode(Bool.self, forKey: .on)) ?? false
        y = (try? c.decode(Double.self, forKey: .y)) ?? 0
        seconds = (try? c.decode(Int.self, forKey: .seconds)) ?? 3
        site = (try? c.decode(String.self, forKey: .site)) ?? ""
        // Новые поля необязательные: в сценариях, записанных раньше, их нет.
        canSkip = (try? c.decode(Bool.self, forKey: .skip)) ?? false
        patient = (try? c.decode(Bool.self, forKey: .slow)) ?? false
    }

    /// Запись прежняя; новые поля пишутся, только когда включены.
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(target, forKey: .target)
        try c.encode(text, forKey: .text)
        try c.encode(value, forKey: .value)
        try c.encode(on, forKey: .on)
        try c.encode(y, forKey: .y)
        try c.encode(seconds, forKey: .seconds)
        try c.encode(site, forKey: .site)
        if canSkip { try c.encode(true, forKey: .skip) }
        if patient { try c.encode(true, forKey: .slow) }
    }

    /// Мелкая строка под шагом: что в нём настроено.
    var optionsNote: String {
        var parts: [String] = []
        if canSkip, allowsSkip { parts.append(String(localized: "если нет — пропустить")) }
        if patient, allowsPatience { parts.append(String(localized: "ждать дольше")) }
        return parts.joined(separator: " · ")
    }

    private var percent: String { min(max(y, 0), 1).formatted(.percent.precision(.fractionLength(0))) }

    var title: String {
        let t = target?.title ?? ""
        return switch kind {
        case .open: String(localized: "Открыть \(text)")
        case .click: String(localized: "Нажать: \(t)")
        case .input: String(localized: "Ввести текст: \(t)")
        case .choose: String(localized: "Выбрать «\(text)»: \(t)")
        case .check: on ? String(localized: "Поставить: \(t)") : String(localized: "Снять: \(t)")
        case .key: text == "Escape" ? String(localized: "Нажать клавишу Esc") : String(localized: "Нажать клавишу Ввод: \(t)")
        case .scroll: String(localized: "Прокрутить до \(percent)")
        case .pause: String(localized: "Пауза: \(seconds) с")
        case .wait: text.isEmpty ? String(localized: "Подождать, пока появится…") : String(localized: "Подождать, пока появится «\(text)»")
        case .human: value == "pay" ? String(localized: "Остановиться и ждать человека: оплата")
            : value == "pwd" ? String(localized: "Остановиться и ждать человека: пароль или код")
            : value == "frame" ? String(localized: "Остановиться и ждать человека: встроенная страница")
            : value == "file" ? String(localized: "Остановиться и ждать человека: выбор файла") : String(localized: "Остановиться и ждать человека")
        }
    }

    var symbol: String {
        switch kind {
        case .open: "globe"
        case .click: "cursorarrow.click"
        case .input: "character.cursor.ibeam"
        case .choose: "list.bullet"
        case .check: "checkmark.square"
        case .key: "return"
        case .scroll: "arrow.up.arrow.down"
        case .pause: "clock"
        case .wait: "hourglass"
        case .human: "person.fill"
        }
    }
}

struct Scenario: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var steps: [ScenarioStep]

    static let maxSteps = 300

    /// Почему сценарий нельзя повторить; nil — можно.
    var problem: String? {
        guard !steps.isEmpty else { return String(localized: "В сценарии нет шагов") }
        guard let first = steps.first, first.kind == .open else { return String(localized: "Первым шагом должен быть адрес сайта") }
        if steps.contains(where: { $0.kind == .open && Scenario.address($0.text) == nil }) { return String(localized: "Проверьте адрес: он должен начинаться с https://") }
        if steps.contains(where: { $0.kind == .open && Scenario.carriesLoginSecret($0.text) }) { return Scenario.secretAddressProblem }
        if steps.contains(where: { $0.kind == .wait && $0.text.trimmingCharacters(in: .whitespaces).isEmpty }) { return String(localized: "Напишите, какого текста ждать") }
        return nil
    }

    /// Одноразовая ссылка входа (ключ в запросе или после #, ответ OAuth, /magic-link/…): сценарий открыл бы её во всех
    /// профилях подряд. Правило то же, что у записи и синхронизатора, — `SensitiveURL`. Страницы оплаты открывать можно:
    /// поля оплаты и так остаются человеку.
    static func carriesLoginSecret(_ s: String) -> Bool { address(s).map { SensitiveURL.reason($0) == .login } ?? false }

    static var secretAddressProblem: String {
        String(localized: "В адресе шага — одноразовая ссылка входа: такой адрес сценарий не открывает. Откройте сам сайт, а вход оставьте шагом «Остановиться и ждать человека»")
    }

    /// Адрес, который можно открыть сценарием: обычный сайт, без логина и пароля внутри.
    static func address(_ s: String) -> URL? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              u.host?.isEmpty == false, u.user == nil, u.password == nil else { return nil }
        return u
    }
}

/// Сценарии в таблице `settings`. Битая запись не мешает остальным.
@MainActor
final class ScenarioStore: ObservableObject {
    static let shared = ScenarioStore()
    static let key = "scenarios.list"

    @Published private(set) var all: [Scenario] = []

    init() { reload() }

    private struct Lenient: Decodable {
        var value: Scenario?
        init(from d: Decoder) throws { value = try? Scenario(from: d) }
    }

    func reload() {
        let saved: [Lenient] = BrowserApp.shared.database.json(Self.key) ?? []
        all = saved.compactMap(\.value)
    }

    func scenario(_ id: UUID?) -> Scenario? { all.first { $0.id == id } }

    /// Куда пишется список; false — база запись не приняла. Подменяется в проверках.
    var persist: ([Scenario]) -> Bool = { list in
        let db = BrowserApp.shared.database
        guard !list.isEmpty else { db.setSetting(ScenarioStore.key, nil); return db.setting(ScenarioStore.key) == nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(list) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        db.setSetting(ScenarioStore.key, text)
        return db.setting(ScenarioStore.key) == text   // `setSetting` об отказе базы молчит: сверяем с тем, что в ней теперь лежит
    }

    /// false — база запись не приняла: список в памяти остаётся прежним, «сохранено» не говорим.
    @discardableResult
    func save(_ s: Scenario) -> Bool {
        var next = all
        if let i = next.firstIndex(where: { $0.id == s.id }) {
            guard next[i] != s else { return true }
            next[i] = s
        } else { next.append(s) }
        guard persist(next) else { return false }
        all = next
        return true
    }

    /// false — база удаление не приняла: сценарий и его итоги остаются (иначе после перезапуска он вернулся бы без итогов).
    @discardableResult
    func delete(_ id: UUID) -> Bool {
        let next = all.filter { $0.id != id }
        guard persist(next) else { return false }
        all = next
        ScenarioHistory.shared.forget(scenario: id)
        return true
    }

    /// «Сценарий 3» — первое свободное имя.
    func freeName() -> String {
        var n = all.count + 1
        while all.contains(where: { $0.name == String(localized: "Сценарий \(n)") }) { n += 1 }
        return String(localized: "Сценарий \(n)")
    }
}
