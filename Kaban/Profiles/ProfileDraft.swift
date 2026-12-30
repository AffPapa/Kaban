// Черновик профиля: что набрано в форме до записи и какие поля поменялись.
import AppKit

/// Черновик карточки профиля. Кнопки «Сохранить» и вопросов нет — всё сохраняется само.
/// Простые поля (название, значок, группа, теги, заметка) сохраняются по окончании ввода.
/// Прокси, защита и отпечаток у закрытого профиля сохраняются сразу. У ОТКРЫТОГО — вступают после перезапуска
/// его окна: в карточке полоска «Вступит после перезапуска окна · Перезапустить», а закроет человек окно сам —
/// правки запишутся в этот момент (см. `ProfilesModel.parked`). Пока окно открыто, в базу их не пишем:
/// новая вкладка того же окна не должна получить другой прокси или отпечаток, чем соседние.
@MainActor
final class ProfileDraft: ObservableObject {
    let id: UUID
    @Published var profile: Profile
    @Published var tagsText = ""
    /// Меняется, когда поля со своим внутренним состоянием (отпечаток) нужно перечитать.
    @Published private(set) var formToken = UUID()
    @Published private(set) var savedAt: Date?
    /// База не приняла последнюю запись: правка осталась в полях, «Сохранено» не показывается.
    @Published private(set) var saveFailed = false
    /// Идёт проверка прокси перед «Перезапустить».
    @Published private(set) var applying = false
    /// Идёт уход с карточки (см. `settleBeforeLeaving`).
    private(set) var settling = false
    /// Идёт своя запись в базу (см. `commit`).
    private var committing = false
    private(set) var original: Profile
    private var originalTags = ""
    private var autosaveTask: Task<Void, Never>?
    /// Пауза после последней правки до автосохранения.
    static var autosaveDelay: Duration = .milliseconds(700)
    /// Отмена ⌘Z для сохранённых правок (берётся из окна карточки).
    weak var undoManager: UndoManager?
    /// Цель записей ⌘Z. Сама карточка целью быть не может: `UndoManager` цель не удерживает, и ⌘Z после ухода
    /// с карточки (выбрали другой профиль) обращался к освобождённой памяти — программа падала.
    private let undoAnchor = ProfileUndoAnchor()

    deinit {
        // Карточки больше нет — её записей в ⌘Z тоже. Якорь живёт, пока не уберёт их в главном потоке.
        let anchor = undoAnchor
        if Thread.isMainThread { MainActor.assumeIsolated { anchor.clear() } } else { DispatchQueue.main.async { anchor.clear() } }
    }

    init(_ p: Profile) {
        id = p.id
        profile = p
        original = p
        load(p)
    }

