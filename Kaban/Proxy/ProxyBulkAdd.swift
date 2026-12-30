import Foundation

/// Добавление большого списка прокси (сотни и тысячи строк разом) так, чтобы программа не замирала.
///
/// Что занимало время: на каждый прокси с паролем — запись в Связку ключей (несколько обращений к системе),
/// и всё это одним куском на главном потоке; на тысяче прокси окно не отвечало секундами.
/// Теперь список записывается порциями по `portion` прокси с короткой передышкой между ними: окно живое,
/// в листе виден ход («Добавляется: 150 из 600»). Проверка новых прокси тоже идёт порциями по `checkPortion`
/// (внутри порции — не больше 5 проверок одновременно, как и раньше).
@MainActor
enum ProxyBulkAdd {
    /// Сколько прокси записывается за один шаг.
    static let portion = 50
    /// Сколько прокси отдаётся на проверку одной порцией.
    static let checkPortion = 100
    /// Передышка между порциями записи: за это время окно успевает принять нажатия и перерисоваться.
    static let pause: UInt64 = 5_000_000

    /// Список одним куском добавляется, пока в нём не больше `portion` новых прокси; длиннее — порциями.
    static func isBig(_ fresh: Int) -> Bool { fresh > portion }

    /// Разрезать список на порции по `size`.
    nonisolated static func portions<T>(_ items: [T], by size: Int) -> [[T]] {
        guard size > 0, items.count > size else { return [items] }
        return stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    /// Добавить список порциями. Повторы пропускаются, названия — как у `ProxyStore.addBatch`.
    /// `progress(добавлено, всего)` зовётся после каждой порции. Проверка новых прокси ставится один раз, в конце.
    @discardableResult
    static func add(_ parsed: [ProxyParser.Parsed], prefix: String = "", project: String = "", to store: ProxyStore,
                    pause: UInt64 = ProxyBulkAdd.pause,
                    progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> (added: [ProxyRecord], dupes: Int) {
        var (fresh, dupes) = store.dedupe(parsed)
        guard !fresh.isEmpty else { return ([], dupes) }
        let names = store.labels(prefix: prefix, count: fresh.count)
        let items = zip(fresh, names).map { (parsed: $0, label: $1) }
        var added: [ProxyRecord] = []
        added.reserveCapacity(items.count)
        // Таблица профилей тоже слушает «прокси изменились»: пока идёт пачка, она перерисовывается с передышкой.
        ProfilesWindow.model.beginBulk()
        defer { ProfilesWindow.model.endBulk() }
        var steps = portions(items, by: portion)
        var total = items.count
        var i = 0
        while i < steps.count {
            added += store.insert(steps[i], project: project)
            store.notifyChange()   // список в окне растёт по мере добавления
            progress(added.count, total)
            i += 1
            guard i < steps.count else { break }
            let expected = store.proxies.count
            try? await Task.sleep(nanoseconds: pause)
            if Task.isCancelled { break }   // создание остановили: оставшиеся порции не пишутся, добавленное остаётся
            // Пока шла передышка, список прокси поменял кто-то ещё (тот же список добавляют из второго места):
            // оставшиеся порции сверяются с ним заново, иначе в списке появились бы повторы.
            if store.proxies.count != expected {
                let have = ProxyMatcher(store)
                let rest = steps[i...].joined().filter { have.find($0.parsed) == nil }
                let dropped = steps[i...].reduce(0) { $0 + $1.count } - rest.count
                dupes += dropped
                total -= dropped
                steps = Array(steps[..<i]) + (rest.isEmpty ? [] : portions(Array(rest), by: portion))
            }
        }
        ProxyGate.shared.proxiesAdded(added.map(\.id), in: store)   // новые прокси проверяются сами
        return (added, dupes)
    }
}
