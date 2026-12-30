// Почта, хранилище (ML3): срок хранения 30 дней и уборка. Запускается функцией `run`; расписание — у очереди (ML4).
import Foundation

/// Что убрано за один проход.
struct MailRetentionReport: Sendable, Hashable {
    /// Указателей писем старше срока.
    var oldHeaders = 0
    /// Указателей ящиков, которых больше нет в списке.
    var strayHeaders = 0
    /// Папок ящиков, которых больше нет в списке.
    var strayFolders = 0
    /// Файлов тел без указателя и брошенных временных файлов.
    var files = 0
}

/// Уборка почты. Замок не спрашивает: она ничего не показывает и работает и при запертом Kaban, как синхронизация.
/// 1. Указатели писем старше `MailRules.historyDays` стираются; их тела уходят пунктом 3.
/// 2. Если передан список живых ящиков: указатели, «закладки» и папки ящиков не из списка стираются («хвосты» удаления).
/// 3. Тела без указателя стираются — кроме записанных только что (`grace`): синхронизация могла положить тело
///    и ещё не успеть записать указатель. Недописанные временные файлы — так же.
/// Указатель без тела — обычное дело (тело грузится при открытии письма), это не мусор.
/// Заполняет: ML3. Вызывает: ML4 (после прохода или раз в сутки), ML5 («Очистить сейчас»).
struct MailRetention: Sendable {
    let index: MailIndex
    let bodies: MailBodies
    /// Файлы моложе этого не трогаем, секунд.
    var grace: TimeInterval = 3600

    init(index: MailIndex, bodies: MailBodies) { (self.index, self.bodies) = (index, bodies) }

    /// - Parameter knownBoxes: номера живых ящиков (`MailBoxStore.syncKnownBoxes()`); `nil` — «хвосты» чужих ящиков не искать.
    @discardableResult
    func run(now: Date = Date(), knownBoxes: Set<UUID>? = nil) async -> MailRetentionReport {
        var report = MailRetentionReport()
        let edge = now.addingTimeInterval(-Double(MailRules.historyDays) * 86400)
        report.oldHeaders = (try? await index.syncDropOlder(than: edge)) ?? 0
        if let knownBoxes { report.strayHeaders = (try? await index.syncDropBoxes(except: knownBoxes)) ?? 0 }
        for box in await bodies.syncBoxFolders() {
            if let knownBoxes, !knownBoxes.contains(box) {
                await bodies.syncDropBox(box)
                report.strayFolders += 1
                continue
            }
            // Список указателей не прочитался — тела не трогаем: лучше лишний файл, чем стёртое письмо.
            guard let alive = try? await index.syncBodyNames(box: box) else { continue }
            for file in await bodies.syncFiles(box: box) where !alive.contains(file.name) && now.timeIntervalSince(file.modified) > grace {
                let name = file.name.split(separator: "/").last.map(String.init) ?? ""
                guard name.hasSuffix(".eml") || name.hasPrefix(".tmp-") else { continue }
                await bodies.syncRemove(box: box, name: file.name)
                report.files += 1
            }
        }
        return report
    }
}
