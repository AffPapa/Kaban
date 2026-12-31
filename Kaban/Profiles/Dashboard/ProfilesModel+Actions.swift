// Действия раздела «Профили»: открыть, закрыть, разложить окна, группа, удаление, выделение.
import AppKit
import SwiftUI

extension ProfilesModel {
    // MARK: Окна профилей

    /// Открыть профили. У тех, что ещё не были открыты, до загрузки первой страницы в строке крутится «Запускается…».
    /// Профили сверх запаса хранилищ WebKit с запуска программы не открываются (за запасом у всех профилей разом
    /// перестают сохраняться загрузки) — о них плашка «Не откроются: N · Показать», как у рабочего набора.
    func open(_ ids: [UUID]) {
        let skipped = WorkSet.plan(ids).overBudget
        let skip = Set(skipped)
        let ids = skip.isEmpty ? ids : ids.filter { !skip.contains($0) }
        defer { if !skipped.isEmpty { WorkSet.notifySkipped(skipped) } }
        let already = openIDs
        let now = Date()
        for id in ids where !already.contains(id) && BrowserApp.shared.workingProfile(id) != nil { launching.insert(id); launchStarted[id] = now }
        ids.forEach { BrowserApp.shared.windows.open(urls: [], in: .persistent($0)) }
        updateLaunching()
    }

    /// Больше стольких новых окон за раз — сначала вопрос (после ⌘A это были бы сотни окон).
    static let manyWindowsThreshold = 10

