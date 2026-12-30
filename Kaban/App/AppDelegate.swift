// Вход в программу: запуск, открытие ссылок и файлов, выход. Сервисы поднимает `BrowserApp`.
import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        AppFocus.prepareLaunch()
        LaunchClock.mark("main")
        let app = NSApplication.shared
        LaunchClock.mark("NSApplication")
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(AppFocus.launchPolicy)
        app.run()
    }

    private var pendingURLs: [URL] = []
    private var launched = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenuBuilder.build()
        LaunchClock.mark("главное меню")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // WebKit поднимается самым первым, до чтения базы и возврата окон (KK40): общие процессы греются, пока читается база,
        // и первое окно профиля — и восстановленное, и пустое — открывается уже не «холодным».
        WebKitWarmup.start()
        LaunchClock.mark("разогрев WebKit")
        _ = BrowserApp.shared
        LaunchClock.mark("база и хранилища")
        BrowserApp.shared.start()
        UnsentTextGuard.watchPowerOff()
        KabanLock.shared.startAtLaunch()   // замок включён — Kaban заперт ещё до первого окна
        SiteNotifications.shared.startAtLaunch()   // нажатия на уведомления сайтов; разрешение у системы здесь не спрашивается
        launched = true
        if let smoke = SmokeTest.requestedURL() {
            BrowserApp.shared.windows.openWindow(profile: nil, urls: [smoke], clean: true)
            SmokeTest.arm()
        } else if !pendingURLs.isEmpty {
            BrowserApp.shared.restoreSavedWindows()   // Kaban открыли ссылкой: прошлые вкладки на месте, ссылка — к ним
            BrowserApp.shared.openExternal(urls: pendingURLs)
        } else {
            BrowserApp.shared.restoreOrOpenFirstWindow()
            LaunchClock.mark("окно профиля")
            ControlCenter.restoreAtLaunch()
            LaunchClock.mark("пульт")
            FirstRun.show(withSheet: NSClassFromString("XCTestCase") == nil)
            WhatsNew.launched()
            #if DEBUG
            if DemoSeed.requested { Task { await DemoSeed.run(); ControlCenter.show(.profiles()) } }
            #endif
        }
        let openedByLink = !pendingURLs.isEmpty
        pendingURLs.removeAll()
        // Сеанс сохраняется и по ходу работы, а не только при выходе (проверочный запуск и тесты — не трогаем).
        if !SmokeTest.isActive, NSClassFromString("XCTestCase") == nil { SessionAutosaver.shared.start(changed: openedByLink) }
        if KabanLock.shared.gate("profileFilesAtLaunch", ask: false, later: { ProfileFileImport.didFinishLaunching() }) { ProfileFileImport.didFinishLaunching() }
        MacSleep.shared.start()
        RobotScheduler.shared.start()
        AutoWarm.shared.start()
        AutoUpkeep.shared.start()
        BackupCenter.shared.start()   // итог замены данных из копии и копия по расписанию
        // Почта: настоящий двигатель и его очередь. Временная почта при запуске в сеть не ходит: её запросы идут с адреса
        // сети этого Mac, поэтому опрос начинается, только когда человек сам открыл раздел в этом сеансе (`sectionOpened`).
        if !SmokeTest.isActive, NSClassFromString("XCTestCase") == nil {
            MailEngineHub.shared = MailEngineLive()
            MailEngineHub.shared.start()
        }
        LaunchClock.mark("службы и почта")
        MenuBarIcon.shared.refresh()
        AppFocus.activate()
        KabanLock.shared.launchFinished()   // запертому — сразу запрос Touch ID
        LaunchClock.finish()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Файл профиля (.kabanprofile) — импорт в пульт, а не вкладка с куки.
        let files = urls.filter(ProfileFileImport.isProfileFile)
        if files.isEmpty || KabanLock.shared.gate(nil, later: { ProfileFileImport.open(files, confirm: true) }) { ProfileFileImport.open(files, confirm: true) }
        let web = urls.filter { ["http", "https", "file"].contains($0.scheme?.lowercased() ?? "") && !ProfileFileImport.isProfileFile($0) }
        if launched { BrowserApp.shared.openExternal(urls: web) } else { pendingURLs.append(contentsOf: web) }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { DockMenu.build() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if KabanLock.shared.handleReopen() { return false }   // скрыт или заперт: сначала возврат (и подтверждение)
        if !flag {
            if BrowserApp.shared.profiles.active.count > 1 { ControlCenter.show() }
            else { BrowserApp.shared.windows.openWindow(profile: nil, urls: []) }
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !BackupCenter.isRelaunching else { prepareToQuit(); Self.endScenarioPass(); return .terminateNow }
        guard DocStore.shared.confirmsQuit() else { return .terminateCancel }
        guard NoteDocuments.shared.confirmsQuit() else { return .terminateCancel }   // заметка не записалась — выход ещё можно отменить
        let answer = UnsentTextGuard.quit { ok in
            sender.reply(toApplicationShouldTerminate: ok && self.readyToQuit())
        }
        if answer == .terminateNow, !readyToQuit() { return .terminateCancel }
        return answer
    }

    /// Последние дела перед выходом. false — выход отменён: окна и вкладки записать не удалось, и человек решил остаться.
    func readyToQuit() -> Bool {
        if prepareToQuit() || UnsentTextGuard.isSystemGoingDown || Self.confirmsLosingSession() {
            Self.endScenarioPass()
            return true
        }
        BrowserApp.shared.isTerminating = false   // Kaban работает дальше: «Применить» снова пересоздаёт вкладки
        return false
    }

    /// Вопрос «вкладки не записались — всё равно выйти?». Подменяется в тестах; под проверками вопроса нет.
    static var confirmsLosingSession: @MainActor () -> Bool = {
        guard !KabanLock.isUnderChecks else { return true }
        let a = NSAlert(String(localized: "Не удалось сохранить окна и вкладки"),
                        String(localized: "Если выйти сейчас, при следующем запуске откроются окна и вкладки прошлого сохранения. Проверьте свободное место на диске."),
                        buttons: [String(localized: "Не выходить"), String(localized: "Выйти без сохранения")])
        return KabanLock.shared.ask(a) == .alertSecondButtonReturn
    }

    /// Выход решён, а сценарий ещё идёт: проход закрывается с тем, что успел, — остальные профили «остановлено».
    /// Иначе «Итог сценария» после запуска показал бы прошлый проход. Без уведомления, как «Стоп» самого человека;
    /// следующую автоматизацию конец прохода при выходе не запускает (`ScenarioRunner.end`).
    static func endScenarioPass() { ScenarioRunner.shared.stop() }

    /// true — сеанс записан (или писать нечего).
    @discardableResult
    private func prepareToQuit() -> Bool {
        // Флаг заранее: «Применить» при выходе только записывает в базу, окна не пересоздаёт (не успеют попасть в сеанс).
        BrowserApp.shared.isTerminating = true
        ScenarioRecorder.shared.finish()   // незаконченная запись сценария сохраняется, а не пропадает
        ProfilesWindow.model.resolvePending()   // правки карточки записываются, вопроса нет
        BrowserApp.shared.settings.controlCenterOpen = ControlCenter.isVisible
        let saved = BrowserApp.shared.saveSessionForQuit()
        BrowserApp.shared.profiles.journal.flush()
        return saved
    }

    /// Выход обрывает загрузки — как в Safari, сначала спрашиваем.
    static func confirmsLosingDownloads() -> Bool {
        let n = BrowserApp.shared.downloads.unfinishedCount
        guard n > 0 else { return true }
        let a = NSAlert(String(localized: "Файлы ещё скачиваются: \(n)"), String(localized: "Если выйти сейчас, загрузка прервётся."),
                        buttons: [String(localized: "Продолжить загрузку"), String(localized: "Выйти")])
        return KabanLock.shared.ask(a) == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        MailEngineHub.shared.stop()
        BrowserApp.shared.saveSession()
    }
}
