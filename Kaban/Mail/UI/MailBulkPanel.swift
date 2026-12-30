// Почта, экран (ML5): массовое добавление. Вставка или файл → разбор (двигатель) → предпросмотр таблицей (пароли точками) →
// привязка обязательна → проверка не больше четырёх разом → итог по строкам; сломанную строку можно поправить на месте.
// Вставленный текст нигде не сохраняется: после разбора поле очищается, пароли живут только в `MailSecret` до записи в Связку.
import AppKit
import SwiftUI

/// К чему привязать ящики списка. Выбор обязателен.
enum MailBulkBinding: Hashable {
    case unset
    /// По имени профиля из строки списка.
    case byName
    /// Всем — этот профиль.
    case all(UUID)
    /// Напрямую, с адреса человека (нужно явное согласие).
    case direct
}

struct MailBulkRow: Identifiable {
    enum State: Equatable {
        case idle, checking
        /// Проверен и добавлен.
        case added
        /// Добавлен, но стоит: у профиля нет прокси и нет согласия «напрямую».
        case stands
        case failed(String)
    }

    let id: Int
    var address: String
    var password: MailSecret
    var host: String
    var profileName: String?
    /// Что не так со строкой по словам разбора.
    var parseProblem: String?
    var state = State.idle

    var isDone: Bool { state == .added || state == .stands }
}

@MainActor
final class MailBulkModel: ObservableObject {
    /// Сколько проверок идёт разом, не больше.
    static let limit = 4
    /// Вместо пароля в таблице — всегда одни и те же точки: длину пароля они не выдают.
    static let dots = "••••••••"

    let model: MailModel
    @Published var text = ""
    @Published private(set) var rows: [MailBulkRow] = []
    @Published var binding = MailBulkBinding.unset
    @Published var directConsent = false
    @Published private(set) var isRunning = false
    @Published var editing: Int?
    private var running = 0
    /// Наибольшее число одновременных проверок за прогон (для проверки предела).
    private(set) var peak = 0

    init(model: MailModel) { self.model = model }

    var engine: any MailEngine { model.engine }

    // MARK: Разбор

    /// Разобрать вставленное. Поле сразу очищается: текст с паролями нигде не остаётся.
    func parse() {
        let lines = engine.parseBulk(text)
        text = ""
        rows = lines.map { line in
            MailBulkRow(id: line.line, address: line.address, password: line.password,
                        host: line.host ?? engine.guess(address: line.address)?.host ?? "", profileName: line.profileName, parseProblem: line.problem)
        }
    }

    func load(from url: URL) {
        text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        parse()
    }

    func clear() {
        rows = []
        text = ""
        editing = nil
    }

    // MARK: Привязка

