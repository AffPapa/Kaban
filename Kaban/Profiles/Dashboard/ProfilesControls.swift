import AppKit
import SwiftUI

/// Полоска над таблицей, когда включён поиск или фильтр: «Показано 5 из 13 · Сбросить». Что за раздел — в заголовке окна.
struct FilterBanner: View {
    @ObservedObject var model: ProfilesModel

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                line(save: model.quickFilter.isActive && model.activeList == nil && model.canSaveList)
                line(save: false)   // рядом с открытой карточкой; сохранить список можно и из «Фильтра»
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.bar)
            Divider()
        }
    }

    private func line(save: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("Показано \(model.rows.count) из \(model.unfilteredCount)").monospacedDigit().lineLimit(1)
            if model.quickFilter.isActive, model.activeList == nil {
                Text("· \(model.quickFilter.title)").foregroundStyle(.secondary).lineLimit(1)
            }
            Text("·").foregroundStyle(.secondary)
            Button("Сбросить") { model.clearFilter() }
                .buttonStyle(.hitLink)
                .help("Убрать поиск и фильтр")
            if save {
                Text("·").foregroundStyle(.secondary)
                Button("Сохранить как список") { model.saveCurrentAsList() }
                    .buttonStyle(.hitLink)
                    .help("Запомнить эти условия под именем — список появится в боковом меню и будет открываться одним щелчком")
            }
            Spacer(minLength: 0)
        }
    }
}

/// Меню статусов в ячейке таблицы (AppKit: у пунктов цветные кружки и галочка у текущего).
@MainActor
enum ProfileStatusMenu {
    static func popUp(current: String, model: ProfilesModel, ids: [UUID]) {
        let menu = NSMenu()
        let now = ProfileStages.stage(current)
        for p in ProfileStages.all {
            let item = ClosureMenuItem(plain: p.title) { model.setStatus(ids, p.title) }
            item.image = dot(ProfileColorPalette.color(p.color))
            item.state = now?.id == p.id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(plain: String(localized: "Новый этап…")) { model.promptCustomStatus(ids) })
        menu.addItem(ClosureMenuItem(plain: String(localized: "Настроить этапы…")) { StageEditor.show() })
        let none = ClosureMenuItem(plain: String(localized: "Без этапа")) { model.setStatus(ids, "") }
        none.isEnabled = !current.isEmpty || ids.count > 1
        menu.addItem(none)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func dot(_ color: NSColor) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }
}

/// Пункты «Статус» для меню строки и полосы массовых действий.
struct ProfileStatusMenuItems: View {
    @ObservedObject var model: ProfilesModel
    let ids: [UUID]
    var body: some View {
        ForEach(ProfileStages.all) { p in
            Button(p.title) { model.setStatus(ids, p.title) }
        }
        Divider()
        Button("Новый этап…") { model.promptCustomStatus(ids) }
        Button("Настроить этапы…") { StageEditor.show() }
        Button("Без этапа") { model.setStatus(ids, "") }
    }
}

/// Пункты меню строки таблицы профилей. Не больше 12 на верхнем уровне (как в Mail и Finder):
/// частое — сверху, редкое — в подменю «Ещё». Всё по-прежнему есть в строке меню или в ⌘K (таблица команд
/// `QuickOpenCommand.all`, профильная часть — `profileCommands`; добавление из файла там одной командой
/// «Добавить профили из файла…»).
enum ProfileRowMenu {
    enum More: Hashable {
        case note, like, saveAsTemplate, cookies, exportFiles, robot, sync
        /// «В таблицу» — строки учёта в «Документах», связанные с профилями.
        case table
        /// «Переименовать…» по образцу («Магазин 001…») — для двух и больше профилей (один правится прямо в строке).
        case rename
    }

