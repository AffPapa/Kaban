import AppKit
import SwiftUI

/// Раздел «Профили» пульта: таблица, карточка профиля справа, полоса массовых действий снизу.
@MainActor
enum ProfilesWindow {
    static let model = ProfilesModel()

    /// Раздел «Профили» в пульте.
    static func show(select: UUID? = nil) { ControlCenter.show(.profiles(select: select)) }
}

@MainActor
final class ProfilesModel: ObservableObject {
    @Published var query = "" { didSet { queryStamp &+= 1; if query != oldValue { invalidateRows() } } }
    /// Раздел пульта. У каждого раздела свои сортировка и фильтр: при смене раздела они возвращаются (`recallView`).
    @Published var section: Section = .all { didSet { if section != oldValue { if section != .all { HomeTable.giveWay() }; invalidateRows(); recallView() } } }
    /// Быстрые фильтры над таблицей (статус, состояние прокси). Запоминаются для раздела между запусками.
    @Published var quickFilter = ProfileQuickFilter() { didSet { if quickFilter != oldValue { invalidateRows(); rememberView() } } }
    /// Сортировка щелчком по заголовку столбца. Закреплённые профили всегда наверху. Запоминается для раздела.
    @Published var sortOrder: [KeyPathComparator<ProfileRow>] = [] { didSet { invalidateRows(); if sortOrder != oldValue { rememberView() } } }
    /// Запоминать ли сортировку и фильтр (`ProfileViewMemory`). Под XCTest выключено, пока тест сам не включит:
    /// остальные тесты не зависят от того, что оставил в разделе предыдущий (как порог `DataStoreRegistry.threshold`).
    var remembersView = ProfilesModel.remembersViewAtStart
    static var remembersViewAtStart = NSClassFromString("XCTestCase") == nil
    /// Идёт возврат запомненного вида — его самого заново не записываем.
    var recallingView = false
    /// Открытый свой список (`ProfileSavedLists`): раздел при этом «Все профили», а условия — из списка.
    @Published var activeList: UUID?
    /// Идёт показ своего списка: смена раздела на «Все профили» из него не выходит.
    var applyingList = false
    /// Выделение в таблице. Правки карточки при смене выделения сохраняются сами (см. `resolvePending`).
    @Published var selection = Set<UUID>() { didSet { selectedVisibleCache = nil; selectionChanged(from: oldValue) } }
    /// Карточка профиля справа (инспектор).
    @Published var inspectorShown = false { didSet { inspectorToggled(from: oldValue) } }
    /// Черновик карточки выбранного профиля (правки до автосохранения).
    @Published private(set) var draft: ProfileDraft?
    /// Черновики открытых профилей с правками прокси/защиты/отпечатка, которые ждут перезапуска окна: человек ушёл
    /// с карточки, а правки не потерялись. Окно профиля закрылось — правки записываются; вернулся на карточку —
    /// снова видна полоска «Вступит после перезапуска окна».
    private(set) var parked: [UUID: ProfileDraft] = [:]
    /// «Шаблон сохранён · Переименовать» в карточке после «Сохранить как шаблон».
    @Published var templateNotice: TemplateNotice?
    /// Профили, которые запускаются: окно открыто, первая страница ещё грузится.
    @Published var launching = Set<UUID>()
    /// Короткая форма «Новый профиль с прокси…» (лист).
    @Published var creating = false
    /// Профиль, у которого в карточке нужно сразу поставить курсор в название (после быстрого создания).
    @Published var focusNameFor: UUID?
    @Published var tick = 0
    /// Куда прокрутить таблицу при следующей сверке («Назад» в пульте); таблица забирает значение сама.
    var scrollTo: PultPlace.Scroll?
    /// Строка, которую таблица должна показать при следующей сверке (новый профиль по «+»); пока она одна выделена.
    var revealRow: UUID?
    /// Номер присваивания запроса: растёт и когда запрос поставили тем же (пустой → пустой по «+»). По нему поле
    /// поиска узнаёт, что набор, ещё не дошедший до модели, устарел (`ProfileSearchRelay`).
    private(set) var queryStamp = 0
    private var observers: [Any] = []
    /// Сколько окон у каждого профиля было при последней перерисовке: рассылка «окна изменились» без смены этого
    /// набора (окно вышло вперёд, сменился порядок) таблицу не перерисовывает.
    private var shownWindowCounts: [UUID: Int] = [:]
    /// Пульт скрыт, а данные за это время менялись: перерисовать, когда его покажут (см. `refreshIfStale`).
    private(set) var stale = false
    /// Идёт большая пачка (создание сотен профилей, вставка списка прокси): таблица перерисовывается не на каждую
    /// порцию, а с передышкой (см. `ProfilesModel+BulkRefresh.swift`).
    var bulk = BulkRefresh()
    /// Скрыто ли окно пульта: закрыто, свёрнуто или его целиком не видно (`pultCovered`). Подменяется в тестах.
    static var pultHidden: @MainActor () -> Bool = {
        guard let w = ControlCenter.window else { return false }
        return !w.isVisible || pultCovered(w)
    }
    /// Окно показано, но человеку его не видно: целиком под другими окнами или на другом рабочем столе. Такой пульт
    /// не перерисовывается; когда он выйдет на вид, система пришлёт `didChangeOcclusionState` — и будет одна
    /// перерисовка (`ControlCenterModel.refreshIfStale`). Частично видимое окно считается видимым.
    /// В тихих тестах окна прозрачны и могут лежать под окнами человека — там система ответила бы «не видно»
    /// про любое окно, поэтому вопрос ей не задаётся. Подменяется в тестах.
    static var pultCovered: @MainActor (NSWindow) -> Bool = { w in
        #if DEBUG
        if TestQuiet.isOn { return false }
        #endif
        return !w.occlusionState.contains(.visible)
    }
    /// Готовый `selectedVisible`: его спрашивают несколько частей пульта за одну перерисовку. Сбрасывается со сменой
    /// выделения и строк.
    var selectedVisibleCache: [UUID]?
    /// Сколько раз строки таблицы пересчитывались: своя таблица (`ProfileGridController`) по этому номеру узнаёт,
    /// что её строки устарели.
    var rowsBuilt = 0
    var cachedRows: [ProfileRow] = []
    var rowsDirty = true
    /// Строки устарели только из-за итогов проверки прокси: хватит поправить строки их профилей (`patchRows`).
    var rowsResultsOnly = false
    /// Сколько раз итоги проверки прокси обошлись без полного пересчёта строк (для тестов).
    var rowsPatched = 0
    /// Хранилище прокси и его версия, по которым собраны строки, и когда: светофор меняется и со временем.
    var rowsProxies: (store: ObjectIdentifier, version: Int, at: Date)?
    /// «Прокси → места его профилей в готовых строках»; собирается к первому итогу проверки после пересчёта.
    var rowsByProxy: [UUID: [Int]]?
    var rowsVersion = -1
    var rowsOpen = Set<UUID>()
    /// id строк текущего раздела (для выделения в таблице: скрытые поиском профили таблице не передаём).
    var cachedVisible = Set<UUID>()
    var launchStarted: [UUID: Date] = [:]
    var launchTimer: Timer?
    /// Сколько ждать первую страницу, прежде чем убрать крутилку.
    static let launchTimeout: TimeInterval = 20

