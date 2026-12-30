import SwiftUI
import WebKit

/// Раздел «Telegram» в пульте: один аккаунт — страница во всю ширину, от двух — список слева.
struct WorkChatsPane: View {
    @ObservedObject var model: WorkChatsModel
    @State private var dialog: WorkChatDialog?

    var body: some View {
        let chats = WorkChatStore.shared.telegrams   // сайты панели в разделе не показываются: они живут в колонке окна
        Group {
            if let c = chats.first(where: { $0.id == model.selected }) ?? chats.first {
                HStack(spacing: 0) {
                    if chats.count > 1 {
                        rail(chats).frame(width: 230)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            WorkChatPathLine(model: model, chat: c) { dialog = $0 }
                            Spacer(minLength: 8)
                            if chats.count == 1 { WorkChatNumber(n: model.unread(c.id)) }
                            WorkChatMenuButton(model: model, chat: c) { dialog = $0 }
                        }
                        .padding(.horizontal, 12).frame(height: 44)
                        Divider()
                        WorkChatPageArea(model: model, chat: c, host: nil) { dialog = $0 }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { empty }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { BrokenPagesStrip(model: model) }
        .onAppear { if let ask = model.takeRequest() { dialog = ask } else { model.paneShown() } }
        .onChange(of: model.request) { if let ask = model.takeRequest() { dialog = ask } }
        .modifier(WorkChatDialogs(model: model, dialog: $dialog))
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Telegram — прямо в Kaban", systemImage: ControlPane.workChats.systemImage)
        } description: {
            VStack(spacing: 8) {
                Text("Он ваш и живёт отдельно от профилей: сайты в них о нём не знают.")
                Text(verbatim: WorkChatWords.promise)
            }
        } actions: {
            Button("Открыть Telegram") { model.addFirst() }   // вид — как у кнопок остальных пустых разделов (`EmptyPane`)
            Button("Через прокси…") { dialog = .add(.proxy) }.buttonStyle(.hitLink)
        }
    }

    // MARK: - Аккаунты

    private func rail(_ chats: [WorkChat]) -> some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selected }, set: { if let id = $0 { model.select(id) } })) {
                ForEach(chats) { c in
                    row(c).tag(c.id).contextMenu { WorkChatMenu(model: model, chat: c, ask: { dialog = $0 }) }
                }
            }
            .listStyle(.inset)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Button { dialog = .add(nil) } label: { Label("Добавить аккаунт…", systemImage: "plus") }
                    .buttonStyle(.hitBorderless(glow: false))
                    .disabled(!WorkChatStore.shared.canAdd)
                    .help(WorkChatStore.shared.canAdd ? "Подключить ещё один аккаунт Telegram" : "Аккаунтов может быть не больше десяти")
                Text(verbatim: WorkChatWords.promise).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(4).frame(height: chats.count > 1 ? 64 : 32, alignment: .topLeading)   // высота известна заранее: столбиком текст не станет
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ c: WorkChat) -> some View {
        let blocked = model.block(c)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: c.title).lineLimit(1)
                HStack(spacing: 4) {
                    if let blocked, !blocked.isWaiting { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                    Text(verbatim: model.stateText(c)).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.callout)
            }
            Spacer(minLength: 4)
            if model.tab(c.id)?.pendingQuestion != nil {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange).help("Telegram ждёт вашего ответа")
            }
            WorkChatNumber(n: model.unread(c.id))
        }
        .padding(.vertical, 4)
    }
}

/// Строки о записях панели, которые не открываются (испорчены или называют чужое хранилище): видны, пока такие записи
/// лежат в списке. «Убрать запись…» спрашивает и убирает только запись (`SidePageAsk.removeBroken`).
struct BrokenPagesStrip: View {
    @ObservedObject var model: WorkChatsModel
    /// Окно, над которым задать вопрос.
    var window: () -> NSWindow? = { ControlCenter.window }

    var body: some View {
        let pages = model.brokenPages
        if !pages.isEmpty {
            VStack(spacing: 0) {
                ForEach(pages) { p in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                        Text(verbatim: SidePanelWords.broken).lineLimit(2)
                        if !p.name.isEmpty { Text(verbatim: p.name).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer(minLength: 8)
                        Button("Убрать запись…") { SidePageAsk.removeBroken(p, in: window()) }
                    }
                    .workChatStrip(.orange)
                }
            }
        }
    }
}

