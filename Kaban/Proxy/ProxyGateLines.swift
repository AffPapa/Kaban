import AppKit
import SwiftUI

// MARK: - Строка в карточке профиля

/// Строка «прокси» в шапке карточки, под строкой прокси: что не так с прокси профиля и одна кнопка.
/// Всё в порядке — строки нет.
struct ProxyGateCardLine: View {
    let profile: Profile
    @State private var tick = 0

    struct Line: Equatable {
        enum Button: Equatable { case replace, assignFree, retry, edit, addProxy, undo, undoPick }
        var text: String
        var warn = true
        var button: Button?
    }

    /// Что показать для профиля. nil — строки нет.
    @MainActor static func line(for p: Profile) -> Line? {
        let app = BrowserApp.shared
        let gate = ProxyGate.shared
        let free = !gate.candidates(for: p.id).isEmpty
        guard p.proxyOnly else { return nil }
        guard let r = app.proxies.proxy(p.proxyID) else {
            return Line(text: String(localized: "Нет прокси — напрямую профиль не ходит"), button: free ? .assignFree : .addProxy)
        }
        if r.lastStatus == "fail" {
            // Причина в логине, пароле или типе — её чинит правка прокси, а не замена и не повторная проверка.
            let edit = ProxyTrouble.of(r)?.fixedByEditing == true
            return Line(text: String(localized: "Прокси не отвечает — профиль не откроет страницы"), button: edit ? .edit : free ? .replace : .retry)
        }
        if let text = gate.replaceLine(p.id) {
            // Прежний прокси уже у другого профиля — «Вернуть» не предлагаем: один прокси — один профиль.
            if gate.undoBlocked(p.id) { return Line(text: text + ". " + String(localized: "Прежний прокси уже занят"), warn: false) }
            return Line(text: text, warn: false, button: .undo)
        }
        if let text = gate.pickLine(p.id) { return Line(text: text, warn: false, button: .undoPick) }   // «+» сам взял свободный прокси
        return nil
    }

    static func title(_ b: Line.Button) -> String {
        switch b {
        case .replace: String(localized: "Заменить на свободный")
        case .assignFree: String(localized: "Дать свободный рабочий прокси")
        case .retry: String(localized: "Проверить ещё раз")
        case .edit: ProxyTrouble.editTitle
        case .addProxy: String(localized: "Добавить прокси…")
        case .undo, .undoPick: String(localized: "Вернуть")
        }
    }

    /// Подсказка кнопки (пустая — подсказка не нужна).
    static func hint(_ b: Line.Button) -> String {
        b == .undoPick ? String(localized: "Снять этот прокси: он снова свободен, а профиль будет ждать другого и напрямую в сеть не пойдёт") : ""
    }

    @MainActor static func perform(_ b: Line.Button, profileID: UUID) {
        switch b {
        case .replace, .assignFree: ProxyGate.shared.replaceFromUI(profileID)
        case .retry:
            if let pid = BrowserApp.shared.profiles.profile(profileID)?.proxyID { ProxiesWindow.model.check([pid]) }
        case .edit:
            if let pid = BrowserApp.shared.profiles.profile(profileID)?.proxyID { ProxyTrouble.edit(pid) }
        case .addProxy: ProxiesWindow.show()
        case .undo: ProxyGate.shared.undoReplaceFromUI(profileID)
        case .undoPick: ProxyGate.shared.undoPick(profileID)
        }
    }

    var body: some View {
        let _ = tick
        Group {
            if let line = Self.line(for: profile) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: line.warn ? "exclamationmark.triangle" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(line.warn ? Color.orange : Color.secondary).accessibilityHidden(true)
                    Text(line.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let b = line.button {
                        Button(Self.title(b)) { Self.perform(b, profileID: profile.id) }.buttonStyle(.hitLink(vertical: 5)).font(.caption).help(Self.hint(b))   // строки карточки идут плотно: по 5 точек вверх и вниз
                    }
                }
                .padding(.horizontal, 8)
                .accessibilityElement(children: .contain)
                if let r = BrowserApp.shared.proxies.proxy(profile.proxyID), let advice = r.advice {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: [r.lastError, advice].filter { !$0.isEmpty }.joined(separator: ". ")).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(6).fixedSize(horizontal: false, vertical: true)   // совет целиком: на двух строках обрывался на «Не помогло — с…»
                        Spacer(minLength: 4)
                        Button(ProxyTrouble.copyTitle) { ProxyTrouble.copyReport(r.id) }.buttonStyle(.hitLink(vertical: 5)).font(.caption)
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanProxyGateChanged)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .kabanProxiesChanged)) { _ in tick += 1 }
    }
}

// MARK: - Строка над таблицей профилей

/// Одна общая строка над таблицей: профили, оставшиеся без прокси (напрямую не ходят), и окна, не открытые
/// при восстановлении сеанса. Нечего сказать — строки нет.
struct ProxyGateSummaryLine: View {
    @ObservedObject private var model = ProxyGateSummaryModel.shared

