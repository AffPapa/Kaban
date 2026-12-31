import AppKit
import SwiftUI
import WebKit

/// Кнопка ■ и «Закрыть окна»: окна профилей закрываются сразу, а терять нечего.
///
/// - Больше одной вкладки — «Закрыто вкладок: 5 · Вернуть» (и ⌘Z): окна возвращаются с вкладками, вопроса нет.
/// - Набран и не отправлен текст (сообщение, форма) — вопрос, один на всё нажатие, сколько бы профилей ни закрывали:
///   WebKit возвращает набранное не на всех сайтах, и «Вернуть» тут обещало бы лишнее.
/// - Одна вкладка без набранного — закрывается молча.
@MainActor
enum ProfileCloseGuard {
    /// Сколько ждать ответа страниц: зависшая страница не мешает закрыть окно.
    static var patience: TimeInterval = 0.6
    /// Профили, страницы которых сейчас спрашивают (второе нажатие ■ ничего не добавляет).
    private(set) static var asking: Set<UUID> = []

    /// Вопрос про неотправленный текст. Подменяется в тестах.
    static var confirm: @MainActor (_ names: [String]) -> Bool = { names in
        let a = NSAlert()
        a.messageText = names.count == 1 ? String(localized: "Закрыть окна профиля «\(names[0])»?") : String(localized: "Закрыть окна профилей?")
        a.informativeText = names.count == 1
            ? String(localized: "На странице набран текст, который не отправлен. Он может пропасть.")
            : String(localized: "Набран и не отправлен текст: \(ProfileCloseGuard.list(names)). Он может пропасть.")
        a.addButton(withTitle: String(localized: "Закрыть"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }

    static func list(_ names: [String]) -> String {
        names.count <= 3 ? names.joined(separator: ", ") : String(localized: "\(names[0]), \(names[1]) и ещё \(names.count - 2)")
    }

    static func close(_ ids: [UUID]) {
        let wanted = Set(ids).subtracting(asking)
        check(ids.filter(wanted.contains)) { finish($0) }
    }

    /// Действие, которое закроет окна этих профилей (архив): сначала тот же вопрос про набранный текст.
    /// Страниц с текстом нет — `done` зовётся сразу, в том же обороте. Отказ человека — `done` не зовётся.
    static func ask(_ ids: [UUID], then done: @escaping @MainActor () -> Void) {
        guard asking.isDisjoint(with: ids) else { return }   // эти профили уже спрашивают — второе нажатие ничего не добавляет
        check(ids) { _ in done() }
    }

    /// «Закрыть все окна профилей» из меню, ⌘K и раздела «Открытые»: тот же вопрос про набранный текст.
    static func closeAll() {
        guard asking.isEmpty else { return }
        ProfilesModel.stopSyncOpening()   // синхронизация большого набора ещё открывает окна — дальше не открывает
        check(openProfiles, all: true) { _ in WorkSet.closeAllProfileWindows() }
    }

    private static var openProfiles: [UUID] {
        var seen = Set<UUID>()
        return BrowserApp.shared.windows.profileWindows.compactMap(\.ref.profileID).filter { seen.insert($0).inserted }
    }

    private static func tabs(_ wanted: Set<UUID>) -> [(profile: UUID, tab: BrowserTab)] {
        BrowserApp.shared.windows.controllers
            .filter { $0.ref.profileID.map(wanted.contains) == true }
            .flatMap { wc in wc.tabs.filter { $0.canHoldText }.map { (profile: wc.ref.profileID!, tab: $0) } }
            // Страницы профиля в панели сайтов закрываются вместе с его окнами.
            + wanted.flatMap { id in ProfileSidePages.shared.liveTabs(of: id).filter { $0.canHoldText }.map { (profile: id, tab: $0) } }
    }

    /// `all` — закрываются все профили: открытые, пока шла проверка, тоже спрашиваются.
    private static func check(_ ids: [UUID], all: Bool = false, then done: @escaping @MainActor ([UUID]) -> Void) {
        let wanted = Set(ids)
        var batch = tabs(wanted)
        guard !batch.isEmpty else { done(ids); return }
        asking.formUnion(wanted)
        Task { @MainActor in
            defer { asking.subtract(wanted) }
            var seen = Set<UUID>()
            // Пока страницы отвечали или человек читал вопрос, мог открыться новый сайт: спрашиваем и его.
            while !batch.isEmpty {
                seen.formUnion(batch.map(\.tab.id))
                let typed = await typedProfiles(batch)
                if !typed.isEmpty {
                    asking.subtract(wanted)
                    // «Скрывать имя профиля в окне»: вопрос показывается поверх окон — имя в нём то же, что в заголовке окна.
                    guard KabanLock.shared.isOpen else { return }   // пока страницы отвечали, Kaban заперли: вопрос с именами не выходит
                    guard confirm(typed.map { ProfileNameMask.name(.persistent($0)) }.sorted()) else { return }
                }
                batch = tabs(all ? Set(openProfiles) : wanted).filter { !seen.contains($0.tab.id) }
            }
            asking.subtract(wanted)
            done(ids)
        }
    }

    private static func typedProfiles(_ tabs: [(profile: UUID, tab: BrowserTab)]) async -> Set<UUID> { await probe(tabs).typed }

    /// Команда macOS («Закрыть все окна профилей»): спросить человека она не может, поэтому не закрывает и профили,
    /// страница которых не успела ответить (`silent`) — набрано ли там что-то, неизвестно.
    /// Окно или вкладка, открытые, пока страницы отвечали, не проверены — их профиль тоже считается «не ответившим»
    /// и остаётся открытым: человек мог уже начать в нём печатать.
    static func openWithTextOrSilent() async -> (typed: Set<UUID>, silent: Set<UUID>) {
        let asked = tabs(Set(openProfiles))
        var found = await probe(asked)
        found.silent.formUnion(lateProfiles(asked: asked.map { (profile: $0.profile, tab: $0.tab.id) }, now: tabs(Set(openProfiles)).map { (profile: $0.profile, tab: $0.tab.id) }))
        found.silent.subtract(found.typed)
        return found
    }

    /// Профили, у которых после начала проверки появилась вкладка, которую не спрашивали.
    static func lateProfiles(asked: [(profile: UUID, tab: UUID)], now: [(profile: UUID, tab: UUID)]) -> Set<UUID> {
        let known = Set(asked.map(\.tab))
        return Set(now.filter { !known.contains($0.tab) }.map(\.profile))
    }

    private static func probe(_ tabs: [(profile: UUID, tab: BrowserTab)]) async -> (typed: Set<UUID>, silent: Set<UUID>) {
        var typed: Set<UUID> = []
        var waiting: [UUID: UUID] = [:]   // вкладка → профиль: страницы, которые ещё не ответили
        for (profile, tab) in tabs { waiting[tab.id] = profile }
        for (profile, tab) in tabs {
            Task { @MainActor in
                if await tab.hasUnsentText() { typed.insert(profile) }
                waiting[tab.id] = nil
            }
        }
        let deadline = Date().addingTimeInterval(patience)
        while !waiting.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 15_000_000) }
        return (typed, Set(waiting.values).subtracting(typed))
    }