    /// Вопрос «Открыть N окон?». Подменяется в тестах.
    static var confirmManyWindows: @MainActor (Int) -> Bool = { n in
        let a = NSAlert()
        a.messageText = String(localized: "Открыть окон: \(n)?")
        a.informativeText = String(localized: "Каждый профиль откроется в своём окне — это займёт память и время.")
        a.addButton(withTitle: String(localized: "Открыть"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Открыть выбранные профили; если новых окон больше `manyWindowsThreshold` — сначала спросить.
    /// Уже открытые профили в счёт не идут: их окна просто выходят вперёд.
    @discardableResult
    func openAsking(_ ids: [UUID]) -> Bool {
        let already = openIDs
        let fresh = Set(ids).subtracting(already).count
        if fresh > Self.manyWindowsThreshold, !Self.confirmManyWindows(fresh) { return false }
        open(ids)
        return true
    }

    /// Снять «Открывается…»: первая страница загрузилась, окно закрыли или ждём слишком долго.
    func updateLaunching() {
        guard !launching.isEmpty else { stopLaunchTimer(); return }
        let wcs = BrowserApp.shared.windows.controllers
        let now = Date()
        let done = launching.filter { id in
            let started = launchStarted[id] ?? now
            if now.timeIntervalSince(started) > Self.launchTimeout { return true }
            guard let wc = wcs.last(where: { $0.ref.profileID == id }) else {
                return now.timeIntervalSince(started) > 1   // окно не появилось (или его уже закрыли)
            }
            return !(wc.selectedTab?.isLoading ?? false)
        }
        if !done.isEmpty {
            launching.subtract(done)
            done.forEach { launchStarted[$0] = nil }
        }
        if launching.isEmpty { stopLaunchTimer() } else { startLaunchTimer() }
    }

    private func startLaunchTimer() {
        guard launchTimer == nil else { return }
        launchTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLaunching() }
        }
    }

    private func stopLaunchTimer() { launchTimer?.invalidate(); launchTimer = nil }

    /// Открыть профиль или вывести вперёд его окно.
    func goToWindow(_ id: UUID) {
        let app = BrowserApp.shared
        if let wc = app.windows.controllers.reversed().first(where: { $0.ref.profileID == id }) {
            wc.showWindow(nil)
            wc.window?.makeKeyAndOrderFront(nil)
            AppFocus.activate()
        } else {
            open([id])
        }
    }

    /// «Открыть выделенные и разложить» из меню строки и полосы массовых действий — рабочий набор (`WorkSet`):
    /// окна сеткой по экрану, не больше запаса профилей с запуска, вопрос при большом числе окон. Архив не открывается.
    @discardableResult
    func openAndTile(_ ids: [UUID]) -> WorkSet.Plan? {
        guard section != .archived else { return nil }
        return WorkSet.openAndTile(ids)
    }

    /// ■ и «Закрыть окна»: с «Вернуть», а если набран текст — с вопросом (`ProfileCloseGuard`).
    func closeWindows(_ ids: [UUID]) { ProfileCloseGuard.close(ids) }

    /// Открыть тест утечек в окне профиля.
    func leakTest(_ id: UUID) {
        guard let url = URL(string: "kaban://leaktest") else { return }
        BrowserApp.shared.windows.open(urls: [url], in: .persistent(id))
    }

    // MARK: Правки профилей (общие для строки, полосы массовых действий и карточки)
    // Каждая правка идёт через `bulkEdit`: сделано сразу, внизу «… · Вернуть», то же по ⌘Z (см. `ProfileBulkUndo.swift`).

    func setGroup(_ ids: [UUID], _ group: UUID?) {
        bulkEdit(ids, fields: .group, actionName: String(localized: "смену группы"),
                 message: { String(localized: "Группа изменена у профилей: \($0)") }) {
            BrowserApp.shared.profiles.setGroup(ids, group)
        }
    }

    /// Добавить тег профилям: одна транзакция и одна рассылка на всю пачку.
    func addTag(_ ids: [UUID], _ tag: String) {
        let name = tag.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !ids.isEmpty else { return }
        bulkEdit(ids, fields: .tags, actionName: String(localized: "добавление тега"),
                 message: { String(localized: "Тег «\(name)» добавлен профилям: \($0)") }) {
            BrowserApp.shared.profiles.addTagsMany(ids, [name])
        }
    }

    /// Снять тег с профилей пачкой: один запрос и одна рассылка (см. `ProfileStore.removeTagMany`).
    func removeTagBatch(_ ids: [UUID], _ tag: String) {
        bulkEdit(ids, fields: .tags, actionName: String(localized: "снятие тега"),
                 message: { String(localized: "Тег «\(tag)» снят с профилей: \($0)") }) {
            BrowserApp.shared.profiles.removeTagMany(ids, tag)
        }
    }

    /// Поставить статус (пустая строка — без статуса).
    func setStatus(_ ids: [UUID], _ status: String) {
        bulkEdit(ids, fields: .status, actionName: String(localized: "смену этапа"),
                 message: { String(localized: "Этап изменён у профилей: \($0)") }) {
            BrowserApp.shared.profiles.setStatus(ids, status)
        }
    }

    /// Меню статуса из ячейки: если строка выделена вместе с другими — для всех выделенных.
    func statusMenu(for row: ProfileRow) {
        let ids = selection.contains(row.id) ? selectedVisible : [row.id]
        ProfileStatusMenu.popUp(current: row.profile.status, model: self, ids: ids)
    }

    /// Закрепить наверху таблицы или открепить.
    func setPinned(_ ids: [UUID], _ on: Bool) {
        bulkEdit(ids, fields: .pinned, actionName: on ? String(localized: "закрепление") : String(localized: "открепление"),
                 message: { on ? String(localized: "Закреплено профилей: \($0)") : String(localized: "Откреплено профилей: \($0)") }) {
            BrowserApp.shared.profiles.setPinned(ids, on)
        }
    }

    /// Подтверждение на всю выборку, когда прямой выход затронет открытые или ждущие прокси профили.
    /// Кнопка по умолчанию — «Отмена». В тестах окно не показывается (ответ «нет»), вопрос подменяется.
    static var confirmDirect: @MainActor (Int) -> Bool = { count in
        guard NSClassFromString("XCTestCase") == nil else { return false }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "Разрешить выход в сеть без прокси?")
        a.informativeText = String(localized: "Открытых или ожидающих прокси профилей: \(count). Без прокси сайты увидят настоящий IP-адрес этого Mac. Изменение коснётся всех выбранных профилей.")
        a.addButton(withTitle: String(localized: "Отмена"))
        a.addButton(withTitle: String(localized: "Без прокси"))
        return a.runModal() == .alertSecondButtonReturn
    }

    static func confirmDirectIfNeeded(_ ids: [UUID], open: Set<UUID>, profile: (UUID) -> Profile?) -> Bool {
        let count = Set(ids).filter { id in
            guard let p = profile(id) else { return false }
            return p.proxyID == nil ? p.netMode != .direct : open.contains(id)
        }.count
        return count == 0 || confirmDirect(count)
    }

    /// Назначить прокси (или убрать) и пересоздать вкладки открытых профилей. Прокси, который после этого стоит
    /// у нескольких профилей, — с предупреждением «общий адрес может связать аккаунты · Взять свободный» (`ProxyShare`).
    func setProxy(_ ids: [UUID], _ proxyID: UUID?) {
        if proxyID == nil {
            let store = BrowserApp.shared.profiles
            guard Self.confirmDirectIfNeeded(ids, open: ProxyDeal.openNow(), profile: { store.profile($0) }) else { return }
        }
        let changed = setProxies(ids.map { ($0, proxyID) }, allowDirect: proxyID == nil)
        ProxyShare.noteAssigned(changed, proxyID: proxyID, model: self)
    }

