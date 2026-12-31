// Нагрузка по обычным окнам. В снимке нет ссылок на WebKit, закрытые окна и частные сеансы.
import SwiftUI
import WebKit

struct WindowUsage {
    private var used = Set<UUID>()
    private(set) var open = Set<UUID>()
    var total: Int { used.count }

    mutating func update(_ refs: [ProfileRef]) {
        open = Set(refs.compactMap(\.profileID))
        used.formUnion(open)
    }
}

@MainActor
enum TabLoad {
    struct Page: Identifiable {
        let id: UUID
        let label: String
        let asleep: Bool
        let candidate: Bool
    }
    struct Window: Identifiable {
        let id: ObjectIdentifier
        let name: String
        let pages: [Page]
    }

    static func available(_ wc: BrowserWindowController) -> Bool {
        let app = BrowserApp.shared
        guard KabanLock.shared.isOpen, let id = wc.ref.profileID, wc.syncRole == .none,
              let profile = app.profiles.profile(id), profile.state == .active,
              !app.downloads.items.contains(where: { $0.state == .running }) else { return false }
        return app.windows.controllers.contains { $0 === wc }
    }

    static func eligible(_ tab: BrowserTab, in wc: BrowserWindowController, own: Set<String>) -> Bool {
        guard !wc.isShowing(tab), !tab.isClosed, !tab.isHibernated, tab.sleepCheck == nil,
              !tab.isLoading, !tab.isInVideoPanel, tab.questions.isEmpty, !tab.isTiedToLivePopup,
              tab.context.gate == nil, !tab.context.isUnavailable, tab.webViewIfLoaded != nil,
              ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") else { return false }
        return TabHibernation.maySleep(tab, selected: wc.selectedTab, cutoff: Date(), messengerHosts: own)
    }

    /// Свои сайты мессенджеров всех профилей одним запросом к базе: раньше запрос шёл на каждое окно при каждом
    /// обновлении списка и трижды за одну пробу.
    static func ownHosts() -> [UUID: Set<String>] {
        var out: [UUID: Set<String>] = [:]
        for r in (try? BrowserApp.shared.database.db.query("SELECT profile_id, url FROM messenger_panels", [])) ?? [] {
            guard let id = r.uuid("profile_id"), let host = MessengerPanel.host(ofPanelURL: r.string("url")) else { continue }
            out[id, default: []].insert(host)
        }
        return out
    }

    static func windows() -> [Window] {
        guard KabanLock.shared.isOpen else { return [] }
        let hosts = ownHosts()
        return BrowserApp.shared.windows.controllers.filter { $0.ref.profileID != nil }.enumerated().compactMap { index, wc in
            guard let id = wc.ref.profileID else { return nil }
            let can = available(wc)
            let own = hosts[id] ?? []
            let pages = wc.tabs.enumerated().map { n, tab in
                let hint = ProfileNameMask.isOn ? "" : (tab.url?.host ?? "")
                return Page(id: tab.id, label: String(localized: "Вкладка \(n + 1)") + (hint.isEmpty ? "" : " · " + hint), asleep: tab.isHibernated,
                            candidate: can && !tab.isCheckingSleep && eligible(tab, in: wc, own: own))
            }
            return Window(id: ObjectIdentifier(wc), name: String(localized: "Окно \(index + 1) · \(ProfileNameMask.name(wc.ref))"), pages: pages)
        }
    }

    /// Что считается риском потери при ручной команде «Проверить и усыпить». Само наличие вложенного кадра или
    /// пустого редактора сну не мешает (кадры есть почти на каждом сайте). Отказ — когда есть что терять: выбранный
    /// файл, стёртое поле, изменённая форма, редактируемая область с текстом — на странице и во вложенных кадрах,
    /// которые страница может прочитать. Кадр чужого источника прочитать нельзя: он мешает сну, только если курсор
    /// стоит внутри него; печатал ли в нём человек, дальше проверяет `hasUnsentText` (`DraftFrames`) в `hibernateIfIdle`.
    static let probeScript = "const dirty=(document)=>{\n" + BrowserTab.dirtyFormScript + "\n};\n" + """
    const scan=(d,depth)=>{
      for(const e of d.querySelectorAll('[contenteditable]:not([contenteditable="false"])')) if((e.textContent||'').trim()) return true;
      for(const e of d.querySelectorAll('input,textarea')) if(e.files?.length||(!e.value&&e.defaultValue)) return true;
      if(dirty(d)) return true;
      for(const f of d.querySelectorAll('iframe,frame')){
        let inner=null; try{ inner=f.contentDocument }catch(x){}
        if(!inner||depth>=8){ if(d.activeElement===f) return true; continue }
        if(scan(inner,depth+1)) return true;
      }
      return false;
    };
    return scan(document,0);
    """

