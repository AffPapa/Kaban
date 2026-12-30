import Foundation

/// Действия со строкой напоминания: выполняются сразу, но возвращаются — кружок «Сделано» легко задеть случайно,
/// а разовое напоминание после него пропадает.
@MainActor
enum ReminderActions {
    static func done(_ id: UUID) {
        guard let r = ProfileReminders.shared.all.first(where: { $0.id == id }) else { return }
        let text = r.text.isEmpty ? String(localized: "Напоминание сделано") : String(localized: "Сделано: \(r.text)")
        undoable(r, text, String(localized: "отметку «Сделано»"),
                 restore: { BrowserApp.shared.profiles.journal.withdrawLast(r.profileID, .reminder, r.text) }) { ProfileReminders.shared.done(id) }
    }

    static func tomorrow(_ id: UUID) {
        guard let r = ProfileReminders.shared.all.first(where: { $0.id == id }) else { return }
        undoable(r, String(localized: "Напоминание перенесено на завтра"), String(localized: "перенос напоминания")) { ProfileReminders.shared.tomorrow(id) }
    }

    static func remove(_ id: UUID) {
        guard let r = ProfileReminders.shared.all.first(where: { $0.id == id }) else { return }
        undoable(r, String(localized: "Напоминание удалено"), String(localized: "удаление напоминания")) { ProfileReminders.shared.remove(id) }
    }

    static func open(_ profile: UUID) {
        BrowserApp.shared.windows.open(urls: [], in: .persistent(profile))
    }

    private static func undoable(_ old: ProfileReminder, _ message: String, _ name: String,
                                 restore: @escaping @MainActor () -> Void = {}, action: () -> Bool) {
        // База правку не приняла — напоминание прежнее: «Вернуть» предлагать нечего.
        guard action() else {
            Toast.showError(String(localized: "Не сохранилось — попробуйте ещё раз"), details: "", in: Toast.controlCenterWindow)
            return
        }
        UndoCenter.offer(message, actionName: name, profiles: [old.profileID]) {
            restore()
            ProfileReminders.shared.save([old])
        }
    }
}
