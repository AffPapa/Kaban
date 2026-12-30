// Части экрана «Временной почты»: форма нового адреса, строка сообщений, список адресов, письма адреса и открытое письмо.
import SwiftUI

enum TempMailWords {
    /// «остался 1 день», «осталось 3 дня», «осталось 87 дней».
    static func left(_ n: Int) -> String {
        let (d, h) = (n % 10, n % 100)
        if d == 1, h != 11 { return String(localized: "остался \(n) день") }
        if (2...4).contains(d), !(12...14).contains(h) { return String(localized: "осталось \(n) дня") }
        return String(localized: "осталось \(n) дней")
    }

    /// Срок адреса. У адреса, упёршегося в срок домена, — с пояснением «до конца оплаты домена».
    static func term(_ a: TempAddress, _ now: Date) -> String {
        switch a.phase(now) {
        case .active, .soon: a.endsWithDomain ? String(localized: "\(left(a.daysLeft(now))) — до конца оплаты домена") : left(a.daysLeft(now))
        case .grace: a.endsWithDomain ? String(localized: "срок вышел: оплата домена кончилась")
            : String(localized: "срок вышел, вернуть можно ещё \(a.daysLeft(now)) дн.")
        case .released: String(localized: "адрес освобождён")
        }
    }

    /// Подпись домена в меню: «работает до 18.02.2027».
    static func works(until: Date) -> String { String(localized: "работает до \(TempMailDates.paidDay(until))") }

    /// Строка меню доменов: имя и, если срок известен, до какого дня домен оплачен.
    static func menuTitle(_ d: TempDomain) -> String { d.until.map { "@\(d.name) — \(works(until: $0))" } ?? "@" + d.name }

    /// У кнопки «Получить адрес», когда домену осталось меньше 90 дней.
    static func shortDomain(_ until: Date) -> String {
        String(localized: "Домен оплачен до \(TempMailDates.paidDay(until)) — адрес проживёт до этого дня")
    }

    /// Почему «Продлить» не нажимается.
    static func noExtend(_ a: TempAddress) -> String {
        a.domainUntil.map { String(localized: "Продлить нельзя: домен адреса оплачен до \(TempMailDates.paidDay($0))") }
            ?? TempMailError.domainExpiring.text
    }

    /// Строка над письмами адреса, упёршегося в срок домена.
    static func openedTerm(_ a: TempAddress) -> String {
        String(localized: "Адрес проживёт до \(TempMailDates.paidDay(a.expiresAt)) — до конца оплаты домена. Продлить его дальше нельзя.")
    }

    static func time(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
    /// Для строки списка: сегодня — только время, раньше — день и месяц.
    static func short(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Код подтверждения «пилюлей»: нажатие копирует.
struct TempMailCodePill: View {
    let code: String
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            copy()
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption2)
                Text(verbatim: code).font(.system(.callout, design: .monospaced).weight(.semibold))
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
        }
        .buttonStyle(.hitPlain)
        .help("Скопировать код")
        .accessibilityLabel(Text("Скопировать код \(code)"))
    }
}

// MARK: - Форма нового адреса

struct TempMailForm: View {
    @ObservedObject var model: TempMailModel
    /// В пустом разделе поля стоят столбиком, в полном — в одну строку рядом с кнопкой.
    let stacked: Bool

    var body: some View {
        if stacked {
            VStack(spacing: 8) {
                HStack(spacing: 8) { domain; own; if model.ownName { name } }
                why
            }
        } else {
            HStack(spacing: 8) { domain; own; if model.ownName { name }; why.frame(minWidth: 110, maxWidth: 260) }
        }
    }

    private var domain: some View {
        // Меню, а не список с выбором: в строках меню — срок оплаты домена, на кнопке — только имя.
        Menu {
            Picker("Домен", selection: $model.domain) {
                Text("Домен: любой").tag(String?.none)
                ForEach(model.domains) { Text(verbatim: TempMailWords.menuTitle($0)).tag(String?.some($0.name)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(verbatim: model.domain.map { "@" + $0 } ?? String(localized: "Домен: любой")).lineLimit(1)
        }
        .fixedSize()
        .help("Домен нового адреса")
    }

    private var own: some View {
        Toggle("Своё имя", isOn: $model.ownName).toggleStyle(.checkbox).fixedSize()
            .help("Иначе имя адреса сервер придумает сам")
    }

    private var name: some View {
        TextField("имя адреса", text: $model.local)
            .textFieldStyle(.roundedBorder)
            .frame(width: 130)
            .onSubmit { Task { await model.getAddress() } }
    }

    private var why: some View {
        TextField("Для чего", text: $model.note)
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await model.getAddress() } }
            .help("Заметка остаётся на этом Mac")
    }
}

// MARK: - Что не получилось и «Вернуть»

struct TempMailNoticeBar: View {
    @ObservedObject var model: TempMailModel

