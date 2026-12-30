// «Не беспокоить»: на время и тихие часы по расписанию. Спрашивают уведомления и «Входящие».
import AppKit
import WebKit

extension Notification.Name {
    /// «Не беспокоить» включили, выключили или пришло время по расписанию.
    static let kabanQuietChanged = Notification.Name("kaban.quiet.changed")
}

/// Часы тишины «с — до» по местному времени. «С» позже «до» — через полночь.
struct QuietHours: Codable, Equatable, Sendable {
    var on = false
    /// Минуты от полуночи.
    var from = 23 * 60
    var to = 8 * 60

    init(on: Bool = false, from: Int = 23 * 60, to: Int = 8 * 60) {
        self.on = on
        self.from = min(max(from, 0), 1439)
        self.to = min(max(to, 0), 1439)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(on: (try? c.decode(Bool.self, forKey: .on)) ?? false, from: (try? c.decode(Int.self, forKey: .from)) ?? 23 * 60,
                  to: (try? c.decode(Int.self, forKey: .to)) ?? 8 * 60)
    }

    /// Промежуток тишины, в который попадает `date`; nil — сейчас не тихо, выключено или «с» равно «до».
    func interval(at date: Date, calendar: Calendar) -> DateInterval? {
        guard on, from != to else { return nil }
        for back in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: back, to: calendar.startOfDay(for: date)), let i = interval(startingOn: day, calendar),
                  i.start <= date, date < i.end else { continue }
            return i
        }
        return nil
    }

    /// Ближайшее начало тишины после `date`.
    func nextStart(after date: Date, calendar: Calendar) -> Date? {
        guard on, from != to else { return nil }
        for ahead in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: date)),
                  let s = Self.moment(from, on: day, calendar), s > date else { continue }
            return s
        }
        return nil
    }

    private func interval(startingOn day: Date, _ calendar: Calendar) -> DateInterval? {
        guard let start = Self.moment(from, on: day, calendar), let endDay = calendar.date(byAdding: .day, value: from < to ? 0 : 1, to: day),
              let end = Self.moment(to, on: endDay, calendar), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// Время суток в этот день — по часам на стене, а не «полночь плюс минуты»: в день перевода часов это разное.
    static func moment(_ minutes: Int, on day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }
}

/// Что записано о «Не беспокоить», и правила: когда тихо и до какого времени. Без часов и базы — проверяется отдельно.
struct QuietState: Codable, Equatable, Sendable {
    /// Включили вручную — до этого времени.
    var until: Date?
    var hours = QuietHours()
    /// Тишину по расписанию выключили сегодня раньше срока: до этого времени расписание не действует.
    var skipUntil: Date?

    init(until: Date? = nil, hours: QuietHours = QuietHours(), skipUntil: Date? = nil) {
        self.until = until
        self.hours = hours
        self.skipUntil = skipUntil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        until = try? c.decode(Date.self, forKey: .until)
        hours = (try? c.decode(QuietHours.self, forKey: .hours)) ?? QuietHours()
        skipUntil = try? c.decode(Date.self, forKey: .skipUntil)
    }

    /// Дольше суток вручную не включить: такая запись — след переведённых часов Mac, а не воля человека.
    static let longest: TimeInterval = 86_400

    /// До какого времени тихо; nil — сейчас не тихо.
    func end(at now: Date, calendar: Calendar) -> Date? {
        var ends: [Date] = []
        if let until, until > now, until.timeIntervalSince(now) <= Self.longest { ends.append(until) }
        if let i = hours.interval(at: now, calendar: calendar), !isSkipped(at: now) { ends.append(i.end) }
        return ends.max()
    }

    private func isSkipped(at now: Date) -> Bool {
        guard let skipUntil else { return false }
        return skipUntil > now && skipUntil.timeIntervalSince(now) <= Self.longest
    }

    /// Когда ответ «тихо или нет» сменится сам.
    func nextChange(after now: Date, calendar: Calendar) -> Date? {
        end(at: now, calendar: calendar) ?? hours.nextStart(after: now, calendar: calendar)
    }

    mutating func quiet(until date: Date) {
        until = date
        skipUntil = nil
    }

    /// Выключить сейчас. Идёт тишина по расписанию — она кончается только на этот раз, завтра расписание сработает.
    mutating func stop(at now: Date, calendar: Calendar) {
        until = nil
        skipUntil = hours.interval(at: now, calendar: calendar)?.end
    }

    /// Ближайшее «утро»: конец часов тишины, если они настроены, иначе 8:00.
    func morning(after now: Date, calendar: Calendar) -> Date {
        let minutes = hours.on ? hours.to : 8 * 60
        for ahead in 0...1 {
            if let day = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now)),
               let m = QuietHours.moment(minutes, on: day, calendar), m > now { return m }
        }
        return now.addingTimeInterval(8 * 3600)
    }
}

/// «Не беспокоить» Kaban: уведомления сайтов не показываются, фоновые мессенджеры не звучат, а числа непрочитанного
/// и «Входящие» продолжают копиться. На программы вокруг и на «Фокусирование» macOS не влияет.
@MainActor
final class DoNotDisturb: ObservableObject {
    static let shared = DoNotDisturb()
    static let key = "doNotDisturb"

    // Подменяется в тестах.
    var clock: () -> Date = { Date() }
    var calendar: () -> Calendar = { .current }

    @Published private(set) var state: QuietState
    /// Во «Входящих» открыта правка часов тишины.
    @Published var editsHours = false
    private var timer: Timer?
    private var wasOn = false

    init() {
        state = Self.load()
        wasOn = isOn
    }

