// Единый верх раздела пульта (F6): раздел не рисует свою шапку, а объявляет данными, что ему нужно в строке окна, —
// поиск, главную кнопку создания «+ …» и прочие кнопки. Рисует всё это один код здесь, одинаково у всех разделов:
// слева направо «вид и фильтр → прочее → „+“ → поиск». Рисование — родными элементами AppKit (`PaneTopNative.swift`, T7). Название раздела в строке окна ставит пульт сам
// (`ControlPane.title`, `ControlCenter.syncTitle`) — второго заголовка внутри раздела не бывает.
// Как пользоваться: `docs/redesign/записки/F6.md`. Образец — `Kaban/Notes/NotesPane.swift`.
// На будущее («не строить посещённый раздел заново», записка L5): раздел, которого нет на экране, получает
// `\.paneOnScreen == false` и ничего в строку окна не кладёт — в ней всегда объявление только текущего раздела.
import AppKit
import SwiftUI

/// Что раздел просит показать в строке окна. Пустое (`PaneTop.none`) — разделу нечего искать и создавать.
@MainActor
struct PaneTop {
    var search: Search?
    var create: Create?
    /// Прочие кнопки, слева направо: сначала вид и фильтр, потом остальное; редкое — в `Item.more` («…»).
    var items: [Item]

    init(search: Search? = nil, create: Create? = nil, items: [Item] = []) {
        (self.search, self.create, self.items) = (search, create, items)
    }

    /// «Настройки», «Справка» и подобные: ни поиска, ни «+».
    static let none = PaneTop()

    /// Поиск раздела: строка модели и подсказка в пустом поле. ⌘F ставит курсор сюда (`ControlCenterMenus.focusSearch`).
    struct Search {
        let text: Binding<String>
        let prompt: String
        let submit: (@MainActor () -> Void)?
        init(_ text: Binding<String>, prompt: String, submit: (@MainActor () -> Void)? = nil) {
            (self.text, self.prompt, self.submit) = (text, prompt, submit)
        }
    }

    /// Главная кнопка создания: значок «+» и подпись одним словом («Заметка», «Профиль», «Ящик»).
    struct Create {
        let title: String
        let help: String
        var enabled = true
        var action: (@MainActor () -> Void)?
        /// Меню собирается в момент нажатия: постоянное меню SwiftUI в строке окна пересобиралось бы на каждое изменение модели.
        var menu: (@MainActor () -> NSMenu)?
        var custom: AnyView?

        /// Создаётся один вид вещей.
        static func button(_ title: String, help: String, enabled: Bool = true, action: @escaping @MainActor () -> Void) -> Create {
            Create(title: title, help: help, enabled: enabled, action: action)
        }
        /// Создаётся несколько видов: нажатие открывает меню (как «+ Создать» на «Главной»).
        static func menu(_ title: String, help: String, enabled: Bool = true, _ menu: @escaping @MainActor () -> NSMenu) -> Create {
            Create(title: title, help: help, enabled: enabled, menu: menu)
        }
        /// Нажатие создаёт главное, стрелка рядом — другие способы.
        static func split(_ title: String, help: String, enabled: Bool = true, action: @escaping @MainActor () -> Void,
                          menu: @escaping @MainActor () -> NSMenu) -> Create {
            Create(title: title, help: help, enabled: enabled, action: action, menu: menu)
        }
        /// Запасной выход: готовый вид кнопки (например, уже отлаженное меню). Подпись и подсказка — для проверок и VoiceOver.
        static func view<V: View>(_ title: String, help: String, _ view: V) -> Create {
            Create(title: title, help: help, custom: AnyView(view))
        }
    }

    /// Прочая кнопка строки окна: значок, а слово — в подсказке и для VoiceOver (`titled` — слово видно и на кнопке).
    struct Item: Identifiable {
        enum Kind {
            case action(@MainActor () -> Void)
            case menu(@MainActor () -> NSMenu)
            case view(AnyView)
        }
        let id: String
        let title: String
        let symbol: String
        let help: String
        let kind: Kind
        var titled = false
        var enabled = true
        /// nil — обычная кнопка; true и false — кнопка-переключатель («Архив», «Только непрочитанные») и её состояние.
        var on: Bool?
        var key: KeyboardShortcut?
        var isView: Bool { if case .view = kind { true } else { false } }

