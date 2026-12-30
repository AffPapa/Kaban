import AppKit
import SwiftUI

/// Выбор окон в разделе синхронизатора. Живёт вне вида: раздел перерисовывается при смене активного окна,
/// и выбор человека не должен при этом сбрасываться.
@MainActor
final class SyncSetup: ObservableObject {
    static let shared = SyncSetup()

    @Published var leaderID: ObjectIdentifier?
    /// Окна, с которых сняли галочку. Окна рабочих профилей отмечены сами — обычно синхронизируют все.
    @Published var excluded = Set<ObjectIdentifier>()
    /// Частные окна и окно основного профиля («Личный») сами НЕ отмечаются: набранный текст и пароли
    /// не должны повторяться в личном профиле — так связываются аккаунты. Их включают только галочкой.
    @Published var included = Set<ObjectIdentifier>()

    static func needsOptIn(_ wc: BrowserWindowController) -> Bool {
        wc.ref.isPrivate || wc.ref.profileID == BrowserApp.shared.defaultProfile.id
    }

    /// Отмеченные окна (главное — всегда среди них), в порядке списка.
    func chosen(in windows: [BrowserWindowController]) -> [BrowserWindowController] {
        windows.filter(isChosen)
    }

    func isChosen(_ wc: BrowserWindowController) -> Bool {
        let id = ObjectIdentifier(wc)
        if id == leaderID { return true }
        return Self.needsOptIn(wc) ? included.contains(id) : !excluded.contains(id)
    }

    func setChosen(_ wc: BrowserWindowController, _ on: Bool) {
        let id = ObjectIdentifier(wc)
        if on { excluded.remove(id); included.insert(id) }
        else { excluded.insert(id); included.remove(id); if leaderID == id { leaderID = nil } }
    }

    /// «Отметить все окна, кроме личных»: рабочие отмечены все, личные и частные — ни одно, даже отмеченное раньше
    /// галочкой. Главным личное окно тоже не остаётся: им становится первое рабочее.
    func chooseWork(in windows: [BrowserWindowController]) {
        excluded = []
        included = []
        if let l = windows.first(where: { ObjectIdentifier($0) == leaderID }), Self.needsOptIn(l) {
            leaderID = windows.first { !Self.needsOptIn($0) }.map(ObjectIdentifier.init)
        }
    }

    /// Уже так: все рабочие отмечены и ни одного личного — кнопке делать нечего.
    func isWorkOnly(in windows: [BrowserWindowController]) -> Bool {
        windows.allSatisfy { isChosen($0) != Self.needsOptIn($0) }
    }

    func makeLeader(_ wc: BrowserWindowController) {
        leaderID = ObjectIdentifier(wc)
        excluded.remove(ObjectIdentifier(wc))
    }

    /// Убрать закрытые окна; главное по умолчанию — переднее окно браузера (обычно в нём и собираются работать).
    func reconcile(windows: [BrowserWindowController], front: BrowserWindowController?) {
        let ids = Set(windows.map(ObjectIdentifier.init))
        excluded.formIntersection(ids)
        included.formIntersection(ids)
        if let l = leaderID, !ids.contains(l) { leaderID = nil }
        // Главным само становится переднее окно, но не «Личный» и не частное окно — их выбирают явно.
        let frontWC = front.flatMap { f in windows.first { $0 === f && !Self.needsOptIn($0) } }
        if leaderID == nil, let w = frontWC ?? windows.first(where: isChosen) {
            leaderID = ObjectIdentifier(w)
        }
    }

    /// Главное окно при запуске без вопроса: переднее окно рабочего профиля среди выбранных, иначе первое рабочее
    /// в порядке таблицы. «Личный» и частное окно главным сами не становятся — только если других нет.
    static func pickLeader(_ wcs: [BrowserWindowController], front: BrowserWindowController?) -> BrowserWindowController? {
        if let f = front, wcs.contains(where: { $0 === f }), !needsOptIn(f) { return f }
        return wcs.first { !needsOptIn($0) } ?? wcs.first
    }

    /// «Синхронизировать окна» с нижней полосы пульта: окна выбраны в таблице явно — разложить сеткой и запустить сразу.
    /// Главное окно меняется потом на плавающей панели («Главное: … ▾»).
    static func startNow(_ wcs: [BrowserWindowController], front: BrowserWindowController? = nil) {
        guard wcs.count >= 2, let leader = pickLeader(wcs, front: front) else { return }
        let s = shared
        // Профили отмечены в пульте явно — в разделе синхронизатора они тоже отмечены (и «Личный», если его выбрали).
        s.excluded = Set(BrowserApp.shared.windows.controllers.filter { w in !wcs.contains { $0 === w } }.map(ObjectIdentifier.init))
        s.included = Set(wcs.map(ObjectIdentifier.init))
        s.makeLeader(leader)
        SyncSession.shared.arrangeGrid([leader] + wcs.filter { $0 !== leader })
        SyncSession.shared.start(leader: leader, followers: wcs.filter { $0 !== leader })
    }

