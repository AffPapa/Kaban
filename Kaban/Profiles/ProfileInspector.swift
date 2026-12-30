import AppKit
import SwiftUI

/// Карточка профиля справа от таблицы: шапка, действия и правка без отдельных окон.
struct ProfileInspector: View {
    @ObservedObject var model: ProfilesModel

    var body: some View {
        let _ = model.tick
        if let p = model.inspected, let d = model.draft, d.id == p.id {
            VStack(spacing: 0) {
                ProfileInspectorHeader(model: model, draft: d, profile: p)
                if let n = model.templateNotice { TemplateNoticeBar(model: model, notice: n) }
                Divider()
                ProfileDraftEditor(draft: d, focusName: model.focusNameFor == p.id, isOpen: model.isOpen(p.id))
                    .id(p.id)
                    .onAppear { if model.focusNameFor == p.id { DispatchQueue.main.async { model.focusNameFor = nil } } }
            }
        } else if model.selectedVisible.count > 1 {
            ProfileMultiActions(model: model, ids: model.selectedVisible)
        } else if model.inspected != nil {
            Color.clear.onAppear { model.syncDraft() }
        } else {
            ContentUnavailableView("Профиль не выбран", systemImage: "person.crop.rectangle",
                                   description: Text("Выберите профиль в таблице, чтобы увидеть и изменить его настройки."))
        }
    }
}

/// Шапка карточки: цвет, значок, имя, прокси, кнопка «Открыть» и меню «…». Показывает черновик — правки видны сразу.
struct ProfileInspectorHeader: View {
    @ObservedObject var model: ProfilesModel
    @ObservedObject var draft: ProfileDraft
    let profile: Profile
    @State private var addingProxy = false

    var body: some View {
        let app = BrowserApp.shared
        let shown = draft.profile
        let isOpen = model.isOpen(profile.id)
        let windows = app.windows.controllers.filter { $0.ref.profileID == profile.id }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: ProfileColorPalette.color(shown.color)).opacity(0.25))
                    Text(shown.icon.isEmpty ? profile.icon : shown.icon).font(.title2)
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(shown.name.isEmpty ? profile.name : shown.name).font(.headline).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(isOpen ? Color.green : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                        Text(isOpen ? String(localized: "Открыт, окон: \(windows)") : String(localized: "Не открыт"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            proxyLine
            // Ворота прокси: «прокси не отвечает», «прокси нет — напрямую не ходит», «прокси заменён · Вернуть».
            ProxyGateCardLine(profile: shown)
            // «Сделано само»: устройство подобрано под прокси — одна строка, одна кнопка отмены.
            DeviceAutoLineView(profile: shown, compact: true) { draft.setFingerprint($0) }
                .padding(.horizontal, 8)
            AutoWarmCardLine(profileID: profile.id)
            LoginTermsCardLine(profileID: profile.id)   // «Вход в Facebook кончится через 3 дня»
            // «1 284 куки с 37 сайтов» — запомненное число, хранилище профиля ради него не заводится.
            CookieStatsCardLine(profileID: profile.id)
            // Одна главная кнопка и меню «…» — вместо шести плиток.
            HStack(spacing: 8) {
                // Архивный профиль не открывается ниоткуда: его главная кнопка — возврат.
                Button { profile.state == .archived ? model.unarchive([profile.id]) : model.goToWindow(profile.id) } label: {
                    let (title, symbol) = Self.mainButton(profile.state, isOpen: isOpen)
                    Label(title, systemImage: symbol).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                ProfileCardMenu(model: model, profile: profile, isOpen: isOpen)
            }
        }
        .controlSize(.small)
        .padding(12)
    }

    static func mainButton(_ state: ProfileState, isOpen: Bool) -> (title: String, symbol: String) {
        if state == .archived { return (String(localized: "Вернуть из архива"), "tray.and.arrow.up") }
        return isOpen ? (String(localized: "Показать окно"), "macwindow") : (String(localized: "Открыть"), "play.fill")
    }

    @ViewBuilder private var proxyLine: some View {
        let app = BrowserApp.shared
        let pending = draft.profile.proxyID != draft.original.proxyID
        Group {
            if let px = app.proxies.proxy(draft.profile.proxyID) {
                let (state, color): (String, Color) = switch px.lastStatus {
                case "ok": (String(localized: "работает"), .green)
                case "fail": (String(localized: "не отвечает"), .red)
                default: (String(localized: "не проверен"), .secondary)
                }
                HStack(spacing: 6) {
                    Text(px.flag)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(px.display).font(.callout).lineLimit(1)
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 6, height: 6)
                            Text(state)
                            if !px.lastIP.isEmpty { Text("· IP \(px.lastIP)") }
                            if let t = px.latencyText { Text(verbatim: "· " + t) }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(px.lastStatus == "fail" ? px.lastError : "")
                    }
                    Spacer()
                    if CardProxyCheckButton.offers(px, for: draft.profile) { CardProxyCheckButton(proxy: px.id) }
                    proxyMenu
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "network.slash").foregroundStyle(.secondary)
                    // Прокси удалили, а прямой выход человек не разрешал — профиль не «без прокси», а «ждёт прокси».
                    Text(draft.profile.proxyOnly ? String(localized: "Прокси нет — напрямую профиль не ходит")
                                                 : String(localized: "Без прокси — сайты видят настоящий адрес"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    proxyMenu
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.08)))
        .overlay(alignment: .topTrailing) {
            if pending {
                Text("после перезапуска").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange.opacity(0.2))).offset(x: -4, y: -7)
            }
        }
    }

    /// «Сменить» пишет в черновик — как вкладка «Защита»: закрытый профиль сохраняется сразу, открытый — после перезапуска окна.
    private var proxyMenu: some View {
        Menu { CardProxyMenuItems(draft: draft) { addingProxy = true } } label: { Text("Сменить") }
            .fixedSize()
            .popover(isPresented: $addingProxy, arrowEdge: .bottom) {
                ProxyQuickAddPopover(selection: Binding(get: { draft.profile.proxyID }, set: { draft.chooseProxy($0) })) { addingProxy = false }
            }
            .help("Назначить другой прокси")
    }
}