    /// Назначить каждому профилю свой прокси одной пачкой: одна запись в базу, одно уведомление,
    /// по одному перезапуску на профиль, у которого прокси действительно сменился. Возвращает такие профили.
    @discardableResult
    func setProxies(_ pairs: [(profile: UUID, proxy: UUID?)], undoSkipsOpen: Bool = false, allowDirect: Bool = false) -> [UUID] {
        let app = BrowserApp.shared
        var target: [UUID: UUID?] = [:]
        var order: [UUID] = []
        for pair in pairs {
            guard let p = app.profiles.profile(pair.profile),
                  p.proxyID != pair.proxy || (allowDirect && pair.proxy == nil && p.netMode != .direct) else { continue }
            if target.updateValue(pair.proxy, forKey: pair.profile) == nil { order.append(pair.profile) }
        }
        guard !order.isEmpty else { return [] }
        // «Вернуть» возвращает прокси вместе с режимом сети и устройством, которые под него подстроились.
        let removed = order.allSatisfy { (target[$0] ?? nil) == nil }
        // База могла запись не принять: окна перезапускаются, а раздача считается сделанной только у тех, у кого
        // прокси действительно сменился.
        let changed = bulkEdit(order, fields: .proxy, actionName: String(localized: "смену прокси"),
                 message: { removed ? String(localized: "Прокси убран у профилей: \($0)") : String(localized: "Прокси изменён у профилей: \($0)") },
                 undoSkipsOpen: undoSkipsOpen) {
            app.profiles.update(ids: order) { p in
                let pid = target[p.id] ?? nil
                p.proxyID = pid
                if pid == nil { p.netMode = .direct }   // «Без прокси» выбрал сам человек — прямой выход разрешён
                let px = app.proxies.proxy(pid)
                FingerprintGenerator.autoFit(&p, proxy: px)
            }
        }
        for id in changed { app.reapplyProfile(id) }
        // Непроверенный прокси: проверить и подстроить пояс после проверки (как в карточке и при создании) — по разу на прокси.
        var unchecked: [UUID: [UUID]] = [:]
        for id in changed {
            if let pid = target[id] ?? nil, app.proxies.proxy(pid)?.lastStatus != "ok" { unchecked[pid, default: []].append(id) }
        }
        if !unchecked.isEmpty { Task { await ProxyFitQueue.run(unchecked) } }   // не больше пяти проверок сразу
        return changed
    }

    /// Раздать выбранным профилям прокси из списка (лист раздела «Прокси»).
    func assignProxies(_ ids: [UUID]) { ProxyAssignSheet.show(profileIDs: ids) }

    /// В архив — «В архиве: N · Вернуть» и ⌘Z. Окна профилей закрываются, вкладки ждут следующего открытия профиля.
    /// Вопрос один: в закрываемом окне набран и не отправлен текст (тот же, что у «Закрыть окна», `ProfileCloseGuard`).
    /// «Отмена» — в архив не уходит никто из выбранных.
    func archive(_ ids: [UUID]) {
        let store = BrowserApp.shared.profiles
        let asked = ids.filter { store.profile($0).map { $0.state == .active } ?? false }
        guard !asked.isEmpty else { return }
        ProfileCloseGuard.ask(asked) { [weak self] in self?.archiveNow(asked) }
    }

    private func archiveNow(_ ids: [UUID]) {
        let store = BrowserApp.shared.profiles
        // Пока страницы отвечали на вопрос о тексте, профиль могли убрать другим путём.
        let asked = ids.filter { store.profile($0).map { $0.state == .active } ?? false }
        guard !asked.isEmpty else { return }
        let hadWindows = Set(asked).intersection(openIDs)
        asked.forEach { BrowserApp.shared.retire($0, reason: BrowserApp.archivedReason, keepsTabs: true) }
        store.archive(asked)
        // База запись не приняла — профиль остался рабочим: его окна, закрытые зря, возвращаются со своими вкладками.
        for id in asked where hadWindows.contains(id) && store.profile(id)?.state == .active {
            BrowserApp.shared.windows.open(urls: [], in: .persistent(id))
        }
        // База могла не принять запись: «В архиве: N» — только о тех, кто действительно там (о сбое скажет своя плашка).
        let ids = asked.filter { store.profile($0)?.state == .archived }
        guard !ids.isEmpty else { return }
        selection.subtract(ids)
        let text = ids.count == 1 ? String(localized: "«\(store.profile(ids[0])?.name ?? "")» — в архиве") : String(localized: "В архиве: \(ids.count)")
        UndoCenter.offer(text, actionName: String(localized: "перенос в архив")) { [weak self] in
            // Профиль за это время могли удалить из архива навсегда — возвращаем только то, что ещё в архиве.
            let back = ids.filter { store.profile($0)?.state == .archived }
            guard !back.isEmpty else { return }
            store.unarchive(back)
            self?.reveal(back)
        }
    }

