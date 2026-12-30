import AppKit
import SwiftUI

/// «Не беспокоить» в меню «Окно»: собирается при открытии, чтобы время и отметка были нынешними.
@MainActor
final class QuietMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = QuietMenuDelegate()

    static func addItems(to m: NSMenu) {
        let sub = NSMenu(title: String(localized: "Не беспокоить"))
        sub.delegate = shared
        m.addItem(.parent(sub.title, sub))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let quiet = DoNotDisturb.shared
        if let status = quiet.statusText {
            menu.addItem(.header(status))
            menu.addItem(ClosureMenuItem(title: "Выключить «Не беспокоить»") { quiet.turnOff() })
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(title: "На час") { quiet.quietForHour() })
        menu.addItem(ClosureMenuItem(plain: Self.morningTitle) { quiet.quietUntilMorning() })
        menu.addItem(.separator())
        var hours = quiet.state.hours
        let byHours = ClosureMenuItem(plain: Self.hoursTitle) { hours.on.toggle(); quiet.setHours(hours) }
        byHours.state = hours.on ? .on : .off
        menu.addItem(byHours)
        menu.addItem(ClosureMenuItem(title: "Изменить часы…") {
            quiet.editsHours = true
            ControlCenter.show(.inbox)
        })
    }

    static var morningTitle: String {
        let q = DoNotDisturb.shared
        return String(localized: "До утра (\(DoNotDisturb.timeText(q.state.morning(after: q.clock(), calendar: q.calendar()))))")
    }

    static var hoursTitle: String {
        let q = DoNotDisturb.shared
        return String(localized: "Каждый день \(q.hoursText(q.state.hours))")
    }
}

/// Строка над «Входящими» — только пока тихо: до какого времени и «Выключить». Тишины нет — строки нет
/// (пустая полоса над пустым разделом была лишней); само меню «Не беспокоить» стоит в панели инструментов раздела.
struct QuietBar: View {
    @ObservedObject var quiet: DoNotDisturb

    var body: some View {
        if let status = quiet.statusText {
            HStack(spacing: 8) {
                Image(systemName: "moon.fill").foregroundStyle(.indigo)
                Text(verbatim: status)
                Text("Новое копится здесь, звука и уведомлений нет.").foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Button("Выключить") { quiet.turnOff() }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
        }
    }
}

/// Кнопка «Не беспокоить» в строке окна «Входящих»: на час, до утра, по часам. Меню собирается при нажатии.
@MainActor
enum QuietMenu {
    /// Тихо — закрашенная луна, чтобы состояние читалось и без строки под панелью.
    static func symbol(quiet on: Bool) -> String { on ? "moon.fill" : "moon" }

    /// Что «Входящие» кладут в строку окна. Искать и создавать здесь нечего.
    static func top(_ quiet: DoNotDisturb) -> PaneTop {
        PaneTop(items: [.menu(String(localized: "Не беспокоить"), symbol: symbol(quiet: quiet.statusText != nil),
                              help: String(localized: "Не беспокоить: без звука и уведомлений на время"), titled: true) { menu(quiet) }])
    }

    static func menu(_ quiet: DoNotDisturb) -> NSMenu {
        var rows: [PaneTop.Row] = quiet.statusText != nil ? [.item(String(localized: "Выключить")) { quiet.turnOff() }, .separator] : []
        rows += [
            .item(String(localized: "На час")) { quiet.quietForHour() },
            .item(QuietMenuDelegate.morningTitle) { quiet.quietUntilMorning() },
            .separator,
            .item(QuietMenuDelegate.hoursTitle, on: quiet.state.hours.on) {
                var h = quiet.state.hours
                h.on.toggle()
                quiet.setHours(h)
            },
            .item(String(localized: "Изменить часы…")) { quiet.editsHours = true },
        ]
        return PaneTop.menu(rows)
    }
}

/// Правка часов тишины: «с» и «до».
struct QuietHoursEditor: View {
    @ObservedObject var quiet: DoNotDisturb

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DatePicker("С", selection: time(\.from), displayedComponents: .hourAndMinute).fixedSize()
                DatePicker("до", selection: time(\.to), displayedComponents: .hourAndMinute).fixedSize()
            }
            Text("Каждый день в эти часы — без звука и уведомлений. Числа непрочитанного обновляются как обычно.")
                .note()
            Button("Готово") { quiet.editsHours = false }.keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .frame(width: 290)
    }

    /// Поправили время — расписание включается само: иначе правка ничего бы не меняла.
    private func time(_ path: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        let cal = quiet.calendar()
        return Binding(get: {
            QuietHours.moment(quiet.state.hours[keyPath: path], on: cal.startOfDay(for: quiet.clock()), cal) ?? quiet.clock()
        }, set: { d in
            let c = cal.dateComponents([.hour, .minute], from: d)
            var h = quiet.state.hours
            h[keyPath: path] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            h.on = true
            quiet.setHours(h)
        })
    }
}
