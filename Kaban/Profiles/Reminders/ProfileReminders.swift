// Напоминания о профилях: хранение, ближайшее по времени, уведомление.
import AppKit

/// Напоминание о профиле: когда, что сделать, повторять ли.
struct ProfileReminder: Identifiable, Equatable, Sendable {
    enum Repeat: String, CaseIterable, Identifiable, Sendable {
        case none = "", day, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: String(localized: "Не повторять")
            case .day: String(localized: "Каждый день")
            case .week: String(localized: "Каждую неделю")
            case .month: String(localized: "Каждый месяц")
            }
        }
        var component: Calendar.Component? {
            switch self { case .none: nil; case .day: .day; case .week: .weekOfYear; case .month: .month }
        }
    }

    var id = UUID()
    var profileID: UUID
    var due: Date
    var text = ""
    var repeats = Repeat.none
    /// С какого срока считается повтор, если `due` от него отошёл: «31-го» побывало 28 февраля, 2:30 — 3:30 в ночь
    /// перевода часов, «Перенести на завтра» сдвинуло один раз. nil — с самого `due`.
    var anchor: Date?
    /// Уведомление об этом сроке уже показано.
    var notified = false

    /// Следующий срок повтора: первый после `now`, в те же часы. nil — напоминание разовое.
    func next(after now: Date, calendar: Calendar) -> Date? {
        guard let c = repeats.component else { return nil }
        // От исходного срока, а не шаг за шагом: «31-го числа» после февраля остаётся 31-м.
        let base = anchor ?? due
        var n = max(1, (calendar.dateComponents([c], from: base, to: now).value(for: c) ?? 0))
        while let d = calendar.date(byAdding: c, value: n, to: base) {
            if d > now, d > due { return d }
            n += 1
        }
        return nil
    }

    /// Правка в окне «Напомнить»: новый срок или повтор — отсчёт заново; сменили только текст — отсчёт прежний.
    mutating func edit(due: Date, text: String, repeats: Repeat) {
        if due != self.due || repeats != self.repeats { anchor = nil }
        self.due = due
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repeats = repeats
        notified = false
    }

    /// Столбец `repeats`: «month» либо «month@<начало отсчёта, секунды с 1970>».
    var storedRepeats: String {
        guard repeats != .none, let anchor, anchor != due else { return repeats.rawValue }
        return "\(repeats.rawValue)@\(anchor.timeIntervalSince1970)"
    }
    /// Напоминание в таблице CSV: «2026-12-25 10:00 [week] текст» — время местное, `[…]` только у повторяемых.
    /// Отметка повтора — как в базе (`storedRepeats`): с началом отсчёта, если срок уже переносился («31-е» после
    /// февраля не превращается в «28-е»). Разовое с текстом на «[» получает пустую отметку «[]»: текст «[day] …»
    /// при чтении не станет повтором.
    var csvLine: String {
        let mark = repeats == .none ? (text.hasPrefix("[") ? "[]" : "") : "[\(storedRepeats)]"
        return [ProfileCsvExport.dateText(due), mark, text.split(whereSeparator: \.isNewline).joined(separator: " ")]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// Напоминания из ячейки, по одному в строке; строки без понятной даты пропускаются.
    static func read(csv cell: String, profile: UUID) -> [ProfileReminder] {
        cell.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let due = ProfileCsvExport.date(String(line.prefix(16))) else { return nil }
            var r = ProfileReminder(profileID: profile, due: due, text: line.dropFirst(16).trimmingCharacters(in: .whitespaces))
            // Отметка повтора — не больше одной: «[week]», «[month@начало отсчёта]» или пустая «[]» у разового.
            if r.text.hasPrefix("["), let end = r.text.firstIndex(of: "]") {
                let mark = String(r.text[r.text.index(after: r.text.startIndex)..<end])
                let (kind, anchor) = readRepeats(mark)
                if mark.isEmpty || kind != .none {
                    r.repeats = kind
                    r.anchor = anchor
                    r.text = r.text[r.text.index(after: end)...].trimmingCharacters(in: .whitespaces)
                }
            }
            return r
        }
    }

    static func readRepeats(_ s: String) -> (Repeat, Date?) {
        let parts = s.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let r = Repeat(rawValue: parts.first ?? "") ?? .none
        let start = parts.count == 2 && r != .none ? Double(parts[1]).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil } : nil
        return (r, start)
    }
}

/// Напоминания профилей: таблица `profile_reminders`, «Дела» на «Главной», системные уведомления.
/// Уведомление показывает сам Kaban в срок (а не macOS по расписанию): в этот миг известно, заперт ли он и включено ли
/// «Не беспокоить». Kaban был закрыт или молчал — покажет при запуске или когда тишина кончится.
@MainActor
final class ProfileReminders: ObservableObject {
    static let shared = ProfileReminders()
    static let notificationPrefix = "reminder."
    /// Больше стольких сразу — одно общее уведомление.
    static let summaryAfter = 3

