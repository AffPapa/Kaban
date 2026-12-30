// Листы раздела «Прокси»: вставить список и править один прокси.
import AppKit
import SwiftUI

/// Вставка списка прокси: по строке на прокси, формат определяется сам. Повторы пропускаются.
struct ProxyPasteSheet: View {
    let done: () -> Void
    @State private var text = ""
    @AppStorage(ProxyAutoType.choiceKey) private var protoRaw = ProxyAutoType.auto
    @State private var project = ""
    @State private var prefix = ""
    @State private var hasDue = false
    @State private var dueDate = ProxyDay(Date()).adding(days: 30).date
    /// Идёт добавление большого списка порциями: сколько уже добавлено и сколько всего.
    @State private var adding: (done: Int, total: Int)?

    /// nil — «Определить сам».
    private var proto: ProxyProtocol? { ProxyProtocol(rawValue: protoRaw) }

    var body: some View {
        // Пока список добавляется, заново его не разбираем: новые прокси уже в списке и считались бы повторами.
        let parsed = adding == nil ? ProxyParser.parseList(text, defaultProtocol: proto) : (ok: [], bad: [])
        let split = BrowserApp.shared.proxies.dedupe(parsed.ok)
        let names = BrowserApp.shared.proxies.labels(prefix: prefix, count: max(1, min(split.fresh.count, 2)))
        VStack(alignment: .leading, spacing: 10) {
            Text("Добавить прокси").sheetTitle()
            Text("По одной строке, в любом виде: адрес:порт:логин:пароль, логин:пароль@адрес:порт, с типом впереди или без. Тип (HTTP, SOCKS5, HTTPS) определится при проверке. Ссылку смены адреса можно дописать в квадратных скобках.").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .disabled(adding != nil)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Picker("Если тип не указан", selection: $protoRaw) {
                        Text("Определить сам").tag(ProxyAutoType.auto)
                        ForEach(ProxyProtocol.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }
                        .frame(width: 260)
                        .help("«Определить сам» — проверка попробует HTTP, SOCKS5 и HTTPS и запишет тот, что ответил")
                    TextField("Проект (необязательно)", text: $project)
                }
                GridRow {
                    TextField("Начало названия, например DE", text: $prefix).frame(width: 260)
                    Text(names.isEmpty || names.first == "" ? String(localized: "Пусто — название по адресу прокси") : String(localized: "Названия: \(names.joined(separator: ", "))…"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                GridRow {
                    Toggle("Оплачены до", isOn: $hasDue).help("За 3 дня до этой даты профили с этими прокси появятся в «Требует внимания»")
                    DatePicker("Оплачены до", selection: $dueDate, displayedComponents: .date).labelsHidden().disabled(!hasDue)
                }
            }
            if adding == nil, !parsed.bad.isEmpty {
                // Неразобранные строки — на виду, без логина и пароля: их можно поправить в поле выше.
                ScrollView {
                    Text(verbatim: ProxyPasteSheet.badLines(parsed.bad)).font(.system(.caption, design: .monospaced)).foregroundStyle(.red)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 44)
            }
            Text("Прокси проверятся сами сразу после добавления.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if let adding {
                    ProgressView().controlSize(.small)
                    Text("Добавляется: \(adding.done) из \(adding.total)").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("Распознано: \(parsed.ok.count)").foregroundStyle(parsed.ok.isEmpty ? Color.secondary : Color.green)
                    if split.dupes > 0 { Text("Уже есть: \(split.dupes) — пропущены").foregroundStyle(.orange).help("Тот же адрес, порт и логин уже есть в списке или повторяется во вставке") }
                    if !parsed.bad.isEmpty { Text("Не разобрано: \(parsed.bad.count)").foregroundStyle(.red).help("Эти строки не будут добавлены — они показаны ниже, логин и пароль скрыты") }
                }
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction).disabled(adding != nil)
                Button("Добавить \(adding?.total ?? split.fresh.count)") {
                    ProxyPasteSheet.add(parsed.ok, prefix: prefix, project: project, due: hasDue ? ProxyDay(dueDate) : nil, progress: { adding = ($0, $1) }, done: done)
                }.keyboardShortcut(.defaultAction).disabled(split.fresh.isEmpty || adding != nil)
            }
        }
        .padding()
        .frame(width: 640, height: 480)
    }

    /// Неразобранные строки для показа: логин и пароль скрыты, не больше `limit` строк, дальше — «и ещё N».
    nonisolated static func badLines(_ bad: [String], limit: Int = 50) -> String {
        var lines = bad.prefix(limit).map(ProxyParser.masked)
        if bad.count > limit { lines.append(String(localized: "…и ещё \(bad.count - limit)")) }
        return lines.joined(separator: "\n")
    }