    func profileID(for row: MailBulkRow) -> UUID? {
        switch binding {
        case .all(let id): return id
        case .byName:
            guard let name = row.profileName?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
            return model.deps.profiles().first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }?.id
        case .unset, .direct: return nil
        }
    }

    /// Что мешает проверить строку — словами; nil — строка годится.
    func problem(_ row: MailBulkRow) -> String? {
        if let p = row.parseProblem, !p.isEmpty { return p }
        if row.password.isEmpty { return MailWords.needPassword }
        if engine.guess(address: row.address)?.supported == false { return MailWords.laterService }
        if row.host.isEmpty { return MailWords.needServer }
        if model.storage.boxes.box(address: row.address) != nil { return MailWords.duplicateBox }
        if binding == .byName, profileID(for: row) == nil {
            return row.profileName.map { MailWords.profileNotFound($0) } ?? MailWords.profileMissing
        }
        return nil
    }

    var isBindingReady: Bool {
        switch binding {
        case .unset: false
        case .direct: directConsent
        case .byName, .all: true
        }
    }

    private var ready: [Int] { rows.filter { !$0.isDone && $0.state != .checking && problem($0) == nil }.map(\.id) }
    var canStart: Bool { isBindingReady && !isRunning && !ready.isEmpty }

    var summary: (added: Int, stands: Int, failed: Int, waiting: Int) {
        var s = (added: 0, stands: 0, failed: 0, waiting: 0)
        for r in rows {
            switch r.state {
            case .added: s.added += 1
            case .stands: s.stands += 1
            case .failed: s.failed += 1
            case .idle, .checking: if problem(r) != nil { s.failed += 1 } else { s.waiting += 1 }
            }
        }
        return s
    }

    // MARK: Проверка

    func start() async {
        guard canStart else { return }
        await run(ready)
    }

    /// Повторить одну строку (после правки на месте).
    func retry(_ id: Int) async {
        guard isBindingReady, !isRunning, let row = rows.first(where: { $0.id == id }), !row.isDone, problem(row) == nil else { return }
        await run([id])
    }

    private func run(_ ids: [Int]) async {
        isRunning = true
        peak = 0
        var added: [UUID] = []
        await withTaskGroup(of: UUID?.self) { group in
            var active = 0
            for id in ids {
                if active >= Self.limit, let done = await group.next() {
                    active -= 1
                    if let done { added.append(done) }
                }
                active += 1
                group.addTask { await self.checkOne(id) }
            }
            for await done in group { if let done { added.append(done) } }
        }
        isRunning = false
        if !added.isEmpty { engine.syncNow(added) }
        await model.reload()
    }

    private func set(_ id: Int, _ state: MailBulkRow.State) {
        if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].state = state }
    }

    /// Одна строка: проверить и добавить. Возвращает номер ящика, которому пора синхронизироваться.
    private func checkOne(_ id: Int) async -> UUID? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        var box = MailBox(address: row.address, host: row.host, service: engine.guess(address: row.address)?.service ?? .other)
        box.profileID = profileID(for: row)
        box.allowsDirect = binding == .direct && directConsent
        if model.route(box) == .stopped {
            // Прокси нет и согласия нет: ящик сохраняется, но стоит; в проверку (в сеть) не идёт.
            box.status = MailBoxStatus(.stopped, reason: MailError(.directNotAllowed), checkedAt: model.deps.now())
            do { try model.storage.boxes.add(box, password: row.password); set(id, .stands) } catch { set(id, .failed(MailWords.saveBoxFailed)) }
            return nil
        }
        set(id, .checking)
        running += 1
        peak = max(peak, running)
        let error = await engine.check(box, password: row.password) { _ in }
        running -= 1
        if let error {
            let words = engine.hint(for: error, box: box)
            set(id, .failed(words.isEmpty ? MailWords.reason(error.reason) : words))
            return nil
        }
        box.status = MailBoxStatus(.working, checkedAt: model.deps.now())
        do { try model.storage.boxes.add(box, password: row.password) } catch { set(id, .failed(MailWords.saveBoxFailed)); return nil }
        set(id, .added)
        return box.id
    }

    // MARK: Правка строки на месте

    /// Поправить строку: адрес, сервер; пароль — только если ввели новый.
    func fix(_ id: Int, address: String, password: String, host: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }), !rows[i].isDone else { return }
        rows[i].address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        rows[i].host = host.trimmingCharacters(in: .whitespaces).lowercased()
        if rows[i].host.isEmpty { rows[i].host = engine.guess(address: rows[i].address)?.host ?? "" }
        if !password.isEmpty { rows[i].password = MailSecret(password) }
        rows[i].parseProblem = nil
        rows[i].state = .idle
    }
}

// MARK: - Вид

struct MailBulkPanel: View {
    @StateObject private var bulk: MailBulkModel

    init(bulk: @autoclosure @escaping () -> MailBulkModel) { _bulk = StateObject(wrappedValue: bulk()) }

