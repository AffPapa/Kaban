// Добавление страницы в панель сайтов: готовая служба или адрес сайта и путь в сеть.
import SwiftUI

/// Что предлагает лист «Новая страница панели» и что он говорит о пределах.
@MainActor
enum SidePageAdd {
    struct Service: Identifiable, Equatable {
        let name: String
        let address: String
        var id: String { address }
        var host: String? { URL(string: address)?.host?.lowercased() }
    }

    /// Готовые службы. Адреса лежат в `MessengerPanel.panelServices` — там, где адреса мессенджеров уже названы на
    /// странице «Данные» (сторож `DataPageC2Tests`).
    static var services: [Service] { MessengerPanel.panelServices.map { Service(name: $0.name, address: $0.address) } }

    /// Что человеку стоит знать до добавления: известные пределы встроенного окна.
    static func note(for address: String) -> String? {
        guard let host = WorkChat.pageURL(address)?.host?.lowercased() else { return nil }
        if host == "google.com" || host.hasSuffix(".google.com") { return String(localized: "Google может не пустить во вход во встроенном окне") }
        if host == "slack.com" || host.hasSuffix(".slack.com") { return String(localized: "Звонки Slack работают только в Chrome и Firefox; переписка — и здесь") }
        return nil
    }

    /// Почему добавить нельзя; nil — можно (или адрес ещё не набран).
    static func refusal(for address: String) -> String? {
        let store = WorkChatStore.shared
        if !store.canAddPage { return SidePanelWords.full }
        if let u = WorkChat.pageURL(address), WorkChatsModel.isHome(u), !store.canAdd { return SidePanelWords.telegramFull }
        return nil
    }

    /// Название страницы готовой службы: «WhatsApp», а если такая уже есть — «WhatsApp 2». У Telegram название ставит модель.
    static func title(for service: Service) -> String? {
        if let u = WorkChat.pageURL(service.address), WorkChatsModel.isHome(u) { return nil }
        let taken = Set(WorkChatStore.shared.chats.map(\.title))
        return ([service.name] + (2...(WorkChat.pageLimit + 1)).map { "\(service.name) \($0)" }).first { !taken.contains($0) }
    }

    /// Название, которое лист подставляет сам (человек может поправить): имя готовой службы — с номером, если такая
    /// уже есть; у своего адреса — сайт. `profile` — страница этого профиля: занятые названия считаются у него.
    static func suggestedTitle(service: Service?, address: String, profile: ProfileRef? = nil) -> String {
        let taken = Set(profile.map { ProfileSidePages.shared.pages(of: $0).map(\.title) } ?? WorkChatStore.shared.chats.map(\.title))
        func free(_ name: String) -> String { ([name] + (2...(WorkChat.pageLimit + 1)).map { "\(name) \($0)" }).first { !taken.contains($0) } ?? name }
        if let service { return free(service.name) }
        guard let host = WorkChat.pageURL(address)?.host?.lowercased() else { return "" }
        if profile == nil, let u = WorkChat.pageURL(address), WorkChatsModel.isHome(u) { return free("Telegram") }
        return SiteHost.withoutWWW(host)
    }

    /// Почему страницу этого профиля завести нельзя; nil — можно.
    static func ownRefusal(_ ref: ProfileRef?) -> String? {
        guard let ref, case .persistent = ref else { return String(localized: "В частном окне недоступно: оно ничего не запоминает.") }
        return ProfileSidePages.shared.canAdd(ref) ? nil : ProfilePageWords.full
    }

    /// Завести страницу этого профиля (куки, прокси и защита — его) и показать в колонке его окна.
    @discardableResult
    static func addOwn(_ address: String, title: String?, phone: Bool = false, in wc: BrowserWindowController?) -> UUID? {
        guard let wc, let pid = wc.ref.profileID, let id = ProfileSidePages.shared.add(address, title: title, profile: pid, phone: phone) else { return nil }
        ProfileSidePages.shared.show(id, in: wc)
        return id
    }

    /// Завести страницу и сразу показать её в колонке окна. nil — не адрес или мест нет.
    @discardableResult
    static func add(_ address: String, title: String?, path: WorkChatPath, phone: Bool? = nil, in wc: BrowserWindowController?, pult: Bool = false) -> UUID? {
        guard refusal(for: address) == nil, let id = WorkChatsModel.shared.addPage(address, title: title, path: path, phone: phone) else { return nil }
        if let wc { WorkChatsModel.shared.present(id, in: wc) } else if pult { WorkChatsModel.shared.showInPultColumn(id) }   // из полосы пульта — в колонку пульта
        return id
    }
}

/// Лист «Новая страница панели»: для кого страница, служба или адрес, название и (у общей) путь в сеть.
/// Высота — по содержимому: строка про Google, поле прокси и отказ добавляют её сами.
struct SidePageAddView: View {
    /// Общая — один отдельный вход на все окна, свои куки и свой путь. Профиля — его вход, прокси и защита, только в его окнах.
    enum Kind: Hashable { case shared, profile }

    let model: WorkChatsModel
    let controller: WeakBrowserWindow?
    /// Лист из полосы пульта (KK37): страница только общая (у пульта нет профиля) и встанет в колонку пульта.
    let pult: Bool
    let close: () -> Void
    @State private var kind: Kind
    @State private var service: SidePageAdd.Service?
    @State private var address = ""
    @State private var title: String
    /// Название, которое лист подставил сам: пока в поле оно, новое подставляется на его место.
    @State private var auto: String
    @State private var way: WorkChatForm.Way?
    @State private var proxyID: UUID?
    /// Вид страницы; nil — человек не выбирал: общая — по общему выбору, страница профиля — устройство профиля.
    @State private var phone: Bool?

