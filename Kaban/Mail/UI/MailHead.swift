// Почта, экран: что раздел кладёт в строку окна (`MailPane.top`: «Проверить», «…», «+ Ящик», поиск), первая строка
// раздела (выбор ящика, «Писем · N», порядок), строка вкладок-видов, предупреждение о неработающем ящике,
// пустое состояние запертого Kaban.
import AppKit
import SwiftUI

/// Что «Почта» кладёт в строку окна (`PaneTop`): «Проверить», «…», «+ Ящик» и поиск писем. Запертый Kaban — ничего;
/// ящиков нет — только «+ Ящик»; открыта панель (добавление, настройки) или «Сломанные» — поиска нет, искать не в чем.
extension MailPane {
    static func top(_ m: MailModel) -> PaneTop {
        guard m.loadedOnce, !m.locked else { return .none }
        let create = PaneTop.Create.button(MailWords.boxButton, help: MailWords.addBoxHelp) { m.panel = .add }
        if m.boxes.isEmpty { return PaneTop(create: create) }
        let lists = m.panel == nil && m.source != .broken
        return PaneTop(
            search: lists ? .init(Binding(get: { m.searchText }, set: { m.searchText = $0 }), prompt: MailWords.findMail, submit: { m.commitSearch(); m.focusList() }) : nil,
            create: create,
            items: [
                .button(MailWords.checkMail, symbol: "arrow.clockwise", help: MailWords.checkMailHelp) { m.check(Array(m.scopeBoxes ?? [])) },
                .more(help: MailWords.moreActions) {
                    PaneTop.menu([
                        .item(MailWords.addBulkMenu) { m.panel = .bulk },
                        .separator,
                        .item(MailWords.checkAll) { m.check([]) },
                        .item(MailWords.settings) { m.panel = .settings },
                    ])
                },
            ])
    }

    /// Курсор — в поиск строки окна (клавиша «/» в списке писем; ⌘F окно пульта делает само). В проверках подменяется.
    static var focusSearch: @MainActor () -> Void = { if let w = ControlCenter.window { ControlCenterMenus.focusSearch(in: w) } }
}

/// Первая строка раздела: выбор ящика, справа «Писем · N» и порядок списка. Названия раздела, поиска и кнопок здесь нет —
/// они в строке окна (`MailPane.top`).
struct MailHead: View {
    @ObservedObject var model: MailModel
    let wide: Bool
    @State private var picking = false

    var body: some View {
        HStack(spacing: 9) {
            Button { picking = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: scopeSymbol).foregroundStyle(.secondary)
                    Text(verbatim: scopeTitle).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9).frame(height: 26)
                .frame(minWidth: 130, maxWidth: wide ? 240 : 190)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain)
            .fixedSize(horizontal: true, vertical: false)
            .help(MailWords.pickBoxHelp)
            .accessibilityLabel(MailWords.pickBoxHelp)
            .accessibilityValue(scopeTitle)
            .popover(isPresented: $picking, arrowEdge: .bottom) { MailBoxPicker(model: model) { picking = false } }
            Spacer(minLength: 8)
            if model.panel == nil, model.source != .broken { MailCountLine(model: model) }
        }
    }

    private var scopeTitle: String {
        switch model.shownScope {
        case .all: MailWords.allBoxes
        case .noProfile: MailWords.noProfile
        case .profile(let id): model.profileName(id).map(MailWords.profileScope) ?? MailWords.allBoxes
        case .box(let id): model.box(id)?.address ?? MailWords.unknownBox
        }
    }

    private var scopeSymbol: String {
        switch model.shownScope {
        case .all: "tray.2"
        case .profile, .noProfile: "person.crop.square"
        case .box: "tray"
        }
    }
}

/// Вкладки-виды со значками; выбранная подсвечена мягко. Справа — «с вложениями» и «Фильтры».
struct MailTabs: View {
    @ObservedObject var model: MailModel
    @State private var showsFilters = false

    private static let views: [(MailView, String)] = [(.all, "tray.full"), (.unread, "envelope.badge"), (.important, "star"), (.codes, "number.square")]

