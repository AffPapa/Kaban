import Foundation
import os

/// Коробка на один раз: значение забирают, и у коробки его больше нет.
/// Так снимок книги уходит в фоновую задачу без второй ссылки: когда задача его отпустит, книга снова правится на месте, без копии.
final class DocOnce<T: Sendable>: Sendable {
    private let held: OSAllocatedUnfairLock<T?>
    init(_ value: T) { held = OSAllocatedUnfairLock(initialState: value) }
    /// Забрать значение; второй раз — nil.
    func take() -> T? {
        held.withLock { v in
            let out = v
            v = nil
            return out
        }
    }
}

/// Разбор формул, запомненный по тексту: правка одной ячейки не разбирает заново все формулы книги.
/// Разбор зависит от листа, где стоит формула, и от имён листов книги — они входят в ключ. Работает на любом потоке.
final class FParseCache: Sendable {
    static let shared = FParseCache()

    struct Key: Hashable, Sendable {
        /// Номер набора имён листов (`open`).
        var scope: Int
        var sheet: Int
        var text: String
        /// Запись сверяется по знакам как есть: «é» одним знаком и «e» с отдельным ударением — разные формулы
        /// (ДЛСТР даёт 1 и 2), хотя обычное сравнение строк считает их равными.
        static func == (a: Key, b: Key) -> Bool { a.scope == b.scope && a.sheet == b.sheet && a.text.utf8.elementsEqual(b.text.utf8) }
        func hash(into h: inout Hasher) { h.combine(scope); h.combine(sheet); h.combine(text) }
    }
    struct Entry: Sendable { var parsed: FParsed? }
    /// Что отдаёт `open`: с этим проход работает сам, без замка на каждую формулу.
    struct Session: Sendable {
        var epoch: Int
        var scope: Int
        var known: [Key: Entry]
    }
    private struct State: Sendable {
        var epoch = 0
        var scopes: [[String: Int]] = []
        var known: [Key: Entry] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Больше разборов не держим: это около десяти мегабайт.
    let limit: Int
    /// Столько разных книг (наборов имён листов) помним разом.
    static let maxScopes = 8

    init(limit: Int = 20_000) { self.limit = limit }

    var count: Int { state.withLock { $0.known.count } }

    /// Начало прохода: что уже разобрано для книги с такими именами листов.
    func open(_ names: [String: Int]) -> Session {
        state.withLock { s in
            if let i = s.scopes.firstIndex(of: names) { return Session(epoch: s.epoch, scope: i, known: s.known) }
            if s.scopes.count >= Self.maxScopes { s = State(epoch: s.epoch + 1) }
            s.scopes.append(names)
            return Session(epoch: s.epoch, scope: s.scopes.count - 1, known: s.known)
        }
    }

    /// Конец прохода: дописать разобранное заново. `hits` — сколько формул прохода нашлось готовыми.
    func add(_ fresh: [Key: Entry], to session: Session, hits: Int) {
        guard !fresh.isEmpty else { return }
        let limit = limit
        state.withLock { s in
            // Пока проход шёл, память сбросили: его номера наборов уже значат другое.
            guard s.epoch == session.epoch else { return }
            // Места нет, а запомненное почти не пригодилось (другая книга) — начать заново.
            if s.known.count + fresh.count > limit, hits < fresh.count { s.known = [:] }
            for (key, entry) in fresh {
                if s.known.count >= limit { break }
                s.known[key] = entry
            }
        }
    }
}