    private static func load() -> QuietState { BrowserApp.shared.database.json(key) ?? QuietState() }

    var isOn: Bool { endsAt != nil }
    var endsAt: Date? { state.end(at: clock(), calendar: calendar()) }

    /// Запуск программы: ждать начала и конца часов тишины.
    func start() {
        arm()
        QuietSound.shared.start()
    }

    // MARK: - Действия

    func quietForHour() { change { $0.quiet(until: clock().addingTimeInterval(3600)) } }
    func quietUntilMorning() { change { $0.quiet(until: $0.morning(after: clock(), calendar: calendar())) } }
    func turnOff() { change { $0.stop(at: clock(), calendar: calendar()) } }
    /// Один переключатель: тихо — выключить, иначе — до утра.
    func toggle() { if isOn { turnOff() } else { quietUntilMorning() } }

    func setHours(_ h: QuietHours) {
        change {
            $0.hours = h
            $0.skipUntil = nil
        }
    }

    private func change(_ body: (inout QuietState) -> Void) {
        var s = state
        body(&s)
        if s != state {
            state = s
            BrowserApp.shared.database.setJSON(Self.key, s == QuietState() ? nil : s)
        }
        refresh()
    }

    /// Пересчитать «тихо или нет» (сработал таймер, Mac проснулся, раз в минуту) и сказать остальным, если ответ сменился.
    func refresh() {
        arm()
        let on = isOn
        guard on != wasOn else { return }
        wasOn = on
        objectWillChange.send()
        NotificationCenter.default.post(name: .kabanQuietChanged, object: self)
        QuietSound.shared.refresh()
    }

    private func arm() {
        timer?.invalidate()
        timer = nil
        guard let next = state.nextChange(after: clock(), calendar: calendar()) else { return }
        timer = .common(max(1, next.timeIntervalSince(clock()) + 0.5), repeats: false) { [weak self] in self?.refresh() }
    }

    /// Для проверок: перечитать запись из базы и забыть подмены.
    func resetForTests() {
        clock = { Date() }
        calendar = { .current }
        state = Self.load()
        editsHours = false
        refresh()
    }

    // MARK: - Подписи

    static func timeText(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// «23:00 – 8:00» — в виде, принятом на этом Mac.
    func hoursText(_ h: QuietHours) -> String {
        let cal = calendar(), day = cal.startOfDay(for: clock())
        let parts = [h.from, h.to].compactMap { QuietHours.moment($0, on: day, cal) }.map(Self.timeText)
        return parts.joined(separator: " – ")
    }

    /// «Тихо до 8:00»; nil — не тихо.
    var statusText: String? { endsAt.map { String(localized: "Тихо до \(Self.timeText($0))") } }
}

/// Звук страниц при «Не беспокоить»: мессенджеры и сайты с уведомлениями, на которые человек сейчас не смотрит,
/// ничего не проигрывают. Только разрешённое WebKit средство (`setAllMediaPlaybackSuspended`), страница не меняется.
/// Не трогаем: вкладку перед глазами, звонок и то, что уже играет, — и все остальные сайты (музыка, видео).
@MainActor
final class QuietSound {
    static let shared = QuietSound()
    /// Страницы, которые придержали мы: только их и отпускаем.
    private let held = NSHashTable<WKWebView>.weakObjects()
    private var watching: [NSObjectProtocol] = []

    func isHeld(_ wv: WKWebView) -> Bool { held.contains(wv) }

    func start() {
        guard watching.isEmpty else { return }
        watching = NotificationCenter.watch([NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]) { QuietSound.shared.refresh() }
        refresh()
    }

    /// Привести звук к состоянию «Не беспокоить». Дёшево: без тишины и без придержанных страниц не делает ничего.
    func refresh() {
        let quiet = DoNotDisturb.shared.isOn
        guard quiet || held.count > 0 else { return }
        var hosts: [UUID: Set<String>] = [:]
        func own(_ tab: BrowserTab) -> Set<String> {
            guard let id = tab.ref.profileID else { return [] }
            if let known = hosts[id] { return known }
            let found = MessengerStore.ownHosts(id)
            hosts[id] = found
            return found
        }
        for tab in Self.liveTabs() where tab.sleepCheck == nil {
            guard let wv = tab.webViewIfLoaded else { continue }
            if quiet, !SiteNotifications.isInFront(tab), SleepWatch.isWatched(tab, ownHosts: own(tab)) { hold(wv) } else { release(wv) }
        }
    }

    private func hold(_ wv: KabanWebView) {
        guard !held.contains(wv), wv.cameraCaptureState == .none, wv.microphoneCaptureState == .none else { return }
        Task { @MainActor [weak wv] in
            guard let wv, await wv.requestMediaPlaybackState() != .playing else { return }   // голосовое или видео дослушают
            guard DoNotDisturb.shared.isOn, let tab = wv.tab, !SiteNotifications.isInFront(tab), !self.held.contains(wv) else { return }
            self.held.add(wv)
            await wv.setAllMediaPlaybackSuspended(true)
        }
    }

    func release(_ wv: WKWebView) {
        guard held.contains(wv) else { return }
        held.remove(wv)
        wv.setAllMediaPlaybackSuspended(false, completionHandler: nil)
    }

    /// Вкладки окон и страницы окон «Мессенджеры».
    static func liveTabs() -> [BrowserTab] {
        BrowserApp.shared.windows.controllers.flatMap(\.tabs) + MessengersWindow.openModels.flatMap { Array($0.pages.values) }
            + Array(WorkChatsModel.shared.tabs.values) + ProfileSidePages.shared.liveTabs
    }
}