    /// Из архива — тоже с «Вернуть»: профили уходят обратно в архив.
    func unarchive(_ ids: [UUID]) {
        bulkEdit(ids, fields: .state, actionName: String(localized: "возврат из архива"),
                 message: { String(localized: "Возвращено из архива: \($0)") }) {
            BrowserApp.shared.profiles.unarchive(ids)
        }
        selection.subtract(ids)
    }

    /// Клавиша ⌫ в таблице: в архив (с «Вернуть»), а в самом архиве — удалить навсегда (с вопросом).
    /// Работа клавишами после этого не обрывается: выделяется строка, вставшая на место убранных (см. `neighbour`),
    /// — следующее ⌫ или ↓ продолжает с того же места списка, а не с его начала.
    func deleteKey() {
        let ids = selectedVisible
        guard !ids.isEmpty else { return }
        let next = neighbour(of: ids)
        if section == .archived { delete(ids) } else { archive(ids) }
        // Отказались от «Удалить навсегда» — выделение осталось прежним, трогать его незачем.
        // Смотрим на видимое выделение: выделенный, но скрытый поиском профиль работе клавишами не мешает.
        if let next, selectedVisible.isEmpty, visibleIDs.contains(next) { selection = [next] }
    }

    /// Набор букв в таблице: выделить первый по порядку строк профиль, чьё название начинается с набранного
    /// (регистр не важен, «ё» = «е»). nil — такого нет, выделение не меняется.
    @discardableResult
    func typeSelect(_ typed: String) -> UUID? {
        let start = ProfileSearch.fold(typed)
        guard !start.isEmpty, let hit = rows.first(where: { ProfileSearch.fold($0.name).hasPrefix(start) }) else { return nil }
        if selection != [hit.id] { selection = [hit.id] }
        return hit.id
    }

    /// Строка, которая встанет на место убираемых: первая ниже последней из них, а если ниже ничего нет — ближайшая выше.
    func neighbour(of ids: [UUID]) -> UUID? {
        let gone = Set(ids)
        let order = rows.map(\.id)
        guard let last = order.lastIndex(where: gone.contains) else { return nil }
        // Ниже ничего нет — ближайшая остающаяся выше последней убранной (между убранными тоже), а не выше первой.
        return order[(last + 1)...].first { !gone.contains($0) } ?? order[..<last].last { !gone.contains($0) }
    }

    /// Синхронизировать окна выбранных профилей: открыть недостающие окна, разложить сеткой и запустить
    /// синхронизатор сразу, без вопроса (главное — первое рабочее окно; сменить — на плавающей панели).
    func sync(_ ids: [UUID]) {
        let app = BrowserApp.shared
        let ids = ids.filter { app.workingProfile($0) != nil }
        guard ids.count >= 2 else {
            let open = openIDs
            for id in ids where !open.contains(id) { app.windows.openWindow(profile: .persistent(id), urls: []) }
            ControlCenter.show(.sync)
            return
        }
        // Окон открывается не больше, чем позволяет запас WebKit; много — сначала вопрос (как «Открыть все и разложить»).
        let plan = WorkSet.plan(ids)
        guard plan.arranged.count >= 2 else { return WorkSet.notifySkipped(plan.overBudget) }
        if plan.open.count > WorkSet.askAbove, !WorkSet.confirm(plan.open.count, plan.overBudget.count) { return }
        if !plan.overBudget.isEmpty { WorkSet.notifySkipped(plan.overBudget) }
        func window(_ id: UUID) -> BrowserWindowController {
            app.windows.controllers.last(where: { $0.ref.profileID == id }) ?? app.windows.openWindow(profile: .persistent(id), urls: [])
        }
        guard plan.open.count > WorkSet.askAbove else { return SyncSetup.startNow(plan.arranged.map(window)) }
        // Большой набор — по одному окну с передышкой, чтобы пульт отвечал. Запуск один: новый отменяет прежний,
        // «Закрыть все окна профилей» останавливает его (`stopSyncOpening`).
        Self.stopSyncOpening()
        Self.syncOpening = Task { @MainActor in
            for id in plan.open {
                guard !Task.isCancelled, KabanLock.shared.isOpen else { return }
                if app.workingProfile(id) != nil { _ = window(id) }
                do { try await Task.sleep(for: WorkSet.pace) } catch { return }
            }
            guard !Task.isCancelled else { return }
            Self.syncOpening = nil
            SyncSetup.startNow(plan.arranged.compactMap { id in app.windows.controllers.last { $0.ref.profileID == id } })
        }
    }