        /// Кнопка. `on` — для переключателя; `key` — клавиша (прежние клавиши раздела сохранять).
        static func button(_ title: String, symbol: String, help: String, on: Bool? = nil, titled: Bool = false, enabled: Bool = true,
                           key: KeyboardShortcut? = nil, action: @escaping @MainActor () -> Void) -> Item {
            Item(id: symbol + "|" + title, title: title, symbol: symbol, help: help, kind: .action(action), titled: titled, enabled: enabled, on: on, key: key)
        }
        /// Кнопка с меню (фильтр, вид, сортировка); меню собирается в момент нажатия.
        static func menu(_ title: String, symbol: String, help: String, titled: Bool = false, enabled: Bool = true,
                         _ menu: @escaping @MainActor () -> NSMenu) -> Item {
            Item(id: symbol + "|" + title, title: title, symbol: symbol, help: help, kind: .menu(menu), titled: titled, enabled: enabled)
        }
        /// «…» — всё редкое одним меню; ставить последней.
        static func more(help: String = String(localized: "Ещё действия"), _ menu: @escaping @MainActor () -> NSMenu) -> Item {
            Item(id: "more", title: String(localized: "Ещё"), symbol: "ellipsis.circle", help: help, kind: .menu(menu))
        }
        /// Запасной выход: готовый вид (переключатель из двух слов, выбор профиля). Следит за моделью — не делать его меню SwiftUI.
        static func view<V: View>(id: String, title: String = "", _ view: V) -> Item {
            Item(id: id, title: title, symbol: "", help: "", kind: .view(AnyView(view)))
        }
    }

    // MARK: Меню «на время показа»

    /// Строка меню для `PaneTop.menu(_:)`.
    enum Row {
        case item(String, symbol: String? = nil, on: Bool = false, enabled: Bool = true, action: @MainActor () -> Void)
        case submenu(String, symbol: String? = nil, [Row])
        case header(String)
        case separator
    }

    /// Меню из строк — чтобы раздел не писал разбор `NSMenu` руками.
    static func menu(_ rows: [Row]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for r in rows {
            switch r {
            case .separator: m.addItem(.separator())
            case .header(let t): m.addItem(.sectionHeader(title: t))
            case .submenu(let t, let symbol, let rows):
                let it = NSMenuItem(title: t, action: nil, keyEquivalent: "")
                it.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                it.submenu = menu(rows)
                m.addItem(it)
            case .item(let t, let symbol, let on, let enabled, let action):
                let it = ClosureMenuItem(plain: t, action: action)
                it.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                it.state = on ? .on : .off
                it.isEnabled = enabled
                m.addItem(it)
            }
        }
        return m
    }

    /// Показ меню у мыши. В проверках подменяется: настоящее меню остановило бы прогон.
    static var popUp: @MainActor (NSMenu) -> Void = { $0.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    /// Всё видимое в объявлении одной строкой: подписи, значки, подсказки, состояния. nil — в объявлении есть готовый
    /// вид (`.view`): сравнить его нельзя, строка окна обновляется при каждой перерисовке раздела.
    /// Действия в сравнение не входят — поэтому действие берёт состояние из модели в момент нажатия, а не из переменных вида.
    var look: String? {
        if create?.custom != nil { return nil }
        var parts = [search.map { $0.prompt + "|" + $0.text.wrappedValue } ?? "-", create.map { "\($0.title)|\($0.help)|\($0.enabled)|\($0.action != nil)|\($0.menu != nil)" } ?? "-"]
        for i in items {
            if case .view = i.kind { return nil }
            parts.append("\(i.id)|\(i.title)|\(i.symbol)|\(i.help)|\(i.titled)|\(i.enabled)|\(i.on.map { $0 ? "1" : "0" } ?? "-")")
        }
        return parts.joined(separator: "\u{1F}")
    }

    // MARK: Что объявлено (для сторожей)

    /// Последнее объявление каждого раздела — сторож сверяет по нему правило единого верха, не разбирая строку окна.
    /// По нему же пульт ставит кнопки раздела в панель окна сразу при смене раздела (`PultBar.showAhead`).
    private(set) static var declared: [ControlPane: PaneTop] = [:]
    fileprivate static func note(_ pane: ControlPane, _ top: PaneTop) { declared[pane] = top }
}

private struct PaneOnScreenKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// Раздел сейчас на экране. Пока пульт строит только текущий раздел — всегда true; когда посещённые разделы начнут
    /// держать построенными, пульт выставит скрытым false, и их кнопки с поиском из строки окна уйдут.
    var paneOnScreen: Bool {
        get { self[PaneOnScreenKey.self] }
        set { self[PaneOnScreenKey.self] = newValue }
    }
}

extension View {
    /// Верх раздела в строке окна. Ставится один раз на корень раздела; своих `.toolbar`, `.searchable`, `.navigationTitle`
    /// и заголовка с названием у раздела после этого нет.
    func paneTop(_ pane: ControlPane, _ top: PaneTop) -> some View { modifier(PaneTopModifier(pane: pane, top: top)) }

