import Foundation

/// Итоги проверки прокси, пришедшие друг за другом, пульт принимает пачкой.
///
/// Каждый итог — рассылка «прокси изменились», а по ней заново строятся окно пульта, таблица профилей, раздел
/// «Прокси» и строка о прокси над таблицей: на 5000 профилей 27–30 мс главного потока на итог. Массовая проверка
/// идёт в скобках большой пачки (`ProfilesModel.beginBulk`), а итоги по одному (профили открываются и проверяют свой
/// прокси, «Проверить» в карточке, смена адреса) шли каждый своей перерисовкой.
///
/// Теперь первый итог рисуется сразу — одиночная проверка видна без задержки. Следующие, пришедшие раньше чем через
/// `window` после конца этой перерисовки, копятся и рисуются одной перерисовкой, когда срок выйдет; после неё срок
/// отсчитывается заново. Срок идёт от конца перерисовки и не короче трёх её длительностей (как у большой пачки):
/// между перерисовками главный поток свободен. Пока есть ненарисованное, таймер взведён: последний итог не остаётся
/// ненарисованным.
///
/// Откладывается только перерисовка пульта. Запись итога в базу, список прокси в памяти, ворота прокси и отметка
/// «строки таблицы устарели» меняются сразу (`ProxyStore.applyCheckResult`, `ProfilesModel.invalidateRows`).
@MainActor
final class CheckResultBatch {
    static let shared = CheckResultBatch()

    /// Что в пульте перерисовывается по итогу проверки.
    enum Part: CaseIterable {
        /// Таблица профилей.
        case table
        /// Окно пульта: боковое меню и счётчики.
        case window
        /// Таблица раздела «Прокси».
        case proxies
        /// Строка о прокси над таблицей профилей.
        case summary
    }

    /// За какой срок собираются итоги, секунды. Человек видит ход проверки без заметной задержки.
    static var window: TimeInterval = 0.15

    /// Какие части ждут перерисовки.
    private(set) var pending = Set<Part>()
    /// Сколько итогов придержано и сколько раз накопленное показано (для тестов).
    private(set) var held = 0, flushes = 0
    /// Номер итога, который рисуется сразу: все части пульта рисуют его в одном витке главного цикла.
    private var shownNow: Int?
    /// До этого времени (от запуска системы) итоги копятся.
    private var until: TimeInterval = 0
    private var timer: Timer?
    /// Растёт при `restart`: отметка «перерисовка кончилась» от прежнего срока новому не указ.
    private var epoch = 0

    /// Часть пульта получила рассылку «прокси изменились». true — это итог проверки, и он придержан: часть будет
    /// перерисована вместе с остальными, когда выйдет срок (`show`). false — перерисовать сейчас.
    func holds(_ part: Part) -> Bool {
        // Не итог проверки (прокси добавили, убрали, поправили) — сразу.
        guard let serial = ProxyStore.postingResult else { return false }
        // Большая пачка придерживает таблицы и окно сама; строку над таблицей профилей она не ведёт — та копит здесь.
        if part != .summary, ProfilesWindow.model.bulk.depth > 0 { return false }
        if serial == shownNow { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if pending.isEmpty, now >= until {
            shownNow = serial
            opened(now)
            return false
        }
        pending.insert(part)
        held += 1
        arm(now)
        return true
    }

    /// Показать накопленное сейчас, не дожидаясь срока.
    func flush() {
        timer?.invalidate()
        timer = nil
        guard !pending.isEmpty else { return }
        let parts = pending
        pending = []
        shownNow = nil
        opened(ProcessInfo.processInfo.systemUptime)
        flushes += 1
        // Все части — в одном витке главного цикла: окно перерисуется один раз.
        for part in Part.allCases where parts.contains(part) { show(part) }
    }

    /// Начать срок заново: накопленное — на экран, следующий итог рисуется сразу (для тестов).
    func restart() {
        flush()
        until = 0
        shownNow = nil
        epoch += 1
    }

    /// Перерисовка начата: срок открыт и будет отсчитан заново от её конца. Таймер с нулевой задержкой срабатывает на
    /// следующем витке главного цикла — когда окно уже перерисовано.
    private func opened(_ started: TimeInterval) {
        until = started + Self.window
        let epoch = epoch
        let done = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.redrawn(started: started, epoch: epoch) }
        }
        RunLoop.main.add(done, forMode: .common)
    }

    private func redrawn(started: TimeInterval, epoch: Int) {
        guard epoch == self.epoch else { return }
        let now = ProcessInfo.processInfo.systemUptime
        until = now + max(Self.window, BulkRefresh.restFactor * (now - started))
        // Итог успел прийти раньше этой отметки — его таймер переводится на новый срок.
        if let t = timer { t.invalidate(); timer = nil; arm(now) }
    }

    /// Обычный путь рассылки для этой части: скрытый пульт ставит отметку «устарело», пачка — придерживает сама.
    private func show(_ part: Part) {
        switch part {
        case .table: ProfilesWindow.model.proxyResultsShown()
        case .window: ControlCenter.model.storeChanged()
        case .proxies: ProxiesWindow.model.proxiesChanged()
        case .summary: ProxyGateSummaryModel.shared.changed()
        }
    }

    private func arm(_ now: TimeInterval) {
        guard timer == nil else { return }
        let t = Timer(timeInterval: max(0.01, until - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)   // и во время прокрутки таблицы
    }
}
