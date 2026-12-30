import Foundation

/// Удаление профиля по шагам с возобновлением после прерывания (план 4.3):
/// 1 — пометить pendingDeletion и закрыть окна; 2 — отпустить хранилище; 3 — удалить хранилище WebKit;
/// 4 — убрать секреты; 5 — убрать строки базы.
@MainActor
enum ProfileDeletion {
    static var interruptAfterStep: Int?   // для тестов: прервать после шага
    /// Убрать один секрет из Связки ключей; false — не убрался. Подменяется в тестах.
    static var removeSecret: @MainActor (String) -> Bool = { BrowserApp.shared.secrets.set($0, nil) }

    /// false — база не приняла отметку «удаляется»: ничего не стёрто, профиль остался как был (в архиве), человеку сказано.
    /// Без записанной отметки стирать куки и пароли нельзя: после обрыва удаление некому было бы продолжить.
    @discardableResult
    static func start(_ id: UUID) -> Bool {
        let app = BrowserApp.shared
        guard app.profiles.update(id, { $0.state = .pendingDeletion; $0.deletionStep = 1 }) else {
            if app.profiles.profile(id) != nil { app.profiles.massWriteFailed(1) }
            return false
        }
        UndoCenter.forget(profile: id)   // ⌘Z и «Вернуть» не воскресят пароли и куки удалённого профиля
        app.retire(id, reason: String(localized: "Остановлен: профиль удалён"))
        continueDeletion(id)
        return true
    }

    static func resumePending() {
        for p in BrowserApp.shared.profiles.pendingDeletion { continueDeletion(p.id) }
    }

    /// WebKit отпускает хранилище не сразу после закрытия вкладок — повторяем с паузой (до ~1 минуты),
    /// а если не вышло — продолжим при следующем запуске (resumePending).
    static func continueDeletion(_ id: UUID, attempt: Int = 0) {
        Task { @MainActor in
            if await run(id) || interruptAfterStep != nil || attempt >= 12 { return }
            try? await Task.sleep(nanoseconds: UInt64(min(10, 1 + attempt * 2)) * 1_000_000_000)
            continueDeletion(id, attempt: attempt + 1)
        }
    }

    @discardableResult
    static func run(_ id: UUID) async -> Bool {
        let app = BrowserApp.shared
        guard let p = app.profiles.profile(id) else { return true }
        var step = max(p.deletionStep, 1)
        func advance(_ s: Int) -> Bool {
            // Шаг не записался — дальше не идём: после обрыва продолжение начнётся с записанного шага, а не с придуманного.
            guard app.profiles.update(id, { $0.deletionStep = s }) else { return false }
            step = s
            if let stop = interruptAfterStep, s > stop { return false }
            return true
        }
        if step <= 1 { app.retire(id, reason: String(localized: "Остановлен: профиль удалён")); guard advance(2) else { return false } }
        if step <= 2 { app.registry.release(p.storeUUID); guard advance(3) else { return false } }
        if step <= 3 {
            // Дать WebKit освободить представления, затем удалить хранилище.
            try? await Task.sleep(nanoseconds: 300_000_000)
            do { try await DataStoreRegistry.removeStore(p.storeUUID) } catch {
                let ids = await DataStoreRegistry.allStoreIdentifiers()
                if ids.contains(p.storeUUID) { NSLog("Kaban: хранилище \(p.storeUUID) пока занято: \(error)"); return false }
            }
            guard advance(4) else { return false }
        }
        if step <= 4 {
            // Связка ключей не ответила — это не «паролей нет»: остаёмся на этом шаге, повтор — позже или при запуске.
            guard let keys = app.secrets.readableKeys(prefix: "profile.\(id.uuidString).") else { return false }
            // Пароль или ключ входа не убрался — остаёмся на этом шаге: строку профиля убирать рано, иначе секрет
            // останется в Связке ключей навсегда и без хозяина. Остальные секреты при этом убираем.
            var left = 0
            for k in keys where !removeSecret(k) { left += 1 }
            if left > 0 { NSLog("Kaban: секреты удаляемого профиля не убраны: %d — повторим", left); return false }
            QuickReplies.forget(id)
            // Заметки профиля — вместе с ним (оставленные уже перенесены в общие). Папка не удалилась — остаёмся на этом
            // шаге: повтор — позже или при запуске, иначе личные заметки остались бы на диске без хозяина.
            guard NoteStore.shared.forget(profile: id) else { return false }
            SiteNotifications.shared.forgetProfile(.persistent(id))   // уведомления удалённого профиля не остаются в Центре уведомлений
            guard advance(5) else { return false }
        }
        return app.profiles.purgeRows([id])   // база не приняла — профиль остаётся «удаляется, шаг 5», повтор позже или при запуске
    }
}