    var body: some View {
        VStack(spacing: 6) {
            if let a = model.undoable {
                HStack(spacing: 8) {
                    Text("Адрес \(a.address) удалён.").summaryLineText()
                    Button("Вернуть") { model.undoDelete(a.id) }.controlSize(.small)
                    if model.canUndoSeveral {
                        Button("Вернуть все") { model.undoRecentDeletes() }.controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
            }
            if let text = model.notice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(verbatim: text).summaryLineText().frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless).help("Скрыть").accessibilityLabel("Скрыть")
                }
            }
        }
        .font(.callout)
        .padding(.bottom, model.undoable == nil && model.notice == nil ? 0 : 8)
    }
}

// MARK: - Сервис не запущен, нет связи

/// Сервис ещё не запущен: честно и без кнопок, которые не сработают.
struct TempMailNotStarted: View {
    var body: some View {
        ContentUnavailableView {
            Label("Сервис ещё не запущен", systemImage: ControlPane.tempMail.systemImage)
        } description: {
            Text("Временные адреса появятся здесь, когда сервис заработает. Делать ничего не нужно: Kaban проверит сам, когда вы откроете раздел.")
        }
    }
}

struct TempMailOffline: View {
    @ObservedObject var model: TempMailModel

    var body: some View {
        ContentUnavailableView {
            Label("Нет связи с сервером временной почты", systemImage: "wifi.slash")
        } description: {
            Text("Проверьте сеть и попробуйте снова.")
        } actions: {
            Button("Проверить снова") { Task { await model.loadDomains() } }
        }
    }
}

// MARK: - Список адресов

struct TempMailAddressList: View {
    @ObservedObject var model: TempMailModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.addresses) { a in
                    TempMailAddressRow(model: model, address: a, unread: model.unread[a.id] ?? 0, isSelected: model.selected == a.id)
                }
            }
            .padding(10)
        }
    }
}

struct TempMailAddressRow: View {
    @ObservedObject var model: TempMailModel
    let address: TempAddress
    let unread: Int
    let isSelected: Bool
    @State private var note = ""
    @State private var copied = false
    @FocusState private var editing: Bool