    /// «Добавить N»: короткий список — сразу, как раньше; большой — порциями (`ProxyBulkAdd`), программа не замирает.
    /// Итог — строка над списком прокси; проверка — всегда, без галочки.
    @MainActor
    static func add(_ parsed: [ProxyParser.Parsed], prefix: String, project: String, due: ProxyDay? = nil,
                    progress: @escaping (Int, Int) -> Void = { _, _ in }, done: @escaping () -> Void) {
        let store = BrowserApp.shared.proxies
        let finish: ((added: [ProxyRecord], dupes: Int)) -> Void = { res in
            let ids = res.added.map(\.id)
            let noPassword = store.takeRefusedPasswords(), failed = parsed.count - res.dupes - ids.count
            ProxiesWindow.model.notice = ProxyStore.batchSummary(added: ids.count, dupes: res.dupes, asked: parsed.count, noPassword: noPassword)
            // Следом пойдёт проверка, и её итог заменит эту строку: о неудачах напомнит и он.
            ProxiesWindow.model.addWarning = ProxyStore.batchWarning(failed: failed, noPassword: noPassword)
            if let due { ProxyNotes.setDue(ids, due) }
            ProxiesWindow.model.check(ids)
            done()
        }
        _ = store.takeRefusedPasswords()
        let fresh = store.dedupe(parsed).fresh.count
        guard ProxyBulkAdd.isBig(fresh) else { finish(store.addBatch(parsed, prefix: prefix, project: project)); return }
        progress(0, fresh)
        Task { @MainActor in
            finish(await ProxyBulkAdd.add(parsed, prefix: prefix, project: project, to: store, progress: progress))
        }
    }
}

struct ProxyEditSheet: View {
    @State var record: ProxyRecord
    let done: () -> Void
    @State private var password = ""
    @State private var portText = ""
    /// Поставщик перешёл на вход без пароля: пустое поле значит «оставить», поэтому удаление — отдельной галочкой.
    @State private var dropsPassword = false
    /// Почему не сохранилось: лист остаётся открытым, прокси — прежним.
    @State private var problem = ""