    private static func finish(_ ids: [UUID]) {
        let app = BrowserApp.shared
        let set = Set(ids)
        let snaps = app.windows.controllers.filter { $0.ref.profileID.map(set.contains) == true }.map { $0.snapshot() }
        guard !snaps.isEmpty else { return }
        ids.forEach { app.windows.closeAll(of: $0) }
        let stamp = UUID()
        app.windows.park(snaps, stamp: stamp)   // откроют профиль снова — вкладки вернутся и без «Вернуть»
        let parked = app.windows.parkedProfiles(stamp: stamp)
        let tabs = snaps.reduce(0) { $0 + $1.tabs.filter { $0.url != nil }.count }
        guard tabs > 1 else { return }
        let owners = Set(snaps.compactMap(\.ref.profileID))
        // Снимки держат состояние страниц (в нём бывает набранное) — возврат забывается, как всё скрытое.
        UndoCenter.offer(owners.count == 1 ? String(localized: "Закрыто вкладок: \(tabs)") : String(localized: "Закрыто окон: \(snaps.count)"),
                         actionName: String(localized: "закрытие окон профилей"), holdsSecret: true, profiles: owners) {
            app.windows.undoClose(snaps, stamp: stamp, parked: parked)
        }
    }
}

extension BrowserTab {
    /// Настоящая страница сайта, которая сейчас загружена: только в ней мог остаться набранный текст.
    var canHoldText: Bool {
        !isHibernated && webViewIfLoaded != nil && ["http", "https", "file"].contains(url?.scheme?.lowercased() ?? "")
    }