    enum Entry: Hashable {
        /// `openAndTile` — «Открыть выделенные и разложить» (рабочий набор, `WorkSet`): только для двух и больше профилей.
        case open, openAndTile, closeWindows, showCard, duplicate, pin(on: Bool)
        case group, status, proxy, tags
        /// «Напомнить…» — вне архива: там напоминания молчат.
        case remind
        case more([More])
        case archive, unarchive, delete
        case divider
    }

    static let maxTopLevel = 12

    static func entries(count: Int, archived: Bool, anyOpen: Bool, allPinned: Bool) -> [Entry] {
        let single = count == 1
        var e: [Entry] = []
        if !archived {
            e.append(.open)
            if count >= 2 { e.append(.openAndTile) }
        }
        if anyOpen { e.append(.closeWindows) }
        if single { e += [.showCard, .duplicate] }
        if !archived { e.append(.pin(on: !allPinned)) }
        e += [.divider, .group, .status, .proxy, .tags]
        if !archived { e.append(.remind) }
        var more: [More] = []
        if single { more += [.note, .saveAsTemplate, .cookies] }   // «Заметка…» — правка прямо в строке
        if count >= 2 { more.append(.rename) }
        if !archived { more.append(.like) }
        more.append(.exportFiles)   // «Перенести…»: в окне сохранения — профиль Kaban или таблица CSV
        if !archived {
            more.append(.table)
            more.append(.robot)
            if count >= 2 { more.append(.sync) }
        }
        e.append(.more(more))
        e += [.divider, archived ? .unarchive : .archive]
        if archived { e.append(.delete) }   // удалить навсегда — только из архива; вне архива ⌫ кладёт в архив с «Вернуть»
        return e
    }

    /// Сколько пунктов на верхнем уровне (без разделителей).
    static func topLevelCount(_ entries: [Entry]) -> Int { entries.filter { $0 != .divider }.count }
}

/// Один пункт меню строки таблицы профилей.
struct ProfileRowMenuItem: View {
    let entry: ProfileRowMenu.Entry
    let ids: [UUID]
    @ObservedObject var model: ProfilesModel

    var body: some View {
        switch entry {
        case .open: Button("Открыть") { model.openAsking(ids) }.keyboardShortcut("o", modifiers: .command)
        case .openAndTile: Button(WorkSetActions.openSelectedTitle) { model.openAndTile(ids) }
        case .closeWindows: Button("Закрыть окна") { model.closeWindows(ids) }
        case .showCard: Button("Показать карточку") { if let id = ids.first { model.focus(id) } }
        case .duplicate: Button("Дублировать") { if let id = ids.first { model.duplicate(id) } }.keyboardShortcut("d", modifiers: .command)
        case .pin(let on): Button(on ? "Закрепить наверху" : "Открепить") { model.setPinned(ids, on) }
        case .group: Button("Группа…") { model.pickGroup(ids) }
        case .status: Menu("Этап") { ProfileStatusMenuItems(model: model, ids: ids) }
        case .proxy: Menu("Прокси") { ProxyMenuItems(model: model, ids: ids) }   // «Заменить нерабочие прокси…» — внутри
        case .tags: Button("Теги…") { model.pickTags(ids) }
        case .remind: Button("Напомнить…") { ReminderEditor.show(ids) }
        case .more(let items):
            Menu("Ещё") {
                ForEach(items, id: \.self) { moreItem($0) }
            }
        case .archive: Button("В архив") { model.archive(ids) }
        case .unarchive: Button("Вернуть из архива") { model.unarchive(ids) }
        case .delete: Button("Удалить навсегда…", role: .destructive) { model.delete(ids) }
        case .divider: Divider()
        }
    }