    var body: some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                tabs(short: false)
                // Узкое окно: слова видов остаются, пока помещаются, — сжимается только предупреждение «Ящики с ошибкой»
                // (значок с числом); одни значки — лишь когда не помещается и так.
                tabs(short: false, shortBroken: true)
                tabs(short: true)
            }
            Spacer(minLength: 8)
            Button { model.onlyAttachments.toggle() } label: {
                Image(systemName: "paperclip").frame(width: 26, height: 26)
                    .foregroundStyle(model.onlyAttachments ? Color.accentColor : Color.secondary)
                    .background(model.onlyAttachments ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain)
            .help(MailWords.withAttachmentsHelp).accessibilityLabel(MailWords.withAttachmentsHelp)
            .accessibilityAddTraits(model.onlyAttachments ? .isSelected : [])
            Button { showsFilters = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(verbatim: MailWords.filters).lineLimit(1)
                    if !model.quick.isEmpty { Text(verbatim: "\(model.quick.count)").font(.caption.weight(.semibold)).monospacedDigit() }
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 9).frame(height: 26)
                .foregroundStyle(model.quick.isEmpty ? Color.primary : Color.accentColor)
                .background(model.quick.isEmpty ? Color.primary.opacity(0.07) : Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain).fixedSize()
            .help(MailWords.filtersHelp)
            .popover(isPresented: $showsFilters, arrowEdge: .bottom) { MailFiltersMenu(model: model) }
        }
    }

    private func tabs(short: Bool, shortBroken: Bool = false) -> some View {
        HStack(spacing: 4) {
            ForEach(Self.views, id: \.0) { view, symbol in
                let on = model.panel == nil && model.shownView == view
                chip(view == .all ? MailWords.allViewTab : MailWords.title(.view(view)), symbol, on: on,
                     count: view == .unread ? model.unreadShown : 0, short: short && !on) { model.choose(view) }
            }
            let broken = model.broken.count
            if broken > 0 || model.source == .broken {
                let on = model.panel == nil && model.source == .broken
                chip(MailWords.title(.broken), "exclamationmark.triangle", on: on, count: broken, short: (short || shortBroken) && !on, warns: true) {
                    model.panel = nil
                    model.source = .broken
                }
            }
        }
    }

    private func chip(_ title: String, _ symbol: String, on: Bool, count: Int, short: Bool, warns: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(warns ? Color.orange : (on ? Color.accentColor : Color.secondary))
                if !short { Text(verbatim: title).fontWeight(on ? .semibold : .regular).lineLimit(1) }
                if count > 0 { Text(verbatim: "\(count)").font(.caption).monospacedDigit().foregroundStyle(on ? Color.accentColor : Color.secondary) }
            }
            .padding(.horizontal, 9).frame(height: 26)
            .foregroundStyle(on ? Color.accentColor : Color.primary)
            .background(on ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain).fixedSize()
        .help(title).accessibilityLabel(title)
        .accessibilityValue(count > 0 ? "\(count)" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// «Писем · N» и «Вид» (порядок и плотность списка) — справа в первой строке раздела. Поиск писем — в строке окна.
struct MailCountLine: View {
    @ObservedObject var model: MailModel
    @State private var showsLook = false

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: MailWords.lettersCount(model.rows.count, more: model.hasMore))
                .font(.callout.weight(.medium)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
            Button { showsLook = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 9).frame(height: 26)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain).fixedSize()
            .help(MailWords.sortHelp).accessibilityLabel(MailWords.sortHelp)
            .popover(isPresented: $showsLook, arrowEdge: .bottom) { MailLookMenu(model: model, hidesDensity: model.source == .view(.codes)) }
        }
    }
}

/// Ящик из выбранных не работает (прокси профиля не отвечает, нужен пароль приложения…): причина словами и две кнопки.
struct MailTroubleLine: View {
    @ObservedObject var model: MailModel

    var body: some View {
        if let box = model.scopeBroken.first, !model.rows.isEmpty {
            let words = MailWords.troubleLine(box.address, model.reasonWords(box))
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(verbatim: words).font(.callout).lineLimit(1).truncationMode(.tail).help(words)
                Spacer(minLength: 8)
                Button(MailWords.checkButton) { model.check([box.id]) }.controlSize(.small)
                Button(MailWords.fixButton) { model.panel = .fix(box.id) }.controlSize(.small)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 8)
        }
    }
}

/// Запертый Kaban: ни ящиков, ни писем, ни имён — только «Отпереть».
struct MailLockedState: View {
    let model: MailModel

    var body: some View {
        ContentUnavailableView {
            Label(MailWords.lockedTitle, systemImage: "lock")
        } description: {
            Text(verbatim: MailWords.lockedNote)
        } actions: {
            Button(MailWords.unlock) { model.deps.unlock() }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(MailPlate())
        .padding(MailLayout.padding(wide: false))
    }
}
