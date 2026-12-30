import AppKit
import SwiftUI

/// Поповер «Защита на этом сайте»: блокировщик, разрешения, масштаб, стереть данные (как меню сайта в Safari).
@MainActor
enum SiteShield {
    static func show(for wc: BrowserWindowController, relativeTo view: NSView) {
        guard let tab = wc.selectedTab, let host = tab.host, let view = wc.popoverAnchor(view, wc.addressBar) else { AppFocus.beep(); return }
        let p = NSPopover()
        p.behavior = .transient
        let content = NSHostingController(rootView: SiteShieldView(ref: wc.ref, host: host, tab: tab, wc: wc) { [weak p] in p?.close() })
        content.sizingOptions = .preferredContentSize   // раздел «Дополнительная защита» раскрылся — окошко выросло
        p.contentViewController = content
        p.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }
}

extension SiteShield {
    /// Переключатель блокировщика. false — менять нечего: это окошко при показе прочитало сохранённое значение,
    /// а не человек нажал, и страницу перезагружать незачем.
    @discardableResult
    static func setBlocker(_ on: Bool, ref: ProfileRef, host: String, tab: BrowserTab) -> Bool {
        let store = BrowserApp.shared.siteSettings
        guard store.blockerDisabled(ref, host: host) == on else { return false }
        store.setBlockerDisabled(ref, host: host, !on)
        tab.resetBlockerState()
        UnsentTextGuard.reload(tab)   // с набранным текстом — сначала вопрос
        return true
    }

    /// Строка о соединении и сертификате: «Соединение защищено · сертификат example.com, выдан R11».
    static func certificateLine(_ tab: BrowserTab) -> (text: String, symbol: String, ok: Bool)? {
        let sec = AddressBar.security(scheme: tab.url?.scheme, onlySecure: tab.webViewIfLoaded?.hasOnlySecureContent ?? false)
        guard let label = sec.label, let symbol = sec.symbol else { return nil }
        var text = label
        if sec != .insecure, let trust = tab.webViewIfLoaded?.serverTrust,
           let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first {
            let subject = (SecCertificateCopySubjectSummary(leaf) as String?) ?? ""
            let issuer = chain.count > 1 ? ((SecCertificateCopySubjectSummary(chain[1]) as String?) ?? "") : ""
            if !subject.isEmpty { text += " · " + String(localized: "сертификат \(subject)") }
            if !issuer.isEmpty { text += ", " + String(localized: "выдан \(issuer)") }
        }
        return (text, symbol, sec == .secure)
    }
}

struct SiteShieldView: View {
    let ref: ProfileRef
    let host: String
    let tab: BrowserTab
    let wc: BrowserWindowController
    let close: () -> Void
    @State private var blockerOn = true
    @State private var perms: [SitePermission: PermissionDecision] = [:]
    /// «Предлагать сохранить пароль» на этом сайте: выключено, если нажали «Никогда для этого сайта».
    @State private var offerPasswords = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SiteSettingsStore.normalizedHost(host)).font(.headline)
            Text("Профиль: \(ProfileNameMask.name(ref))").font(.caption).foregroundStyle(.secondary)
            if let line = SiteShield.certificateLine(tab) {
                Label(line.text, systemImage: line.symbol).font(.caption).foregroundStyle(line.ok ? Color.secondary : Color.orange)
            }
            if let proxy = tab.context.proxy, ref.profileID.flatMap({ DirectSites.shared.site($0, host: host) }) == nil {
                Label("Через прокси \(proxy.display)", systemImage: "network").font(.caption)
            }
            if tab.context.leakGuardActive {
                Label("Защита от утечек включена", systemImage: "checkmark.shield").font(.caption).foregroundStyle(.green)
            }
            DirectSiteToggle(ref: ref, host: host, window: wc.window, close: close)   // «Открывать мимо прокси»
            Divider()
            Toggle("Блокировать рекламу и трекеры", isOn: $blockerOn)
                .onChange(of: blockerOn) { _, v in SiteShield.setBlocker(v, ref: ref, host: host, tab: tab) }
            ForEach([SitePermission.camera, .microphone, .location, .notifications, .popups], id: \.self) { p in
                Picker(p.title, selection: Binding(get: { perms[p] ?? .ask }, set: { v in
                    perms[p] = v
                    BrowserApp.shared.siteSettings.setPermission(ref, host: host, p, v)
                    if p == .location || p == .notifications { SiteData.refreshScripts(ref) }
                    if p == .popups { tab.applyPopupPolicy() }
                    if v == .deny { LivePages.stopCapture(ref, host: host, p) }   // запрет действует сразу, а не со следующего вопроса
                })) {
                    Text("Спрашивать").tag(PermissionDecision.ask)
                    Text("Разрешить").tag(PermissionDecision.allow)
                    Text("Запретить").tag(PermissionDecision.deny)
                }
            }
            if let pid = ref.profileID {
                Toggle("Предлагать сохранить пароль", isOn: $offerPasswords)
                    .onChange(of: offerPasswords) { _, v in BrowserApp.shared.passwords.setNeverSave(pid, host: host, !v) }
            }
            StrictSiteRows(ref: ref, host: host, tab: tab)
            Divider()
            HStack {
                Button("Масштаб −") { tab.zoom(-1) }
                Text("\(Int((tab.webViewIfLoaded?.pageZoom ?? 1) * 100))%").monospacedDigit()
                Button("+") { tab.zoom(1) }
                Spacer()
            }
            Button(SiteCache.siteTitle) {
                close()
                Task { await SiteCache.run(tab, wholeProfile: false) }
            }
            .help("Сайт сломался или показывает старое — начните с этого")
            Button("Стереть данные этого сайта в профиле", role: .destructive) {
                close()
                wc.clearSiteData(of: tab)   // той вкладки, для которой открыли окошко
            }
        }
        .padding(16)
        .frame(width: 330)
        .onAppear {
            blockerOn = !BrowserApp.shared.siteSettings.blockerDisabled(ref, host: host)
            for p in SitePermission.allCases { perms[p] = BrowserApp.shared.siteSettings.permission(ref, host: host, p) }
            if let pid = ref.profileID { offerPasswords = !BrowserApp.shared.passwords.isNeverSave(pid, host: host) }
        }
    }
}
