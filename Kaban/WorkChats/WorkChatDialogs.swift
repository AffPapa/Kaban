import SwiftUI

/// Что спрашивают о странице панели (аккаунте Telegram или сайте). В пульте — листом раздела (`WorkChatDialogs`),
/// в окне браузера — листом окна (`SidePageAsk`).
enum WorkChatDialog: Equatable {
    case add(WorkChatForm.Way?), path(UUID), rename(UUID), delete(UUID)
}

struct WorkChatDialogs: ViewModifier {
    let model: WorkChatsModel
    @Binding var dialog: WorkChatDialog?
    @State private var name = ""

    private func open(_ match: @escaping (WorkChatDialog) -> Bool) -> Binding<Bool> {
        Binding(get: { dialog.map(match) ?? false }, set: { if !$0, dialog.map(match) == true { dialog = nil } })
    }
    private var chat: WorkChat? {
        switch dialog {
        case .rename(let id), .delete(let id), .path(let id): WorkChatStore.shared.chat(id)
        default: nil
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: open { if case .add = $0 { true } else if case .path = $0 { true } else { false } }) {
                if case .add(let way) = dialog { WorkChatForm(chat: nil, model: model, way: way) } else if let chat { WorkChatForm(chat: chat, model: model) }
            }
            .onChange(of: dialog) { if case .rename = dialog { name = chat?.title ?? "" } }
            .alert("Название аккаунта", isPresented: open { if case .rename = $0 { true } else { false } }, presenting: chat) { c in
                TextField("Название", text: $name)
                Button("Сохранить") { model.rename(c.id, name) }
                Button("Отмена", role: .cancel) {}
            }
            .alert("Удалить аккаунт «\(chat?.title ?? "")»?", isPresented: open { if case .delete = $0 { true } else { false } }, presenting: chat) { c in
                Button("Удалить", role: .destructive) { WorkChatDeletion.start(c.id) }
                Button("Сначала выйти в Telegram") { model.select(c.id) }
                Button("Отмена", role: .cancel) {}
            } message: { _ in
                Text("Kaban сотрёт вход и данные этого аккаунта на этом Mac, вернуть их нельзя. Переписка в Telegram останется. Чтобы вход пропал и из списка устройств Telegram, сначала выйдите из аккаунта в настройках самого Telegram.")
            }
    }
}

/// Один вопрос: каким путём страница ходит в сеть. Новому аккаунту Telegram (`chat` nil) название ставится само.
struct WorkChatForm: View {
    enum Way: Hashable { case direct, proxy }

    let chat: WorkChat?
    let model: WorkChatsModel
    /// Лист показан не средствами SwiftUI (из колонки окна, `SidePageAsk`): закрывает его тот, кто показал.
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var way: Way?
    @State private var proxyID: UUID?
    /// Останется ли хранилище при смене пути (`WorkChatsModel.keepsStore`); nil — ещё не спросили.
    @State private var keeps: Bool?
    @State private var asking = false

    init(chat: WorkChat?, model: WorkChatsModel, way: Way? = nil, close: (() -> Void)? = nil) {
        self.chat = chat
        self.model = model
        self.close = close
        // Telegram до входа: строка «Через прокси…» ведёт сюда — выбор уже ясен. У сайта отмечен его нынешний путь.
        _way = State(initialValue: chat.map { $0.path == .direct && (!$0.isTelegram || model.isSignedIn($0)) ? .direct : .proxy } ?? way)
        _proxyID = State(initialValue: chat?.path.proxyID.flatMap { BrowserApp.shared.proxies.proxy($0)?.id })
    }

    private var path: WorkChatPath? { Self.path(way, proxyID) }
    private var telegram: Bool { chat?.isTelegram != false }

    static func path(_ way: Way?, _ proxyID: UUID?) -> WorkChatPath? {
        switch way {
        case .direct: .direct
        case .proxy: proxyID.map { .proxy($0) }
        case nil: nil
        }
    }

    /// Спросить ли человека «Оставить вход» или «Начать заново»: путь меняют до замеченного входа, а в хранилище
    /// уже есть данные сайта. Молча ни стирать вход, ни связывать прежний адрес с новым нельзя.
    static func asksToKeep(signedIn: Bool, holdsData: Bool?, changed: Bool) -> Bool { changed && !signedIn && holdsData == true }

