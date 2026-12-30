import AppKit
import SwiftUI

// Цена прокси за месяц и поставщик — для строки «трат в месяц · простаивают · кончается оплата» внизу окна «Прокси».
// Хранятся в настройках по номеру прокси, как «Оплачен до» (`ProxyNotes`): схема базы не меняется. Это числа и слова
// для учёта, не секреты; в журналы и отчёты они не попадают.

/// Цена за месяц: число и метка валюты («USD», «₽»). Деньги не считаются и не списываются — только складываются в итог.
struct ProxyPrice: Equatable, Sendable {
    var amount: Double
    var currency: String

    static let supplierLimit = 40, currencyLimit = 6, amountLimit = 1_000_000.0

    /// Из записи в настройках: «12.5|USD».
    init?(stored: String) {
        let parts = stored.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let a = Double(parts[0]) else { return nil }
        self.init(amount: a, currency: String(parts[1]))
    }

    /// Нельзя: отрицательное, не число, больше миллиона в месяц. Метка валюты чистится и обрезается.
    init?(amount: Double, currency: String) {
        guard amount.isFinite, amount >= 0, amount <= Self.amountLimit else { return nil }
        self.amount = (amount * 100).rounded() / 100
        self.currency = Self.cleanCurrency(currency)
    }

    /// Из полей листа: «12,5» и «12.5» — одно и то же.
    init?(text: String, currency: String) {
        guard let a = Self.number(text) else { return nil }
        self.init(amount: a, currency: currency)
    }

    var stored: String { "\(amount)|\(currency)" }

    static func cleanCurrency(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 != "|" && !$0.isNewline }.prefix(currencyLimit)).uppercased()
    }

    static func cleanSupplier(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }.prefix(supplierLimit))
    }

    /// «12,5 USD» — на языке интерфейса.
    var shown: String { Self.format(amount) + (currency.isEmpty ? "" : " \(currency)") }

    static func format(_ amount: Double) -> String { amount.formatted(.number.precision(.fractionLength(0...2))) }

    /// Число для поля листа — без разделителя тысяч (03-Н55): «1,200» из американских настроек поле прочитало бы как 1,2.
    static func fieldText(_ amount: Double) -> String { amount.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) }

    /// «12,5» и «12.5» — одно и то же; пробелы между тысячами убираются.
    static func number(_ text: String) -> Double? {
        Double(text.filter { !$0.isWhitespace && $0 != "\u{00A0}" && $0 != "\u{202F}" }.replacingOccurrences(of: ",", with: "."))
    }

    /// Итог по многим прокси: предел одной цены (миллион) к сумме не относится (03-Н56).
    fileprivate init(sum: Double, currency: String) {
        amount = (sum * 100).rounded() / 100
        self.currency = currency
    }
}

/// Итог для строки внизу окна «Прокси».
struct ProxySpend: Equatable {
    /// Сумма в месяц по меткам валют (метки не пересчитываются друг в друга), по алфавиту.
    var perMonth: [ProxyPrice] = []
    /// Прокси, у которых нет ни одного профиля.
    var idle = 0
    /// Оплата кончилась или кончится в ближайшие `ProxyNotes.warnDays` дней.
    var ending = 0
    /// У скольких прокси цена задана.
    var priced = 0

    static func make(_ ids: [UUID], price: (UUID) -> ProxyPrice?, due: (UUID) -> ProxyDay?, users: (UUID) -> Int, today: ProxyDay) -> ProxySpend {
        var sums: [String: Double] = [:]
        var out = ProxySpend()
        let edge = today.adding(days: ProxyNotes.warnDays)
        for id in ids {
            if let p = price(id) { sums[p.currency, default: 0] += p.amount; out.priced += 1 }
            if users(id) == 0 { out.idle += 1 }
            if let d = due(id), d <= edge { out.ending += 1 }
        }
        out.perMonth = sums.keys.sorted().compactMap { c in sums[c].flatMap { $0.isFinite ? ProxyPrice(sum: $0, currency: c) : nil } }
        return out
    }

    /// «120 USD + 30 EUR»; цен нет — «—».
    var sumText: String { perMonth.isEmpty ? "—" : perMonth.map(\.shown).joined(separator: " + ") }

