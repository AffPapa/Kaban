import AppKit
import SwiftUI

/// Вопрос «Открывать сайт мимо прокси?». Без ответа «да» сайт в список не попадает.
@MainActor
enum DirectSiteConsent {
    static func alert(site: String, profile: String) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = String(localized: "Открывать \(site) мимо прокси?")
        a.informativeText = String(localized: "Сайт \(site) и его поддомены увидят настоящий адрес этого Mac и смогут связать с ним профиль «\(profile)». Напрямую пойдут и кнопки, картинки и вставки этого сайта на чужих страницах, а имя сайта будет спрашиваться у обычной службы имён Mac, а не через прокси. Остальные сайты по-прежнему идут через прокси.")
        a.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\r"
        let go = a.addButton(withTitle: String(localized: "Показать настоящий адрес"))
        go.hasDestructiveAction = true
        go.keyEquivalent = ""
        return a
    }

    static func ask(host: String, profileID: UUID, window: NSWindow?) {
        guard let site = DirectSites.allowed(host) else { return }
        let a = alert(site: site, profile: ProfileNameMask.name(.persistent(profileID)))
        let answer: @MainActor (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertSecondButtonReturn else { return }
            guard DirectSites.shared.approve(profileID, host: site) else {
                Toast.show(verbatim: String(localized: "Не удалось записать: сайт по-прежнему идёт через прокси"), in: window, isError: true)
                return
            }
            BrowserApp.shared.reapplyProfile(profileID)
        }
        if let window, window.isVisible {
            a.beginSheetModal(for: window) { r in MainActor.assumeIsolated { answer(r) } }
        } else {
            answer(a.runModal())
        }
    }
}

extension DirectSiteConsent {
    /// «Вернуть через прокси»: вкладки пересоздаются уже без исключения. База отзыв не приняла — сайт всё равно
    /// уходит за прокси до конца запуска, а человеку говорим, что запись надо повторить.
    static func revoke(_ profileID: UUID, site: String, window: NSWindow?) {
        let saved = DirectSites.shared.remove(profileID, site: site)
        BrowserApp.shared.reapplyProfile(profileID)
        if !saved { Toast.show(verbatim: DirectSites.notSavedText, in: window, isError: true) }
    }
}

/// Строка в «Защите на этом сайте»: только у профиля с прокси и только у сайта, который можно исключить.
struct DirectSiteToggle: View {
    let ref: ProfileRef
    let host: String
    let window: NSWindow?
    let close: () -> Void
    @StateObject private var tick = NoticeTick(.kabanDirectSitesChanged)

    var body: some View {
        let _ = tick.value
        if let id = ref.profileID, BrowserApp.shared.profiles.profile(id)?.proxyID != nil, let name = DirectSites.allowed(host) {
            let on = DirectSites.shared.site(id, host: host)
            Toggle("Открывать мимо прокси", isOn: Binding(get: { on != nil }, set: { v in
                close()
                if v {
                    DirectSiteConsent.ask(host: name, profileID: id, window: window)
                } else if let on {
                    DirectSiteConsent.revoke(id, site: on, window: window)
                }
            }))
            if on != nil {
                Label("Сайт видит настоящий адрес этого Mac", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Карточка профиля, «Защита»: какие сайты идут мимо прокси. Таких нет — строки нет.
struct DirectSitesRow: View {
    let profileID: UUID
    @StateObject private var tick = NoticeTick(.kabanDirectSitesChanged)

    var body: some View {
        let _ = tick.value
        ForEach(DirectSites.shared.list(profileID), id: \.self) { site in
            LabeledContent {
                Button("Вернуть через прокси") { DirectSiteConsent.revoke(profileID, site: site, window: Toast.controlCenterWindow) }
            } label: {
                Label("\(site) — мимо прокси", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

extension AddressBar {
    /// Открытый сайт идёт мимо прокси — оранжевый значок у плашки профиля.
    static func directBadge(for tab: BrowserTab?) -> ProxyBadge? {
        guard let tab, let id = tab.ref.profileID, tab.context.proxy != nil,
              let site = DirectSites.shared.site(id, host: tab.host) else { return nil }
        return ProxyBadge(kind: .noProxy, symbol: "network.slash", label: String(localized: "Мимо прокси"),
                          tip: String(localized: "\(site) открыт мимо прокси: сайт видит настоящий адрес этого Mac.\nВернуть через прокси — в «Защите на этом сайте»."))
    }
}
