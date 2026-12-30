// Вкладка: спросить перед загрузкой файла и перед открытием другой программы.
import AppKit

// MARK: - Ворота: загрузка без нажатия и «Открыть в другом приложении?»

extension BrowserTab {
    /// Сайты, которым в этой вкладке разрешили загрузки без нажатия.
    var downloadHosts: Set<String> { gates.downloadHosts }

    /// Загрузка без нажатия пользователя — с вопросом (один вопрос за раз; «Разрешить» действует для сайта до закрытия вкладки).
    func allowDownload(gesture: Bool) async -> Bool {
        let site = host ?? ""
        if DownloadGate.allowsSilently(hadGesture: gesture, hostAllowed: gates.downloadHosts.contains(site)) { return true }
        guard !gates.downloadPromptOpen, owner?.tabWindow(self) != nil else { return false }
        gates.downloadPromptOpen = true
        defer { gates.downloadPromptOpen = false }
        let ok = await ask(TabQuestion(title: String(localized: "Сайт «\(site.isEmpty ? String(localized: "без адреса") : site)» хочет скачать файл"),
                                       message: String(localized: "Загрузка началась без вашего нажатия. Разрешить этому сайту скачивать файлы в этой вкладке?"),
                                       buttons: [String(localized: "Разрешить"), String(localized: "Отмена")], cancelIndex: 1, defaultIndex: nil)).button == 0
        if ok { gates.downloadHosts.insert(site) }
        return ok
    }

    /// «Открыть в другом приложении?» — внутри своей вкладки (не на всё окно), один вопрос за раз,
    /// не больше одного на нажатие пользователя и одного на страницу без нажатия; остальные попытки молча отменяются.
    func askExternal(_ url: URL) {
        let now = clock()
        let decision = ExternalOpenGate.decide(now: now, lastUserInput: webViewIfLoaded?.lastUserInput, lastPromptAt: gates.lastExternalPromptAt,
                                               promptOpen: gates.externalPromptOpen, askedWithoutGesture: gates.externalAskedWithoutGesture)
        guard decision != .ignore, owner?.tabWindow(self) != nil else { return }
        if decision == .askWithoutGesture { gates.externalAskedWithoutGesture = true }
        gates.externalPromptOpen = true
        gates.lastExternalPromptAt = now
        let q = TabQuestion(title: String(localized: "Открыть ссылку в другом приложении?"), message: url.absoluteString,
                            buttons: [String(localized: "Открыть"), String(localized: "Отмена")], cancelIndex: 1, defaultIndex: nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.ask(q).button == 0
            self.gates.externalPromptOpen = false
            if ok { NSWorkspace.shared.open(url) }
        }
    }

    /// Для тестов: открыт ли сейчас вопрос «Открыть в другом приложении?».
    var isAskingExternal: Bool { gates.externalPromptOpen }
}