    private var phase: TempAddress.Phase { address.phase(model.now) }
    /// За 30 дней до конца срока строка желтеет.
    private var warns: Bool { phase == .soon || phase == .grace }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    model.select(address.id)
                    model.copyAddress(address)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: address.address).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.hitPlain)
                .help("Скопировать адрес")
                Spacer(minLength: 4)
                if unread > 0 {
                    Text(verbatim: "\(unread)").font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                        .help("Новые письма")
                        .accessibilityLabel(Text("Новых писем: \(unread)"))
                }
            }
            HStack(spacing: 6) {
                TextField("Для чего", text: $note)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .focused($editing)
                    .onSubmit { model.setNote(address.id, note) }
                    .onChange(of: editing) { _, now in if !now { model.setNote(address.id, note) } }
                    .help("Заметка остаётся на этом Mac")
                if let code = address.lastCode { TempMailCodePill(code: code) { model.copyCode(code) } }
            }
            HStack(spacing: 8) {
                profileMenu
                if !warns { term }
                Spacer(minLength: 0)
                Button { model.delete(address.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.hitBorderless).help("Удалить адрес").accessibilityLabel("Удалить адрес")
            }
            if warns {
                // Срок на исходе: слова о сроке и кнопка продления — отдельной строкой, чтобы ничего не обрезалось.
                HStack(spacing: 8) {
                    term
                    Spacer(minLength: 0)
                    if address.canExtend(model.now) {
                        // Адрес упёрся в срок домена: кнопка видна, но не нажимается, подсказка говорит почему.
                        Button(phase == .grace ? "Вернуть на 90 дней" : "Продлить на 90 дней") { Task { await model.extend(address.id) } }
                            .controlSize(.small).fixedSize()
                            .disabled(address.endsWithDomain)
                            .help(address.endsWithDomain ? TempMailWords.noExtend(address) : "")
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(warns ? Color.yellow.opacity(0.22) : (isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
                .overlay { if isSelected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) } }
                .contentShape(Rectangle())
                .onTapGesture { model.select(address.id) }
        }
        .onAppear { note = address.note }
        .onChange(of: address.note) { _, new in if !editing { note = new } }
    }

    private var term: some View {
        Text(verbatim: TempMailWords.term(address, model.now)).font(.caption)
            .foregroundStyle(warns ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary)).summaryLineText()
    }

    private var profileMenu: some View {
        Menu {
            Button("Без профиля") { model.setProfile(address.id, nil) }
            Divider()
            ForEach(model.deps.profiles(), id: \.id) { p in
                Button { model.setProfile(address.id, p.id) } label: { Text(verbatim: p.title) }
            }
        } label: {
            Label { Text(verbatim: model.profileTitle(address.profile) ?? String(localized: "Без профиля")).lineLimit(1) } icon: { Image(systemName: "person.crop.circle") }
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(maxWidth: 150, alignment: .leading)
        .help("Профиль, для которого заведён адрес. Остаётся на этом Mac")
    }
}

// MARK: - Письма адреса

struct TempMailMessages: View {
    @ObservedObject var model: TempMailModel

    var body: some View {
        VStack(spacing: 0) {
            if let a = model.addresses.first(where: { $0.id == model.selected }), a.endsWithDomain, a.isLive(model.now) {
                Text(verbatim: TempMailWords.openedTerm(a)).font(.caption).foregroundStyle(.secondary).summaryLineText()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                Divider()
            }
            if model.messages.isEmpty {
                ContentUnavailableView {
                    Label("Писем пока нет", systemImage: "tray")
                } description: {
                    Text("Новые письма появятся сами: пока раздел открыт, Kaban проверяет почту каждые 15 секунд.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.messages) { m in
                            TempMailMessageRow(model: model, message: m, isOpen: model.opened?.message.id == m.id)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: model.opened == nil ? .infinity : 150)
                if let o = model.opened {
                    Divider()
                    TempMailOpened(model: model, opened: o)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TempMailMessageRow: View {
    @ObservedObject var model: TempMailModel
    let message: TempMessage
    let isOpen: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { Task { await model.open(message) } } label: {
                HStack(spacing: 8) {
                    Circle().fill(message.unread ? Color.accentColor : Color.clear).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: TempMailModel.sender(message.from).shown).fontWeight(message.unread ? .semibold : .regular).lineLimit(1)
                        Text(verbatim: message.subject.isEmpty ? String(localized: "Без темы") : message.subject)
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(verbatim: TempMailWords.short(message.receivedAt)).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.hitPlain)
            if let code = message.code { TempMailCodePill(code: code) { model.copyCode(code) } }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(isOpen ? Color.accentColor.opacity(0.12) : Color.clear)
    }
}

// MARK: - Открытое письмо

struct TempMailOpened: View {
    @ObservedObject var model: TempMailModel
    let opened: TempOpenedMessage

    var body: some View {
        let p = opened.parsed
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: p.subject.isEmpty ? String(localized: "Без темы") : p.subject).font(.headline).lineLimit(2)
                    Text(verbatim: [p.from.map { $0.name.isEmpty ? $0.address : "\($0.name) <\($0.address)>" }, p.date.map(TempMailWords.time)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Button { Task { await model.delete(message: opened.message) } } label: { Image(systemName: "trash") }
                    .buttonStyle(.hitBorderless(trailing: 2)).help("Удалить письмо").accessibilityLabel("Удалить письмо")
                Button { model.closeMessage() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless(leading: 2)).help("Закрыть письмо").accessibilityLabel("Закрыть письмо")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            if !p.found.isEmpty { found(p.found).padding(.horizontal, 14).padding(.bottom, 8) }
            Divider()
            TempMailBody(parsed: p)
            if !p.attachments.isEmpty || opened.truncated {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    if !p.attachments.isEmpty {
                        Text("Вложения сервер не хранит, только имена: \(p.attachments.map(\.name).joined(separator: ", "))").summaryLineText()
                    }
                    if opened.truncated { Text("Письмо длинное: сервер сохранил только его начало.").summaryLineText() }
                }
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Полоса найденного: код — скопировать, ссылка подтверждения — открыть в профиле.
    private func found(_ f: MailFound) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let code = f.code {
                MailCodeBadge(code: code) { model.copyCode(code) }
            }
            if let link = f.link {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Подтвердить адрес").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        Spacer(minLength: 0)
                        Button("Открыть в профиле…") { model.openLink(link, address: opened.message.addressID) }
                            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()   // как «Скопировать» на плашке кода
                    }
                    Text(verbatim: link.host() ?? link.absoluteString).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(link.absoluteString)
                }
            }
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
    }
}