struct WorkChatNumber: View {
    let n: Int
    var body: some View {
        if let s = UnreadCenter.tabText(n) {
            Text(verbatim: s).font(.callout.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                .accessibilityLabel("Непрочитанных: \(s)")
        }
    }
}

// MARK: - Меню и путь в сеть (общие для пульта и колонки окна)

struct WorkChatMenuButton: View {
    let model: WorkChatsModel
    let chat: WorkChat
    var inPanel = false
    let ask: (WorkChatDialog) -> Void

    var body: some View {
        Menu { WorkChatMenu(model: model, chat: chat, inPanel: inPanel, ask: ask) } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Действия с аккаунтом")
    }
}

struct WorkChatMenu: View {
    let model: WorkChatsModel
    let chat: WorkChat
    var inPanel = false
    let ask: (WorkChatDialog) -> Void

    var body: some View {
        let list = WorkChatStore.shared.telegrams
        if inPanel { Button("Показать в пульте") { ControlCenter.show(.workChats(chat.id)) } }
        // Страница стоит в колонке окна — отсюда её не перезагружаем (там может быть набран текст): раздел покажет «Показать здесь».
        Button("Обновить страницу") { model.select(chat.id); if model.place(chat.id) == nil { model.tab(chat.id)?.reload() } }.disabled(model.block(chat) != nil)
        Divider()
        Toggle("Без звука", isOn: Binding(get: { chat.muted }, set: { model.setSound(chat.id, muted: $0) }))
        Toggle("Всегда на связи", isOn: Binding(get: { chat.alwaysOn }, set: { model.setAlwaysOn(chat.id, $0) }))
            .disabled(!model.canStayOn(chat)).help(WorkChatWords.alwaysOn(canTurnOn: model.canStayOn(chat)))
        Button("Путь в сеть…") { ask(.path(chat.id)) }
        Divider()
        Button("Добавить аккаунт…") { ask(.add(nil)) }.disabled(!WorkChatStore.shared.canAdd)
        Button("Переименовать…") { ask(.rename(chat.id)) }
        if list.count > 1, !inPanel {
            Button("Поднять выше") { model.move(chat.id, by: -1) }.disabled(list.first?.id == chat.id)
            Button("Опустить ниже") { model.move(chat.id, by: 1) }.disabled(list.last?.id == chat.id)
        }
        Divider()
        Button("Удалить аккаунт…", role: .destructive) { ask(.delete(chat.id)) }
    }
}

/// Всегда над страницей: каким путём она ходит в сеть. Telegram до входа: прокси выбирают прямо отсюда; у сайта
/// признака входа нет — у него строка всегда одна и ведёт в тот же вопрос о пути.
struct WorkChatPathLine: View {
    let model: WorkChatsModel
    let chat: WorkChat
    let ask: (WorkChatDialog) -> Void

    var body: some View {
        let fresh = chat.isTelegram && chat.path == .direct && !model.isSignedIn(chat)
        HStack(spacing: 6) {
            Image(systemName: chat.path == .direct ? "globe" : "network").foregroundStyle(.secondary).accessibilityHidden(true)
            if fresh {
                ViewThatFits(in: .horizontal) {   // узко: короткие слова вместо обрезанных
                    Text(verbatim: WorkChatWords.path(chat)).lineLimit(1)
                    Text(verbatim: WorkChatWords.path(chat, short: true)).lineLimit(1)
                }
                Button("Через прокси…") { ask(.path(chat.id)) }.buttonStyle(.hitLink).fixedSize()
            } else {
                Button { ask(.path(chat.id)) } label: { Text(verbatim: WorkChatWords.path(chat, short: chat.path == .direct)).lineLimit(1) }
                    .buttonStyle(.hitPlain)
            }
        }
        .help(WorkChatWords.path(chat))
    }
}

// MARK: - Страница

/// Страница аккаунта или то, почему её здесь нет. `host` — окно, в колонке которого она стоит; nil — пульт.
struct WorkChatPageArea: View {
    @ObservedObject var model: WorkChatsModel
    let chat: WorkChat
    let host: BrowserWindowController?
    /// Страница показана в колонке пульта справа (KK37); в разделе «Telegram» и в окнах — нет.
    var pult = false
    let ask: (WorkChatDialog) -> Void
    @AppStorage("workChats.hintSeen") private var hintSeen = false