    /// Почему «Запустить» недоступна — пишем под кнопкой, а не заставляем гадать.
    static func startBlocker(windows: Int, hasLeader: Bool, chosen: Int) -> String? {
        if windows < 2 { return String(localized: "Нужно хотя бы два окна браузера — откройте ещё одно (обычно в другом профиле).") }
        if !hasLeader { return String(localized: "Выберите главное окно — «Сделать главным» у нужной строки.") }
        if chosen < 2 { return String(localized: "Отметьте хотя бы одно окно, которое будет повторять.") }
        return nil
    }
}

/// Окон меньше двух: синхронизатор тремя шагами, чем он отличается от сценария и одна кнопка.
struct SyncEmptyView: View {
    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Откройте два окна").font(.title2.weight(.semibold))
                Text("Синхронизатор повторяет действия одного окна в остальных. Откройте хотя бы два профиля.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).wrapped()
            }
            HowStepsRow(steps: SyncHowTo.steps)
            HStack(spacing: 6) {
                Text(verbatim: SyncHowTo.difference + ".").foregroundStyle(.secondary).lineLimit(1)
                Button("Открыть «Сценарии»") { ControlCenter.show(.scenarios()) }.buttonStyle(.hitLink())
            }
            Button("Открыть профили…") { ControlCenter.show(.profiles()) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .help("Отметьте профили в таблице и выберите «Синхронизировать окна»")
        }
        .frame(maxWidth: 720).padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Слова о синхронизаторе: для пустого раздела и для «Как это работает».
enum SyncHowTo {
    static var steps: [HowStep] {
        [HowStep(symbol: "rectangle.on.rectangle", title: String(localized: "Откройте окна"), text: String(localized: "Два профиля или больше, каждый в своём окне")),
         HowStep(symbol: "crown", title: String(localized: "Выберите главное"), text: String(localized: "Остальные отмеченные окна будут повторять за ним")),
         HowStep(symbol: "cursorarrow.click", title: String(localized: "Работайте"), text: String(localized: "Нажимайте и печатайте в главном окне. Пароль в каждом окне вводите сами"))]
    }
    static var difference: String { String(localized: "Синхронизатор повторяет сразу, сценарий — потом и по одному") }
}

struct SyncView: View {
    @ObservedObject var session: SyncSession
    @ObservedObject private var setup = SyncSetup.shared
    @State private var tick = 0

    private var windows: [BrowserWindowController] { BrowserApp.shared.windows.controllers }
    private func title(_ wc: BrowserWindowController) -> String {
        "\(ProfileNameMask.name(wc.ref)) — \(wc.selectedTab?.displayTitle ?? String(localized: "пусто"))"
    }

    private func profileDot(_ wc: BrowserWindowController) -> some View {
        let p = wc.ref.profileID.flatMap { BrowserApp.shared.profiles.profile($0) }
        return ProfileIconTile(icon: p?.icon ?? "🕶", color: p?.color ?? .gray)
    }