    enum Section: Hashable { case all, running, archived, group(UUID), tag(String), stage(UUID) }

    init() {
        recallView()   // вид раздела «Все профили», каким его оставили в прошлый запуск
        pruneViewMemory()   // записи вида разделов, которых уже нет
        // Пароли: от них зависят столбец «Аккаунты» и поиск по сайту и имени входа.
        for n in [Notification.Name.kabanProfilesChanged, .kabanProxiesChanged, .kabanWindowsChanged, .kabanPasswordsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Итог проверки прокси правит только строки профилей этого прокси (`patchRows`); остальное — пересчёт.
                    // Смена активного окна (тот же набор окон в другом порядке) строк не меняет: раздел «Открытые» сверяет набор
                    // сам (`rows`: `open == rowsOpen`). Сброс здесь заново собирал до 5000 строк на каждый щелчок по окну.
                    if n == .kabanProxiesChanged, ProxyStore.postingResult != nil { self.proxyResultArrived() }
                    else if n != .kabanWindowsChanged { self.invalidateRows() }
                    self.dataChanged(n)
                    if n == .kabanProfilesChanged {
                        self.pruneViewMemory()
                        self.draft?.externalChange()
                        for d in self.parked.values { d.externalChange() }
                        self.syncDraft()
                    }
                    if n == .kabanWindowsChanged { self.updateLaunching(); self.settleParked() }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: .kabanProfilesWriteFailed, object: nil, queue: .main) { note in
            let count = note.userInfo?[ProfileStore.failedCountKey] as? Int ?? 0
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            // Только хранилище программы: своё хранилище теста или копии базы пульту не интересно.
            MainActor.assumeIsolated { if sender == ObjectIdentifier(BrowserApp.shared.profiles) { Self.massWriteFailed(count) } }
        })
    }

    /// База не приняла массовую правку (архив, группа, этап, прокси у многих): молчать нельзя — иначе человек считает
    /// дело сделанным. Таблица к этому моменту уже показывает то, что в базе.
    static func massWriteFailed(_ count: Int) {
        Toast.show(verbatim: String(localized: "Не сохранилось: профилей — \(count). В таблице то, что записано. Попробуйте ещё раз"),
                   in: Toast.controlCenterWindow, isError: true)
    }

    /// Данные изменились: перерисовать раздел — но только если на экране действительно что-то поменяется.
    private func dataChanged(_ n: Notification.Name) {
        if n == .kabanWindowsChanged {
            let counts = windowCounts
            guard counts != shownWindowCounts else { return }
            shownWindowCounts = counts
        }
        // Скрытый пульт не перерисовывается: только пометка «устарело».
        if Self.pultHidden() { stale = true; return }
        // Итоги проверки прокси, идущие друг за другом, рисуются пачкой (`CheckResultBatch`).
        if n == .kabanProxiesChanged, CheckResultBatch.shared.holds(.table) { return }
        // Идёт большая пачка (или буря рассылок о паролях): перерисовка — не на каждую порцию.
        if bulkHolds(n), !bulkMayRedrawNow() { return }
        redrawNow()
    }

    /// Накопленные итоги проверки прокси — на экран (`CheckResultBatch`): тот же путь, что у рассылки.
    func proxyResultsShown() { dataChanged(.kabanProxiesChanged) }

    /// Перерисовать раздел сейчас.
    func redrawNow() {
        stale = false   // перерисовали сейчас — отложенная перерисовка больше не нужна
        tick += 1
    }

    /// Данные менялись, а пульт скрыт: перерисовать, когда его покажут.
    func markStale() { stale = true }

    /// Пульт показали (`ControlCenterModel.refreshIfStale`): если данные менялись, пока он был скрыт, — перерисовать один раз.
    func refreshIfStale() {
        guard stale, !Self.pultHidden() else { return }
        redrawNow()
    }

    // MARK: Правки карточки при уходе — без вопросов

    /// Уход с карточки: простое уже сохранено; прокси/защита/отпечаток открытого профиля ждут перезапуска его окна
    /// (черновик паркуется). Вопроса нет — уйти можно всегда. При выходе из программы всё записывается в базу.
    func resolvePending() {
        if BrowserApp.shared.isTerminating { flushAll(); return }
        guard let d = draft, d.isDirty else { return }
        guard let p = BrowserApp.shared.profiles.profile(d.id), p.state != .pendingDeletion else { d.revert(); return }
        if d.settleBeforeLeaving() { parked[d.id] = d }
    }

    /// Окна профилей закрылись — припаркованные правки вступают: записываем их в базу.
    func settleParked() {
        if let d = draft, d.applyEdited, !d.profileIsOpen, !d.settling { d.autosave() }
        for (id, d) in parked where !d.profileIsOpen || BrowserApp.shared.usableProfile(id) == nil {
            parked[id] = nil
            if BrowserApp.shared.usableProfile(id) != nil { d.autosave() }
        }
    }

    /// Профиль сейчас откроется (первое окно): правка карточки, ждущая автосохранения (0,7 с), записывается сразу —
    /// иначе окно пошло бы со старым прокси, защитой или отпечатком, а правка повисла бы «до перезапуска».
    func flushDraft(beforeOpening id: UUID) {
        for d in [draft, parked[id]].compactMap({ $0 }) where d.id == id && d.isDirty && !d.settling {
            d.autosave()
        }
        if parked[id]?.isDirty == false { parked[id] = nil }
    }

    /// Выход из программы: всё, что ждало перезапуска окна, записывается (окна при выходе не пересоздаются).
    private func flushAll() {
        for d in Array(parked.values) + [draft].compactMap({ $0 }) where BrowserApp.shared.usableProfile(d.id) != nil {
            d.apply()
        }
        parked = [:]
    }

    private func selectionChanged(from old: Set<UUID>) {
        guard selection != old else { return }
        ProfileNoteEdit.shared.selectionMoved(selection)
        if let d = draft, selection != [d.id] { resolvePending() }
        syncDraft()
    }

    #if DEBUG
    /// Кто последним открыл карточку (для тестов: «карточку открыли снова» должно называть виновника).
    static var lastCardOpener: [String] = []
    #endif
    private func inspectorToggled(from old: Bool) {
        #if DEBUG
        if !old, inspectorShown { Self.lastCardOpener = Array(Thread.callStackSymbols.dropFirst(1).prefix(14)) }
        #endif
        if old, !inspectorShown { resolvePending(); cardClosedAt = ProcessInfo.processInfo.systemUptime }
    }

    /// Когда карточку закрыли в последний раз (время работы системы).
    private var cardClosedAt: TimeInterval = -.infinity
    /// Сколько секунд после закрытия сообщение SwiftUI «карточка открыта» считается запоздалым.
    static let cardEchoWindow: TimeInterval = 1.5
    /// Сколько раз запоздалое «открыта» было отменено (для тестов).
    private(set) var cardEchoes = 0

    /// Связь карточки с `.inspector`. Если карточку закрыть, пока она ещё выезжает (два нажатия ⌥⌘I или пробела подряд),
    /// SwiftUI по окончании выезда сам записывает сюда «открыта» — и карточка возвращалась. Такое запоздалое «открыта»
    /// принимаем (иначе вид и модель разойдутся) и на следующем шаге закрываем уже доехавшую карточку.
    var cardBinding: Binding<Bool> {
        Binding(get: { self.inspectorShown }, set: { self.cardReported($0) })
    }

    func cardReported(_ shown: Bool) {
        guard shown != inspectorShown else { return }
        let echo = shown && ProcessInfo.processInfo.systemUptime - cardClosedAt < Self.cardEchoWindow
        inspectorShown = shown
        guard echo else { return }
        cardEchoes += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.inspectorShown else { return }
            self.inspectorShown = false
        }
    }

    /// Черновик всегда соответствует профилю карточки.
    func syncDraft() {
        guard draft?.settling != true else { return }   // идёт уход с карточки: автосохранение не должно подменить черновик
        let p = inspected
        if p?.id != draft?.id {
            if let d = draft, d.needsRestart { parked[d.id] = d }   // ушли не через выделение (удаление, поиск) — не теряем
            draft = p.map { parked.removeValue(forKey: $0.id) ?? ProfileDraft($0) }
        }
    }
}
