import Foundation

// Почта: договор между экраном (ML5) и «двигателем» — синхронизацией, очередью и проверкой ящика (ML4).
// Экран не трогает сеть и не зовёт входы `sync…` хранилища: всё, что требует сервера, он просит здесь.

/// Шаг проверки ящика — строки с галочками в панели добавления.
enum MailCheckStep: String, CaseIterable, Sendable, Codable {
    case server, encryption, login, folders, messages
}

/// Ход проверки: шаг начат (`error == nil`, `done == false`), пройден (`done == true`) или отказал (`error`).
struct MailCheckProgress: Sendable {
    var step: MailCheckStep
    var done: Bool
    var error: MailError?
}

/// Что известно о сервере по адресу ящика — из встроенной таблицы, без сети.
struct MailServerGuess: Sendable, Equatable {
    var service: MailService
    var host: String
    var port: Int
    /// false — сервис пока не поддержан (Outlook): экран пишет «появится позже» и не даёт добавить.
    var supported: Bool
    /// Нужен пароль приложения (Gmail, Яндекс) — экран раскрывает встроенную инструкцию.
    var needsAppPassword: Bool
}

/// Строка массового добавления после разбора. Пароль — только в `MailSecret`.
struct MailBulkLine: Sendable, Identifiable {
    var id: Int { line }
    /// Номер строки во вставленном тексте, с единицы.
    var line: Int
    var address: String
    var password: MailSecret
    var host: String?
    var port: Int?
    var profileName: String?
    /// Что не так со строкой словами для человека; nil — строка годится.
    var problem: String?
}

/// Чем занята очередь — для строки состояния раздела.
struct MailEngineActivity: Sendable, Equatable {
    var running: Int
    var waiting: Int
    var lastRound: Date?
}

/// Двигатель почты. Заполняет: ML4 (`Mail/Sync`). Читает: ML5 (`Mail/UI`).
@MainActor
protocol MailEngine: AnyObject {
    /// Сервер по адресу из встроенной таблицы; nil — сервис незнаком (экран предложит ручной ввод).
    func guess(address: String) -> MailServerGuess?
    /// Проверка ящика по шагам. Ничего не сохраняет. Возвращает nil, если все шаги пройдены.
    func check(_ box: MailBox, password: MailSecret, progress: @escaping @MainActor (MailCheckProgress) -> Void) async -> MailError?
    /// Подсказка «как исправить» для причины отказа — человеческими словами, уже переведённая.
    func hint(for error: MailError, box: MailBox?) -> String
    /// Разбор вставленного списка ящиков. Текст нигде не сохраняется.
    func parseBulk(_ text: String) -> [MailBulkLine]
    /// Проверить ящики сейчас, без очереди. Пустой список — все.
    func syncNow(_ boxes: [UUID])
    /// «Жду код»: держать постоянное ожидание письма у ящика 10 минут.
    func waitForCode(_ box: UUID)
    /// Тело письма: с диска, а если его нет — скачать (через прокси профиля ящика) и сохранить.
    func body(_ key: MailMessageKey) async throws -> Data
    /// Период обхода в минутах; 0 — только вручную.
    var roundMinutes: Int { get set }
    var activity: MailEngineActivity { get }
    /// Запуск и остановка очереди (при старте программы и выходе).
    func start()
    func stop()
}

extension Notification.Name {
    /// Двигатель положил новые письма или сменил состояние ящиков: экрану пора перечитать страницу.
    static let kabanMailChanged = Notification.Name("kabanMailChanged")
}

/// Точка, где экран берёт двигатель. До подключения настоящего (ML4) — пустой.
@MainActor
enum MailEngineHub {
    static var shared: any MailEngine = MailEngineIdle()
}

/// Пустой двигатель: ничего не делает и в сеть не ходит.
@MainActor
final class MailEngineIdle: MailEngine {
    func guess(address: String) -> MailServerGuess? { nil }
    func check(_ box: MailBox, password: MailSecret, progress: @escaping @MainActor (MailCheckProgress) -> Void) async -> MailError? {
        MailError(.other)
    }
    func hint(for error: MailError, box: MailBox?) -> String { "" }
    func parseBulk(_ text: String) -> [MailBulkLine] { [] }
    func syncNow(_ boxes: [UUID]) {}
    func waitForCode(_ box: UUID) {}
    func body(_ key: MailMessageKey) async throws -> Data { throw MailError(.other) }
    var roundMinutes = 10
    var activity: MailEngineActivity { MailEngineActivity(running: 0, waiting: 0, lastRound: nil) }
    func start() {}
    func stop() {}
}