    /// Можно ли нажать «Сохранить»: путь выбран, а у страницы, которой путь меняют, хранилище уже ответило, есть ли
    /// в нём данные. До ответа нельзя: молча хранилище не остаётся (прежний адрес связался бы с новым) и не стирается.
    static func canSave(path: WorkChatPath?, existing: Bool, holdsData: Bool?) -> Bool { path != nil && (!existing || holdsData != nil) }

    private var mustAsk: Bool {
        guard let chat, let path else { return false }
        return Self.asksToKeep(signedIn: model.trustsSignIn(chat), holdsData: keeps, changed: path != chat.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(chat == nil ? "Новый аккаунт Telegram" : "Путь в сеть").font(.headline).padding([.horizontal, .top], 20)
            Form {
                Section {
                    WorkChatPathPicker(way: $way, proxyID: $proxyID)
                } footer: {
                    Text(verbatim: note).font(.callout).foregroundStyle(.secondary).summaryLineText()
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)   // высота листа — по содержимому: поле прокси добавляет её само
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { done() }.keyboardShortcut(.cancelAction)
                Button(chat == nil ? "Продолжить" : "Сохранить") { press() }
                    .keyboardShortcut(.defaultAction).disabled(!Self.canSave(path: path, existing: chat != nil, holdsData: keeps))
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task { if let chat { keeps = await model.keepsStore(chat) } }
        .alert(SidePanelWords.keepTitle(chat), isPresented: $asking) {
            Button("Оставить вход") { save(keep: true) }
            Button("Начать заново", role: .destructive) { save(keep: false) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(verbatim: SidePanelWords.keepText(chat))
        }
    }

    private var note: String {
        var lines: [String] = []
        switch way {
        case nil: lines.append(SidePanelWords.note(.choose, telegram: telegram))
        case .direct: lines.append(SidePanelWords.note(.direct, telegram: telegram))
        case .proxy: lines.append(proxyID.flatMap { SidePanelWords.shared($0, telegram: telegram) } ?? SidePanelWords.note(.proxyDown, telegram: telegram))
        }
        // Что станет с входом, говорим только после ответа хранилища: до него обещать «чистый лист» нельзя.
        if let chat, path != nil, path != chat.path, let keeps {
            lines.append(SidePanelWords.note(mustAsk ? .asks : keeps ? .keeps : .fresh, telegram: telegram))
        }
        return lines.joined(separator: " ")
    }

    private func done() { if let close { close() } else { dismiss() } }

    /// «Сохранить». Хранилище спрашивается заново прямо перед записью: пока лист был открыт, в аккаунт могли войти
    /// (в этой странице или в другом окне) — тогда вместо молчаливого «вход остаётся» задаётся обещанный вопрос.
    private func press() {
        guard let chat, let path, path != chat.path else { save(keep: nil); return }
        Task { @MainActor in
            let now = await Self.recheck(chat, path, model: model)
            keeps = now.keeps
            if now.ask { asking = true } else { save(keep: now.keeps ? nil : false) }
        }
    }

    /// Ответ хранилища на эту минуту и нужно ли спросить человека «Оставить вход / Начать заново».
    static func recheck(_ chat: WorkChat, _ path: WorkChatPath, model: WorkChatsModel) async -> (keeps: Bool, ask: Bool) {
        let keeps = await model.keepsStore(chat)
        return (keeps, asksToKeep(signedIn: model.trustsSignIn(chat), holdsData: keeps, changed: path != chat.path))
    }

    private func save(keep: Bool?) {
        guard let path, Self.canSave(path: path, existing: chat != nil, holdsData: keeps) else { return }
        guard let chat else { model.add(path: path); done(); return }
        // Страница откроется заново: звонок — отказ, набранный текст — вопрос. Отказ — путь и страница прежние, лист открыт.
        model.changePath(chat.id, path, keep: keep) { done() }
    }
}

/// Выбор пути в сеть — один вид на аккаунт Telegram и на страницу панели: напрямую или через прокси из списка.
struct WorkChatPathPicker: View {
    @Binding var way: WorkChatForm.Way?
    @Binding var proxyID: UUID?
    @State private var adding = false

    var body: some View {
        Picker("Путь в сеть", selection: $way) {
            Text("Напрямую").tag(WorkChatForm.Way?.some(.direct))
            Text("Через прокси").tag(WorkChatForm.Way?.some(.proxy))
        }
        .pickerStyle(.radioGroup)
        if way == .proxy {
            Picker(ProxyWords.single, selection: $proxyID) {
                Text("Выберите прокси").tag(UUID?.none)
                ForEach(BrowserApp.shared.proxies.proxies) { p in Text(verbatim: "\(p.flag) \(p.display)").tag(Optional(p.id)) }
            }
            Button { adding = true } label: { Label("Добавить прокси…", systemImage: "plus") }
                .popover(isPresented: $adding, arrowEdge: .bottom) { ProxyQuickAddPopover(selection: $proxyID) { adding = false } }
        }
    }
}

/// Вопросы о странице панели из окна браузера (меню значка, шапка колонки): лист окна, а не раздела пульта.
@MainActor
enum SidePageAsk {
    /// Подменяется в тестах и при съёмке: настоящих листов там не показывают.
    static var show: (WorkChatDialog, BrowserWindowController?) -> Void = { present($0, over: $1) }

    static func present(_ dialog: WorkChatDialog, in wc: BrowserWindowController?) { show(dialog, wc) }

    private static func present(_ dialog: WorkChatDialog, over wc: BrowserWindowController?) {
        // Окна профиля нет — вопрос из полосы пульта (KK37): лист пульта.
        let window = wc?.window ?? (wc == nil ? ControlCenter.window : nil), store = WorkChatStore.shared, model = WorkChatsModel.shared
        switch dialog {
        case .add:
            Sheets.show(over: window, alone: window == nil) { close in SidePageAddView(model: model, controller: wc.map(WeakBrowserWindow.init), pult: wc == nil && window != nil, close: close) }
        case .path(let id):
            guard let c = store.chat(id) else { return }
            Sheets.show(over: window, alone: window == nil) { close in WorkChatForm(chat: c, model: model, close: close) }
        case .rename(let id):
            guard let c = store.chat(id) else { return }
            let (alert, field) = renameAlert(c)
            alert.whenConfirmed(in: window) { model.rename(id, field.stringValue) }
        case .delete(let id):
            guard let c = store.chat(id) else { return }
            let alert = deleteAlert(c)
            guard let window, window.isVisible else { answer(alert.runModal(), to: c); return }
            alert.beginSheetModal(for: window) { r in MainActor.assumeIsolated { answer(r, to: c) } }
        }
    }

    static func renameAlert(_ c: WorkChat) -> (NSAlert, NSTextField) {
        let alert = NSAlert(SidePanelWords.renameTitle(c), "", buttons: [String(localized: "Сохранить"), String(localized: "Отмена")])
        let field = NSTextField(string: c.title)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityLabel(String(localized: "Название"))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return (alert, field)
    }

    /// Вопрос перед удалением — тот же, что у аккаунта Telegram в пульте; у сайта без кнопки «Сначала выйти в Telegram».
    static func deleteAlert(_ c: WorkChat) -> NSAlert {
        var buttons = [String(localized: "Удалить")]
        if c.isTelegram { buttons.append(String(localized: "Сначала выйти в Telegram")) }
        return NSAlert(SidePanelWords.deleteTitle(c), SidePanelWords.deleteText(c), buttons: buttons + [String(localized: "Отмена")], destructive: true)
    }

    /// Первая кнопка — удалить теми же шагами, что аккаунт Telegram (`WorkChatDeletion`); вторая у Telegram — показать
    /// его, чтобы человек вышел из аккаунта сам.
    static func answer(_ r: NSApplication.ModalResponse, to c: WorkChat) {
        if r == .alertFirstButtonReturn { WorkChatsModel.shared.remove(c.id) } else if r == .alertSecondButtonReturn, c.isTelegram { WorkChatsModel.shared.reveal(c.id) }
    }
}