    private var profiles: [MailProfileName] { bulk.model.deps.profiles() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if bulk.rows.isEmpty { input } else { preview }
        }
    }

    // MARK: Вставка

    private var input: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: MailWords.bulkIntro).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(4)
            TextEditor(text: $bulk.text).font(.system(.body, design: .monospaced))
                .frame(minHeight: 120, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            HStack(spacing: 8) {
                Button(MailWords.bulkParse) { bulk.parse() }.buttonStyle(.borderedProminent)
                    .disabled(bulk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(MailWords.bulkFile) { MailSave.askBulkFile { bulk.load(from: $0) } }
                Spacer(minLength: 8)
                Text(verbatim: MailWords.bulkNotSaved).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(16)
    }

    // MARK: Предпросмотр и итог

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            bindingBar.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            tableHead
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(bulk.rows) { row in
                        tableRow(row)
                        if bulk.editing == row.id { MailBulkFix(bulk: bulk, row: row) }
                        Divider()
                    }
                }
            }
            Divider()
            footer.padding(.horizontal, 16).frame(height: 44)
        }
    }

    private var bindingBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(verbatim: MailWords.bulkBinding).foregroundStyle(.secondary).lineLimit(1)
                Picker("", selection: $bulk.binding) {
                    Text(verbatim: MailWords.chooseBinding).tag(MailBulkBinding.unset)
                    Text(verbatim: MailWords.bindByName).tag(MailBulkBinding.byName)
                    Divider()
                    ForEach(profiles) { Text(verbatim: MailWords.bindAll($0.name)).tag(MailBulkBinding.all($0.id)) }
                    Divider()
                    Text(verbatim: MailWords.bindDirect).tag(MailBulkBinding.direct)
                }
                .labelsHidden().frame(maxWidth: 320, alignment: .leading)
                Spacer(minLength: 0)
            }
            if bulk.binding == .direct {
                MailDirectConsent(isOn: $bulk.directConsent, note: MailWords.directNote)
            } else if bulk.binding == .unset {
                Text(verbatim: MailWords.choiceNote).font(.callout).foregroundStyle(.secondary).summaryLineText()
            }
        }
    }

    private enum Col {
        static let number: CGFloat = 34
        static let password: CGFloat = 84
        static let server: CGFloat = 150
        static let profile: CGFloat = 120
        static let action: CGFloat = 96
    }

    private func cells<N: View, A: View, P: View, S: View, F: View, R: View, B: View>(
        _ number: N, _ address: A, _ password: P, _ server: S, _ profile: F, _ result: R, _ action: B) -> some View {
        // Широкий раздел — все столбцы; узкий (пульт 980) — без сервера и плотнее, иначе таблица шире раздела.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                number.frame(width: Col.number, alignment: .trailing)
                address.frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                password.frame(width: Col.password, alignment: .leading)
                server.frame(width: Col.server, alignment: .leading)
                profile.frame(width: Col.profile, alignment: .leading)
                result.frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                action.frame(width: Col.action, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            HStack(spacing: 8) {
                number.frame(width: 26, alignment: .trailing)
                address.frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                password.frame(width: 60, alignment: .leading)
                profile.frame(width: 76, alignment: .leading)
                result.frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                action.frame(width: 88, alignment: .trailing)
            }
            .padding(.horizontal, 12)
        }
    }

    private var tableHead: some View {
        cells(Text(verbatim: "№"), Text(verbatim: MailWords.address), Text(verbatim: MailWords.password), Text(verbatim: MailWords.server),
              Text(verbatim: MailWords.profileField), Text(verbatim: MailWords.bulkResult), Color.clear.frame(height: 1))
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).frame(height: 24)
    }

    private func tableRow(_ row: MailBulkRow) -> some View {
        let problem = bulk.problem(row)
        return cells(
            Text(verbatim: "\(row.id)").monospacedDigit().foregroundStyle(.secondary),
            Text(verbatim: row.address).lineLimit(1).truncationMode(.middle),
            Text(verbatim: row.password.isEmpty ? "—" : MailBulkModel.dots).foregroundStyle(.secondary).accessibilityLabel(MailWords.passwordHidden),
            Text(verbatim: row.host.isEmpty ? "—" : row.host).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary),
            Text(verbatim: profileWords(row)).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary),
            result(row, problem),
            Group {
                if !row.isDone, row.state != .checking {
                    Button(bulk.editing == row.id ? MailWords.close : MailWords.fixRow) { bulk.editing = bulk.editing == row.id ? nil : row.id }
                        .buttonStyle(.hitLink)
                }
            })
            .frame(minHeight: 28)
    }

    private func profileWords(_ row: MailBulkRow) -> String {
        switch bulk.binding {
        case .unset: row.profileName ?? "—"
        case .byName: row.profileName ?? "—"
        case .all(let id): bulk.model.profileName(id) ?? "—"
        case .direct: MailWords.routeDirectShort
        }
    }

    @ViewBuilder private func result(_ row: MailBulkRow, _ problem: String?) -> some View {
        switch row.state {
        case .checking: HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(verbatim: MailWords.bulkChecking).foregroundStyle(.secondary) }
        case .added: Label(MailWords.bulkAdded, systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(1)
        case .stands: Label(MailWords.bulkStands, systemImage: "pause.circle").foregroundStyle(.orange).lineLimit(1).help(MailWords.willStand)
        case .failed(let why): Label(why, systemImage: "xmark.circle.fill").foregroundStyle(.red).lineLimit(2).help(why)
        case .idle:
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2).help(problem) }
            else { Text(verbatim: MailWords.bulkReady).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private var footer: some View {
        let s = bulk.summary
        return HStack(spacing: 10) {
            Text(verbatim: MailWords.bulkSummary(rows: bulk.rows.count, added: s.added, stands: s.stands, failed: s.failed))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            if bulk.isRunning { ProgressView().controlSize(.small) }
            Button(MailWords.bulkAnother) { bulk.clear() }.disabled(bulk.isRunning)
            Button(s.added + s.stands > 0 ? MailWords.bulkRepeat : MailWords.bulkStart) { Task { await bulk.start() } }
                .buttonStyle(.borderedProminent).disabled(!bulk.canStart)
        }
    }
}

/// Правка сломанной строки на месте: адрес, новый пароль (защищённый ввод), сервер — и «Повторить».
struct MailBulkFix: View {
    @ObservedObject var bulk: MailBulkModel
    let row: MailBulkRow
    @State private var address = ""
    @State private var password = ""
    @State private var host = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField(MailWords.address, text: $address).textFieldStyle(.roundedBorder).frame(minWidth: 160)
            SecureField(MailWords.keepPassword, text: $password).textFieldStyle(.roundedBorder).frame(width: 150)
            TextField(MailWords.server, text: $host).textFieldStyle(.roundedBorder).frame(width: 170)
            Button(MailWords.bulkRetry) {
                bulk.fix(row.id, address: address, password: password, host: host)
                password = ""
                bulk.editing = nil
                Task { await bulk.retry(row.id) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.leading, 44).padding(.vertical, 6)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.3))
        .onAppear { address = row.address; host = row.host }
    }
}
