import SwiftUI

/// Мягкая строка «копию базы давно не делали» на «Главной» (карточкой и над таблицей). Расписание копий не трогает:
/// только ведёт к «Сделать копию…» и прячется на `BackupReminder.quietDays` дней.
/// «Показываться ли» решается прямо при отрисовке (строка бывает пустой — см. `NoticeTick`).
struct BackupReminderLine: View {
    @ObservedObject var center: BackupCenter
    /// Сколько активных профилей; в тестах подменяется.
    var profiles: Int = PultScale.count
    var card = false

    init(center: BackupCenter = .shared, profiles: Int? = nil, card: Bool = false) {
        self.center = center
        self.profiles = profiles ?? PultScale.count
        self.card = card
    }

    var body: some View {
        let last = center.lastCopyAt
        if BackupReminder.shows(profiles: profiles, lastCopy: last, hiddenAt: center.reminderHiddenAt, now: center.now()) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(verbatim: BackupReminder.text(lastCopy: last)).foregroundStyle(.secondary).font(.callout)
                        .summaryLineText()
                    Spacer(minLength: 8)
                    Button("Сделать копию…") { BackupFlow.makeCopy() }
                        .buttonStyle(.hitLink)
                        .help("Сохранить копию базы в файл с паролем")
                    Button { center.reminderHiddenAt = center.now() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless)
                        .help("Напомнить через две недели")
                        .accessibilityLabel("Напомнить через две недели")
                }
                .padding(.horizontal, card ? 10 : 12).padding(.vertical, card ? 4 : 8)   // на «Главной» — тонкой строкой
                .background(card ? AnyShapeStyle(Color.primary.opacity(0.045)) : AnyShapeStyle(.bar), in: RoundedRectangle(cornerRadius: card ? 8 : 0, style: .continuous))
                if !card { Divider() }
            }
        }
    }
}
