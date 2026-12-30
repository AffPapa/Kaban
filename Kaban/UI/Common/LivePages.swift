import AppKit
import WebKit

/// Все живые страницы программы — вкладки окон, страницы панели, окна входа — для того, что касается каждой из них.
@MainActor
enum LivePages {
    static var all: [BrowserTab] { QuietSound.liveTabs() + SidePagePopup.all.map(\.tab) }

    /// Сайту запретили камеру или микрофон: идущая съёмка и запись на его страницах в этом профиле останавливаются.
    static func stopCapture(_ ref: ProfileRef, host: String, _ p: SitePermission) {
        guard p == .camera || p == .microphone else { return }
        let site = SiteSettingsStore.normalizedHost(host)
        for t in all where t.ref == ref && SiteSettingsStore.normalizedHost(t.host) == site {
            guard let wv = t.webViewIfLoaded else { continue }
            if p == .camera, wv.cameraCaptureState != .none { wv.setCameraCaptureState(.none) }
            if p == .microphone, wv.microphoneCaptureState != .none { wv.setMicrophoneCaptureState(.none) }
        }
    }

    /// Режим разработчика включили или выключили. Переписка рабочего чата инспектору не открывается никогда.
    static func applyInspector() {
        let on = BrowserApp.shared.settings.developerMode
        for t in all { t.webViewIfLoaded?.isInspectable = on && t.ref.workChatID == nil }
    }
}