    /// Строка внизу раздела: только то, о чём есть что сказать, с прописной буквы. Сказать нечего — пусто.
    var line: String {
        var parts: [String] = []
        if !perMonth.isEmpty { parts.append(String(localized: "трат в месяц \(sumText)")) }
        if idle > 0 { parts.append(String(localized: "простаивают \(idle)")) }
        if ending > 0 { parts.append(String(localized: "кончается оплата \(ending)")) }
        let s = parts.joined(separator: " · ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// То же, а когда сказать нечего — сколько прокси в списке.
    func line(total: Int) -> String { line.isEmpty ? String(localized: "Прокси в списке: \(total)") : line }
}

/// Лист «Цена и поставщик…» — одному прокси или пачке. Пустое поле у пачки — «не менять».
struct ProxyPriceSheet: View {
    let ids: [UUID]
    let done: () -> Void
    @State private var amount: String
    @State private var currency: String
    @State private var supplier: String

    init(ids: [UUID], done: @escaping () -> Void) {
        self.ids = ids
        self.done = done
        let prices = ids.map { ProxyNotes.price($0) }, suppliers = ids.map { ProxyNotes.supplier($0) }
        let same = prices.dropFirst().allSatisfy { $0 == prices.first }
        _amount = State(initialValue: same ? prices.first.flatMap { $0 }.map { ProxyPrice.fieldText($0.amount) } ?? "" : "")
        _currency = State(initialValue: same ? prices.first.flatMap { $0 }?.currency ?? "USD" : "USD")
        _supplier = State(initialValue: suppliers.dropFirst().allSatisfy { $0 == suppliers.first } ? suppliers.first.flatMap { $0 } ?? "" : "")
    }

    @MainActor static func show(_ ids: [UUID]) {
        if !ControlCenter.isVisible { ControlCenter.show() }
        guard let host = ControlCenter.window, host.attachedSheet == nil, !ids.isEmpty else { return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentViewController = NSHostingController(rootView: ProxyPriceSheet(ids: ids) { [weak host, weak w] in if let w { host?.endSheet(w) } })
        host.beginSheet(w)
    }

    private var price: ProxyPrice? { ProxyPrice(text: amount, currency: currency) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: ids.count == 1 ? String(localized: "Цена и поставщик") : String(localized: "Цена и поставщик: прокси — \(ids.count)")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Цена за месяц")
                    HStack {
                        TextField("", text: $amount).frame(width: 90).accessibilityLabel(Text("Цена за месяц"))
                        TextField("", text: $currency).frame(width: 60).accessibilityLabel(Text("Валюта"))
                    }
                }
                GridRow {
                    Text("Поставщик")
                    TextField("", text: $supplier).frame(width: 190).accessibilityLabel(Text("Поставщик"))
                }
            }
            Text(verbatim: ids.count == 1 ? String(localized: "Цена нужна только для строки итогов внизу окна «Прокси». Деньги Kaban не списывает.")
                 : String(localized: "Пустое поле — не менять. Цена нужна только для строки итогов внизу окна «Прокси»."))
                .font(.caption).foregroundStyle(.secondary).summaryLineText()
            HStack {
                if ids.contains(where: { ProxyNotes.price($0) != nil || ProxyNotes.supplier($0) != nil }) {
                    Button("Убрать цену и поставщика") { ProxyNotes.setPrice(ids, nil); ProxyNotes.setSupplier(ids, nil); done() }
                }
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!amount.trimmingCharacters(in: .whitespaces).isEmpty && price == nil)
            }
        }
        .padding()
        .frame(width: 400)
    }

    private func save() {
        if let p = price { ProxyNotes.setPrice(ids, p) }
        else if ids.count == 1 { ProxyNotes.setPrice(ids, nil) }   // у одного прокси пустое поле — цену убрали
        if !supplier.trimmingCharacters(in: .whitespaces).isEmpty { ProxyNotes.setSupplier(ids, supplier) }
        else if ids.count == 1 { ProxyNotes.setSupplier(ids, nil) }
        done()
    }
}
