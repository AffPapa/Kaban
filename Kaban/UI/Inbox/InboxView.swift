import AppKit
import SwiftUI

/// Строка «Входящих»: профиль · сайт · сколько непрочитанного · когда.
struct InboxRow: Identifiable, Equatable {
    let id: String
    let profileID: UUID
    let profileName: String
    let profileIcon: String
    let color: ProfileColor
    let host: String
    /// 0 — числа в заголовке страницы нет, но сайт прислал уведомление.
    let count: Int
    let since: Date
    let tabID: UUID

    /// «3», «9999+» или «новое», когда числа нет.
    var countText: String {
        count <= 0 ? String(localized: "новое") : count > UnreadTitle.limit ? "\(UnreadTitle.limit)+" : String(count)
    }

    /// «только что», «5 мин назад», «2 ч назад» — на языке системы.
    func whenText(now: Date = Date()) -> String {
        let gap = now.timeIntervalSince(since)
        if gap < 60 { return String(localized: "только что") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: since, relativeTo: now)
    }
}

/// «Входящие» пульта: все «где новое» по всем профилям одним списком. Источник — `UnreadCenter.inbox`
/// (числа из заголовков открытых вкладок и уведомления сайтов); саму переписку Kaban не читает.
@MainActor
final class InboxModel: ObservableObject {
    static let shared = InboxModel()
    @Published private(set) var rows: [InboxRow] = []
    /// «Показывать число непрочитанного» включено в настройках.
    @Published private(set) var enabled = true
    private var changes: StoreChanges?
    /// Подмена в тестах: придуманное «Новое» для картинок.
    var fixedRows: [InboxRow]? { didSet { reload() } }

    init() {
        reload()
        changes = StoreChanges([.kabanUnreadChanged, .kabanProfilesChanged]) { [weak self] _ in self?.reload() }
    }

    func reload() {
        if let fixedRows { rows = fixedRows; enabled = true; return }
        let app = BrowserApp.shared
        let on = UnreadCenter.shared.isEnabled
        let fresh: [InboxRow] = UnreadCenter.shared.inbox.compactMap { item in
            if let c = WorkChatStore.shared.chat(item.profile) {
                return InboxRow(id: item.id, profileID: c.id, profileName: c.title, profileIcon: "💬", color: .gray,
                                host: item.host, count: item.count, since: item.since, tabID: item.tabID)
            }
            // Удалённый и удаляемый профиль во «Входящих» не показываем.
            guard let p = app.usableProfile(item.profile) else { return nil }
            return InboxRow(id: item.id, profileID: p.id, profileName: p.name, profileIcon: p.icon, color: p.color,
                            host: item.host, count: item.count, since: item.since, tabID: item.tabID)
        }
        if on != enabled { enabled = on }
        if fresh != rows { rows = fresh }
    }

    /// Щелчок по строке: окно профиля вперёд, вкладка выбрана. Вкладки уже нет — открывается окно профиля.
    @discardableResult
    func open(_ row: InboxRow) -> Bool {
        // Отметка «новое» снимается, когда страницу показали. Показать не дали (в колонке идёт звонок) — сообщение
        // не увидели, строка во «Входящих» остаётся.
        let seen = { UnreadCenter.shared.clearNotifications(tabID: row.tabID) }
        if WorkChatStore.shared.chat(row.profileID) != nil { seen(); WorkChatsModel.shared.reveal(row.profileID); return true }
        if let tab = TabReveal.tab(id: row.tabID, profile: row.profileID), !tab.isClosed {
            if TabReveal.reveal(tab) { seen(); return true }
            if ProfileSidePages.shared.tab(tab.id) === tab { return false }
        } else {
            seen()
        }
        guard BrowserApp.shared.usableProfile(row.profileID) != nil else { return false }
        BrowserApp.shared.windows.open(urls: [], in: .persistent(row.profileID))
        return false
    }

    /// Кнопка пустого состояния: включить число непрочитанного (то же, что выключатель в настройках).
    func enableCounts() {
        BrowserApp.shared.settings.showUnread = true
        UnreadCenter.shared.settingChanged()
        BrowserApp.shared.windows.controllers.forEach { $0.updateChrome() }
        reload()
    }
}

struct InboxView: View {
    @ObservedObject var model: InboxModel
    @ObservedObject private var quiet = DoNotDisturb.shared

    var body: some View {
        VStack(spacing: 0) {
            QuietBar(quiet: DoNotDisturb.shared)
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // «Не беспокоить» — в строке окна (`PaneTop`); правка часов — окошком у правого края под строкой окна.
        .overlay(alignment: .topTrailing) {
            Color.clear.frame(width: 1, height: 1).padding(.trailing, 60)
                .popover(isPresented: $quiet.editsHours, arrowEdge: .bottom) { QuietHoursEditor(quiet: quiet) }
        }
        .paneTop(.inbox, QuietMenu.top(quiet))
    }

    private var list: some View {
        Group {
            if !model.enabled {
                EmptyPane("Число непрочитанного выключено", "tray", "«Входящие» собираются из чисел непрочитанного в открытых вкладках. Сейчас они выключены в настройках.") {
                    Button("Включить") { model.enableCounts() }
                }
            } else if model.rows.isEmpty {
                EmptyPane("Нового нет", "tray", "Здесь появятся профили, в открытых вкладках которых есть непрочитанное или пришло уведомление сайта.") {
                    OpenProfileButton()
                }
            } else {
                // Раз в минуту «когда» пересчитывается само.
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    List(model.rows) { row in
                        Button { model.open(row) } label: { line(row, now: timeline.date) }
                            .buttonStyle(.plain)
                            .help("Открыть окно профиля на этой вкладке")
                    }
                    .listStyle(.inset)
                }
            }
        }
        .onAppear { model.reload() }
    }

    private func line(_ row: InboxRow, now: Date) -> some View {
        HStack(spacing: 10) {
            ProfileIconTile(icon: row.profileIcon, color: row.color, side: 22)
            Text(verbatim: row.profileName).lineLimit(1)
            Text(verbatim: row.host).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 12)
            Text(verbatim: row.countText)
                .font(.callout.monospacedDigit())
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            Text(verbatim: row.whenText(now: now)).foregroundStyle(.secondary).font(.callout)
                .frame(minWidth: 90, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