    @ViewBuilder private func moreItem(_ m: ProfileRowMenu.More) -> some View {
        switch m {
        case .note: Button("Изменить заметку") { if let id = ids.first { model.editNote(id) } }
        case .like: Button("Сделать как у…") { LikeProfileSheet.show(ids, model: model) }
        case .saveAsTemplate: Button("Сохранить как шаблон") { if let id = ids.first { model.saveAsTemplate(id) } }
        case .cookies: Button("Куки") { if let id = ids.first { CookiesWindow.show(profile: .persistent(id)) } }
        case .exportFiles: Button(ids.count == 1 ? "Перенести профиль…" : "Перенести профили…") { model.transfer(ids) }
        case .table: DocFromProfilesMenu(ids: ids)
        case .robot: WarmMenuItems(ids: ids)
        case .sync: Button("Синхронизировать окна") { model.sync(ids) }
        case .rename: Button("Переименовать…") { ProfileBulkRename.show(ids) }
        }
    }
}

/// Подпись прокси в меню выбора: видно, работает ли он и свободен ли.
enum ProxyMenuTitle {
    static func state(_ px: ProxyRecord) -> String {
        switch px.lastStatus {
        case "ok": String(localized: "работает")
        case "fail": String(localized: "не отвечает")
        default: String(localized: "не проверен")
        }
    }

    @MainActor static func title(_ px: ProxyRecord, users: Int) -> String { "\(px.flag) \(px.display) · \(state(px)) · \(ProxyUsage.text(px.id, users))" }
}

/// Пункты «Прокси»: свободный рабочий, без прокси или один из сохранённых (с состоянием и занятостью).
struct ProxyMenuItems: View {
    @ObservedObject var model: ProfilesModel
    let ids: [UUID]
    /// Прокси больше — вместо сотен пунктов один: «Все прокси…» открывает тот же список отдельным меню по щелчку.
    static let compactThreshold = 20

    var body: some View {
        let app = BrowserApp.shared
        let users = ProxyUsage.counts()
        let freeOK = app.proxies.proxies.filter { $0.lastStatus == "ok" && (users[$0.id] ?? 0) == 0 }.count
        Button("Проверить прокси") { model.checkProxies(of: ids) }
            .disabled(!model.hasProxy(ids))
        Divider()
        Button(ids.count >= 2 ? "Свободные рабочие (каждому свой)" : "Любой свободный рабочий прокси") { model.assignFreeWorking(ids) }
            .disabled(freeOK == 0)
        if model.hasDeadProxy(ids) {
            Button("Заменить прокси, которые не отвечают…") { model.replaceDeadProxies(ids) }
        }
        if ids.count >= 2 {
            Button("Раздать по одному из списка…") { model.assignProxies(ids) }
        }
        Divider()
        ProxyChoices(users: users, add: { ProxyAddSheet.show(for: ids) }) { model.setProxy(ids, $0) }
    }
}

/// «Без прокси», сами прокси (немного — все; сотни — первые и «Все прокси…»), «Добавить» и «Открыть».
/// Общее у меню таблицы, полосы и карточки.
struct ProxyChoices: View {
    /// Занятость — из `ProxyUsage.counts()`, посчитанная один раз на всё меню.
    let users: [UUID: Int]
    let add: () -> Void
    let choose: @MainActor (UUID?) -> Void

    var body: some View {
        let all = BrowserApp.shared.proxies.proxies
        Button("Без прокси") { choose(nil) }
        if !all.isEmpty { Divider() }
        let shown = ProxyPickMenu.shown(all, users: users)
        ForEach(shown) { px in
            Button(ProxyMenuTitle.title(px, users: users[px.id] ?? 0)) { choose(px.id) }
        }
        if shown.count < all.count {
            Button { ProxyPickMenu.popUp(users: users) { choose($0) } } label: { Text(verbatim: ProxyPickMenu.title) }
        }
        Divider()
        Button("Добавить прокси…", action: add)   // у новичка список пуст — вставить строку можно прямо здесь
        Button("Открыть «Прокси»") { ProxiesWindow.show() }
    }
}

/// Полный список прокси отдельным меню: те же подписи и действие, но строится по щелчку.
@MainActor
enum ProxyPickMenu {
    static var title: String { String(localized: "Все прокси") + "…" }
    /// Сколько прокси показать сразу, когда всех больше `ProxyMenuItems.compactThreshold`.
    static let first = 10