    private static func norm(_ tags: String) -> [String] {
        Array(Set(tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
    }
    private static func tagString(_ id: UUID) -> String { BrowserApp.shared.profiles.tags(of: id).map(\.name).joined(separator: ", ") }

    var tagsEdited: Bool { Self.norm(tagsText) != Self.norm(originalTags) }
    /// Прокси, защита или отпечаток отличаются от сохранённых.
    var applyEdited: Bool { !ProfileFieldSet.sameApply(original, profile) }
    /// Простые поля отличаются от сохранённых.
    var simpleEdited: Bool { !ProfileFieldSet.sameSimple(original, profile) || tagsEdited }
    /// В карточке есть несохранённые правки.
    var isDirty: Bool { simpleEdited || applyEdited }
    /// У профиля есть окна — прокси/защита/отпечаток вступают только с перезапуском окна.
    var profileIsOpen: Bool { BrowserApp.shared.windows.controllers.contains { $0.ref.profileID == id } }
    /// Показать полоску «Вступит после перезапуска окна · Перезапустить».
    var needsRestart: Bool { applyEdited && profileIsOpen }

    private func load(_ p: Profile) {
        profile = p
        original = p
        tagsText = Self.tagString(p.id)
        originalTags = tagsText
        formToken = UUID()
        if saveFailed { saveFailed = false }
    }

    /// Вернуть то, что лежит в базе (все неприменённые правки отброшены).
    func revert() {
        autosaveTask?.cancel(); autosaveTask = nil
        load(BrowserApp.shared.profiles.profile(id) ?? original)
    }

    /// «Вернуть как было»: отменить прокси/защиту/отпечаток, ждущие перезапуска окна.
    func revertApply() {
        undoNetMode = nil
        profile.proxyID = original.proxyID
        profile.netMode = original.netMode   // прокси выбирали — режим стал «только через прокси»; вернуть и его, иначе карточка скажет «напрямую не ходит» про прямой профиль
        profile.leak = original.leak
        profile.fingerprintJSON = original.fingerprintJSON
        formToken = UUID()
    }

    /// Профиль поменяли снаружи (массовое действие, запуск, прокси): подтянуть поля, которые пользователь не трогал.
    /// Свои правки остаются; поля ввода не пересоздаются (курсор не теряется), кроме отпечатка.
    func externalChange() {
        guard !committing, let fresh = BrowserApp.shared.profiles.profile(id) else { return }
        let freshTags = Self.tagString(id)
        guard fresh != original || Self.norm(freshTags) != Self.norm(originalTags) else { return }
        let tagsWereEdited = tagsEdited
        let old = original
        original = fresh
        rebase(from: old, to: fresh)
        if !tagsWereEdited { tagsText = freshTags }
        originalTags = freshTags
    }

    /// Новая основа из базы: поля, которые пользователь не трогал относительно `old`, берутся из `fresh`.
    private func rebase(from old: Profile, to fresh: Profile) {
        let shown = profile
        var p = fresh
        // Прокси, защита и отпечаток: если их поменяли снаружи («Раздать прокси», массовые действия, подстройка под
        // страну прокси), новое значение важнее отложенной правки карточки — она сбрасывается, а не затирает его
        // при закрытии окна. Своя правка остаётся, только если снаружи это поле не трогали.
        ProfileFieldSet.takeChanged(ProfileFieldSet.simple, from: profile, base: old, into: &p)
        ProfileFieldSet.takeChanged(ProfileFieldSet.applyPlain.filter { $0.same(fresh, old) }, from: profile, base: old, into: &p)
        if ProfileMerge.sameFingerprint(fresh.fingerprintJSON, old.fingerprintJSON),
           !ProfileMerge.sameFingerprint(profile.fingerprintJSON, old.fingerprintJSON) { p.fingerprintJSON = profile.fingerprintJSON }
        // Режим сети идёт вместе с прокси: свой выбор «Без прокси» (напрямую можно) остаётся, пока снаружи сеть не трогали.
        if p.proxyID == nil, profile.proxyID == nil, fresh.proxyID == old.proxyID, fresh.netMode == old.netMode { p.netMode = profile.netMode }
        if p != profile { profile = p }
        refreshEditorsIfNeeded(shown)
    }

    /// Отпечаток держит свою копию полей — перечитать, если значение поменялось не из него.
    private func refreshEditorsIfNeeded(_ shown: Profile) {
        if !ProfileMerge.sameFingerprint(shown.fingerprintJSON, profile.fingerprintJSON) {
            formToken = UUID()
        }
    }

    // MARK: Сохранение

    /// Поле поменялось — сохранить, когда пользователь остановится.
    func scheduleAutosave() {
        autosaveTask?.cancel()
        guard isDirty else { autosaveTask = nil; return }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: ProfileDraft.autosaveDelay)
            guard !Task.isCancelled else { return }
            self?.autosave()
        }
    }

    /// Сохранить без вопросов всё, что не требует перезагрузки вкладок (у закрытого профиля — всё).
    func autosave() { commit(applyToo: !profileIsOpen) }

    /// Записать всё сразу; вкладки открытого профиля пересоздаются («Перезапустить»).
    func apply() { commit(applyToo: true) }

    /// «Перезапустить» с проверкой: непроверенный прокси сначала проверяем, чтобы отпечаток подстроился под его страну и пояс.
    func applyChecked() async {
        let app = BrowserApp.shared
        if profile.proxyID != original.proxyID, let pid = profile.proxyID, app.proxies.proxy(pid)?.lastStatus != "ok" {
            let asked = profile
            applying = true
            _ = await app.proxies.check(pid)
            applying = false
            // Пока прокси проверялся, в карточке выбрали другой или поправили ещё что-то: проверен не тот набор,
            // о котором просили. Ничего не применяем — «Перезапустить» нажмут заново, уже для нового.
            guard profile == asked else { return }
        }
        apply()
    }

    /// Кнопка строки «Устройство подобрано само» в шапке карточки («Вернуть», «Включить Авто»):
    /// то же поведение, что правка маскировки на вкладке «Защита».
    func setFingerprint(_ json: String) {
        profile.fingerprintJSON = json
        formToken = UUID()
        autosave()
    }

    /// Режим сети, который вернёт отмена (⌘Z) назначения прокси; nil — обычная правка.
    private var undoNetMode: ProfileNetMode?