    var body: some View {
        VStack(spacing: 0) {
            if chat.isTelegram, !model.isSignedIn(chat), !hintSeen, model.tab(chat.id) != nil {
                HStack(alignment: .top, spacing: 8) {
                    Text("Войдите по коду: телефон → Настройки → Устройства → Подключить устройство. По номеру — оставьте галочку «Keep me signed in», иначе вход не сохранится.")
                        .fixedSize(horizontal: false, vertical: true)   // целиком и в узкой колонке: галочка — в конце строки
                    Button("Понятно") { hintSeen = true }.fixedSize()
                }
                .workChatStrip(.accentColor)
            }
            if model.isLongIdle(chat) { Label { Text(verbatim: SidePanelWords.idle(chat)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "hand.tap") }.workChatStrip(.orange) }
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Страница стоит именно здесь: в этом окне, в колонке пульта или (Telegram) в разделе пульта.
    private var isHere: Bool {
        if let host { return model.place(chat.id) === host }
        return pult ? model.pultHolds(chat.id) : model.place(chat.id) == nil && !model.pultHolds(chat.id)
    }

    @ViewBuilder private var page: some View {
        if !isHere {
            ContentUnavailableView {
                Label(host == nil && !pult && model.pultHolds(chat.id) ? PultSideWords.inColumn(chat)
                      : SidePanelWords.elsewhere(chat, window: model.place(chat.id) == nil ? nil : model.hostName(chat.id)), systemImage: "macwindow.on.rectangle")
            } actions: {
                Button("Показать здесь") {
                    if let host { model.show(chat.id, in: host) } else if pult { model.showInPultColumn(chat.id) } else if model.showInPult(chat.id) { model.prepare(chat.id) }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if let block = model.block(chat) {
            blocked(block)
        } else if model.needsRelaunch(chat) {
            state(chat.isTelegram ? "Перезапустите Kaban, чтобы открыть этот аккаунт" : "Перезапустите Kaban, чтобы открыть эту страницу", "arrow.clockwise",
                  chat.isTelegram ? "С запуска открыто слишком много профилей: вход в аккаунт мог бы не запомниться." : "С запуска открыто слишком много профилей: вход на сайт мог бы не запомниться.") {
                Button("Перезапустить") { AppRelaunch.request() }
            }
        } else if model.isPaused(chat) {
            state("Ждёт вас", "hand.tap", chat.isTelegram ? "В этом Telegram давно ничего не нажимали. Чтобы вход не пропал, без вас Kaban его не открывает."
                                                          : "На этой странице давно ничего не нажимали. Чтобы вход не пропал, без вас Kaban её не открывает.") {
                Button("Открыть") { model.resume(chat.id) }.buttonStyle(.borderedProminent)
            }
        } else if let t = model.tab(chat.id), !t.isHibernated {
            if t.lastError != nil, !model.online {
                state("Нет сети", "wifi.slash", chat.isTelegram ? "Telegram откроется сам, когда она появится." : "Страница откроется сама, когда она появится.") {}
            } else {
                WorkChatPageHost(model: model, page: t).id(ObjectIdentifier(t))
                    // Telegram закрыт заставкой до первого числа на значке; сайт — пока не пришла сама страница.
                    .overlay { if t.isLoading, chat.isTelegram ? t.badgeCount == nil : t.progress < 0.5 { WorkChatLoading(title: SidePanelWords.opening(chat)) { t.reload() }.id(ObjectIdentifier(t)) } }
            }
        } else if model.tab(chat.id) != nil {
            // Спит. Перед человеком колонка страницу будит — тогда здесь уже сама страница, и строки «Спит» нет.
            // Разбудить сейчас нельзя (Kaban заперт, окно свёрнуто) — спокойная заглушка, а не «Открываем…».
            SidePageAsleep(wake: { model.wakeUp(chat.id) }) { if model.isOnScreen(chat.id) { model.prepare(chat.id) } }
        } else {
            ProgressView(SidePanelWords.opening(chat)).onAppear { model.prepare(chat.id) }
        }
    }

    @ViewBuilder private func blocked(_ block: ProxyGateBlock) -> some View {
        if block.isWaiting {
            ProgressView("Проверяем прокси…")
        } else if block == .noProxy {
            state(chat.isTelegram ? "Прокси этого аккаунта удалён" : "Прокси этой страницы удалён", "network.slash",
                  chat.isTelegram ? "Выберите путь: сам Kaban напрямую Telegram не пустит." : "Выберите путь: сам Kaban напрямую эту страницу не пустит.") {
                Button("Выбрать…") { ask(.path(chat.id)) }.buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                if block == .offline { Label("Нет интернета", systemImage: "wifi.slash") } else {
                    Label("Прокси «\(WorkChatWords.proxyName(chat))» не отвечает", systemImage: "exclamationmark.triangle")
                }
            } description: {
                VStack(spacing: 6) {
                    if case .down(let why) = block, let reason = WorkChatWords.reason(why) { Text(verbatim: reason) }
                    Text(chat.isTelegram ? LocalizedStringKey("Напрямую Telegram не пускаем.") : LocalizedStringKey("Напрямую эту страницу не пускаем."))
                }
            } actions: {
                HStack {
                    Button("Проверить ещё раз") { model.check(chat.id) }.buttonStyle(.borderedProminent)
                    Button("Другое подключение…") { ask(.path(chat.id)) }
                }
                .fixedSize()   // иначе в узком окне обрезается «Проверить ещё раз»
            }
        }
    }

    private func state(_ title: LocalizedStringKey, _ image: String, _ text: LocalizedStringKey, @ViewBuilder _ actions: () -> some View) -> some View {
        ContentUnavailableView { Label(title, systemImage: image) } description: { Text(text) } actions: { actions() }
    }
}

private extension View {
    /// Полоска над страницей: подсказка до входа, «давно не трогали».
    func workChatStrip(_ tint: Color) -> some View {
        font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6).background(tint.opacity(0.14))
    }
}

/// Пока страница не загрузилась; дольше двадцати секунд — с кнопкой.
private struct WorkChatLoading: View {
    let title: String
    let reload: () -> Void
    @State private var slow = false

    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(verbatim: slow ? String(localized: "Долго не отвечает") : title).foregroundStyle(.secondary)
            if slow { Button("Обновить") { slow = false; reload() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: slow) { if !slow { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { slow = true } } }
    }
}

struct WorkChatPageHost: NSViewRepresentable {
    let model: WorkChatsModel
    let page: BrowserTab

    func makeNSView(context: Context) -> MessengerPageView {
        let v = MessengerPageView(page: page)
        model.pageViews[page.id] = WeakPageView(v)
        return v
    }

    /// Страницу держит только последнее место показа: прежнее, пока его не убрали, назад её не тянет.
    func updateNSView(_ v: MessengerPageView, context: Context) {
        if !page.isHibernated, model.pageViews[page.id]?.view === v { v.attach() }
    }
}

extension WorkChatsModel {
    func unread(_ id: UUID) -> Int { UnreadCenter.shared.count(forProfile: id) }
    /// Сумма по аккаунтам Telegram — число у раздела в боковом меню и на кнопке окна. По всем страницам — `unreadInPanel`.
    var unread: Int { WorkChatStore.shared.telegrams.reduce(0) { $0 + unread($1.id) } }

    /// Вторая строка в списке аккаунтов.
    func stateText(_ c: WorkChat) -> String {
        switch block(c) {
        case .noProxy: return String(localized: "Прокси удалён")
        case .down: return String(localized: "Прокси не отвечает")
        case .offline: return String(localized: "Нет интернета")
        case .checking, .slow: return String(localized: "Проверяем прокси…")
        case nil: break
        }
        if isPaused(c) { return String(localized: "Ждёт вас") }
        if tab(c.id) == nil, needsRelaunch(c) { return String(localized: "Нужен перезапуск Kaban") }   // страницы нет и проверок нет
        if let t = tab(c.id), !t.isHibernated || t.sleepCheck != nil { return c.alwaysOn ? String(localized: "Всегда на связи") : String(localized: "На связи") }
        return String(localized: "Спит, проверяем раз в 15 минут")
    }
}