    /// Что стоит в меню сразу: всё, пока прокси немного; иначе — свободные рабочие, в порядке списка.
    static func shown(_ all: [ProxyRecord], users: [UUID: Int], keep: UUID? = nil) -> [ProxyRecord] {
        guard all.count > ProxyMenuItems.compactThreshold else { return all }
        let head = Set(all.lazy.filter { $0.lastStatus == "ok" && (users[$0.id] ?? 0) == 0 }.prefix(first).map(\.id))
        return all.filter { head.contains($0.id) || $0.id == keep }
    }

    static func items(users: [UUID: Int], choose: @escaping @MainActor (UUID) -> Void) -> [NSMenuItem] {
        BrowserApp.shared.proxies.proxies.map { px in
            ClosureMenuItem(plain: ProxyMenuTitle.title(px, users: users[px.id] ?? 0)) { choose(px.id) }
        }
    }

    static func popUp(users: [UUID: Int], choose: @escaping @MainActor (UUID) -> Void) {
        let menu = NSMenu()
        items(users: users, choose: choose).forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// Полоса массовых действий: видна, когда выделено два профиля и больше.
///
/// По ширине пульта у полосы четыре вида (`BulkBarVariant`). Ширина каждого измеряется один раз за запуск (`BulkBarFit`),
/// и строится сразу нужный: `ViewThatFits` на каждую перерисовку измерял все — больше половины работы главного
/// потока при выделенных профилях. Система подбирает вид только при первом появлении полосы.
struct BulkBar: View {
    @ObservedObject var model: ProfilesModel
    let ids: [UUID]
    /// Растёт, когда по новой ширине подходит другой вид полосы: полоса строится заново.
    @State private var refit = 0

    /// Подсказка кнопки «Открыть»: что прячется под стрелкой.
    static var openHelp: String { String(localized: "Открыть выбранные профили. Стрелка — открыть и разложить окна сеткой по экрану") }

    var body: some View {
        let _ = refit
        let archived = model.section == .archived
        let digits = String(ids.count).count
        let variant = BulkBarFit.pick(archived: archived, digits: digits)
        VStack(spacing: 0) {
            Divider()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    BulkBarFit.barWidth = width
                    if BulkBarFit.pick(archived: archived, digits: digits) != variant { refit += 1 }
                }
            HStack(spacing: 10) {
                Text("Выбрано: \(ids.count)").fontWeight(.semibold).monospacedDigit()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        BulkBarFit.countWidths[digits] = width
                        if BulkBarFit.pick(archived: archived, digits: digits) != variant { refit += 1 }
                    }
                Spacer(minLength: 6)
                if let variant {
                    BulkBarButtons(model: model, ids: ids, archived: archived, variant: variant)
                } else {
                    ViewThatFits(in: .horizontal) {
                        ForEach(BulkBarVariant.allCases, id: \.self) { BulkBarButtons(model: model, ids: ids, archived: archived, variant: $0) }
                    }
                    .task(id: archived) {
                        BulkBarFit.measure(archived: archived, model: model)
                        if BulkBarFit.pick(archived: archived, digits: digits) != nil { refit += 1 }
                    }
                }
            }
            .barStrip()
        }
    }
}

/// Кнопки полосы массовых действий: чем уже пульт, тем больше их в «Ещё». Кнопка всегда со словом, и слово то же,
/// что в меню строки и в карточке.
struct BulkBarButtons: View {
    @ObservedObject var model: ProfilesModel
    let ids: [UUID]
    let archived: Bool
    let variant: BulkBarVariant

