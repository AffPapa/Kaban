// Вкладка: сообщения от скриптов страницы (значок сайта, поля пароля, жесты).
import WebKit

// MARK: - Сообщения со страницы (PageBridgeScript): вход, синхронизатор, ссылка под курсором, значок сайта

extension BrowserTab {
    func handleBridge(_ body: Any, frame: WKFrameInfo? = nil) {
        guard let m = body as? [String: Any], let type = m["type"] as? String else { return }
        // Во вложенном кадре печатали: запоминается сам кадр (без текста), чтобы спросить его о набранном.
        // Сообщению одному не верим: текст, который кадр вставил себе сам, движок тоже выдаёт за ввод человека. Нужно ещё
        // настоящее нажатие клавиши или мыши в этой странице, только что.
        // Вложенный кадр назвался (`PageTyper.frameScript`): по нему «Напечатать из буфера» проверяет поле внутри кадра.
        if type == "frame" {
            if let frame, !frame.isMainFrame, typingFrames.count < PageTyper.maxFrames { typingFrames.append(frame); applySound(toNew: frame) }
            return
        }
        if type == "draft" {
            if let at = webViewIfLoaded?.lastUserInput, Date().timeIntervalSince(at) <= DraftFrames.humanWindow {
                DraftFrames.note(frame, doc: m["doc"] as? String ?? "", in: self)
            }
            return
        }
        if ref.workChatID != nil, type != "ctx" {
            // Страница панели сообщает программе только число непрочитанного и адрес значка сайта — из главного кадра.
            // Окно входа (`SidePagePopup`) не сообщает и этого.
            guard frame?.isMainFrame ?? true, !SidePagePopup.owns(self) else { return }
            switch type {
            case "badge": SidePageSite.noteOwnBadge(self); noteBadge((m["n"] as? NSNumber)?.intValue ?? 0)
            case "unread": SidePageSite.noteRuleCount((m["n"] as? NSNumber)?.intValue ?? 0, from: self)
            case "icon": SidePageSite.noteIcon(m["href"] as? String ?? "", from: self)
            default: break
            }
            return
        }
        if type == "login" {
            guard case .persistent(let pid) = ref, !SmokeTest.isActive, BrowserApp.shared.settings.offerSavePasswords, canUsePasswords,
                  let host = url?.host, let pwd = m["pwd"] as? String, !pwd.isEmpty else { return }
            // Вход из фрейма чужого сайта (и из пустого окна, куда пишет открывший его сайт) не сохраняем под адресом главной страницы.
            if let f = frame {
                let o = f.securityOrigin
                guard ["http", "https"].contains(o.protocol.lowercased()), PasswordStore.normalize(o.host) == PasswordStore.normalize(host) else { return }
            }
            let user = m["user"] as? String ?? ""
            if BrowserApp.shared.passwords.isKnown(pid, host: host, username: user, password: pwd) { return }
            PasswordPrompt.offerSave(profileID: pid, host: host, username: user, password: pwd, tab: self,
                                     place: frame.flatMap { LoginPlace($0.securityOrigin) } ?? LoginPlace(url))
            return
        }
        if type == "sync" {
            SyncSession.shared.handle(m, from: self)
            if m["ev"] as? String == "ready" { ScenarioRecorder.shared.pageReady(self) }
            return
        }
        if type == "scn" { ScenarioRecorder.shared.handle(m, from: self); return }
        if type == "geo-ask" {
            GeoQuestion.requested(by: self, frame: frame)
            return
        }
        if type == "tr" { PageTranslation.of(self).pageHasMore(); return }   // переведённая страница показала новый текст
        if type == "ctx" {
            lastContextLink = (m["href"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            return
        }
        if type == "page" {
            // Вкладка без сети (профиль удалён или ворота прокси закрыты) значков не грузит: это был бы запрос от имени профиля.
            if context.isUnavailable { return }
            hasPasswordField = (m["hasPassword"] as? Bool) ?? false
            let icons = (m["icons"] as? [[String: String]]) ?? []
            // Адрес значка задаёт страница: берём первый, который можно запрашивать (`FaviconLoader.allowed`).
            let page = url
            let best = icons.compactMap { $0["href"].flatMap(URL.init(string:)) }.first { FaviconLoader.allowed($0, page: page) }
            let fallback = url.flatMap { u -> URL? in
                guard let s = u.scheme, s.hasPrefix("http") else { return nil }
                var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
                c?.path = "/favicon.ico"; c?.query = nil; c?.fragment = nil
                return c?.url
            }
            if let icon = best ?? fallback, icon != faviconURL, FaviconLoader.allowed(icon, page: page) {
                faviconURL = icon
                FaviconLoader.shared.load(icon, ref: ref, proxy: context.proxy, language: context.language) { [weak self] img in
                    guard let self, self.faviconURL == icon else { return }   // пока грузился, вкладка ушла на другой сайт
                    self.favicon = img
                    self.notifyOwner()
                }
            }
        }
    }
}