    /// Идущее открытие окон для синхронизации большого набора.
    private(set) static var syncOpening: Task<Void, Never>?

    /// Остановить открытие окон для синхронизации: дальше ни новых окон, ни запуска синхронизатора.
    static func stopSyncOpening() {
        syncOpening?.cancel()
        syncOpening = nil
    }

    // MARK: Создание

    /// «+» и ⌘N: сразу создать «Профиль N» (по шаблону по умолчанию или как последний созданный) в текущей группе,
    /// теге или этапе, выделить, открыть карточку и поставить курсор в название прямо в строке таблицы.
    @discardableResult
    func quickCreate() -> Profile? {
        resolvePending()
        var sectionTags: [String] = []
        switch section {
        case .tag(let t): sectionTags = [t]
        case .running, .archived: section = .all
        default: break
        }
        guard let p = ProfileCreator.quickProfileSaved(groupID: currentGroup, sectionTags: sectionTags) else { return nil }   // база не приняла — профиля нет
        // В разделе этапа новый профиль — сразу на этом этапе, иначе его строки в таблице не было бы.
        if case .stage(let s) = section, let t = ProfileStages.book.stage(id: s)?.title { BrowserApp.shared.profiles.setStatus([p.id], t) }
        query = ""
        if quickFilter.isActive, !visibleIDs.contains(p.id) { quickFilter = ProfileQuickFilter() }
        selection = [p.id]
        inspectorShown = true
        revealRow = p.id   // строка могла встать за краем таблицы: без прокрутки поля названия не появится
        ProfileRename.shared.id = p.id
        return p
    }

    /// «Удалить»: обычные профили — в архив без вопроса (с «Вернуть»); из архива — навсегда, после вопроса
    /// (куки, входы, история и секреты не возвращаются).
    func delete(_ ids: [UUID]) {
        let store = BrowserApp.shared.profiles
        let archived = ids.filter { store.profile($0)?.state == .archived }
        let active = ids.filter { store.profile($0)?.state == .active }
        if !active.isEmpty { archive(active) }
        guard !archived.isEmpty, Self.confirmPermanentDelete(archived.compactMap { store.profile($0)?.name }) else { return }
        guard NotesFarewell.settle(archived) else { return }   // у профиля есть заметки: удалить с ним или оставить общими
        let left = Set(store.active.map(\.id))
        if left.isEmpty { store.create(name: String(localized: "Личный")) }
        archived.forEach { ProfileDeletion.start($0) }
        selection.subtract(archived)
    }

    /// Вопрос «Удалить навсегда?» — только для архива. Подменяется в тестах.
    static var confirmPermanentDelete: @MainActor ([String]) -> Bool = { names in
        let a = NSAlert()
        a.messageText = names.count == 1 ? String(localized: "Удалить профиль «\(names.first ?? "")» навсегда?") : String(localized: "Удалить профили навсегда: \(names.count)?")
        a.informativeText = String(localized: "Будут удалены куки, входы на сайты, история, закладки и пароли профиля. Это нельзя отменить.")
        a.alertStyle = .warning
        let del = a.addButton(withTitle: String(localized: "Удалить"))
        a.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\u{1b}"
        // Удаление без возврата: кнопки по умолчанию нет — Ввод (особенно после ⌫) ничего не удаляет, Esc — отмена.
        del.hasDestructiveAction = true
        del.keyEquivalent = ""
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: Перетаскивание профилей на группу или тег в боковом меню

    static let dragPrefix = "kaban-profiles:"

    static func draggedIDs(_ items: [String]) -> [UUID] {
        items.flatMap { s -> [UUID] in
            guard s.hasPrefix(dragPrefix) else { return [] }
            return s.dropFirst(dragPrefix.count).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        }
    }

    /// Бросили профили на пункт бокового меню. `true` — приняли.
    @discardableResult
    func drop(_ items: [String], on target: Section) -> Bool {
        let ids = Self.draggedIDs(items)
        guard !ids.isEmpty else { return false }
        switch target {
        case .group(let g): setGroup(ids, g)
        case .tag(let t): addTag(ids, t)
        case .archived: archive(ids)
        case .stage(let s): if let t = ProfileStages.book.stage(id: s)?.title { setStatus(ids, t) }
        case .all, .running: return false
        }
        return true
    }
}