    var body: some View {
        let _ = BulkBarFit.noteBuild()
        HStack(spacing: 6) {
            if archived { archiveButtons } else { buttons }
            Menu { more } label: { Label("Ещё", systemImage: "ellipsis.circle") }
                .fixedSize()
                .help("Остальные действия с выделенными профилями")
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()   // иначе «Группа» сжимается до «…», хотя место есть
    }

    @ViewBuilder private var archiveButtons: some View {
        Button { model.unarchive(ids) } label: { Label("Вернуть из архива", systemImage: "arrow.uturn.backward") }
        if variant < .short { stage }
    }

    @ViewBuilder private var buttons: some View {
        // Щелчок — открыть; стрелка — «Открыть выделенные и разложить» (окна сеткой по экрану, `WorkSet`).
        Menu {
            Button(WorkSetActions.openSelectedTitle) { model.openAndTile(ids) }.disabled(ids.count < 2)
        } label: { Label("Открыть", systemImage: "play.fill") } primaryAction: { model.openAsking(ids) }
            .fixedSize()
            .help(BulkBar.openHelp)
        if variant < .short {
            Button { model.closeWindows(ids) } label: { Label("Закрыть окна", systemImage: "stop.circle") }.disabled(!anyOpen)
        }
        if variant == .full {
            Button { model.pickGroup(ids, anchor: .mouse) } label: { Label("Группа", systemImage: "folder") }
            Button { model.pickTags(ids, anchor: .mouse) } label: { Label("Теги", systemImage: "tag") }
        }
        if variant < .short { stage }
        if variant < .tiny {
            Menu { ProxyMenuItems(model: model, ids: ids) } label: { Label("Прокси", systemImage: "network") }.fixedSize()
        }
        if variant == .full {
            Button { model.sync(ids) } label: { Label("Синхронизировать окна", systemImage: "rectangle.on.rectangle") }
                .help("Открыть окна выбранных профилей, разложить сеткой и повторять действия первого во всех остальных")
        }
        if variant < .tiny {
            Button { QuickWarm.start(ids) } label: { Label("Прогреть", systemImage: "wand.and.stars") }
                .help("Прогреть сразу, обычным темпом. С ⌥ — выбрать сайты и темп")
        }
        if variant == .full {
            Button { model.archive(ids) } label: { Label("В архив", systemImage: "archivebox") }
        }
    }

    private var stage: some View {
        Menu { ProfileStatusMenuItems(model: model, ids: ids) } label: { Label("Этап", systemImage: "circle.lefthalf.filled") }.fixedSize()
    }

    private var anyOpen: Bool { ids.contains { model.isOpen($0) } }

    /// «Ещё»: чего нет на полосе — в том же порядке, что в меню строки.
    @ViewBuilder private var more: some View {
        if archived {
            if variant >= .short { Menu("Этап") { ProfileStatusMenuItems(model: model, ids: ids) } }
        } else {
            if variant >= .short { Button("Закрыть окна") { model.closeWindows(ids) }.disabled(!anyOpen) }
            if variant != .full {
                Button("Группа…") { model.pickGroup(ids, anchor: .mouse) }
                Button("Теги…") { model.pickTags(ids, anchor: .mouse) }
            }
            if variant >= .short { Menu("Этап") { ProfileStatusMenuItems(model: model, ids: ids) } }
            if variant == .tiny { Menu("Прокси") { ProxyMenuItems(model: model, ids: ids) } }
            Button("Напомнить…") { ReminderEditor.show(ids) }
            Divider()
            WarmMenuItems(ids: ids)
            if variant != .full { Button("Синхронизировать окна") { model.sync(ids) } }
            Button("Сделать как у…") { LikeProfileSheet.show(ids, model: model) }
            Button("Раздать прокси…") { model.assignProxies(ids) }   // «Заменить нерабочие…» — в меню «Прокси»
            Divider()
        }
        Button("Переименовать…") { ProfileBulkRename.show(ids) }
        Button("Перенести профили…") { model.transfer(ids) }
        if !archived { DocFromProfilesMenu(ids: ids) }
        Button("Экспорт куки…") { model.exportCookies(ids) }
        if archived {
            Divider()
            Button("Удалить навсегда…", role: .destructive) { model.delete(ids) }
        } else if variant != .full {
            Divider()
            Button("В архив") { model.archive(ids) }
        }
    }
}