    init(model: WorkChatsModel, controller: WeakBrowserWindow?, service: SidePageAdd.Service? = nil, way: WorkChatForm.Way? = nil,
         kind: Kind = .shared, phone: Bool? = nil, pult: Bool = false, close: @escaping () -> Void) {
        (self.model, self.controller, self.pult, self.close) = (model, controller, pult, close)
        _phone = State(initialValue: phone)
        let name = SidePageAdd.suggestedTitle(service: service, address: "", profile: kind == .profile ? controller?.value?.ref : nil)
        _kind = State(initialValue: kind)
        _service = State(initialValue: service)
        _way = State(initialValue: way)
        _title = State(initialValue: name)
        _auto = State(initialValue: name)
    }

    private var ref: ProfileRef? { controller?.value?.ref }
    private var chosen: String { service?.address ?? address }
    private var path: WorkChatPath? { WorkChatForm.path(way, proxyID) }
    private var refusal: String? { kind == .profile ? SidePageAdd.ownRefusal(ref) : SidePageAdd.refusal(for: chosen) }
    private var ready: Bool { (kind == .profile || path != nil) && refusal == nil && WorkChat.pageURL(chosen) != nil }
    private var telegram: Bool { WorkChat.pageURL(chosen).map(WorkChatsModel.isHome) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Новая страница панели").font(.headline).padding([.horizontal, .top], 20)
            Form {
                if pult {
                    Section { Label { Text(verbatim: PultSideWords.addNote).summaryLineText() } icon: { Image(systemName: "info.circle") }.font(.callout).foregroundStyle(.secondary) }
                } else {
                    Section {
                        kindRow(.shared, "Для всех окон", SidePageKindWords.sharedNote(private: ref?.isPrivate == true))
                        kindRow(.profile, "Только в этом профиле", ref?.profileID == nil ? SidePageAdd.ownRefusal(ref) ?? "" : SidePageKindWords.ownNote)
                            .disabled(ref?.profileID == nil)
                    }
                }
                Section {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(SidePageAdd.services) { tile($0) }
                    }
                    TextField("Адрес сайта", text: $address, prompt: Text("например: example.com"))
                        .onChange(of: address) { if !address.isEmpty { service = nil }; rename() }
                    TextField("Название", text: $title, prompt: Text(verbatim: auto))
                    SidePageLookRow(phone: $phone, own: kind == .profile)   // вид: как на телефоне или как на компьютере (KK27)
                } footer: {
                    if let note = SidePageAdd.note(for: chosen) {
                        Label { Text(verbatim: note).summaryLineText() } icon: { Image(systemName: "info.circle") }.font(.callout).foregroundStyle(.secondary)
                    }
                }
                if kind == .shared {
                    Section {
                        WorkChatPathPicker(way: $way, proxyID: $proxyID)
                    } footer: {
                        Text(verbatim: pathNote).font(.callout).foregroundStyle(.secondary).summaryLineText()
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            SheetButtons("Добавить", ready: ready, cancel: close, action: add) {
                if let refusal { Text(verbatim: refusal).font(.callout).foregroundStyle(.orange).summaryLineText() }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: kind) { rename() }
        .onChange(of: service) { rename() }
    }

    /// Подставить название заново — если человек своё не вписал.
    private func rename() {
        let name = SidePageAdd.suggestedTitle(service: service, address: address, profile: kind == .profile ? ref : nil)
        if title == auto || title.isEmpty { title = name }
        auto = name
    }

    private func kindRow(_ k: Kind, _ name: LocalizedStringKey, _ note: String) -> some View {
        let on = kind == k
        return Button { kind = k } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Color.accentColor : .secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(verbatim: note).font(.callout).foregroundStyle(.secondary).summaryLineText()
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.hitPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tile(_ s: SidePageAdd.Service) -> some View {
        let on = service == s
        return Button {
            service = on ? nil : s
            if !on { address = "" }
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: SidePanelStrip.letterIcon(String(s.name.prefix(1)), SidePanelStrip.tint(host: WorkChatsModel.isHome(URL(string: s.address) ?? WorkChat.home) ? nil : s.host), size: 22))
                    .accessibilityHidden(true)
                Text(verbatim: s.name).lineLimit(1).fontWeight(on ? .semibold : .regular)
                Spacer(minLength: 0)
                if on { Image(systemName: "checkmark").font(.callout.weight(.bold)).foregroundStyle(Color.accentColor).accessibilityHidden(true) }
            }
            .padding(.horizontal, 8).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.hitPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var pathNote: String {
        switch way {
        case nil: SidePanelWords.note(.choose, telegram: telegram)
        case .direct: SidePanelWords.note(.direct, telegram: telegram)
        case .proxy: proxyID.flatMap { SidePanelWords.shared($0, telegram: telegram) } ?? SidePanelWords.note(.proxyDown, telegram: telegram)
        }
    }

    private func add() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .profile {
            guard SidePageAdd.addOwn(chosen, title: name.isEmpty ? auto : name, phone: phone ?? false, in: controller?.value) != nil else { return }
        } else {
            // Аккаунту Telegram с подставленным названием имя ставит модель («Telegram», «Telegram 2»…).
            let given = name.isEmpty || (telegram && name == auto) ? (telegram ? nil : auto) : name
            guard let path, SidePageAdd.add(chosen, title: given, path: path, phone: phone, in: controller?.value, pult: pult) != nil else { return }
        }
        close()
    }
}