    /// Выбор прокси из шапки карточки: то же поведение, что на вкладке «Защита».
    func chooseProxy(_ proxyID: UUID?) {
        undoNetMode = nil
        profile.proxyID = proxyID
        // «Без прокси» выбрал сам человек — прямой выход разрешён, даже если прокси у профиля уже не было (его удалили,
        // и профиль ждал прокси): иначе выбор в карточке ничего бы не менял, а надпись осталась бы «напрямую не ходит».
        if proxyID == nil { profile.netMode = .direct }
        autosave()
    }

    /// Уход с карточки (другой профиль, другой раздел, закрытие пульта) — без вопросов.
    /// Простое сохраняется; `true` — остались правки, ждущие перезапуска окна (черновик нужно припарковать).
    func settleBeforeLeaving() -> Bool {
        settling = true
        defer { settling = false }
        autosave()
        guard isDirty else { return false }
        // Осталось только пустое название — его не сохраняем. База не приняла запись — правку не выбрасываем:
        // черновик паркуется, вернётесь к профилю — она в полях, и запись повторится.
        guard needsRestart || saveFailed else { revert(); return false }
        return true
    }

    private func commit(applyToo: Bool) {
        autosaveTask?.cancel(); autosaveTask = nil
        let app = BrowserApp.shared
        guard let before = app.profiles.profile(id) else { return }
        var d = profile
        if d.name.trimmingCharacters(in: .whitespaces).isEmpty { d.name = original.name }
        if d.icon.trimmingCharacters(in: .whitespaces).isEmpty { d.icon = original.icon }
        var proxyChanged = false
        if applyToo {
            proxyChanged = d.proxyID != original.proxyID
            if proxyChanged { FingerprintGenerator.autoFit(&d, proxy: app.proxies.proxy(d.proxyID)) }
        } else {
            d.proxyID = original.proxyID; d.netMode = original.netMode; d.leak = original.leak; d.fingerprintJSON = original.fingerprintJSON
        }
        let editTags = tagsEdited
        guard !ProfileMerge.sameEditable(original, d) || editTags else { return }
        var merged = ProfileMerge.merge(base: original, draft: d, current: before)
        // «Без прокси» в карточке выбрал сам человек — прямой выход разрешён (иначе профиль без прокси не откроется).
        // Отмена назначения прокси (⌘Z) возвращает и прежний режим: был «прокси удалён, напрямую нельзя» — так и останется.
        if proxyChanged, merged.proxyID == nil { merged.netMode = undoNetMode ?? .direct }
        let old = original, oldTags = originalTags
        let tags = tagsText
        let shown = profile
        // Основа — до записи: уведомление о смене не должно считать это чужой правкой.
        original = merged; originalTags = tags
        rebase(from: old, to: merged)
        if applyToo {
            profile.proxyID = merged.proxyID; profile.netMode = merged.netMode; profile.leak = merged.leak; profile.fingerprintJSON = merged.fingerprintJSON
            refreshEditorsIfNeeded(shown)
        }
        // Рассылки хранилища на время записи пропускаем: при отказе базы они вернули бы в поля старые значения.
        committing = true
        defer { committing = false }
        guard app.profiles.save(merged) else {
            // База не приняла запись: основа и поля — как до попытки. «Сохранено» не показываем, ⌘Z не записываем,
            // вкладки не трогаем; запись повторится со следующей правкой или при уходе с карточки.
            original = old; originalTags = oldTags
            if profile != shown { profile = shown }
            saveFailed = true
            return
        }
        var tagsSaved = true
        if editTags {
            tagsSaved = app.profiles.setTags(id, tags.split(separator: ",").map(String.init))
            if !tagsSaved { originalTags = oldTags }   // теги не записались — остаются правкой
        }
        committing = false
        if applyToo { undoNetMode = nil }   // прокси ждёт перезапуска окна — прежний режим ждёт вместе с ним
        externalChange()   // что хранилище поправило при записи (имя в одну строку, устройство «Авто», порядок тегов)
        if applyToo, ProfileMerge.needsReapply(before, merged), profileIsOpen {
            app.reapplyProfile(id)   // прокси/защита/отпечаток меняются только с пересозданием вкладок
        }
        if proxyChanged, let pid = merged.proxyID, app.proxies.proxy(pid)?.lastStatus != "ok" {
            let pidCopy = id
            Task { await ProfileProxyFit.checkThenFit([pidCopy], proxyID: pid) }   // проверить и подстроить отпечаток
        }
        registerUndo(old: old, oldTags: editTags && tagsSaved ? oldTags : nil,
                     applied: applyToo && !ProfileFieldSet.sameApply(old, merged))
        saveFailed = !tagsSaved
        if tagsSaved { savedAt = Date() }
    }