/// «Проверить» у прокси в шапке карточки: прокси не отвечает или не проверен — проверка в одно нажатие прямо здесь,
/// без похода в раздел «Прокси» и без открытия профиля ради страницы «Прокси не отвечает».
struct CardProxyCheckButton: View {
    let proxy: UUID
    @State private var busy = false

    /// Нужна ли кнопка: прокси работает — проверять незачем; строка ниже уже предлагает «Проверить ещё раз» — второй не нужно.
    @MainActor static func offers(_ px: ProxyRecord, for profile: Profile) -> Bool {
        px.lastStatus != "ok" && ProxyGateCardLine.line(for: profile)?.button != .retry
    }

    /// Проверка и её итог плашкой («Прокси не отвечает: причина» или состояние). Подменяется в тестах.
    static var run: @MainActor (UUID) async -> Void = { id in
        ProxyStateMenu.checkNow(id, in: Toast.controlCenterWindow)
        await BrowserApp.shared.proxies.check(id)   // не вторая проверка: ждём итог той же
    }

    var body: some View {
        if busy {
            ProgressView().controlSize(.small).accessibilityLabel("Проверяется…")
        } else {
            Button("Проверить") {
                busy = true
                Task { @MainActor in await Self.run(proxy); busy = false }
            }
            .fixedSize()
            .help("Проверить прокси сейчас")
        }
    }
}

/// Пункты «Сменить» в шапке карточки. Отдельным видом: занятость прокси считается, когда меню открывают, а не с карточкой.
private struct CardProxyMenuItems: View {
    let draft: ProfileDraft
    let add: () -> Void

    var body: some View {
        var users = ProxyUsage.counts()
        if let own = draft.original.proxyID { users[own] = max(0, (users[own] ?? 0) - 1) }   // свой прокси профиля занятым не считаем
        let freeOK = BrowserApp.shared.proxies.proxies.first { $0.lastStatus == "ok" && (users[$0.id] ?? 0) == 0 }
        return Group {
            Button("Любой свободный рабочий прокси") { if let px = freeOK { draft.chooseProxy(px.id) } }
                .disabled(freeOK == nil)
            ProxyChoices(users: users, add: add) { draft.chooseProxy($0) }
        }
    }
}

/// Меню «…» карточки: всё, что раньше было плитками и «Ещё». Частое сверху, опасное в конце.
struct ProfileCardMenu: View {
    @ObservedObject var model: ProfilesModel
    let profile: Profile
    let isOpen: Bool

