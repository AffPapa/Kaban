import AppKit
import WebKit

/// Звук: «Выключить звук сайта» (на весь профиль, и для новых вкладок), «Где звук» и «Выключить звук везде» в ⌘K.
/// Решение хранится среди настроек сайта (`SiteSettingsStore`, ключ `mute`), применяет его сама вкладка (`BrowserTab.applySound`).
@MainActor
enum SiteSound {
    static let key = "mute"

    static func isMuted(_ ref: ProfileRef, host: String?) -> Bool {
        host != nil && BrowserApp.shared.siteSettings.value(ref, host: host, key: key) == "1"
    }

    static func setMuted(_ ref: ProfileRef, host: String?, _ on: Bool) {
        guard let host, !host.isEmpty else { return }
        BrowserApp.shared.siteSettings.set(ref, host: host, key: key, on ? "1" : nil)
        let site = SiteSettingsStore.normalizedHost(host)
        for tab in allTabs() where tab.ref == ref && SiteSettingsStore.normalizedHost(tab.host) == site { tab.applySound(); tab.notifyOwner() }
    }

    static func title(_ tab: BrowserTab) -> String {
        tab.isSiteMuted ? String(localized: "Включить звук сайта") : String(localized: "Выключить звук сайта")
    }

    /// Все живые вкладки программы: окна, мессенджеры профилей, рабочие чаты, страницы профилей в панели сайтов.
    static func allTabs() -> [BrowserTab] {
        let app = BrowserApp.shared
        var tabs = app.windows.controllers.flatMap(\.tabs)
        for p in app.profiles.profiles {
            if let m = MessengersWindow.model(profileID: p.id) { tabs.append(contentsOf: m.pages.values) }
        }
        return tabs + Array(WorkChatsModel.shared.tabs.values) + ProfileSidePages.shared.liveTabs
    }

    // MARK: ⌘K

    /// Вкладки, которые сейчас слышно. Спрашиваем сам WebKit; видео без звука и выключенное на странице не считаем.
    static func playing() async -> [BrowserTab] {
        var out: [BrowserTab] = []
        for tab in allTabs() where !tab.isSilenced {
            guard let web = tab.webViewIfLoaded, await web.requestMediaPlaybackState() == .playing else { continue }
            let silent = try? await web.callAsyncJavaScript(allSilentScript, arguments: [:], in: nil, contentWorld: .defaultClient)
            if silent as? Bool != true { out.append(tab) }
        }
        return out
    }

    /// Все играющие видео страницы — без звука. Играет не в самой странице (во вставке) — считаем, что звук есть.
    static let allSilentScript = """
    const p=[...document.querySelectorAll('video,audio')].filter(m=>!m.paused&&!m.ended);
    return p.length>0&&p.every(m=>m.muted||m.volume===0||m.webkitAudioDecodedByteCount===0);
    """

    /// «Где звук»: показать вкладку, которую слышно. Звучат несколько — каждое нажатие ведёт к следующей.
    static func showPlaying() async {
        let list = await playing()
        guard !list.isEmpty else { Toast.show("Сейчас нигде не играет звук", in: BrowserApp.shared.windows.frontmost?.window); return }
        let front = BrowserApp.shared.windows.keyBrowser?.selectedTab
        let next = list.firstIndex { $0 === front }.map { ($0 + 1) % list.count } ?? 0
        let tab = list[next]
        if let wc = tab.owner as? BrowserWindowController { wc.select(tab) }
        let window = tab.owner?.tabWindow(tab)
        KabanLock.shared.front(window, key: true)
        if list.count > 1 { Toast.show("Звук в нескольких вкладках: \(list.count). Повторите «Где звук», чтобы перейти к следующей", in: window) }
    }

    /// «Выключить звук везде»: у всех вкладок, которые сейчас слышно, — с «Вернуть».
    static func muteAll() async {
        let list = await playing()
        guard !list.isEmpty else { Toast.show("Сейчас нигде не играет звук", in: BrowserApp.shared.windows.frontmost?.window); return }
        list.forEach { $0.setMuted(true) }
        let weak = list.map { WeakTab(tab: $0) }
        UndoCenter.offer(String(localized: "Звук выключен у вкладок: \(list.count)"), actionName: String(localized: "выключение звука")) {
            weak.compactMap(\.tab).filter { !$0.isClosed }.forEach { $0.setMuted(false) }
        }
    }

    private struct WeakTab { weak var tab: BrowserTab? }

    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("whereSound", String(localized: "Где звук"), "speaker.wave.2",
                          ["звук", "играет", "музыка", "видео", "какая вкладка", "sound", "audio", "playing"]) { _ in Task { await showPlaying() } },
         QuickOpenCommand("muteAll", String(localized: "Выключить звук везде"), "speaker.slash",
                          ["звук", "тишина", "выключить звук", "mute", "silence", "sound"]) { _ in Task { await muteAll() } }]
    }
}

extension BrowserTab {
    /// Звук этого сайта выключен для всего профиля.
    var isSiteMuted: Bool { SiteSound.isMuted(ref, host: host) }
    /// Вкладку не слышно: выключили её саму или её сайт.
    var isSilenced: Bool { isMuted || isSiteMuted }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        applySound()
        notifyOwner()
    }

    /// Привести страницу к нужному звуку; спящей — после пробуждения (`didCommit`).
    func applySound() {
        guard let web = webViewIfLoaded else { return }
        let script = Self.soundScript(silent: isSilenced)
        web.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
        // Проигрыватель во вставке (iframe) — отдельный документ: из главного кадра его не видно. Вложенные кадры
        // называются сами (`PageTyper.frameScript`); кадр, появившийся позже, получает звук, когда назовётся.
        for frame in typingFrames { web.evaluateJavaScript(script, in: frame, in: .defaultClient, completionHandler: nil) }
    }

    /// Вложенный кадр назвался, а вкладку не слышно: его проигрыватель тоже молчит.
    func applySound(toNew frame: WKFrameInfo) {
        guard isSilenced else { return }
        webViewIfLoaded?.evaluateJavaScript(Self.soundScript(silent: true), in: frame, in: .defaultClient, completionHandler: nil)
    }

    /// Скрипт живёт в отдельном мире: сайт его не видит. Событие о смене громкости, вызванной нами, до сайта не доходит —
    /// иначе плеер запомнил бы «без звука» в своих настройках. Включаем обратно только то, что выключили сами:
    /// ролики, которые сайт сам пустил без звука, не заговорят. Само свойство `muted` странице прочитать можно —
    /// открытого способа заглушить WKWebView снаружи у macOS нет.
    static func soundScript(silent: Bool) -> String {
        """
        (()=>{let k=window.__kabanSound;
        if(!k){const ours=new WeakSet(),quiet=new WeakSet();
          k=window.__kabanSound={on:false,all:()=>document.querySelectorAll('video,audio'),
            mute(m){if(!m.muted){ours.add(m);quiet.add(m);m.muted=true}},
            back(m){if(ours.delete(m)&&m.muted){quiet.add(m);m.muted=false}}};
          window.addEventListener('volumechange',e=>{if(quiet.delete(e.target))e.stopImmediatePropagation()},true);
          window.addEventListener('play',e=>{if(k.on&&e.target.muted===false)k.mute(e.target)},true);
          new MutationObserver(()=>{if(k.on)k.all().forEach(k.mute)}).observe(document,{childList:true,subtree:true});}
        k.on=\(silent);k.all().forEach(\(silent)?k.mute:k.back);})();
        """
    }
}
