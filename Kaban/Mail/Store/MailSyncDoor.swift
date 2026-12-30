// Почта, хранилище (ML3): вход для синхронизации. Запертый Kaban ничего не показывает, но очередь продолжает тихо
// складывать письма на диск (проект, раздел «Замок») — поэтому у записи из синхронизации свой, явный вход: он замок
// не спрашивает. Всё, что идёт на экран, ходит обычными функциями `MailIndex` и `MailBodies` — они при запертом
// Kaban бросают `MailError(.locked)`. Ящики и пароли для очереди — `MailBoxStore.syncBoxes`, `syncPassword`, `syncSetStatus`.
import Foundation

/// Запись писем из синхронизации: указатели и тела одним местом.
/// Заполняет: ML3. Вызывает: только ML4 (`MailSync`, `MailScheduler`). Экран сюда не ходит.
struct MailSyncDoor: Sendable {
    let index: MailIndex
    let bodies: MailBodies

    init(index: MailIndex, bodies: MailBodies) { (self.index, self.bodies) = (index, bodies) }

    /// «Закладка» папки; `nil` — папку ещё не читали или кэш пересоздан: читать с начала.
    func cursor(box: UUID, folder: MailFolder) async throws -> MailFolderCursor? {
        try await index.syncCursor(box: box, folder: folder)
    }

    /// Записать «закладку». Сменилось поколение папки (UIDVALIDITY) — кэш папки сброшен: указатели и тела прежних
    /// поколений стёрты, местные отметки этих писем пропали вместе с ними. Возвращает «поколение сменилось».
    @discardableResult
    func saveCursor(_ cursor: MailFolderCursor) async throws -> Bool {
        let changed = try await index.syncSaveCursor(cursor)
        await bodies.syncDropFolder(box: cursor.box, folder: cursor.folder, keeping: cursor.uidValidity)
        return changed
    }

    /// Записать заголовки пачкой, одной операцией. Повторная запись письма местные отметки не трогает.
    func save(_ headers: [MailHeader]) async throws {
        try await index.syncSave(headers)
    }

    /// Номера писем папки, которые уже есть в кэше.
    func knownUIDs(box: UUID, folder: MailFolder, uidValidity: UInt32) async throws -> Set<UInt32> {
        try await index.syncUIDs(box: box, folder: folder, uidValidity: uidValidity)
    }

    func header(_ key: MailMessageKey) async throws -> MailHeader? {
        try await index.syncHeader(key)
    }

    /// Записать тело письма как пришло. Сначала заголовок (`save`), потом тело.
    func saveBody(_ data: Data, for key: MailMessageKey) async throws {
        try await bodies.syncWrite(data, for: key)
    }

    func hasBody(_ key: MailMessageKey) async -> Bool {
        await bodies.syncHas(key)
    }

    /// Письма пропали с сервера: убрать указатели и тела.
    func remove(_ keys: [MailMessageKey]) async throws {
        try await index.syncDelete(keys)
        await bodies.syncDelete(keys)
    }
}