    /// Отметка в списке предварительная. При явной команде дополнительно отказываемся от сна,
    /// если страница не ответила либо на ней есть что терять (`probeScript`).
    static func sleep(_ id: UUID, window: ObjectIdentifier) async -> Bool {
        guard let wc = BrowserApp.shared.windows.controllers.first(where: { ObjectIdentifier($0) == window }),
              let pid = wc.ref.profileID, let tab = wc.tabs.first(where: { $0.id == id }),
              let web = tab.webViewIfLoaded, !tab.isCheckingSleep else { return false }
        let seen = tab.lastActive, url = tab.url
        let own = MessengerStore.ownHosts(pid)   // один раз на пробу
        func valid() -> Bool {
            !Task.isCancelled && available(wc) && wc.tabs.contains(where: { $0 === tab }) &&
            tab.lastActive == seen && tab.url == url && tab.webViewIfLoaded === web &&
            eligible(tab, in: wc, own: own)
        }
        guard valid() else { return false }
        let blocked = try? await web.callAsyncJavaScript(probeScript, arguments: [:], in: nil, contentWorld: .defaultClient)
        guard blocked as? Bool == false, valid() else { return false }
        return await tab.hibernateIfIdle(still: valid)
    }
}

struct TabLoadButton: View {
    @State private var open = false
    var body: some View {
        Button { open = KabanLock.shared.isOpen } label: {
            Label("Нагрузка и сон вкладок", systemImage: "memorychip").labelStyle(.iconOnly).frame(width: 30, height: 28)
        }
        .buttonStyle(.hitBorderless(glow: false))
        .help("Нагрузка и сон вкладок")
        .popover(isPresented: $open) { TabLoadDetails() }
        .onReceive(NotificationCenter.default.publisher(for: .kabanLockChanged)) { _ in open = false }
    }
}

private struct TabLoadDetails: View {
    @State private var windows: [TabLoad.Window] = []
    @State private var pending: UUID?
    @State private var message = ""
    @State private var usage = WindowUsage()
    @Environment(\.dismiss) private var dismiss

    private func refresh() {
        guard KabanLock.shared.isOpen else { windows = []; pending = nil; dismiss(); return }
        usage = BrowserApp.shared.windows.usage
        windows = TabLoad.windows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Нагрузка и сон вкладок").font(.headline)
                Spacer()
                Button("Обновить") { refresh() }
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Профилей открыто: \(usage.open.count) · С запуска: \(usage.total)").monospacedDigit()
            Text("Обычные окна. Перед сном Kaban проверит фоновую вкладку. Сохраните работу на сайте, при пробуждении страница может загрузиться заново.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty { Text(verbatim: message).font(.callout) }
            if windows.isEmpty {
                Text("Нет открытых окон профилей").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(windows) { window in
                            Divider()
                            Text(verbatim: window.name).bold().lineLimit(1)
                            Text("Вкладок: \(window.pages.count) · Спят: \(window.pages.filter(\.asleep).count) · Можно проверить: \(window.pages.filter(\.candidate).count)")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(window.pages.filter { $0.asleep || $0.candidate }) { page in
                                HStack {
                                    Text(verbatim: page.label).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if page.asleep { Label("Спит", systemImage: "moon").foregroundStyle(.secondary) }
                                    else {
                                        Button("Проверить и усыпить") { pending = page.id; message = "" }
                                            .disabled(pending != nil)
                                    }
                                }
                            }
                        }
                    }.padding(4)
                }.frame(height: min(325, CGFloat(windows.reduce(0) { $0 + 70 + $1.pages.filter { $0.asleep || $0.candidate }.count * 32 })))
            }
        }
        .padding(16).frame(width: 420)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .kabanWindowsChanged)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .kabanProfilesChanged)) { _ in refresh() }
        .task(id: pending) {
            guard let id = pending else { return }
            defer { if pending == id { pending = nil } }
            guard let win = windows.first(where: { $0.pages.contains { $0.id == id } }) else { return }
            let slept = await TabLoad.sleep(id, window: win.id)
            guard !Task.isCancelled else { return }
            message = slept ? String(localized: "Вкладка спит. Чтобы разбудить её, откройте вкладку.")
                            : String(localized: "Вкладка осталась открытой. Она занята или её состояние изменилось.")
            refresh()
        }
    }
}
