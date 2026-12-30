import Foundation
import WebKit

/// Удаление рабочего чата по шагам, с продолжением после обрыва (как `ProfileDeletion`):
/// 1 — помечен, страница закрыта; 2 — хранилище отпущено; 3 — хранилище стёрто; 4 — убраны уведомления;
/// последними уходят разрешения и сама запись. Пока хранилище не стёрто, запись остаётся — о нём не забудут.
@MainActor
enum WorkChatDeletion {
    static var interruptAfterStep: Int?   // для тестов: прервать после шага
    static var removeStore: (UUID) async throws -> Void = { try await DataStoreRegistry.removeStore($0) }
    static var storeExists: (UUID) async -> Bool = { await DataStoreRegistry.allStoreIdentifiers().contains($0) }
    /// Есть ли в хранилище данные сайта, в которых может жить вход: куки, память страницы, базы, служебные работники.
    /// Копии страниц и картинок (кэш) не в счёт — вход в них не лежит. От ответа зависит, стирать ли хранилище при
    /// смене пути до замеченного входа (`WorkChatsModel.setPath`).
    static var holdsLogin: (WKWebsiteDataStore) async -> Bool = { store in
        let caches: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache]
        return await !store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes().subtracting(caches)).isEmpty
    }

    static func start(_ id: UUID) {
        // Отметка о начале не сохранилась — удаление не начинаем: без неё обрыв оставил бы хранилище без записи о деле.
        guard WorkChatStore.shared.update(id, { $0.deletionStep = 1 }) else { WorkChatsModel.shared.saveFailed(id); return }
        WorkChatsModel.shared.forget(id)
        continueDeletion(id)
    }

    static func resumePending() {
        for c in WorkChatStore.shared.all {
            if c.deletionStep != nil { continueDeletion(c.id) } else if !c.oldStores.isEmpty { dropOldStores(c.id) }
        }
    }

    /// Стереть хранилища, брошенные до входа. Не вышло — номера остаются в записи до следующего запуска.
    static func dropOldStores(_ id: UUID) {
        Task { @MainActor in
            for attempt in 0..<13 {
                try? await Task.sleep(nanoseconds: UInt64(min(10, 1 + attempt * 2)) * 1_000_000_000)   // WebKit отпускает не сразу
                for s in WorkChatStore.shared.chat(id)?.oldStores ?? [] {
                    // Действующее хранилище среди брошенных (запись испортили уже после чтения): номер снимаем, не стирая.
                    guard WorkChatStore.shared.chat(id)?.storeUUID != s else { WorkChatStore.shared.update(id) { $0.oldStores.removeAll { $0 == s } }; continue }
                    if await erase(s, of: id) { WorkChatStore.shared.update(id) { $0.oldStores.removeAll { $0 == s } } }
                }
                if WorkChatStore.shared.chat(id)?.oldStores.isEmpty != false { return }
            }
        }
    }

    /// Стереть хранилище записи `id`. Номер занят профилем или другой страницей — не трогаем: «стёрто», чужое цело.
    private static func erase(_ store: UUID, of id: UUID) async -> Bool {
        if WorkChatStore.shared.isForeign(store, to: id) { return true }
        BrowserApp.shared.registry.release(store)
        do { try await removeStore(store); return true } catch { return await !storeExists(store) }
    }

    /// WebKit отпускает хранилище не сразу: повторяем около минуты, не вышло — продолжим при следующем запуске.
    private static func continueDeletion(_ id: UUID) {
        Task { @MainActor in
            for attempt in 0..<13 {
                if await run(id) || interruptAfterStep != nil { return }
                try? await Task.sleep(nanoseconds: UInt64(min(10, 1 + attempt * 2)) * 1_000_000_000)
            }
        }
    }

    @discardableResult
    static func run(_ id: UUID) async -> Bool {
        let store = WorkChatStore.shared
        guard let c = store.all.first(where: { $0.id == id }) else { return true }
        guard var step = c.deletionStep else { return true }
        func done(_ s: Int) -> Bool {
            guard store.update(id, { $0.deletionStep = s }) else { return false }   // шаг не записан — дальше (к стиранию) не идём
            step = s
            return interruptAfterStep.map { s < $0 } ?? true
        }
        if step <= 1 {
            WorkChatsModel.shared.forget(id)
            if !store.isForeign(c.storeUUID, to: id) { BrowserApp.shared.registry.release(c.storeUUID) }
            guard done(2) else { return false }
        }
        if step <= 2 {
            try? await Task.sleep(nanoseconds: 300_000_000)   // WebKit отпускает представления
            for s in [c.storeUUID] + c.oldStores { guard await erase(s, of: id) else { return false } }
            guard done(3) else { return false }
        }
        if step <= 3 {
            SiteNotifications.shared.forgetProfile(.workChat(id))
            guard done(4) else { return false }
        }
        store.remove(id)
        BrowserApp.shared.siteSettings.forgetCache()
        return true
    }
}