    /// Набран ли текст, который жалко потерять. Строже, чем проверка перед сном (`dirtyFormScript`): поиск, поля входа и
    /// галочки не считаются — иначе вопрос выскакивал бы на каждом втором сайте. Смотрит все редакторы страницы
    /// (поля, многострочные поля, редактируемые блоки; поля внутри открытых `shadowRoot` — тоже) независимо от того, где курсор, и вложенные кадры, в которых
    /// человек печатал (`DraftFrames`). Со страницы приходит только «есть / нет», сам текст программа не читает.
    func hasUnsentText() async -> Bool {
        guard let webView = webViewIfLoaded else { return false }
        if (try? await webView.callAsyncJavaScript(Self.unsentTextScript, arguments: [:], in: nil, contentWorld: .defaultClient)) as? Bool == true { return true }
        // Кадр отвечает ещё и номером своего документа: две записи об одном и том же кадре (он перезагружался) — одна лишняя.
        var asked: Set<String> = []
        for frame in DraftFrames.of(self) {
            guard let frame else { continue }
            do {
                let r = try await webView.callAsyncJavaScript(Self.frameTextScript, arguments: [:], in: frame, contentWorld: .defaultClient) as? [Any]
                let doc = r?.first as? String ?? ""
                if !doc.isEmpty, !asked.insert(doc).inserted { DraftFrames.forget(frame, in: self); continue }
                if r?.last as? Bool == true { return true }
            } catch {
                DraftFrames.forget(frame, in: self)   // кадра больше нет
            }
        }
        return false
    }

    /// То же, что `unsentTextScript`, для вложенного кадра: ответ — номер документа кадра и «есть / нет».
    static let frameTextScript = "const has=(()=>{\n" + unsentTextScript + "\n})(); return [window.__kabanDraftDoc||'', !!has];"

    static let unsentTextScript = """
    const text=['','text','url','tel','number'], find=/search|поиск|query/i;
    const fields=(root)=>{let out=[...root.querySelectorAll('textarea,input')];
      for(const h of root.querySelectorAll('*'))if(h.shadowRoot)out=out.concat(fields(h.shadowRoot));return out};
    for(const e of fields(document)){
      if(e.disabled||e.readOnly||!e.value.trim()||e.value===e.defaultValue)continue;
      if(e.closest('[role=search]')||e.getAttribute('role')==='searchbox')continue;
      if(e.tagName==='TEXTAREA'){if(e.name!=='q')return true;continue}
      if(!text.includes((e.getAttribute('type')||'').toLowerCase())||e.name==='q')continue;
      if(e.form){if(e.form.querySelector('input[type=password],input[type=search]'))continue}
      else if(document.querySelector('input[type=password]')||find.test([e.name,e.id,e.getAttribute('placeholder'),e.getAttribute('aria-label')].join(' ')))continue;
      return true}
    if(window.__kabanDraft&&window.__kabanDraft())return true;
    const a=document.activeElement;
    return !!(a&&a.isContentEditable&&(a.textContent||'').trim());
    """

    /// Следит в каждом кадре страницы (мир программы), в каких редактируемых блоках печатал человек: у такого блока нет
    /// «значения по умолчанию», и после ухода курсора иначе не узнать, что текст в нём набран. Вложенный кадр сообщает
    /// программе, что в нём печатают, — без текста и не чаще раза в 20 секунд: по этому сообщению его потом спрашивает
    /// `hasUnsentText`. Событию ввода одному верить нельзя: текст, который кадр вставил
    /// себе сам (`execCommand`), движок выдаёт за настоящий ввод (проверено тестом) — поэтому программа принимает
    /// сообщение, только если в страницу только что пришло настоящее нажатие (`DraftFrames.humanWindow`).
    static let draftTrackerScript = """
    (function(){
      if(window.__kabanDraft) return;
      const dirty=new Set(); let told=0;
      window.__kabanDraftDoc=Math.random().toString(36).slice(2)+Date.now().toString(36);
      const host=(el)=>{ while(el.parentElement&&el.parentElement.isContentEditable) el=el.parentElement; return el; };
      document.addEventListener('input',(e)=>{ if(!e.isTrusted) return;
        const p=e.composedPath?e.composedPath():[], t=p[0]&&p[0].nodeType===1?p[0]:e.target;
        if(!t||t.nodeType!==1) return;
        const edit=t.isContentEditable; if(edit) dirty.add(host(t));
        if(window.top!==window&&Date.now()-told>20000&&(edit||t.tagName==='TEXTAREA'||t.tagName==='INPUT')){ told=Date.now();
          try{ window.webkit.messageHandlers.kaban.postMessage({type:'draft',doc:window.__kabanDraftDoc}); }catch(x){} } },true);
      window.__kabanDraft=()=>{ for(const el of dirty){ if(!el.isConnected) dirty.delete(el); else if((el.textContent||'').trim()) return true; } return false; };
    })();
    """
}

