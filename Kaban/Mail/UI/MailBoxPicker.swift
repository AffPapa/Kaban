// Почта, экран: выбор ящика у заголовка (окошко: все ящики, профили, ящики; поиск) и вид «Сломанные» (список ящиков с причиной).
import AppKit
import SwiftUI

extension MailBoxState {
    /// Цвет точки состояния в списке ящиков.
    var dotColor: Color {
        switch self {
        case .working: .green
        case .unchecked: Color(nsColor: .tertiaryLabelColor)
        case .loginFailed, .stopped: .red
        case .offline, .proxyDown: .orange
        }
    }
}

extension MailBoxPath {
    var symbol: String {
        switch self {
        case .proxy: "lock.shield"
        case .direct: "wifi"
        case .stopped: "pause.circle"
        }
    }

    var words: String {
        switch self {
        case .proxy: MailWords.routeProxy
        case .direct: MailWords.routeDirect
        case .stopped: MailWords.routeStopped
        }
    }
}

/// Окошко выбора у заголовка: «Все ящики», профили (все ящики профиля разом) и отдельные ящики; при многих ящиках — поиск.
/// У строки ящика то же меню правой кнопки, что было в колонке: «Всегда важное», «Проверить», «Жду код», «Исправить», «Удалить».
struct MailBoxPicker: View {
    @ObservedObject var model: MailModel
    let close: () -> Void
    @State private var removing: MailBox?
    @FocusState private var searching: Bool

    /// С этого числа ящиков в окошке есть поиск.
    static let searchFrom = 8

    var body: some View {
        VStack(spacing: 0) {
            if model.boxes.count >= Self.searchFrom {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(MailWords.findBox, text: $model.boxSearch).textFieldStyle(.plain).focused($searching)
                }
                .padding(.horizontal, 12).frame(height: 34)
                Divider()
            }
            ScrollView {
                // Ленивый столбец: при сотнях ящиков строятся только видимые строки.
                LazyVStack(alignment: .leading, spacing: 1) {
                    row(.all, symbol: "tray.2", title: MailWords.allBoxes, count: model.unreadTotal)
                    ForEach(model.boxGroups) { group in
                        groupRow(group)
                        ForEach(group.boxes) { boxRow($0) }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 330)
        .onAppear { if model.boxes.count >= Self.searchFrom { searching = true } }
        .onDisappear { model.boxSearch = "" }
        .confirmationDialog(MailWords.removeQuestion(removing?.address ?? ""), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(MailWords.removeBox, role: .destructive) {
                if let id = removing?.id { Task { await model.remove(id) } }
                removing = nil
            }
        } message: { Text(verbatim: MailWords.removeNote) }
    }

    private func pick(_ scope: MailScope) {
        model.choose(scope)
        close()
    }

    private func selected(_ scope: MailScope) -> Bool { model.shownScope == scope }

    private func row(_ scope: MailScope, symbol: String, title: String, count: Int) -> some View {
        Button { pick(scope) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(Color.accentColor)
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text(verbatim: "\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected(scope) ? Color.accentColor.opacity(0.16) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .accessibilityAddTraits(selected(scope) ? .isSelected : [])
    }

    /// Заголовок группы — тоже выбор: все ящики этого профиля (или все «без профиля»).
    private func groupRow(_ group: MailBoxGroup) -> some View {
        let scope: MailScope = UUID(uuidString: group.id).map { .profile($0) } ?? .noProfile
        return Button { pick(scope) } label: {
            HStack(spacing: 6) {
                Text(verbatim: group.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(verbatim: MailWords.allOfProfile).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                Spacer(minLength: 4)
            }
            .foregroundStyle(selected(scope) ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 6).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected(scope) ? Color.accentColor.opacity(0.16) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .padding(.top, 8)
        .accessibilityLabel(group.title + ", " + MailWords.allOfProfile)
    }

    private func boxRow(_ box: MailBox) -> some View {
        let route = model.route(box)
        let unread = model.unread[box.id] ?? 0
        return Button { pick(.box(box.id)) } label: {
            HStack(spacing: 6) {
                Circle().fill(box.status.state.dotColor).frame(width: 8, height: 8).frame(width: 18)
                    .help(MailWords.state(box.status.state))
                Text(verbatim: box.address).lineLimit(1).truncationMode(.middle)
                if box.isPinned { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                Spacer(minLength: 4)
                Image(systemName: route.symbol).font(.caption).foregroundStyle(route == .proxy ? Color.secondary : Color.orange).help(route.words)
                    .accessibilityLabel(route.words)
                if unread > 0 { Text(verbatim: "\(unread)").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected(.box(box.id)) ? Color.accentColor.opacity(0.16) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .accessibilityAddTraits(selected(.box(box.id)) ? .isSelected : [])
        .contextMenu {
            Toggle(MailWords.alwaysImportant, isOn: Binding(get: { box.isPinned }, set: { model.pinBox(box.id, $0) }))
            Button(MailWords.checkNow) { model.check([box.id]) }
            Button(MailWords.waitCode) { model.waitForCode(box.id) }
            Divider()
            Button(MailWords.fixButton) { model.panel = .fix(box.id); close() }
            Button(MailWords.removeBoxAsk, role: .destructive) { removing = box }
        }
    }
}

/// Вид «Сломанные»: ящики с ошибкой — причина словами, «Проверить», «Исправить», «Выгрузить список».
struct MailBrokenList: View {
    @ObservedObject var model: MailModel

    var body: some View {
        let list = model.broken
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: MailWords.title(.broken)).font(.headline)
                Spacer(minLength: 8)
                Button(MailWords.checkAll) { model.check(list.map(\.id)) }.disabled(list.isEmpty)
                Button(MailWords.exportList) { MailSave.askAndExportBroken(model) }.disabled(list.isEmpty)
            }
            .padding(.horizontal, 14).frame(height: 44)
            Divider()
            if list.isEmpty {
                ContentUnavailableView { Label(MailWords.noBroken, systemImage: "checkmark.circle") }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { box in
                            row(box)
                            Divider().padding(.leading, 12)
                        }
                    }
                }
            }
        }
    }

    private func row(_ box: MailBox) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle().fill(box.status.state.dotColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: box.address).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: model.profileName(box.profileID) ?? MailWords.noProfile).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(verbatim: model.reasonWords(box)).font(.callout).foregroundStyle(.secondary).summaryLineText()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(MailWords.checkButton) { model.check([box.id]) }
            Button(MailWords.fixButton) { model.panel = .fix(box.id) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
