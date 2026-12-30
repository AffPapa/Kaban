import Foundation
import WebKit

/// Одно правило движка (`WKContentRuleList`): готовое из кэша WebKit или собранное заново.
/// Наследники — `ContentBlocker` (реклама), `LocalNetGuard` (местные адреса мимо прокси), `TrafficSaver` (картинки и видео).
@MainActor
class RuleList {
    /// Имя правила в кэше WebKit: приставка и отпечаток текста. Сменился текст — сменилось имя, и правило соберётся заново.
    private let prefix: String, identifier: String
    private let json: () -> String

    private(set) var compiled: WKContentRuleList?
    private(set) var lastError: String?
    /// Подготовка закончена (успешно или нет): дальше ждать нечего.
    private(set) var isSettled = false
    /// Правило взято готовым из кэша WebKit; nil — его ещё нет.
    private(set) var loadedFromCache: Bool?
    /// Правило готово — применить его во вкладках (ставит приложение).
    var onReady: (() -> Void)?
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Контроллеры страниц, созданные до того, как правило было готово.
    private let pending = NSHashTable<WKUserContentController>.weakObjects()

    init(prefix: String, identifier: String, json: @escaping () -> String) {
        self.prefix = prefix
        self.identifier = identifier
        self.json = json
    }

    nonisolated static func name(_ prefix: String, of text: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325   // FNV-1a: одинаков между запусками (Hasher — нет)
        for b in text.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return prefix + String(h, radix: 16)
    }

    /// Подготовить правило. Повторный вызов ничего не делает.
    func prepare() {
        guard !started else { return }
        started = true
        #if DEBUG
        if failsForTests { finish(nil, error: "проверка"); return }
        #endif
        guard let store = WKContentRuleListStore.default() else { finish(nil, error: "нет хранилища правил"); return }
        store.lookUpContentRuleList(forIdentifier: identifier) { cached, _ in
            MainActor.assumeIsolated {
                if let cached { self.finish(cached, fromCache: true); self.removeStale(store); return }
                store.compileContentRuleList(forIdentifier: self.identifier, encodedContentRuleList: self.json()) { list, err in
                    MainActor.assumeIsolated {
                        self.finish(list, error: err?.localizedDescription)
                        if list != nil { self.removeStale(store) }
                    }
                }
            }
        }
    }

    private func finish(_ list: WKContentRuleList?, error: String? = nil, fromCache: Bool = false) {
        compiled = list
        lastError = list == nil ? (error ?? "правило не собралось") : nil
        loadedFromCache = list == nil ? nil : fromCache
        isSettled = true
        if let list { pending.allObjects.forEach { $0.add(list) } } else { NSLog("Kaban: правило \(identifier) не собралось") }
        pending.removeAllObjects()
        waiters.forEach { $0.resume() }
        waiters = []
        onReady?()
    }

    /// Дождаться конца подготовки (доли секунды при запуске; дальше возвращается сразу).
    func settle() async {
        prepare()
        if !isSettled { await withCheckedContinuation { waiters.append($0) } }
    }

    /// Дождаться правила, без которого страницу открывать нельзя. Не собралось — ещё одна попытка; false — правила нет.
    func ensure() async -> Bool {
        await settle()
        if compiled != nil { return true }
        if isSettled { started = false; isSettled = false }   // вторая вкладка в это же время просто дождётся этой попытки
        await settle()
        return compiled != nil
    }

    /// Поставить правило странице. Ещё не готово — встанет, как только будет.
    func install(on ucc: WKUserContentController) {
        prepare()
        if let compiled { ucc.add(compiled) } else if !isSettled { pending.add(ucc) }
    }

    /// Правила прошлых версий в кэше больше не нужны.
    private func removeStale(_ store: WKContentRuleListStore) {
        store.getAvailableContentRuleListIdentifiers { ids in
            MainActor.assumeIsolated {
                for id in ids ?? [] where id.hasPrefix(self.prefix) && id != self.identifier { store.removeContentRuleList(forIdentifier: id) { _ in } }
            }
        }
    }

    #if DEBUG
    /// Для проверок: сборка правила не удаётся.
    var failsForTests = false
    /// Для проверок: подменить итог сборки правила (и вернуть прежний).
    func setCompiledForTests(_ list: WKContentRuleList?, error: String?) { compiled = list; lastError = error; isSettled = true }
    #endif
}
