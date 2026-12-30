import AppKit

/// Самопроверка запуска: `Kaban -KabanSmoke 1` открывает встроенную страницу,
/// после загрузки пишет маркер в контейнер приложения и выходит.
@MainActor
enum SmokeTest {
    static var isActive = false

    static func requestedURL() -> URL? {
        // Только в отладочной сборке: проверочный запуск выключает проверку прокси перед запуском (`ProxyGate.enabled`),
        // в сборке для людей ключ запуска ничего не делает.
        #if DEBUG
        guard UserDefaults.standard.string(forKey: "KabanSmoke") != nil else { return nil }
        isActive = true
        return URL(string: "kaban://smoke")
        #else
        return nil
        #endif
    }

    static var markerURL: URL { AppPaths.support.appendingPathComponent("smoke.txt") }

    static func arm() {
        try? FileManager.default.removeItem(at: markerURL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            write("timeout")
            NSApp.terminate(nil)
        }
    }

    static func pageDidFinish(title: String) {
        guard isActive, !title.isEmpty else { return }
        #if DEBUG
        if let phase = UserDefaults.standard.string(forKey: "KabanSmokeLogin") {
            // Страница самой проверки тоже приходит сюда: второй раз не начинать.
            if !SmokeLogin.started { SmokeLogin.started = true; Task { write(await SmokeLogin.run(phase)); NSApp.terminate(nil) } }
            return
        }
        #endif
        write("ok \(title)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    private static func write(_ text: String) {
        try? text.write(to: markerURL, atomically: true, encoding: .utf8)
    }
}

#if DEBUG
import WebKit

/// Вход Telegram переживает настоящий перезапуск: первый запуск (`-KabanSmokeLogin write`) пишет ключи в хранилище аккаунта,
/// второй (`read`) находит аккаунт в списке, а ключи — на диске. В интернет не ходит: страница — своя строка под адресом Telegram.
@MainActor
private enum SmokeLogin {
    static let title = "Проверка входа"
    static var started = false

    static func run(_ phase: String) async -> String {
        let store = WorkChatStore.shared
        if phase == "write" {   // остатки оборванной проверки — убрать, иначе второй запуск прочтёт чужое
            for old in store.chats where old.title == title { WorkChatDeletion.start(old.id) }
            store.add(WorkChat(title: title, path: .direct))
        }
        guard let c = store.chats.first(where: { $0.title == title }) else { return "fail: аккаунта нет в списке" }
        var answer = await page(c, phase == "write")
        if phase == "write" { try? await Task.sleep(for: .seconds(1.5)); return answer }   // запись на диск задерживается до полсекунды
        await erase(c.id)
        if store.all.contains(where: { $0.id == c.id }) { answer += " (хранилище не стёрлось)" }
        return answer
    }

    private static func erase(_ id: UUID) async {
        WorkChatStore.shared.update(id) { $0.deletionStep = 1 }
        for _ in 0..<8 { if await WorkChatDeletion.run(id) { return }; try? await Task.sleep(for: .seconds(1)) }
    }

    private static func page(_ c: WorkChat, _ writes: Bool) async -> String {
        guard let ctx = WorkChatsModel.shared.context(c.id) else { return "fail: страница закрыта" }
        let t = BrowserTab(context: ctx, id: c.id)
        defer { t.close() }
        t.webView.loadHTMLString("<title>вход</title>", baseURL: WorkChat.home)
        for _ in 0..<50 where t.webView.isLoading || t.webView.title != "вход" { try? await Task.sleep(for: .milliseconds(100)) }
        let js = """
        const base = await new Promise((ok, no)=>{ const r = indexedDB.open('tt-data', 1); r.onupgradeneeded = ()=>r.result.createObjectStore('store'); r.onsuccess = ()=>ok(r.result); r.onerror = ()=>no(r.error); });
        if (writes) localStorage.setItem('account1', 'ключ');
        const kept = await new Promise((ok)=>{ const x = base.transaction('store', 'readwrite'), s = x.objectStore('store'); if (writes) s.put('ключ', 'k'); const g = s.get('k'); x.oncomplete = ()=>ok(g.result || ''); });
        return localStorage.getItem('account1') + '|' + kept;
        """
        let got = try? await t.webView.callAsyncJavaScript(js, arguments: ["writes": writes], in: nil, contentWorld: .page) as? String
        return got == "ключ|ключ" ? "ok login \(writes ? "write" : "read")" : "fail: \(got ?? "нет ответа")"
    }
}
#endif
