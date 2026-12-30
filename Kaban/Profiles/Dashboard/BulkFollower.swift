import Foundation

/// Ведомый большой пачки: то, что внутри пачки (`ProfilesModel.beginBulk`) перерисовывается вместе с таблицей
/// профилей, а не на каждую рассылку, — окно пульта (боковое меню, счётчики) и таблица раздела «Прокси».
///
/// Таблица профилей внутри пачки рисуется сразу на первую рассылку, дальше — с передышкой (`BulkRefresh`), в конце —
/// итог. Ведомый рисуется в те же моменты: две перерисовки одного окна в одном витке главного цикла сливаются в одну.
/// Если таблице рисовать нечего (рассылка её не касается), ведомый показывает своё сам, не позже чем через
/// `BulkRefresh.every`. Ничего не теряется: всё, что пришло после последнего показа, помечено и будет показано.
@MainActor
final class BulkFollower {
    /// Рассылка пришла, а показа с тех пор не было.
    private(set) var pending = false
    /// Сколько рассылок не привели к показу сразу (для тестов).
    private(set) var held = 0
    /// На какой по счёту перерисовке таблицы ведомый показывался последний раз.
    private var shownAtRedraw = -1
    private var timer: Timer?
    private let show: @MainActor () -> Void

    init(show: @escaping @MainActor () -> Void) { self.show = show }

    /// Рассылка внутри пачки.
    func changed() {
        let table = ProfilesWindow.model.bulk
        // Таблица перерисовывается в этом же витке, а ведомый для этой перерисовки ещё не показывался — вместе с ней.
        if table.rendering, shownAtRedraw != table.redraws { showNow(); return }
        pending = true
        held += 1
        arm()
    }

    /// Таблица профилей перерисовывается сейчас (внутри пачки).
    func withTable() { if pending { showNow() } }

    /// Пачка закончилась: всё придержанное — на экран сразу.
    func ended() {
        timer?.invalidate()
        timer = nil
        if pending { showNow() }
    }

    private func showNow() {
        pending = false
        timer?.invalidate()
        timer = nil
        shownAtRedraw = ProfilesWindow.model.bulk.redraws
        show()
    }

    private func arm() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: BulkRefresh.every, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                guard self.pending else { return }
                // Таблица вот-вот перерисуется сама — показать вместе с ней, а не отдельной перерисовкой окна.
                let table = ProfilesWindow.model.bulk
                if table.depth > 0, table.timer != nil { self.arm(); return }
                self.showNow()
            }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }
}
