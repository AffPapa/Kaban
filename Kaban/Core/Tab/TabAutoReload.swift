import AppKit

/// «Обновлять каждые…» в меню вкладки (`TabMenu`): вкладка сама перезагружает страницу раз в 1, 5, 15 или 30 минут —
/// кабинет со статистикой, очередь заявок, сайт с коротким сроком входа. Ничего не сравнивается и никуда не пишется:
/// настройка живёт, пока открыта вкладка.
@MainActor
enum TabAutoReload {
    static let choices = [1, 5, 15, 30]
    /// При «экономии трафика» — не чаще, чем раз в столько минут: каждая перезагрузка идёт через прокси.
    static let saverFloor = 15
    /// Включена ли у профиля «экономия трафика». В проверках подменяется.
    static var saverOn: (ProfileRef) -> Bool = { TrafficSaver.shared.isOn($0) }

    /// Допуск таймера с шагом `minutes`: Mac может позвать его позже на столько секунд.
    nonisolated static func tolerance(_ minutes: Int) -> Double { Double(minutes) * 6 }

    /// Пора ли обновлять: с прошлого обновления прошло `passed` секунд, срок — `every` минут, шаг таймера — `step` минут.
    /// Прошлый вызов таймера мог опоздать на весь допуск, а этот прийти вовремя — между ними меньше срока ровно на допуск.
    /// Без этой поправки исправная страница пропускала целый срок.
    nonisolated static func isDue(passed: TimeInterval, every: Int, step: Int) -> Bool {
        passed >= Double(every) * 60 - tolerance(step) - 5
    }

    static func title(_ minutes: Int) -> String {
        minutes == 1 ? String(localized: "Каждую минуту") : String(localized: "Каждые \(minutes) минут")
    }

    /// Почему вкладка с включённым сроком не обновляется: страница — ответ на отправку формы.
    static var heldHint: String { String(localized: "Страница получена отправкой формы — сама не обновляется") }

    /// Подменю для меню вкладки.
    static func menuItem(for tab: BrowserTab) -> NSMenuItem {
        let sub = NSMenu()
        if tab.reloadMinutes != nil, tab.reloadHeldByForm {
            let note = NSMenuItem(title: heldHint, action: nil, keyEquivalent: "")
            note.isEnabled = false
            sub.addItem(note)
            sub.addItem(.separator())
        }
        for m in choices {
            let it = ClosureMenuItem(plain: title(m)) { [weak tab] in tab?.setAutoReload(m) }
            it.state = tab.reloadMinutes == m ? .on : .off
            sub.addItem(it)
        }
        sub.addItem(.separator())
        let off = ClosureMenuItem(plain: String(localized: "Не обновлять")) { [weak tab] in tab?.setAutoReload(nil) }
        off.state = tab.reloadMinutes == nil ? .on : .off
        sub.addItem(off)
        return .parent(String(localized: "Обновлять каждые…"), sub)
    }
}

extension BrowserTab {
    /// Отметка в названии вкладки: страница обновляется сама. На странице-ответе на форму отметка гаснет: её не обновляем.
    var reloadMark: String { reloadMinutes == nil || reloadHeldByForm ? "" : "↻ " }

    /// Строка подсказки вкладки: как часто обновляется или почему не обновляется.
    var reloadHint: String? {
        guard let every = effectiveReloadMinutes else { return nil }
        return reloadHeldByForm ? TabAutoReload.heldHint : String(localized: "Обновляется сама: \(TabAutoReload.title(every).lowercased())")
    }

    /// Как часто вкладка обновляется на деле: при «экономии трафика» — не чаще четверти часа.
    var effectiveReloadMinutes: Int? {
        reloadMinutes.map { TabAutoReload.saverOn(ref) ? max($0, TabAutoReload.saverFloor) : $0 }
    }

    /// Включить, поменять срок или выключить (nil). Отсчёт начинается заново.
    func setAutoReload(_ minutes: Int?) {
        reloadTimer?.invalidate()
        reloadTimer = nil
        reloadMinutes = minutes
        lastAutoReload = clock()
        if let minutes {
            // Таймер идёт с выбранным шагом; срок с учётом «экономии трафика» сверяется на каждом шаге — её могут включить позже.
            let t = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }   // закрытая вкладка таймер остановила сама (`close`)
                    Task { await self.autoReloadTick() }
                }
            }
            t.tolerance = TabAutoReload.tolerance(minutes)
            reloadTimer = t
            if let real = effectiveReloadMinutes, real != minutes, let wc = owner as? BrowserWindowController {
                Toast.show("Включена экономия трафика — страница обновляется раз в \(real) минут", in: wc.window)
            }
        }
        notifyOwner()
    }

    /// Шаг отсчёта. true — страница перезагружена. Не трогаем: спящую вкладку, вкладку за воротами прокси, страницу,
    /// которая грузится или ждёт ответа на вопрос, страницу с набранным текстом и страницу-ответ на отправку формы
    /// (перезагрузка отправила бы форму ещё раз). Второй рубеж — в `decidePolicyFor`: переход «повторная отправка»,
    /// начатый отсюда, отменяется.
    @discardableResult
    func autoReloadTick() async -> Bool {
        guard let every = effectiveReloadMinutes, !isClosed, !isHibernated, context.gate == nil, !isLoading, questions.isEmpty,
              webViewIfLoaded != nil, !reloadHeldByForm else { return false }
        guard TabAutoReload.isDue(passed: clock().timeIntervalSince(lastAutoReload), every: every, step: reloadMinutes ?? every) else { return false }
        if canHoldText, await hasUnsentText() { return false }
        guard reloadMinutes != nil, !isClosed, !isHibernated else { return false }   // пока спрашивали страницу, вкладку могли закрыть
        lastAutoReload = clock()
        autoReloadCount += 1
        autoReloadStarted = Date()
        reload()
        return true
    }
}
