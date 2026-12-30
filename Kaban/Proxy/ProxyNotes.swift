import AppKit
import SwiftUI

// Заметки о прокси, которых нет в его записи: «Оплачен до», цена, поставщик и «страна сменилась, пока профиль был закрыт».
// Лежат в настройках по номеру прокси (схема базы не меняется, в копию базы попадают). Читают: светофор профиля
// (`ProfileHealthBook`), таблица «Прокси».

@MainActor
enum ProxyNotes {
    private static var db: AppDatabase { BrowserApp.shared.database }
    private static func dueKey(_ id: UUID) -> String { "proxy.due.\(id.uuidString)" }
    private static func countryKey(_ id: UUID) -> String { "proxy.country.\(id.uuidString)" }
    private static func priceKey(_ id: UUID) -> String { "proxy.price.\(id.uuidString)" }
    private static func supplierKey(_ id: UUID) -> String { "proxy.supplier.\(id.uuidString)" }

    /// Прокси, о которых что-нибудь записано.
    static func noted() -> Set<UUID> {
        Set(["proxy.due.", "proxy.country."].flatMap { prefix in db.settingKeys(prefix: prefix).compactMap { UUID(uuidString: String($0.dropFirst(prefix.count))) } })
    }

    /// Заметки изменились: светофор и таблицы пересчитываются.
    private static func changed() {
        ProfileHealthBook.shared.invalidate()
        BrowserApp.shared.proxies.notifyChange()
    }

    // MARK: Оплачен до

    /// За сколько дней до конца срока говорить о нём.
    nonisolated static let warnDays = 3

    static func due(_ id: UUID) -> ProxyDay? { db.setting(dueKey(id)).flatMap(ProxyDay.init(text:)) }

    static func setDue(_ ids: [UUID], _ day: ProxyDay?) {
        guard !ids.isEmpty else { return }
        for id in ids where BrowserApp.shared.proxies.proxy(id) != nil { db.setSetting(dueKey(id), day?.text) }
        changed()
    }

    // MARK: Цена и поставщик (только для учёта расходов: числа и слова, не секреты)

    static func price(_ id: UUID) -> ProxyPrice? { db.setting(priceKey(id)).flatMap(ProxyPrice.init(stored:)) }
    static func supplier(_ id: UUID) -> String? { db.setting(supplierKey(id)).flatMap { $0.isEmpty ? nil : $0 } }

    /// nil — убрать.
    static func setPrice(_ ids: [UUID], _ price: ProxyPrice?) {
        guard !ids.isEmpty else { return }
        for id in ids where BrowserApp.shared.proxies.proxy(id) != nil { db.setSetting(priceKey(id), price?.stored) }
        changed()
    }

    /// nil или пусто — убрать. Длиннее `ProxyPrice.supplierLimit` знаков обрезается.
    static func setSupplier(_ ids: [UUID], _ name: String?) {
        guard !ids.isEmpty else { return }
        let clean = name.map(ProxyPrice.cleanSupplier).flatMap { $0.isEmpty ? nil : $0 }
        for id in ids where BrowserApp.shared.proxies.proxy(id) != nil { db.setSetting(supplierKey(id), clean) }
        changed()
    }

    // MARK: Страна сменилась

    struct Move: Codable, Equatable, Sendable {
        /// Коды стран: с чем профили работали и что у прокси теперь. Пусто — смены нет, помнятся только `known`.
        var from = "", to = ""
        /// Профили, которые были закрыты, когда страна сменилась.
        var profiles: [UUID] = []
        /// Страны, с которыми человек согласился: у мобильных и сменных прокси они чередуются, второй раз не тревожим.
        var known: [String] = []
    }

    static func move(_ id: UUID) -> Move? { parsed(id)?.move }

    /// Разобранная запись о смене страны: светофор спрашивает её на каждый профиль прокси, и разбирать список из
    /// тысяч профилей на каждый вопрос нельзя (5000 профилей на одном прокси — 25 млн разобранных номеров).
    /// Записи сверяются с текстом настройки, поэтому устареть не могут: сменился текст — разбирается заново.
    private static var parsedMoves: [UUID: (text: String, move: Move, profiles: Set<UUID>)] = [:]
    /// Сколько раз запись разбиралась из текста (для тестов).
    private(set) static var moveDecodes = 0

    private static func parsed(_ id: UUID) -> (text: String, move: Move, profiles: Set<UUID>)? {
        guard let text = db.setting(countryKey(id)) else { parsedMoves[id] = nil; return nil }
        if let known = parsedMoves[id], known.text == text { return known }
        moveDecodes += 1
        guard let m = try? JSONDecoder().decode(Move.self, from: Data(text.utf8)) else { parsedMoves[id] = nil; return nil }
        if parsedMoves.count > 512 { parsedMoves.removeAll() }
        let entry = (text, m, Set(m.profiles))
        parsedMoves[id] = entry
        return entry
    }

    /// Смена страны, о которой надо сказать этому профилю.
    static func pendingMove(_ id: UUID, profile: UUID) -> Move? {
        parsed(id).flatMap { !$0.move.to.isEmpty && $0.profiles.contains(profile) ? $0.move : nil }
    }

    private static func write(_ id: UUID, _ m: Move?) {
        let text = m.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        db.setSetting(countryKey(id), text)
        changed()
    }

