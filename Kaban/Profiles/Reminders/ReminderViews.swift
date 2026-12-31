import SwiftUI

/// Все напоминания (из «Дел» на «Главной»): просроченное, сегодняшнее и ближайшее.
struct TodayPane: View {
    @ObservedObject var reminders: ProfileReminders

    /// Верх раздела в строке окна: одна кнопка «Главная» — через общий верх (`PaneTop`), своей панели у раздела нет.
    @MainActor static func top(back: @escaping @MainActor () -> Void = { PultHistory.shared.leaveReminders() }) -> PaneTop {
        PaneTop(items: [.button(String(localized: "Главная"), symbol: "chevron.left", help: String(localized: "Вернуться на «Главную»"), action: back)])
    }

    var body: some View {
        let t = reminders.today
        Group {
            if t.count + t.later.count == 0 {
                ContentUnavailableView {
                    Label("На сегодня дел нет", systemImage: "checkmark.circle")
                } description: {
                    Text("Нажмите правой кнопкой на профиль в таблице и выберите «Напомнить…».")
                } actions: {
                    Button("Открыть профили…") { ControlCenter.show(.profiles()) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if t.count == 0 { Text("На сегодня дел нет").foregroundStyle(.secondary) }
                    section("Просрочено", t.overdue, late: true)
                    section("Сегодня", t.today, late: false)
                    section("Позже", t.later, late: false)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ list: [ProfileReminder], late: Bool) -> some View {
        if !list.isEmpty {
            Section(title) { ForEach(list) { ReminderRow(reminder: $0, late: late, showsProfile: true) } }
        }
    }
}

struct ReminderRow: View {
    let reminder: ProfileReminder
    var late = false
    var showsProfile = false

    var body: some View {
        let p = BrowserApp.shared.profiles.profile(reminder.profileID)
        HStack(spacing: 10) {
            Button { ReminderActions.done(reminder.id) } label: { Image(systemName: "circle") }
                .buttonStyle(.hitBorderless)
                .help("Сделано")
                .accessibilityLabel(Text("Сделано"))
            VStack(alignment: .leading, spacing: 2) {
                if showsProfile { Text(verbatim: "\(p?.icon ?? "") \(p?.name ?? "")").fontWeight(.medium).lineLimit(1) }
                if !reminder.text.isEmpty { Text(reminder.text).lineLimit(3) }
                HStack(spacing: 4) {
                    if late { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel(Text("Просрочено")) }
                    Text(reminder.due, format: .dateTime.day().month().hour().minute())
                        .foregroundStyle(late ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    if reminder.repeats != .none { (Text(Image(systemName: "repeat")) + Text(verbatim: " " + reminder.repeats.title)).foregroundStyle(.secondary) }
                }
                .font(.callout)
            }
            Spacer(minLength: 8)
            // Дело почти всегда — внутри профиля: главная кнопка открывает его окно, строка в списке — в меню «…».
            if showsProfile { Button("Открыть") { ReminderActions.open(reminder.profileID) }.help("Открыть окно профиля") }
            Menu {
                ReminderMenuItems(reminder: reminder, showsProfile: showsProfile)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(Text("Действия с напоминанием"))
        }
        .padding(.vertical, 2)
    }
}

struct ReminderMenuItems: View {
    let reminder: ProfileReminder
    let showsProfile: Bool

    var body: some View {
        if showsProfile {
            Button("Показать в списке профилей") { ControlCenter.show(.profiles(select: reminder.profileID)) }
            Divider()
        }
        Button("Сделано") { ReminderActions.done(reminder.id) }
        Button("Перенести на завтра") { ReminderActions.tomorrow(reminder.id) }
        Button("Изменить…") { ReminderEditor.show([reminder.profileID], editing: reminder) }
        Divider()
        Button("Удалить напоминание") { ReminderActions.remove(reminder.id) }
    }
}

/// Окошко «Напомнить»: когда, что сделать, повтор.
struct ReminderEditor: View {
    let title: String
    @State var due: Date
    @State var text: String
    @State var repeats: ProfileReminder.Repeat
    let onDone: (Date, String, ProfileReminder.Repeat) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).sheetTitle().lineLimit(1)
            Form {
                TextField("Что сделать", text: $text, prompt: Text("например: ответить клиенту"))
                DatePicker("Когда", selection: $due)
                Picker("Повтор", selection: $repeats) { ForEach(ProfileReminder.Repeat.allCases) { Text($0.title).tag($0) } }
            }
            if due < Date() {
                Text("Этот срок уже прошёл: напоминание сразу попадёт в «Просрочено».").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Отмена", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Напомнить") { onDone(due, text, repeats) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    /// Завтра в десять утра — обычный срок нового напоминания.
    static func defaultDue(_ now: Date, _ cal: Calendar) -> Date {
        let day = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
        return cal.date(bySettingHour: 10, minute: 0, second: 0, of: day) ?? day
    }

    @MainActor static func show(_ profiles: [UUID], editing: ProfileReminder? = nil) {
        guard !profiles.isEmpty, let host = ControlCenter.window else { return }
        let r = ProfileReminders.shared
        let name = profiles.count == 1 ? BrowserApp.shared.profiles.profile(profiles[0])?.name ?? "" : String(localized: "Профилей: \(profiles.count)")
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        // Лист держит свой вид, вид — замыкание закрытия: сам лист в нём слабо, иначе закрытый лист не уходит из памяти.
        let close = { [weak host, weak sheet] in if let sheet { host?.endSheet(sheet) } }
        let view = ReminderEditor(title: String(localized: "Напомнить: \(name)"), due: editing?.due ?? defaultDue(r.clock(), r.calendar()),
                                  text: editing?.text ?? "", repeats: editing?.repeats ?? .none, onDone: { due, text, rep in
            // База не приняла — лист остаётся открытым с набранным: можно нажать ещё раз.
            let saved: Bool
            if var e = editing {
                e.edit(due: due, text: text, repeats: rep)
                saved = r.save([e])
            } else { saved = r.add(profiles, due: due, text: text, repeats: rep) }
            guard saved else {
                Toast.showError(String(localized: "Не сохранилось — попробуйте ещё раз"), details: "", in: Toast.controlCenterWindow)
                return
            }
            close()
            MacStart.offerOnce(in: host)
        }, onCancel: close)
        sheet.contentViewController = NSHostingController(rootView: view)
        host.beginSheet(sheet)
    }
}

/// Карточка профиля: напоминания и журнал. Пусто — строк нет.
struct ProfileHistorySection: View {
    let profileID: UUID
    @ObservedObject private var reminders = ProfileReminders.shared
    @State private var open = false

    var body: some View {
        let mine = reminders.of(profileID)
        Section {
            ForEach(mine) { ReminderRow(reminder: $0) }
            Button("Напомнить…") { ReminderEditor.show([profileID]) }
            DisclosureRow("Журнал профиля", isExpanded: $open) { if open { ProfileJournalList(profileID: profileID) } }
        }
    }
}

struct ProfileJournalList: View {
    let profileID: UUID

    var body: some View {
        let events = BrowserApp.shared.profiles.journal.events(profileID)
        if events.isEmpty { Text("Пока пусто").foregroundStyle(.secondary) }
        ForEach(events) { e in
            HStack(alignment: .firstTextBaseline) {
                Text(Self.text(e)).lineLimit(2)
                Spacer(minLength: 8)
                Text(e.date, format: .dateTime.day().month().hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func text(_ e: ProfileJournal.Event) -> String {
        switch e.kind {
        case .created: return String(localized: "Создан")
        case .opened: return String(localized: "Открыт")
        case .warmed: return String(localized: "Прогрет")
        case .stage: return e.detail.isEmpty ? String(localized: "Этап снят") : String(localized: "Этап: \(ProfileStages.display(e.detail))")
        case .reminder: return e.detail.isEmpty ? String(localized: "Напоминание сделано") : String(localized: "Сделано: \(e.detail)")
        case .proxy:
            if e.detail.isEmpty { return String(localized: "Прокси снят") }
            guard let px = BrowserApp.shared.proxies.proxy(UUID(uuidString: e.detail)) else { return String(localized: "Прокси сменён (того прокси уже нет)") }
            return String(localized: "Прокси: \(px.display)")
        }
    }
}
