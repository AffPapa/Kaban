// Части листов и списков пульта: показ листа, пустой список, нижний ряд кнопок, кнопка-значок, выбор группы, полоса над списком, мелкое пояснение.
import SwiftUI

/// Показ листа — один на все листы программы.
@MainActor
enum Sheets {
    /// Лист поверх `host`; содержимое получает «закрыть». `onClose` зовут ровно один раз — кнопкой или крестиком окна.
    /// `alone` — окна нет, оно скрыто или на нём уже лист: показать отдельным окном (без `alone` лист ждёт своей очереди,
    /// а без окна не показывается). `forget` — после закрытия содержимое отпускается сразу (в его состоянии пароли).
    static func show<V: View>(_ title: String? = nil, over host: NSWindow?, alone: Bool = false, forget: Bool = false,
                              onClose: (() -> Void)? = nil, @ViewBuilder _ content: (_ close: @escaping () -> Void) -> V) {
        guard alone || host != nil else { return }
        let hc = NSHostingController(rootView: AnyView(EmptyView()))
        let sheet = NSWindow(contentViewController: hc)
        sheet.isReleasedWhenClosed = false
        if let title { sheet.title = title }
        var onClose = onClose, watcher: NSObjectProtocol?
        let closed: @MainActor () -> Void = {
            if let watcher { NotificationCenter.default.removeObserver(watcher) }
            let tell = onClose
            (watcher, onClose) = (nil, nil)
            tell?()
        }
        watcher = NotificationCenter.watch(NSWindow.willCloseNotification, of: sheet, closed)
        hc.rootView = AnyView(content { [weak host, weak sheet, weak hc] in
            closed()
            guard let sheet else { return }
            if let host, host.attachedSheet === sheet { host.endSheet(sheet) } else { sheet.close() }
            if forget { hc?.rootView = AnyView(EmptyView()) }
        })
        if let host, !alone || (host.isVisible && host.attachedSheet == nil) { host.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
    }
}

/// Пустой список: что это и что сделать. Ищут, а не нашлось — системное «Нет результатов».
struct EmptyPane<Actions: View>: View {
    private let title: LocalizedStringKey, symbol: String, note: LocalizedStringKey?, query: String
    private let actions: Actions

    init(_ title: LocalizedStringKey, _ symbol: String, _ note: LocalizedStringKey? = nil, query: String = "", @ViewBuilder actions: () -> Actions) {
        (self.title, self.symbol, self.note, self.query) = (title, symbol, note, query)
        self.actions = actions()
    }

    var body: some View {
        if query.isEmpty {
            ContentUnavailableView { Label(title, systemImage: symbol) } description: { if let note { Text(note) } } actions: { actions }
        } else {
            ContentUnavailableView.search(text: query)
        }
    }
}

/// Нижний ряд листа: слева — что положат, справа «Отмена» (Esc) и главная кнопка (Ввод).
struct SheetButtons<Leading: View>: View {
    private let yes: LocalizedStringKey, ready: Bool, cancel: () -> Void, action: () -> Void
    private let leading: Leading

    init(_ yes: LocalizedStringKey, ready: Bool = true, cancel: @escaping () -> Void, action: @escaping () -> Void, @ViewBuilder leading: () -> Leading = { EmptyView() }) {
        (self.yes, self.ready, self.cancel, self.action) = (yes, ready, cancel, action)
        self.leading = leading()
    }

    var body: some View {
        HStack {
            leading
            Spacer()
            Button("Отмена", action: cancel).keyboardShortcut(.cancelAction)
            Button(yes, action: action).keyboardShortcut(.defaultAction).disabled(!ready)
        }
    }
}

/// Кнопка из одного значка: название — в подсказке и для VoiceOver.
struct IconButton: View {
    private let name: LocalizedStringKey, symbol: String, action: () -> Void

    init(_ name: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) {
        (self.name, self.symbol, self.action) = (name, symbol, action)
    }

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(.hitBorderless).help(name).accessibilityLabel(Text(name))
    }
}

/// Выбор группы профиля: «Без группы» и все группы. Функция, а не вид: список групп читается при каждой отрисовке хозяина.
@MainActor func groupPicker(_ selection: Binding<UUID?>) -> some View {
    Picker("Группа", selection: selection) {
        Text("Без группы").tag(UUID?.none)
        ForEach(ProfileListCache.shared.groups) { g in Text(g.name).tag(Optional(g.id)) }
    }
}

extension View {
    /// Полоса над списком (подсказка, итог, действия с отмеченными): мелкие кнопки на фоне панели.
    func barStrip() -> some View {
        controlSize(.small).padding(.horizontal, 12).padding(.vertical, 7).background(.bar)
    }

    /// Мелкое пояснение: переносится, а не обрезается.
    func note(_ color: Color = .secondary) -> some View {
        font(.caption).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Заголовок листа — один вид на все листы программы (раньше у одних был `.headline`, у других `.title3`).
    func sheetTitle() -> some View { font(.title3.weight(.semibold)) }
}