    /// Страна прокси после удачной проверки. Смена города или адреса — не событие. Прокси до этого не проверялся
    /// (новый или его данные поправил человек) — сравнивать не с чем. true — страна новая, и о ней надо сказать.
    @discardableResult
    static func checked(_ r: ProxyRecord, previous: ProxyRecord) -> Bool {
        let now = r.lastCountryCode
        guard r.lastStatus == "ok", !now.isEmpty else { return false }
        var m = move(r.id) ?? Move()
        if previous.lastStatus == "unchecked" {
            if move(r.id) != nil { write(r.id, nil) }   // другой прокси под тем же номером
            return false
        }
        let old = m.to.isEmpty ? previous.lastCountryCode : m.from
        guard !old.isEmpty else { return false }
        if now == old || m.known.contains(now) {
            // Вернулась прежняя или уже знакомая страна — тревожить нечем.
            if !m.to.isEmpty { m.from = ""; m.to = ""; m.profiles = []; write(r.id, m.known.isEmpty ? nil : m) }
            return false
        }
        guard now != m.to else { return false }   // об этой смене уже сказано
        let open = ProxyDeal.openNow()
        let users = BrowserApp.shared.profiles.active.filter { $0.proxyID == r.id }.map(\.id)
        m.from = old; m.to = now
        m.profiles = Array(Set(m.profiles).union(users.filter { !open.contains($0) }))
        write(r.id, m)
        return true
    }

    /// «Оставить новую страну»: сказанного больше не показывать, и эта страна теперь знакома.
    static func acceptCountry(_ ids: [UUID]) {
        for id in ids {
            guard let m = move(id), !m.to.isEmpty else { continue }
            write(id, Move(known: Array(Set(m.known + [m.from, m.to])).sorted()))
        }
    }

    // MARK: Удаление и возврат прокси

    /// Всё, что записано о прокси, — чтобы «Вернуть» после удаления вернуло и это.
    static func texts(_ ids: [UUID]) -> [String: String] {
        var out: [String: String] = [:]
        for key in ids.flatMap({ [dueKey($0), countryKey($0), priceKey($0), supplierKey($0)] }) { if let v = db.setting(key) { out[key] = v } }
        return out
    }

    static func restore(_ texts: [String: String]) {
        guard !texts.isEmpty else { return }
        texts.forEach { db.setSetting($0.key, $0.value) }
        changed()
    }

    static func forget(_ ids: some Sequence<UUID>) {
        for id in ids {
            [dueKey(id), countryKey(id), priceKey(id), supplierKey(id)].forEach { db.setSetting($0, nil) }
            ProxyRotation.forgetConsent(id)   // согласие на прямой запрос по ссылке смены адреса — вместе с прокси
        }
    }
}

/// День без времени и пояса: «2027-01-15». Строка сравнивается как дата.
struct ProxyDay: Equatable, Comparable, Sendable {
    let text: String

    init?(text: String) {
        let n = text.split(separator: "-").compactMap { Int($0) }
        guard n.count == 3, text.count == 10, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        self.text = text
    }

    init(_ date: Date, calendar: Calendar = .current) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        text = String(format: "%04d-%02d-%02d", c.year ?? 1, c.month ?? 1, c.day ?? 1)
    }

    static func < (a: Self, b: Self) -> Bool { a.text < b.text }

    var date: Date {
        let n = text.split(separator: "-").compactMap { Int($0) }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: 12)) ?? Date()
    }

    /// «15 янв. 2027 г.» — на языке интерфейса.
    var shown: String { date.formatted(date: .abbreviated, time: .omitted) }

    func adding(days: Int) -> ProxyDay { ProxyDay(Calendar(identifier: .gregorian).date(byAdding: .day, value: days, to: date) ?? date) }
}

/// Лист «Оплачен до» — одному прокси или пачке.
struct ProxyDueSheet: View {
    let ids: [UUID]
    let done: () -> Void
    @State private var date: Date

    init(ids: [UUID], done: @escaping () -> Void) {
        self.ids = ids
        self.done = done
        _date = State(initialValue: ids.lazy.compactMap { ProxyNotes.due($0) }.first?.date ?? ProxyDay(Date()).adding(days: 30).date)
    }

    @MainActor static func show(_ ids: [UUID]) {
        if !ControlCenter.isVisible { ControlCenter.show() }
        guard let host = ControlCenter.window, host.attachedSheet == nil, !ids.isEmpty else { return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentViewController = NSHostingController(rootView: ProxyDueSheet(ids: ids) { [weak host, weak w] in if let w { host?.endSheet(w) } })
        host.beginSheet(w)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ids.count == 1 ? "Оплачен до" : "Оплачены до: прокси — \(ids.count)").font(.headline)
            HStack {
                DatePicker("Дата", selection: $date, displayedComponents: .date).labelsHidden()
                Button("+30 дней") { date = ProxyDay(max(date, Date())).adding(days: 30).date }
            }
            Text("За 3 дня до этой даты профили с прокси появятся в «Требует внимания».").font(.caption).foregroundStyle(.secondary).summaryLineText()
            HStack {
                if ids.contains(where: { ProxyNotes.due($0) != nil }) {
                    Button("Убрать срок") { ProxyNotes.setDue(ids, nil); done() }
                }
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { ProxyNotes.setDue(ids, ProxyDay(date)); done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 360)
    }
}