    struct Summary: Equatable {
        var text: String
        /// Профили без прокси, которым прямой выход запрещён.
        var noProxy: [UUID]
        /// Профили, чьи окна отложены воротами.
        var held: [UUID]
    }

    @MainActor static func summary() -> Summary? {
        let app = BrowserApp.shared
        let noProxy = noProxy()
        // Отложенные окна, которые ещё ждут проверку, не считаем: они откроются сами.
        let held = app.windows.heldProfiles.filter { id in ProxyGate.shared.windowBlock(id).map { !$0.isWaiting } ?? false }.sorted { $0.uuidString < $1.uuidString }
        var parts: [String] = []
        if !held.isEmpty { parts.append(String(localized: "Не открыты при запуске: \(held.count) — прокси не отвечает")) }
        if !noProxy.isEmpty { parts.append(ProxyOrphans.reminder(noProxy.count)) }
        guard !parts.isEmpty else { return nil }
        return Summary(text: parts.joined(separator: " · "), noProxy: noProxy, held: held)
    }

    @MainActor private static var noProxyMemo: (profilesStore: ObjectIdentifier, profiles: Int, proxiesStore: ObjectIdentifier, proxies: Int, ids: [UUID])?
    /// Сколько раз профили перебирались заново (для проверок).
    @MainActor private(set) static var noProxyScans = 0

    /// Профили без прокси, которым прямой выход запрещён. Зависит от профилей и от того, какие прокси есть; итог
    /// проверки список не меняет — после итогов он берётся готовым, а не перебором всех профилей.
    @MainActor private static func noProxy() -> [UUID] {
        let app = BrowserApp.shared
        let ps = ObjectIdentifier(app.profiles), xs = ObjectIdentifier(app.proxies)
        if let m = noProxyMemo, m.profilesStore == ps, m.profiles == app.profiles.version, m.proxiesStore == xs,
           app.proxies.checkedOnly(since: m.proxies) != nil {
            noProxyMemo?.proxies = app.proxies.version
            return m.ids
        }
        noProxyScans += 1
        let ids = app.profiles.profiles.filter { $0.state == .active && $0.proxyOnly && app.proxies.proxy($0.proxyID) == nil }.map(\.id)
        noProxyMemo = (ps, app.profiles.version, xs, app.proxies.version, ids)
        return ids
    }

    var body: some View {
        Group {
            if let s = model.summary {
                HStack(spacing: 8) {
                    Image(systemName: "network.slash").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(s.text).font(.callout).monospacedDigit().summaryLineText()
                    Spacer(minLength: 0)
                    if !s.noProxy.isEmpty {
                        Button("Раздать свободные") { ProxyOrphans.dealFree(s.noProxy) }
                            .fixedSize().help("Каждому профилю без прокси — свой свободный рабочий прокси. Не хватит на всех — раздадим сколько есть")
                    }
                    Button("Показать") { ProxyOrphans.show(noProxy: s.noProxy, held: s.held) }.fixedSize()
                        .help("Оставить в таблице только эти профили")
                }
                .controlSize(.small)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.orange.opacity(0.10))
            }
        }
    }
}

/// Готовый итог для строки над таблицей профилей. Считается заново по рассылкам «ворота / прокси / профили
/// изменились», а строку будит, только когда итог стал другим: итог проверки одного прокси её не перерисовывает.
/// Пульт скрыт — не считается вовсе, ставится отметка «устарело»; при показе пульта — свежий (`ProxiesModel.pultShown`).
@MainActor
final class ProxyGateSummaryModel: ObservableObject {
    static let shared = ProxyGateSummaryModel()
    @Published private(set) var summary: ProxyGateSummaryLine.Summary?
    private(set) var stale = false
    /// Сколько раз итог пересчитывался (для тестов).
    private(set) var recounts = 0
    private var watch: [NSObjectProtocol] = []

    private init() {
        summary = ProxyGateSummaryLine.summary()
        for name in [Notification.Name.kabanProxyGateChanged, .kabanProxiesChanged, .kabanProfilesChanged] {
            watch.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed() }
            })
        }
    }

    /// Итоги проверки подряд пересчитываются пачкой (`CheckResultBatch`); «ворота / профили изменились» — сразу.
    func changed() {
        if ProfilesModel.pultHidden() { stale = true; return }
        if CheckResultBatch.shared.holds(.summary) { return }
        recount()
    }

    /// Пульт показали: данные менялись, пока он был скрыт, — пересчитать.
    func refreshIfStale() {
        guard stale, !ProfilesModel.pultHidden() else { return }
        recount()
    }

    private func recount() {
        stale = false
        recounts += 1
        let fresh = ProxyGateSummaryLine.summary()
        if fresh != summary { summary = fresh }
    }
}
