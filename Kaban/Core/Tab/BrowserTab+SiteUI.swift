// Вкладка: всплывающие окна сайта, вопросы сайта, выбор файла, доступ к камере и микрофону.
import AppKit
import WebKit

// MARK: - WKUIDelegate: окна сайта, alert/confirm/prompt, выбор файла, камера и микрофон

extension BrowserTab: WKUIDelegate {
    /// Всплывающие окна: «Разрешить» — сайт может открывать окна и без нажатия; иначе как в Safari — только по нажатию.
    func applyPopupPolicy() {
        guard let webView = webViewIfLoaded else { return }
        let allow = BrowserApp.shared.siteSettings.permission(ref, host: webView.url?.host, .popups) == .allow
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = allow
    }

    /// Всплывающее окно и target=_blank: ОБЯЗАТЕЛЬНО используем конфигурацию от WebKit (window.opener, вход через окна).
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // «Запретить»: окна скриптом не открываются совсем (обычные ссылки target=_blank работают).
        if action.navigationType != .linkActivated, BrowserApp.shared.siteSettings.permission(ref, host: host, .popups) == .deny {
            owner?.tab(self, blockedPopupTo: action.request.url)
            return nil
        }
        lastPopupWasScripted = action.navigationType != .linkActivated
        let tab = owner?.tab(self, openNewTabWith: configuration, request: action.request, background: false)
        if let tab, action.navigationType != .linkActivated {   // окно открыл скрипт: у него есть window.opener
            tab.openerTab = self
            scriptedPopups.add(tab)
        }
        return tab?.webViewIfLoaded
    }

    func webViewDidClose(_ webView: WKWebView) { owner?.tabRequestsClose(self) }

    /// Подпись вопроса сайта: «Сайт example.com сообщает» — чтобы было видно, что пишет страница, а не Kaban.
    private static func siteTitle(_ frame: WKFrameInfo) -> String {
        let h = frame.securityOrigin.host
        return h.isEmpty ? String(localized: "Сообщение страницы") : String(localized: "Сайт \(h) сообщает")
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(TabQuestion(title: Self.siteTitle(frame), message: message, buttons: [String(localized: "ОК")], cancelIndex: 0))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let a = await ask(TabQuestion(title: Self.siteTitle(frame), message: message,
                                      buttons: [String(localized: "ОК"), String(localized: "Отмена")], cancelIndex: 1))
        return a.button == 0 && !a.cancelled
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let a = await ask(TabQuestion(title: Self.siteTitle(frame), message: prompt, input: .text(defaultText ?? ""),
                                      buttons: [String(localized: "ОК"), String(localized: "Отмена")], cancelIndex: 1))
        return a.button == 0 && !a.cancelled ? a.text : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        if let dir = MaterialsFolder.panelDirectory() { p.directoryURL = dir }   // папка материалов — общая для всех профилей
        guard let w = owner?.tabWindow(self) else { return p.runModal() == .OK ? p.urls : nil }
        return await withCheckedContinuation { cont in
            p.beginSheetModal(for: w) { r in cont.resume(returning: r == .OK ? p.urls : nil) }
        }
    }

    /// Чьё это разрешение — строка под вопросом о камере и микрофоне. Страница панели — не профиль: называем её саму.
    var mediaQuestionOwner: String {
        ref.workChatID == nil ? String(localized: "Профиль: \(ProfileNameMask.name(ref))")
            : String(localized: "Страница панели: \(BrowserApp.shared.profileName(ref))")
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        let perms: [SitePermission] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        let store = BrowserApp.shared.siteSettings
        let decisions = perms.map { store.permission(ref, host: origin.host, $0) }
        // Сервис на другом порту того же сервера запомненным «Разрешить» не пользуется (`mediaMemoryCovers`).
        let remembered = SiteSettingsStore.mediaMemoryCovers(scheme: origin.`protocol`, port: origin.port)
        if remembered, decisions.allSatisfy({ $0 == .allow }) { return .grant }
        if decisions.contains(.deny) { return .deny }
        let a = await ask(TabQuestion(title: String(localized: "Сайт «\(origin.host)» просит доступ: \(perms.map(\.title).joined(separator: " и "))"),
                                      message: mediaQuestionOwner,
                                      input: .checkbox(String(localized: "Запомнить для этого сайта"), true),
                                      buttons: [String(localized: "Разрешить"), String(localized: "Запретить")], cancelIndex: 1, defaultIndex: nil))
        let ok = a.button == 0 && !a.cancelled
        if a.checked, !a.cancelled, remembered || !ok { perms.forEach { store.setPermission(ref, host: origin.host, $0, ok ? .allow : .deny) } }
        return ok ? .grant : .deny
    }
}
