import AppKit

/// Когда окно пульта перерисовывается по рассылкам «профили / прокси / окна изменились».
///
/// За `tick` модели пульта (`ControlCenterModel`) заново строится всё содержимое окна вместе с таблицей профилей — на
/// 5000 профилей 65–83 мс главного потока. Поэтому:
/// - окно пульта скрыто — ничего не перерисовывается, ставится отметка «устарело»; при показе окна — одна перерисовка;
/// - идёт большая пачка (`ProfilesModel.beginBulk`: создание профилей, добавление и проверка прокси) — окно
///   перерисовывается вместе с таблицей профилей (`BulkFollower`), а не на каждую рассылку; в конце пачки — итог.
/// - итоги проверки прокси идут друг за другом вне пачки — первый рисуется сразу, следующие копятся `CheckResultBatch.window`
///   и рисуются одной перерисовкой (`CheckResultBatch`).
/// В остальных случаях при видимом окне — перерисовка сразу.
struct PultRefresh {
    /// Данные менялись, пока окно было скрыто.
    var stale = false
    /// Сколько рассылок пришло, пока окно было скрыто (для тестов).
    var skipped = 0
    /// Придержка внутри большой пачки.
    var follower: BulkFollower?
}

@MainActor
extension ControlCenterModel {
    /// Рассылка «данные изменились».
    func storeChanged() {
        if ProfilesModel.pultHidden() { refresh.stale = true; refresh.skipped += 1; return }
        if CheckResultBatch.shared.holds(.window) { return }   // итоги проверки прокси подряд — одной перерисовкой
        if ProfilesWindow.model.bulk.depth > 0 { bulkFollower.changed(); return }
        redrawForData()
    }

    /// Окно пульта показали: если данные менялись, пока оно было скрыто, — одна перерисовка окна и таблицы профилей.
    func refreshIfStale() {
        ProfilesWindow.model.refreshIfStale()
        ProxiesModel.pultShown()   // раздел «Прокси» и строка о прокси над таблицей профилей
        guard refresh.stale, !ProfilesModel.pultHidden() else { return }
        redrawForData()
    }

    /// Придержка перерисовок окна внутри большой пачки.
    var bulkFollower: BulkFollower {
        if let f = refresh.follower { return f }
        let f = BulkFollower { [weak self] in
            guard let self else { return }
            if ProfilesModel.pultHidden() { self.refresh.stale = true } else { self.redrawForData() }
        }
        refresh.follower = f
        return f
    }

    private func redrawForData() {
        refresh.stale = false
        tick += 1
    }
}