    /// Место в пульте, где объявление текущего раздела попадает в строку окна (T7). Ставится один раз, снаружи раздела:
    /// строка окна показывает объявление только того раздела, что на экране (`\.paneOnScreen`).
    @ViewBuilder func paneTopBar(_ bar: PultBar? = nil) -> some View {
        if let bar {
            onPreferenceChange(PaneTopKey.self) { box in
                MainActor.assumeIsolated {
                    // Уходящая карточка профиля может отдать прежнее объявление последней.
                    let pane = ControlCenter.model.pane
                    if let box {
                        if box.pane == pane { bar.show(box.top, pane: pane) }
                    } else {
                        bar.show(.none, pane: pane)   // раздел верх не объявил: кнопки прошлого раздела в панели не остаются (P9)
                    }
                }
            }
        } else {
            backgroundPreferenceValue(PaneTopKey.self) { box in PaneTopBar(top: box?.top ?? .none).equatable() }
        }
    }
}

/// Объявление раздела по дороге от раздела к пульту. Равны, пока не сменилось видимое (`PaneTop.look`).
private struct PaneTopBox: Equatable, @unchecked Sendable {
    let pane: ControlPane
    let top: PaneTop
    let look: String?

    nonisolated static func == (a: Self, b: Self) -> Bool { a.pane == b.pane && a.look != nil && a.look == b.look }
}

private struct PaneTopKey: PreferenceKey {
    static let defaultValue: PaneTopBox? = nil
    static func reduce(value: inout PaneTopBox?, nextValue: () -> PaneTopBox?) { if let n = nextValue() { value = n } }
}

private struct PaneTopModifier: ViewModifier {
    let pane: ControlPane
    let top: PaneTop
    @Environment(\.paneOnScreen) private var onScreen

    func body(content: Content) -> some View {
        let _ = PaneTop.note(pane, top)
        // Раздел только объявляет; рисует пульт (`paneTopBar`). Раздел не на экране — объявления нет, строка окна не его.
        content.preference(key: PaneTopKey.self, value: onScreen ? PaneTopBox(pane: pane, top: top, look: top.look) : nil)
    }
}

/// То, что уходит в строку окна: готовые виды, кнопки раздела одним родным элементом (`PaneBarControl`), «+» — вторым,
/// а поиск система сама ставит последним, у правого края. Место одно на весь пульт; у раздела без кнопок элемент скрыт.
/// Поставить «+» правее поиска родными средствами нельзя: `DefaultToolbarItem(kind: .search)` порядок не меняет (проверено).
private struct PaneTopBar: View, Equatable {
    let top: PaneTop

    /// Раздел перерисовывается часто (каждая буква, каждая запись на диск), а строку окна трогать дорого: система
    /// раскладывает её заново. Пока видимое в объявлении не сменилось, строка окна остаётся как была.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated { a.top.look == b.top.look && a.top.look != nil }
    }

    var body: some View {
        let buttons = top.items.filter { !$0.isView }.map(PaneTop.segment)
        let plus = top.create.flatMap { $0.custom == nil ? PaneTop.segments($0) : nil } ?? []
        // Поиск меняется отдельно. Его появление не меняет тип представления, владеющего кнопками.
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .background {
                if let s = top.search {
                    Color.clear.searchable(text: s.text, placement: .toolbar, prompt: Text(verbatim: s.prompt))
                }
            }
            .toolbar {
                ForEach(top.items.filter(\.isView)) { v in ToolbarItem { PaneTopItemView(item: v) } }
                slot(.buttons, buttons, overflow: String(localized: "Действия раздела"))
                if let v = top.create?.custom { ToolbarItem { v } }
                slot(.plus, plus, label: plus.first?.title ?? "", overflow: plus.first?.title ?? "")
            }
    }

    /// Элемент строки окна с родными кнопками: пустой — скрыт (до macOS 15 скрыть элемент нельзя — там его нет вовсе).
    @ToolbarContentBuilder
    private func slot(_ place: PaneBarControl.Place, _ segments: [PaneBarSegment], label: String = "", overflow: String) -> some ToolbarContent {
        let id = place == .buttons ? "pult.actions" : "pult.create"
        if #available(macOS 15.0, *) {
            ToolbarItem(id: id) { PaneBarSlot(place: place, segments: segments, label: label, overflow: overflow) }.hidden(segments.isEmpty)
        } else if !segments.isEmpty {
            ToolbarItem(id: id) { PaneBarSlot(place: place, segments: segments, label: label, overflow: overflow) }
        }
    }


}

/// Готовый вид раздела в строке окна (`PaneTop.Item.view`).
private struct PaneTopItemView: View {
    let item: PaneTop.Item

    var body: some View {
        if case .view(let v) = item.kind { v }
    }
}