    var body: some View {
        let id = profile.id
        Menu {
            Button("Куки") { CookiesWindow.show(profile: .persistent(id)) }
            Button("Пароли") { ControlCenter.show(.passwords(profile: id)) }
            if profile.state != .archived {   // архив не открывается и не ходит на сайты
                if MessengerStore.hasAny(id) { Button("Мессенджеры") { MessengersWindow.show(profileID: id) } }
                WarmMenuItems(ids: [id])
                Button("Что видит сайт") { model.leakTest(id) }
            }
            if isOpen {
                Divider()
                Button("Закрыть окна") { model.closeWindows([id]) }
            }
            Divider()
            Button("Дублировать") { model.duplicate(id) }
                .help("Те же настройки, но без куки, входов и паролей; прокси — свободный из той же страны")
            Button("Сохранить как шаблон") { model.saveAsTemplate(id) }
            Button("Перенести профиль…") { model.transfer([id]) }
            Divider()
            if profile.state != .archived { Button("В архив") { model.archive([id]) } }
            if profile.state == .archived { Button("Удалить навсегда…", role: .destructive) { model.delete([id]) } }
        } label: {
            Image(systemName: "ellipsis").frame(width: 22, height: 18)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Действия с профилем"))
        .help("Куки, пароли, прогрев, проверка, копия, шаблон, перенос, архив")
    }
}

/// Несколько выделенных профилей: те же действия, что в полосе внизу таблицы, но списком с подписями.
struct ProfileMultiActions: View {
    @ObservedObject var model: ProfilesModel
    let ids: [UUID]

    var body: some View {
        let app = BrowserApp.shared
        let archived = model.section == .archived
        // Имён видно три, выбранных бывает 5000: собираем только показанные.
        let names = ids.prefix(3).compactMap { app.profiles.profile($0)?.name }
        let summary = ProxyUsage.summary(names, limit: 3) + (ids.count > names.count ? " +\(ids.count - names.count)" : "")
        let windows = model.windowCounts
        let anyOpen = !windows.isEmpty && ids.contains { windows[$0] != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "person.2.fill").font(.title2).foregroundStyle(.secondary).frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Выбрано: \(ids.count)").font(.headline)
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.bottom, 8)

                if archived {
                    row("Вернуть из архива", "arrow.uturn.backward") { model.unarchive(ids) }
                } else {
                    row("Открыть", "play.fill") { model.openAsking(ids) }
                    row("Закрыть окна", "stop.fill") { model.closeWindows(ids) }.disabled(!anyOpen)
                    Divider().padding(.vertical, 4)
                    row("Группа", "folder") { model.pickGroup(ids, anchor: .mouse) }
                    row("Теги", "tag") { model.pickTags(ids, anchor: .mouse) }
                    menuRow("Этап", "flag") {
                        ProfileStatusMenuItems(model: model, ids: ids)
                    }
                    menuRow("Прокси", "network") { ProxyMenuItems(model: model, ids: ids) }
                    row("Раздать прокси…", "arrow.triangle.branch") { model.assignProxies(ids) }
                        .help("Каждому выбранному профилю — свой прокси из списка")
                    Divider().padding(.vertical, 4)
                    row("Прогреть", "wand.and.stars") { QuickWarm.start(ids) }
                        .help("Прогреть сразу, обычным темпом. С ⌥ — выбрать сайты и темп")
                    row("Синхронизировать окна", "rectangle.on.rectangle") { model.sync(ids) }
                        .help("Открыть окна выбранных профилей, разложить сеткой и повторять действия первого во всех остальных")
                    Divider().padding(.vertical, 4)
                    row("В архив", "archivebox") { model.archive(ids) }
                }
                row("Перенести профили…", "square.and.arrow.up") { model.transfer(ids) }
                    .help("Сохранить профили в файл для другого Mac или в таблицу CSV")
                if archived { row("Удалить навсегда…", "trash", role: .destructive) { model.delete(ids) } }
            }
            .padding(12)
        }
    }


    private func rowLabel(_ title: LocalizedStringKey, _ image: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: image).frame(width: 20)
            Text(title)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func row(_ title: LocalizedStringKey, _ image: String, role: ButtonRole? = nil, _ run: @escaping () -> Void) -> some View {
        // Область нажатия — вся строка вместе с её отступами (5 сверху и снизу, 6 по бокам). Подложки под указателем нет:
        // соседние строки-меню её показать не могут, а вразнобой хуже.
        Button(role: role, action: run) { rowLabel(title, image) }
            .buttonStyle(.hitBorderless(leading: 6, trailing: 6, vertical: 5, glow: false))
            .foregroundStyle(role == .destructive ? Color.red : Color.primary)
            .padding(.vertical, 5).padding(.horizontal, 6)
    }

    private func menuRow<Items: View>(_ title: LocalizedStringKey, _ image: String, @ViewBuilder _ items: () -> Items) -> some View {
        Menu(content: items) { rowLabel(title, image) }
            .menuStyle(.borderlessButton)
            .foregroundStyle(Color.primary)
            .padding(.vertical, 5).padding(.horizontal, 6)
    }
}