    var body: some View {
        let _ = tick
        let windows = windows
        let chosen = setup.chosen(in: windows)
        let leader = windows.first { ObjectIdentifier($0) == setup.leaderID }
        Form {
            if session.isRunning {
                Section {
                    Label(session.isPaused ? "На паузе: \(session.pausedReason ?? "")" : "Идёт: главное окно и повторяющих \(session.followers.count)",
                          systemImage: session.isPaused ? "pause.circle" : "dot.radiowaves.left.and.right")
                        .foregroundStyle(session.isPaused ? .orange : .green)
                    Text(verbatim: [session.tally, session.strayedNote, session.missNote].compactMap { $0 }.joined(separator: ". "))
                        .font(.caption).foregroundStyle(session.missed > 0 ? Color.orange : Color.secondary).summaryLineText()
                    Text("Пока идёт синхронизация, поверх окон висит маленькая панель: там же меняется главное окно и есть «Стоп».")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if session.isPaused { Button("Продолжить") { session.resume() } }
                        Button("Разложить сеткой") { session.arrangeGrid() }
                        Spacer()
                        Button("Стоп (⌃⇧⌘S)", role: .destructive) { session.stop() }
                    }
                }
            } else {
                Section {
                    if windows.count < 2 {
                        Text("Откройте хотя бы два окна (обычно — в разных профилях).").foregroundStyle(.secondary)
                        Button("Открыть профили…") { ControlCenter.show(.profiles()) }
                            .help("Отметьте профили в таблице и выберите «Синхронизировать окна»")
                    }
                    ForEach(windows, id: \.self) { wc in
                        let isLeader = leader === wc
                        HStack {
                            if isLeader {
                                // У главного вместо галочки — корона: снять его нельзя, только назначить другое.
                                Image(systemName: "crown.fill").foregroundStyle(Color.accentColor).frame(width: 16)
                                    .accessibilityHidden(true)
                            } else {
                                Toggle("", isOn: Binding(get: { setup.isChosen(wc) }, set: { setup.setChosen(wc, $0) }))
                                    .toggleStyle(.checkbox).labelsHidden()
                                    .accessibilityLabel(Text("Повторяет: \(title(wc))"))
                            }
                            profileDot(wc)
                            Text(title(wc)).lineLimit(1)
                            Spacer()
                            if isLeader {
                                Text("Главное").fontWeight(.semibold)
                                    .help("Действия в этом окне повторяют остальные")
                            } else {
                                Button("Сделать главным") { setup.makeLeader(wc) }.buttonStyle(.hitBorderless(glow: false)).foregroundStyle(Color.accentColor)
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                    if windows.contains(where: SyncSetup.needsOptIn) {
                        Text("Окна основного профиля и частные окна сами не отмечаются: набранный текст не попадёт в ваши личные аккаунты.")
                            .note()
                    }
                    if windows.count >= 2 {
                        HStack {
                            Button("Отметить все окна, кроме личных") { setup.chooseWork(in: windows) }.disabled(setup.isWorkOnly(in: windows))
                            Button("Снять все") { setup.excluded = Set(windows.map(ObjectIdentifier.init)).subtracting([setup.leaderID].compactMap { $0 }); setup.included = [] }
                                .disabled(chosen.count <= 1)
                        }
                        .controlSize(.small)
                    }
                } header: {
                    Text("Окна")
                } footer: {
                    if windows.count >= 2 {
                        Text("Отмечены все открытые окна. Снимите галочку с тех, где действия повторять не нужно.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("Что делаете в главном окне, повторяется в остальных. На полях пароля и оплаты синхронизация сама встаёт на паузу — их заполняйте в каждом окне вручную.")
                        .font(.caption).foregroundStyle(.secondary)
                    DisclosureRow("Дополнительно") {
                        HStack {
                            Text("Пауза перед повтором")
                            Spacer()
                            Text("от")
                            TextField("от", value: $session.minDelay, format: .number.precision(.fractionLength(0...2))).frame(width: 60).labelsHidden()
                            Text("до")
                            TextField("до", value: $session.maxDelay, format: .number.precision(.fractionLength(0...2))).frame(width: 60).labelsHidden()
                            Text("с")
                        }
                        .help("Повторяющие окна делают действие не сразу, а через случайную паузу из этого промежутка — так поведение больше похоже на человека")
                        Picker("Нажатия", selection: $session.clickMode) { ForEach(SyncSession.ClickMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    }
                }
                Section {
                    HowItWorksButton(steps: SyncHowTo.steps, note: SyncHowTo.difference)
                    Text("После запуска поверх окон появится маленькая панель: главное окно, «Разложить сеткой» и «Стоп» (или ⌃⇧⌘S).")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Разложить сеткой") { session.arrangeGrid(chosen) }
                            .disabled(chosen.count < 2)
                        Spacer()
                        // Без «основного действия»: Ввод в поле задержки не должен запускать синхронизацию.
                        Button("Запустить") {
                            guard let l = leader else { return }
                            session.start(leader: l, followers: chosen.filter { $0 !== l })
                        }
                        .keyboardShortcut(RobotView.runShortcut)
                        .help("Запустить синхронизацию (⌘↩)")
                        .disabled(leader == nil || chosen.count < 2)
                    }
                    if let why = SyncSetup.startBlocker(windows: windows.count, hasLeader: leader != nil, chosen: chosen.count) {
                        Text(why).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reconcile)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in tick += 1; reconcile() }
        .onReceive(NotificationCenter.default.publisher(for: .kabanWindowsChanged)) { _ in tick += 1; reconcile() }
    }

    private func reconcile() {
        setup.reconcile(windows: windows, front: BrowserApp.shared.windows.keyBrowser ?? BrowserApp.shared.windows.frontmost)
    }
}