    // Подменяются в тестах.
    var clock: () -> Date = { Date() }
    var calendar: () -> Calendar = { .current }
    var isLocked: () -> Bool = { !KabanLock.shared.isOpen }

    @Published private(set) var all: [ProfileReminder] = []
    private var timer: Timer?
    private var watch: [NSObjectProtocol] = []
    private var db: SQLiteDatabase { BrowserApp.shared.database.db }

    private init() { reload() }

    func reload() {
        all = ((try? db.query("SELECT * FROM profile_reminders ORDER BY due_at, rowid")) ?? []).compactMap { r in
            guard let id = r.uuid("id"), let p = r.uuid("profile_id"), let due = r.date("due_at") else { return nil }
            let (repeats, anchor) = ProfileReminder.readRepeats(r.string("repeats"))
            return ProfileReminder(id: id, profileID: p, due: due, text: r.string("text"),
                                   repeats: repeats, anchor: anchor, notified: r.date("notified_at") != nil)
        }
    }

    /// Запуск программы: показать просроченное и ждать следующего срока.
    func start() {
        guard watch.isEmpty else { return }
        for n in [Notification.Name.kabanQuietChanged, NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            watch.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.objectWillChange.send(); self?.deliver() }
            })
        }
        watch.append(NotificationCenter.default.addObserver(forName: .kabanProfilesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.profilesChanged() }
        })
        // Заперли Kaban — показанные напоминания с именами и текстом уходят из Центра уведомлений; сами дела ждут на «Главной».
        watch.append(NotificationCenter.default.addObserver(forName: .kabanLockChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideShownIfLocked() }
        })
        watch.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send(); self?.deliver() }
        })
        deliver()
    }

    private var lastActive: Set<UUID> = []
    /// Профиль удалили навсегда — база убрала его напоминания сама, здесь они уходят из памяти.
    /// Вернули из архива — его напоминания снова ждут срока, а пропущенное показывается.
    func profilesChanged() {
        guard !all.isEmpty else { return }
        let profiles = BrowserApp.shared.profiles
        if all.contains(where: { profiles.profile($0.profileID) == nil }) { reload() }
        if !Set(active.map(\.id)).isSubset(of: lastActive) { deliver() }
    }

    /// Заперли — из Центра уведомлений уходят уведомления всех напоминаний, а не только отмеченных «показано»:
    /// отметку могла снять правка срока или перевод часов, а старое уведомление с именем и текстом ещё висит.
    func hideShownIfLocked() {
        if isLocked(), !all.isEmpty { withdraw(all.map(\.id)) }
    }

    // MARK: Списки

    /// Напоминания живых профилей: архив и удаляемые молчат, но не теряются.
    var active: [ProfileReminder] {
        let profiles = BrowserApp.shared.profiles
        return all.filter { profiles.profile($0.profileID)?.state == .active }
    }
    func of(_ profile: UUID) -> [ProfileReminder] { all.filter { $0.profileID == profile } }

    struct Today: Equatable { var overdue: [ProfileReminder] = [], today: [ProfileReminder] = [], later: [ProfileReminder] = []
        var count: Int { overdue.count + today.count }
    }
    /// Просроченное (раньше сегодняшнего дня), сегодняшнее и ближайшее.
    var today: Today {
        let cal = calendar(), start = cal.startOfDay(for: clock())
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        var t = Today()
        for r in active { if r.due < start { t.overdue.append(r) } else if r.due < end { t.today.append(r) } else { t.later.append(r) } }
        return t
    }

    // MARK: Правка

    /// Ответ — приняла ли база запись: при отказе ничего не меняется (и показанные уведомления остаются).
    @discardableResult
    func save(_ list: [ProfileReminder]) -> Bool {
        guard !list.isEmpty else { return true }
        // Срок или текст поменяли после показа («Изменить…»): прежнее уведомление со старым текстом отзывается.
        let shown = Set(all.lazy.filter(\.notified).map(\.id))
        let stale = list.filter { !$0.notified && shown.contains($0.id) }.map(\.id)
        let saved: Void? = try? db.transaction {
            for r in list {
                try db.run("""
                    INSERT INTO profile_reminders(id,profile_id,due_at,text,repeats,notified_at,created_at) VALUES(?,?,?,?,?,NULLIF(?,0),?)
                    ON CONFLICT(id) DO UPDATE SET due_at=excluded.due_at,text=excluded.text,repeats=excluded.repeats,notified_at=excluded.notified_at
                    """, [r.id, r.profileID, r.due, r.text, r.storedRepeats, r.notified ? 1 : 0, clock()])
            }
        }
        guard saved != nil else { return false }
        if !stale.isEmpty { withdraw(stale) }
        changed()
        return true
    }

    /// Напомнить о профилях: каждому — своё напоминание. Разрешение на уведомления спрашивается здесь, а не при запуске.
    @discardableResult
    func add(_ profiles: [UUID], due: Date, text: String, repeats: ProfileReminder.Repeat = .none) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard save(profiles.map { ProfileReminder(profileID: $0, due: due, text: t, repeats: repeats) }) else { return false }
        SiteNotifications.shared.presenter.authorize { SiteNotificationSettings.systemDenied = !$0 }
        return true
    }

    /// «Сделано»: разовое уходит, повтор переносится на следующий срок. В журнале профиля — строка.
    /// Строка в журнале и отзыв уведомления — только после того, как база приняла правку.
    @discardableResult
    func done(_ id: UUID) -> Bool {
        guard var r = all.first(where: { $0.id == id }) else { return false }
        let text = r.text
        if let next = r.next(after: clock(), calendar: calendar()) {
            r.anchor = r.anchor ?? r.due
            r.due = next
            r.notified = false
            guard save([r]) else { return false }
            withdraw([id])
        } else if !remove(id) { return false }
        BrowserApp.shared.profiles.journal.note([r.profileID], .reminder, text)
        return true
    }

    /// «Перенести на завтра»: завтрашний день, час прежний. Повтор переносится один раз: следующий срок — по-старому.
    @discardableResult
    func tomorrow(_ id: UUID) -> Bool {
        guard var r = all.first(where: { $0.id == id }) else { return false }
        let cal = calendar(), time = cal.dateComponents([.hour, .minute], from: r.anchor ?? r.due)
        let day = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: clock())) ?? clock()
        if r.repeats != .none { r.anchor = r.anchor ?? r.due }
        r.due = cal.date(bySettingHour: time.hour ?? 10, minute: time.minute ?? 0, second: 0, of: day) ?? day
        r.notified = false
        guard save([r]) else { return false }
        withdraw([id])
        return true
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        guard (try? db.run("DELETE FROM profile_reminders WHERE id=?", [id])) != nil else { return false }
        withdraw([id])
        changed()
        return true
    }

    private func changed() {
        reload()
        deliver()
        ControlCenter.model.tick += 1   // счётчик «Главной» в боковом меню
    }

    private func withdraw(_ ids: [UUID]) { SiteNotifications.shared.presenter.remove(ids.map { Self.notificationPrefix + $0.uuidString }) }

    // MARK: Уведомления

    /// Показать наступившее. «Не беспокоить» — ждём его конца; Kaban заперт — без имени профиля и текста.
    func deliver() {
        defer { arm() }
        let now = clock()
        // Часы забежали вперёд, напоминания показались раньше времени, часы вернули — в настоящий срок показать снова.
        let early = all.filter { $0.notified && $0.due > now.addingTimeInterval(300) }.map(\.id)
        if !early.isEmpty {
            withdraw(early)   // показанное раньше срока — убрать: в настоящий срок придёт новое
            try? db.transaction { for id in early { try db.run("UPDATE profile_reminders SET notified_at=NULL WHERE id=?", [id]) } }
            reload()
        }
        let due = active.filter { !$0.notified && $0.due <= now }
        guard !due.isEmpty, !DoNotDisturb.shared.isOn else { return }
        let marks = due.map(\.id)
        try? db.transaction { for id in marks { try db.run("UPDATE profile_reminders SET notified_at=? WHERE id=?", [now, id]) } }
        reload()
        let out = SiteNotifications.shared.presenter, locked = isLocked()
        let showsName = SiteNotifications.showsProfile(locked: locked)   // «показывать имя профиля» — одна настройка на все уведомления
        func show(_ id: String, _ title: String, _ body: String, _ profile: String) {
            out.show(SiteNotificationContent(id: Self.notificationPrefix + id, title: title, body: body, thread: "reminders",
                                             silent: false, profile: profile, host: ""))
        }
        if due.count > Self.summaryAfter {
            show("summary", String(localized: "Напоминания"), String(localized: "Пора заняться профилями: \(due.count)"), "")
        } else {
            for r in due {
                let name = BrowserApp.shared.profiles.profile(r.profileID)?.name ?? ""
                if locked { show(r.id.uuidString, "Kaban", String(localized: "Есть напоминание"), "") }
                else { show(r.id.uuidString, showsName ? name : "Kaban", r.text.isEmpty ? String(localized: "Пора заняться этим профилем") : r.text, r.profileID.uuidString) }
            }
        }
    }

    private func arm() {
        timer?.invalidate()
        timer = nil
        lastActive = Set(active.map(\.id))
        guard !watch.isEmpty, let next = active.first(where: { !$0.notified && $0.due > clock() })?.due else { return }
        let t = Timer(timeInterval: max(1, next.timeIntervalSince(clock())), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send(); self?.deliver() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Нажали уведомление: «Главная» (запертый Kaban сначала спросит владельца).
    static func clicked() {
        NSApp.activate()
        ControlCenter.show(.today)
    }
}