    /// ⌘Z: вернуть правку к значениям до сохранения. Сохранение без вопроса — значит, отмена должна быть всегда:
    /// и для простых полей, и для прокси/защиты/отпечатка (у открытого профиля возврат снова ждёт перезапуска окна).
    private func registerUndo(old: Profile, oldTags: String?, applied: Bool) {
        guard let um = undoManager else { return }
        guard !ProfileFieldSet.sameSimple(old, original) || oldTags != nil || applied else { return }
        undoAnchor.managers.add(um)
        let saved = original   // что записала эта правка
        um.registerUndo(withTarget: undoAnchor) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let d = self else { return }
                var p = d.profile
                // Возвращаются только поля этой правки — и только те, что с тех пор никто не менял: группу, этап или прокси
                // могли сменить снаружи (таблица, «Раздать прокси»), и отмена заметки не должна откатить их заодно.
                let now = d.original
                for f in ProfileFieldSet.simple where !f.same(old, saved) && f.same(saved, now) { f.copy(old, &p) }
                if applied {
                    let net = !ProfileFieldSet.sameNet(old, saved) && ProfileFieldSet.sameNet(saved, now)
                    if net {
                        p.proxyID = old.proxyID
                        if old.proxyID == nil { p.netMode = old.netMode; d.undoNetMode = old.netMode }
                    }
                    if old.leak != saved.leak, saved.leak == now.leak { p.leak = old.leak }
                    if !ProfileMerge.sameFingerprint(old.fingerprintJSON, saved.fingerprintJSON),
                       ProfileMerge.sameFingerprint(saved.fingerprintJSON, now.fingerprintJSON) { p.fingerprintJSON = old.fingerprintJSON }
                }
                d.profile = p
                if let oldTags { d.tagsText = oldTags }
                d.formToken = UUID()
                d.commit(applyToo: applied && !d.profileIsOpen)
            }
        }
        um.setActionName(String(localized: "Изменение профиля"))
    }
}

/// Цель записей ⌘Z карточки профиля: уходит вместе с карточкой и забирает её записи из всех `UndoManager`.
final class ProfileUndoAnchor: NSObject, @unchecked Sendable {
    @MainActor let managers = NSHashTable<UndoManager>.weakObjects()

    @MainActor func clear() {
        for um in managers.allObjects { um.removeAllActions(withTarget: self) }
        managers.removeAllObjects()
    }
}

/// Какие поля карточки сохраняются сами, а какие требуют перезагрузки вкладок.
/// Список полей — один на сравнение, копирование, слияние правок и подтягивание чужих изменений.
enum ProfileFieldSet {
    /// Одно поле профиля: сравнить у двух профилей и скопировать из одного в другой.
    struct Field {
        let same: (Profile, Profile) -> Bool
        let copy: (Profile, inout Profile) -> Void
    }

    private static func field<T: Equatable>(_ kp: WritableKeyPath<Profile, T>) -> Field {
        Field(same: { $0[keyPath: kp] == $1[keyPath: kp] }, copy: { $1[keyPath: kp] = $0[keyPath: kp] })
    }

    /// Простые поля: сохраняются сами по окончании ввода.
    static var simple: [Field] {
        [field(\.name), field(\.color), field(\.icon), field(\.groupID), field(\.status), field(\.startURL), field(\.note), field(\.sharedBookmarks)]
    }

    /// Прокси и защита: вступают с перезапуском окна. Отпечаток сравнивается по смыслу — отдельно (`ProfileMerge.sameFingerprint`).
    static var applyPlain: [Field] { [field(\.proxyID), field(\.leak)] }

    static func sameSimple(_ a: Profile, _ b: Profile) -> Bool { simple.allSatisfy { $0.same(a, b) } }

    static func sameApply(_ a: Profile, _ b: Profile) -> Bool {
        applyPlain.allSatisfy { $0.same(a, b) } && sameNet(a, b) && ProfileMerge.sameFingerprint(a.fingerprintJSON, b.fingerprintJSON)
    }

    /// Сеть та же: тот же прокси, а без прокси — тот же режим («напрямую можно» и «ждёт прокси» — разное).
    static func sameNet(_ a: Profile, _ b: Profile) -> Bool {
        a.proxyID == b.proxyID && (a.proxyID != nil || a.netMode == b.netMode)
    }

    /// Перенести в `target` те поля `source`, которые отличаются от `base` (то есть правки относительно основы).
    static func takeChanged(_ fields: [Field], from source: Profile, base: Profile, into target: inout Profile) {
        for f in fields where !f.same(source, base) { f.copy(source, &target) }
    }
}