/// Вложенные кадры вкладки, в которых человек печатал. Хранится только ссылка на кадр; кадр, которого больше нет,
/// забывается при первой же проверке.
/// Граница (KK25). Кадр того же сайта, что и страница, держит автообновление и вопрос о закрытии, пока в нём есть текст.
/// Кадр другого сайта (реклама, чужая вставка) — только `foreignHold` после того, как человек печатал в нём в последний
/// раз: дальше его текст считается его собственным делом, иначе чужой кадр держал бы страницу бесконечно.
/// Один кадр — одна запись; сверх предела новые не принимаются (прежние, с настоящим черновиком, не вытесняются).
@MainActor
enum DraftFrames {
    private final class Entry {
        let frame: WKFrameInfo, foreign: Bool
        var doc: String, at: Date
        init(_ frame: WKFrameInfo, doc: String, foreign: Bool, at: Date) { self.frame = frame; self.doc = doc; self.foreign = foreign; self.at = at }
    }

    private static let frames = NSMapTable<BrowserTab, NSMutableArray>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    static let limit = 12
    /// Сколько кадр другого сайта бережёт набранное после последнего ввода человека.
    static let foreignHold: TimeInterval = 600
    /// Сообщению кадра «во мне печатают» верим, если настоящее нажатие клавиши или мыши пришло в страницу не раньше.
    static let humanWindow: TimeInterval = 5

    /// Кадр другого сайта: адреса кадра и страницы — не один сайт (и не его поддомен); кадр без своего адреса
    /// (закрытая вставка `sandbox`) — тоже чужой.
    static func isForeign(frameHost: String, pageHost: String) -> Bool { SiteMatch.of(page: frameHost, login: pageHost) == nil }
    /// Для тестов: считать кадр чужим.
    static var foreignCheck: (WKFrameInfo, BrowserTab) -> Bool = defaultForeignCheck
    static let defaultForeignCheck: (WKFrameInfo, BrowserTab) -> Bool = { frame, tab in
        isForeign(frameHost: frame.securityOrigin.host, pageHost: tab.url?.host ?? "")
    }

    private static func live(_ tab: BrowserTab) -> [Entry] {
        guard let list = frames.object(forKey: tab) else { return [] }
        let now = tab.clock()
        for case let e as Entry in list.copy() as? [Any] ?? [] where e.foreign && now.timeIntervalSince(e.at) > foreignHold { list.remove(e) }
        return list.compactMap { $0 as? Entry }
    }

    static func of(_ tab: BrowserTab) -> [WKFrameInfo?] { live(tab).map(\.frame) }

    /// Кадр сообщил, что в нём печатают. `doc` — номер его документа (пусто — неизвестен).
    static func note(_ frame: WKFrameInfo?, doc: String = "", in tab: BrowserTab) {
        guard let frame, !frame.isMainFrame else { return }
        let now = tab.clock(), known = live(tab)
        if let e = known.first(where: { $0.frame === frame || (!doc.isEmpty && $0.doc == doc) }) { e.at = now; return }
        guard known.count < limit else { return }
        let foreign = foreignCheck(frame, tab)
        let list = frames.object(forKey: tab) ?? NSMutableArray()
        list.add(Entry(frame, doc: String(doc.prefix(40)), foreign: foreign, at: now))
        frames.setObject(list, forKey: tab)
    }

    static func forget(_ frame: WKFrameInfo, in tab: BrowserTab) {
        guard let list = frames.object(forKey: tab) else { return }
        for case let e as Entry in list.copy() as? [Any] ?? [] where e.frame === frame { list.remove(e) }
    }
}

extension ProfilesModel {
    static var usualOrderTitle: String { String(localized: "Обычный порядок") }

    /// Убрать из условий удалённые группы и исчезнувшие теги; в своём списке — с записью в сам список.
    func dropLostConditions() {
        let f = quickFilter.withoutLost
        guard let id = activeList else { quickFilter = f; return }
        guard f.isActive else { deleteList(id); return }
        ProfileSavedLists.setFilter(id, f)
        showList(id)
    }
}

/// Пустая таблица, потому что группы или тега из условия больше нет.
struct LostConditionState: View {
    @ObservedObject var model: ProfilesModel
    let lost: ProfileQuickFilter.Lost

    var body: some View {
        let onlyThis = !model.quickFilter.withoutLost.isActive
        ContentUnavailableView {
            Label(lost == .group ? String(localized: "Группы из условия больше нет") : String(localized: "Тега из условия больше нет"),
                  systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text(lost == .group ? String(localized: "Группу удалили, поэтому под фильтр никто не подходит.")
                                : String(localized: "Тег удалили или сняли со всех профилей, поэтому под фильтр никто не подходит."))
        } actions: {
            if model.activeList != nil, onlyThis {
                Button("Удалить список") { model.dropLostConditions() }
            } else {
                Button("Убрать это условие") { model.dropLostConditions() }
            }
        }
    }
}