    var body: some View {
        VStack(spacing: 0) {
            Text("Изменить прокси").sheetTitle().frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 20)
            Form {
                TextField("Название", text: $record.label)
                TextField("Проект", text: $record.project)
                Picker("Тип", selection: $record.proto) { ForEach(ProxyProtocol.allCases, id: \.self) { Text($0.title).tag($0) } }
                TextField("Адрес", text: $record.host)
                if pasted != nil {
                    Text("В адресе целая строка подключения. При сохранении она разойдётся по полям: адрес, порт, логин и пароль.")
                        .font(.caption).foregroundStyle(.orange).summaryLineText()
                } else if !hostOK, !record.host.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("В адресе — только имя сервера или IP, без порта, логина и пароля.").font(.caption).foregroundStyle(.red).summaryLineText()
                }
                TextField("Порт", text: $portText)
                TextField("Логин", text: $record.username)
                SecureField(record.hasPassword ? String(localized: "Пароль (сохранён, оставьте пустым)") : String(localized: "Пароль"), text: $password)
                    .disabled(dropsPassword)
                if record.hasPassword { Toggle("Удалить сохранённый пароль", isOn: $dropsPassword) }
                Section {
                    TextField("Ссылка смены адреса", text: $record.changeIPURL, prompt: Text("https://…"))
                } footer: {
                    Text("Для мобильных прокси: по этой ссылке поставщик выдаёт прокси новый адрес. С ней на странице «Прокси не отвечает» появится кнопка «Сменить адрес и повторить». Kaban открывает ссылку напрямую, с настоящего адреса этого Mac, мимо прокси, и только по вашему нажатию: поставщик увидит этот адрес. Берите ссылку https — по http ключ и адрес видны в сети. Ссылки на этот Mac и домашнюю сеть не открываются.").font(.caption)
                }
            }.formStyle(.grouped)
            HStack {
                if !problem.isEmpty { Text(verbatim: problem).font(.caption).foregroundStyle(.red).summaryLineText() }
                Spacer()
                Button("Отмена") { done() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(!(hostOK || pasted != nil) || port == nil)
            }.padding()
        }
        .frame(width: 480, height: 560)
        .onAppear { portText = String(record.port) }
    }

    private var port: Int? { Int(portText.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }
    private var hostOK: Bool { ProxyParser.isBareHost(record.host.trimmingCharacters(in: .whitespaces)) }
    /// В поле адреса вставили строку подключения целиком.
    private var pasted: ProxyParser.Parsed? { ProxyParser.pastedLine(host: record.host, port: port ?? record.port, proto: record.proto) }

    /// Строка подключения из поля адреса — по своим полям: в адресе остаётся только адрес, пароль уходит в Связку
    /// ключей, а не в открытую запись (откуда попал бы в «Скопировать строку», отчёт и список в файл).
    /// Возвращает пароль из строки (nil — в строке его нет).
    static func unpack(_ r: inout ProxyRecord) -> String? {
        guard let p = ProxyParser.pastedLine(host: r.host, port: r.port, proto: r.proto) else { return nil }
        r.host = p.host; r.port = p.port
        if !p.typeGuessed { r.proto = p.proto }
        if !p.username.isEmpty { r.username = p.username }
        if r.changeIPURL.isEmpty, !p.changeIPURL.isEmpty { r.changeIPURL = p.changeIPURL }
        return p.password.isEmpty ? nil : p.password
    }

    /// Правки листа поверх нынешней записи: пока лист открыт, мог прийти итог проверки — он не затирается старым.
    /// Сменилось подключение (или пароль) — прежний итог ни о чём не говорит. nil — прокси тем временем удалили.
    static func merged(_ edited: ProxyRecord, into current: ProxyRecord?, newPassword: Bool) -> (record: ProxyRecord, reconnects: Bool)? {
        guard var r = current else { return nil }
        let host = edited.host.trimmingCharacters(in: .whitespaces)
        let reconnects = newPassword || r.host != host || r.port != edited.port || r.proto != edited.proto || r.username != edited.username
        r.label = edited.label; r.project = edited.project; r.changeIPURL = edited.changeIPURL
        r.proto = edited.proto; r.host = host; r.port = edited.port; r.username = edited.username
        // Другой сервер — прежние адрес выхода, страна, задержка и время проверки к нему не относятся (03-Н40).
        if reconnects { r.forgetCheck() }
        return (r, reconnects)
    }

    @MainActor private func save() {
        record.port = port ?? record.port
        let linkBefore = record.changeIPURL
        let fromLine = Self.unpack(&record)
        if fromLine != nil { portText = String(record.port) }
        let typed = dropsPassword ? "" : password.isEmpty ? fromLine : password
        switch Self.commit(record, password: typed, linkTyped: record.changeIPURL == linkBefore) {
        case .gone, .saved: done()
        case .failed: problem = String(localized: "Не сохранилось: Связка ключей или база не приняли запись. Прокси остался прежним — повторите.")
        }
    }

    enum Commit: Equatable { case saved, failed, gone }

    /// Записать правку. Не записалась (Связка ключей не приняла новый пароль, база — запись) — прокси остаётся
    /// прежним, профили не перезапускаются и проверка не идёт: иначе новый адрес проверялся бы со старым паролем.
    /// `password`: nil — не менять, пусто — удалить.
    @MainActor static func commit(_ edited: ProxyRecord, password: String?, linkTyped: Bool = true) -> Commit {
        let app = BrowserApp.shared
        let before = app.proxies.proxy(edited.id)
        guard let (record, reconnects) = merged(edited, into: before, newPassword: password != nil) else { return .gone }
        guard app.proxies.save(record, password: password) else { return .failed }
        // Тип человек выбрал сам — больше он не подбирается (`ProxyAutoType`).
        if let before, before.proto != record.proto { ProxyAutoType.forget([record.id]) }
        // Ссылку смены адреса человек вписал здесь сам, рядом с пояснением, куда и с какого адреса пойдёт запрос.
        if record.changeIPURL != before?.changeIPURL {
            // Ссылка пришла из вставленной строки — человек её в своём поле не видел: согласие спросит первая смена адреса.
            if linkTyped || record.changeIPURL.isEmpty { ProxyRotation.approveLink(record) } else { ProxyRotation.forgetConsent(record.id) }
        }
        if reconnects {
            // Профили с этим прокси открываются заново: прокси хранилища меняется только с пересозданием вкладок.
            app.profiles.profiles.filter { $0.proxyID == record.id }.forEach { app.reapplyProfile($0.id) }
            ProxyGate.shared.proxyEdited(record.id)   // частные окна на этом прокси — тоже на новое подключение
            ProxyGate.shared.proxiesAdded([record.id], in: app.proxies)   // поправленный прокси проверяется сам
        }
        return .saved
    }
}
