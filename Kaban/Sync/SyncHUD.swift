import AppKit
import SwiftUI

/// Маленькая плавающая панель, пока идёт синхронизация: статус, главное окно (меняется здесь же), «Разложить сеткой», «Стоп».
/// Одна на приложение; позиция запоминается. Настройка синхронизатора — в разделе пульта.
@MainActor
enum SyncHUD {
    static let identifier = NSUserInterfaceItemIdentifier("KabanSyncHUD")
    private(set) static var panel: NSPanel?

    static var isVisible: Bool { panel?.isVisible == true }

    static func show() {
        let p = panel ?? FloatingPanel.make(String(localized: "Синхронизатор"), SyncHUDView(session: .shared),
                                            size: NSSize(width: 300, height: 150), style: .hudWindow, name: identifier.rawValue, corner: .topRight)
        panel = p
        // Запертый или скрытый Kaban панель не показывает (на ней главное окно и причина пропуска с подписями кнопок):
        // она убрана, как остальные окна, и вернётся после отпирания.
        guard KabanLock.shared.isOpen else { KabanLock.shared.vault.park(p, show: true); return }
        p.orderFrontRegardless()
    }

    static func hide() {
        panel?.orderOut(nil)
        SyncTextPanel.hide()
    }
}

struct SyncHUDView: View {
    @ObservedObject var session: SyncSession
    /// Открыта строка «Открыть адрес во всех».
    @State private var asksAddress = false
    @State private var address = ""
    @State private var addressProblem: String?

    private var leaderTitle: String {
        guard let l = session.leader else { return "—" }
        return ProfileNameMask.name(l.ref)
    }

    /// «Главное: Профиль 3 ▾» — выбрать, в каком окне работать; остальные повторяют.
    private var leaderMenu: some View {
        Menu {
            ForEach(session.followers, id: \.self) { wc in
                Button(ProfileNameMask.name(wc.ref)) { session.changeLeader(to: wc) }
            }
        } label: {
            Text("Главное: \(leaderTitle)").lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(session.followers.isEmpty)
        .help("Сменить главное окно: его действия повторяют остальные")
        .accessibilityLabel(Text("Главное окно: \(leaderTitle)"))
    }

    private var addressRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Адрес сайта", text: $address).textFieldStyle(.roundedBorder).onSubmit(openAddress)
                Button("Открыть", action: openAddress).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                Button { asksAddress = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless).accessibilityLabel(Text("Закрыть"))
            }
            if let addressProblem {
                Text(addressProblem).note(.orange)
            }
        }
    }

    private func openAddress() {
        addressProblem = session.openEverywhere(address)
        if addressProblem == nil { address = ""; asksAddress = false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: session.isPaused ? "pause.circle.fill" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(session.isPaused ? .orange : .green)
                // Строка одна: ход работы встаёт на место числа окон, панель не прыгает.
                if let p = session.progress {
                    Text("Окно \(min(p.done + 1, p.total)) из \(p.total)").fontWeight(.semibold).monospacedDigit()
                    Spacer()
                    Button("Прервать") { session.cancelPending() }
                        .controlSize(.small)
                        .help("Остановить начатое; синхронизация останется включённой")
                } else {
                    Text("Окон в синхронизации: \(session.isRunning ? session.followers.count + 1 : 0)")
                        .fontWeight(.semibold)
                }
            }
            .frame(minHeight: 20)
            leaderMenu
            if let reason = session.pausedReason {
                Text("На паузе: \(reason)").font(.caption).foregroundStyle(.orange)
            }
            if session.inFrame {
                Text("Встроенная страница: действия в ней не повторяются").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: session.tally).font(.caption).foregroundStyle(session.missed > 0 ? Color.orange : Color.secondary).monospacedDigit()
            if let stray = session.strayedNote {
                Text(verbatim: stray).font(.caption).foregroundStyle(.orange).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .help("В этих окнах не нашлось то, что вы нажали или заполнили в главном. Рамка такого окна жёлтая до следующего перехода по адресу")
            }
            if let why = session.missNote {
                Text(verbatim: why).font(.caption).foregroundStyle(.orange).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .help("Почему последнее действие не повторено. Кнопка с другой подписью, суммой или состоянием не нажимается")
            }
            Picker("Как повторять", selection: $session.order) {
                ForEach(SyncOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .disabled(session.progress != nil)
            .help("По очереди — окно за окном, со случайной паузой между ними")
            HStack {
                Button("Свой текст…") { SyncTextPanel.show() }
                    .help("Вставить в каждое окно свой текст")
                Menu("Вкладки") {
                    Button("Открыть адрес во всех…") { addressProblem = nil; asksAddress = true }
                    Button("Закрыть лишние вкладки во всех: \(session.extraTabsCount)") { session.closeExtraTabsEverywhere() }
                        .disabled(session.extraTabsCount == 0)
                }
                .fixedSize()
                .disabled(session.isPaused)
            }
            if asksAddress { addressRow }
            HStack {
                if session.isPaused { Button("Продолжить") { session.resume() } }
                Button("Разложить сеткой") { session.arrangeGrid() }
                Spacer()
                Button("Стоп", role: .destructive) { session.stop() }
            }
            HStack {
                Text("⌃⇧⌘S — остановить").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Настройки…") { ControlCenter.show(.sync) }
                    .buttonStyle(.hitLink).font(.caption2)
            }
        }
        .padding(12)
        .frame(width: 300)
    }
}
