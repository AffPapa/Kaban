// Почта, экран (ML5): панель «Добавить ящик» внутри раздела (не окно) и она же — «Исправить» для существующего ящика.
// Адрес и пароль; сервер — под «Вручную» (порт всегда 993); инструкция для Gmail и Яндекса; выбор профиля обязателен;
// проверка по шагам с галочками. Пароль сразу уходит в Связку ключей (`MailBoxStore.add(_:password:)`), в журналы и ошибки не попадает.
import AppKit
import SwiftUI

/// К какому профилю привязать ящик. Выбор обязателен: «не выбрано» добавить не даёт.
enum MailProfileChoice: Hashable {
    case unset
    case profile(UUID)
    /// «Без профиля».
    case none
}

enum MailStepState: Equatable { case waiting, running, done, failed }

@MainActor
final class MailAddModel: ObservableObject {
    let model: MailModel
    /// Исправляемый ящик; nil — добавляем новый.
    let fixing: MailBox?

    @Published var address = ""
    @Published var password = "" { didSet { if password != oldValue { failedCheck = nil } } }
    /// Сохранение с отказом допустимо только для проверенного набора настроек.
    private var failedCheck: MailBox?
    var canSaveAnyway: Bool {
        guard let failedCheck, failure != nil, !isChecking, problem == nil,
              !model.deps.isLocked() else { return false }
        return matchesForm(failedCheck)
    }
    @Published var manual = false
    @Published var host = ""
    /// Смена профиля — это другой путь в сеть: согласие «напрямую» давалось для прежнего, выключатель сбрасывается.
    @Published var choice = MailProfileChoice.unset { didSet { if choice != oldValue { allowsDirect = false } } }
    @Published var allowsDirect = false
    @Published var guideOpen = true
    @Published private(set) var steps: [MailCheckStep: MailStepState] = [:]
    @Published private(set) var failure: MailError?
    @Published private(set) var hint = ""
    /// Подсказка без отказа: «данные изменились во время проверки — проверьте ещё раз».
    @Published private(set) var notice = ""
    @Published private(set) var isChecking = false

    init(model: MailModel, fixing: MailBox? = nil) {
        self.model = model
        self.fixing = fixing
        guard let box = fixing else { return }
        address = box.address
        host = box.host
        choice = box.profileID.map { model.profileName($0) == nil ? .none : .profile($0) } ?? .none
        allowsDirect = box.allowsDirect   // после выбора: смена выбора согласие сбрасывает
    }

    var engine: any MailEngine { model.engine }
    var cleanAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isAddressValid: Bool {
        let parts = cleanAddress.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !cleanAddress.contains(where: \.isWhitespace)
    }

    var guess: MailServerGuess? { isAddressValid ? engine.guess(address: cleanAddress) : nil }
    var service: MailService { guess?.service ?? fixing?.service ?? .other }
    /// Сервис пока не поддержан (Outlook, Hotmail): честная строка «появится позже», добавить нельзя.
    var isUnsupported: Bool { guess?.supported == false }
    /// Нужен пароль приложения: под полем пароля раскрывается инструкция, пробелы из пароля убираются.
    var needsAppPassword: Bool { !isUnsupported && MailGuide.has(service) && (guess?.needsAppPassword ?? true) }
    /// Сервис незнаком — сервер вводится руками.
    var mustTypeServer: Bool { isAddressValid && guess == nil && fixing == nil }
    var showsServer: Bool { manual || mustTypeServer }
    var serverHost: String { showsServer || guess == nil ? host.trimmingCharacters(in: .whitespaces).lowercased() : (guess?.host ?? "") }

    /// Пароль, каким он уйдёт на сервер и в Связку: у пароля приложения пробелы убираются сами.
    static func cleanPassword(_ password: String, appPassword: Bool) -> String {
        appPassword ? password.filter { !$0.isWhitespace } : password
    }

    var secret: MailSecret { MailSecret(Self.cleanPassword(password, appPassword: needsAppPassword)) }

    var profileID: UUID? { if case .profile(let id) = choice { id } else { nil } }
    /// У выбранного пути нет прокси: без профиля либо у профиля прокси не задан.
    var hasNoProxy: Bool {
        switch choice {
        case .unset: false
        case .none: true
        case .profile(let id): model.deps.proxy(id) == nil
        }
    }
    /// Ящик сохранится, но ходить не будет: прокси нет и согласия «напрямую» нет. В проверку такой ящик не идёт.
    var willStand: Bool { hasNoProxy && !allowsDirect }

    var isDuplicate: Bool { fixing == nil && isAddressValid && model.storage.boxes.box(address: cleanAddress) != nil }

    /// Почему нельзя нажать главную кнопку — словами; nil — можно.
    var problem: String? {
        if !isAddressValid { return cleanAddress.isEmpty ? MailWords.needAddress : MailWords.badAddress }
        if isUnsupported { return MailWords.laterService }
        if isDuplicate { return MailWords.duplicateBox }
        if secret.isEmpty && fixing == nil { return MailWords.needPassword }
        if serverHost.isEmpty || serverHost.contains(where: \.isWhitespace) { return MailWords.needServer }
        if choice == .unset { return MailWords.needChoice }
        return nil
    }

    var canSubmit: Bool { problem == nil && !isChecking }

    /// Заголовок отказа. Шагов проверки не было — значит, до сервера не дошли: говорим подсказкой, а не «причиной сервера».
    func failureTitle(_ failure: MailError) -> String { steps.isEmpty && !hint.isEmpty ? hint : MailWords.reason(failure.reason) }

    func makeBox() -> MailBox {
        var box = fixing ?? MailBox(address: cleanAddress, host: serverHost)
        box.address = cleanAddress
        box.host = serverHost
        box.port = MailRules.port
        box.service = service
        box.profileID = profileID
        box.allowsDirect = hasNoProxy && allowsDirect
        return box
    }

    /// Проверить и сохранить. true — ящик сохранён (панель можно закрыть).
    func submit() async -> Bool {
        guard canSubmit else { return false }
        var box = makeBox()
        failedCheck = nil
        failure = nil
        hint = ""
        notice = ""
        if willStand {
            let error = MailError(.directNotAllowed)
            box.status = MailBoxStatus(.stopped, reason: error, checkedAt: model.deps.now())
            return await save(box, start: false)
        }
        guard let pass = secret.isEmpty ? model.storage.boxes.password(for: box.id) : secret else {
            failure = MailError(.wrongPassword)
            hint = MailWords.needPassword
            return false
        }
        let revision = model.panelRevision
        let input = password
        isChecking = true
        steps = Dictionary(uniqueKeysWithValues: MailCheckStep.allCases.map { ($0, .waiting) })
        let error = await engine.check(box, password: pass) { [weak self] p in
            self?.steps[p.step] = p.error != nil ? .failed : (p.done ? .done : .running)
        }
        isChecking = false
        guard !Task.isCancelled, revision == model.panelRevision, !model.deps.isLocked() else { return false }
        guard password == input, matchesForm(box) else {
            // Поля поправили, пока шла проверка: её итог относится к прежним данным. Шаги сбрасываются, человеку — подсказка.
            steps = [:]
            notice = MailWords.changedWhileChecking
            return false
        }
        if let error {
            failedCheck = box
            failure = error
            let words = engine.hint(for: error, box: box)
            hint = words.isEmpty ? MailWords.reason(error.reason) : words
            return false
        }
        box.status = MailBoxStatus(.working, checkedAt: model.deps.now())
        return await save(box, start: true)
    }

    private func matchesForm(_ checked: MailBox) -> Bool {
        let current = makeBox()
        return current.address == checked.address && current.host == checked.host && current.port == checked.port
            && current.service == checked.service && current.profileID == checked.profileID && current.allowsDirect == checked.allowsDirect
    }

    /// После отказа проверки: сохранить как есть — ящик попадёт в «Сломанные» с этой причиной.
    func saveAnyway() async -> Bool {
        guard canSaveAnyway, let error = failure else { return false }
        var box = makeBox()
        box.status = MailBoxStatus.failed(error, at: model.deps.now()) ?? MailBoxStatus(.stopped, reason: error, checkedAt: model.deps.now())
        return await save(box, start: false)
    }

    private func save(_ box: MailBox, start: Bool) async -> Bool {
        failedCheck = nil
        do {
            if fixing == nil {
                try model.storage.boxes.add(box, password: secret)
            } else {
                try model.storage.boxes.update(box, replacingPassword: secret)
            }
        } catch {
            failure = error as? MailError ?? MailError(.other)
            hint = error is MailBoxStore.PasswordRollbackFailure
                ? String(localized: "Ящик сохранил прежние настройки и пароль. Не удалось удалить временную запись в Связке ключей. Повторите сохранение.")
                : MailWords.saveBoxFailed
            return false
        }
        password = ""
        if start { engine.syncNow([box.id]) }
        let revision = model.panelRevision
        await model.reload()
        guard revision == model.panelRevision, !Task.isCancelled else { return true }
        model.panel = nil
        model.source = .box(box.id)
        return true
    }

    /// Страница инструкции: в окне выбранного профиля, а без него — вопрос «в каком профиле». Системный браузер не участвует.
    func openGuide(_ url: URL) {
        if let id = profileID { model.deps.openInProfile(url, id) } else { model.deps.askProfile(url) }
    }
}

// MARK: - Общие части панелей

/// Рамка панели внутри раздела: название, «Закрыть», содержимое с прокруткой.
struct MailPanelHost: View {
    @ObservedObject var model: MailModel
    let kind: MailPanelKind

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: MailWords.panelTitle(kind)).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                Button(MailWords.close) { model.panel = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14).frame(height: 40)
            Divider()
            Group {
                switch kind {
                case .add: MailAddPanel(form: MailAddModel(model: model))
                case .fix(let id): MailAddPanel(form: MailAddModel(model: model, fixing: model.box(id)))
                case .bulk: MailBulkPanel(bulk: MailBulkModel(model: model))
                case .settings: MailSettingsPanel(model: model)
                }
            }
            .id(kind)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Выключатель «Разрешить напрямую, с моего адреса сети» с предупреждением. По умолчанию выключен.
struct MailDirectConsent: View {
    @Binding var isOn: Bool
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(MailWords.allowDirect, isOn: $isOn)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                Text(verbatim: note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(4)
            }
        }
    }
}

/// Строка формы: подпись слева в общем столбце, поле справа.
struct MailField<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    static var labelWidth: CGFloat { 96 }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: title).foregroundStyle(.secondary).lineLimit(1).frame(width: Self.labelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: 6) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Панель добавления

struct MailAddPanel: View {
    @StateObject private var form: MailAddModel

    init(form: @autoclosure @escaping () -> MailAddModel) { _form = StateObject(wrappedValue: form()) }

    private var profiles: [MailProfileName] { form.model.deps.profiles() }
    private var profileName: String? { form.profileID.flatMap { form.model.profileName($0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MailField(title: MailWords.address) {
                    TextField("name@example.com", text: $form.address).textFieldStyle(.roundedBorder).disabled(form.fixing != nil)
                }
                if form.isUnsupported {
                    MailField(title: "") { Label(MailWords.laterService, systemImage: "clock").foregroundStyle(.secondary).summaryLineText() }
                }
                MailField(title: MailWords.password) {
                    SecureField(form.fixing == nil ? "" : MailWords.keepPassword, text: $form.password).textFieldStyle(.roundedBorder)
                }
                if form.needsAppPassword {
                    MailField(title: "") {
                        MailGuideView(service: form.service, profile: profileName, open: { form.openGuide($0) }, isOpen: $form.guideOpen)
                    }
                }
                server
                profile
                MailField(title: "") { actions }
                if !form.steps.isEmpty { MailField(title: MailWords.checking) { steps } }
                // Отказ без шагов проверки (пароля в Связке нет, ящик не записался): причина всё равно видна.
                else if form.failure != nil { MailField(title: "") { failureWords } }
            }
            .padding(16).frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var server: some View {
        if form.showsServer {
            MailField(title: MailWords.server) {
                HStack(spacing: 8) {
                    TextField("imap.example.com", text: $form.host).textFieldStyle(.roundedBorder)
                    Text(verbatim: MailWords.portFixed).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            if form.mustTypeServer {
                MailField(title: "") { Text(verbatim: MailWords.unknownService).font(.callout).foregroundStyle(.secondary).summaryLineText() }
            }
        }
        if !form.mustTypeServer {
            MailField(title: "") {
                Toggle(MailWords.manual, isOn: $form.manual).toggleStyle(.checkbox)
                if !form.showsServer, let guess = form.guess, !form.isUnsupported {
                    Text(verbatim: MailWords.serverFound(guess.host)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var profile: some View {
        Group {
            MailField(title: MailWords.profileField) {
                Picker("", selection: $form.choice) {
                    Text(verbatim: MailWords.chooseProfile).tag(MailProfileChoice.unset)
                    ForEach(profiles) { Text(verbatim: $0.name).tag(MailProfileChoice.profile($0.id)) }
                    Divider()
                    Text(verbatim: MailWords.noProfile).tag(MailProfileChoice.none)
                }
                .labelsHidden().frame(maxWidth: 280, alignment: .leading)
            }
            MailField(title: "") {
                if form.choice == .unset {
                    Text(verbatim: MailWords.choiceNote).font(.callout).foregroundStyle(.secondary).summaryLineText()
                } else if form.hasNoProxy {
                    MailDirectConsent(isOn: $form.allowsDirect, note: form.choice == .none ? MailWords.directNote : MailWords.directNoteProfile)
                    if form.willStand {
                        Text(verbatim: MailWords.willStand).font(.callout).foregroundStyle(.secondary).summaryLineText()
                    }
                } else {
                    Label(MailWords.viaProxy(profileName ?? ""), systemImage: MailBoxPath.proxy.symbol).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(form.willStand ? MailWords.saveStanding : (form.fixing == nil ? MailWords.checkAndAdd : MailWords.checkAndSave)) {
                    Task { _ = await form.submit() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!form.canSubmit)
                if form.isChecking { ProgressView().controlSize(.small) }
                if form.canSaveAnyway {
                    Button(MailWords.saveAnyway) { Task { _ = await form.saveAnyway() } }.help(MailWords.saveAnywayHelp)
                }
            }
            if let problem = form.problem, !form.cleanAddress.isEmpty, !form.isUnsupported {
                Text(verbatim: problem).font(.callout).foregroundStyle(.secondary).summaryLineText()
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(MailCheckStep.allCases, id: \.self) { step in
                let state = form.steps[step] ?? .waiting
                HStack(spacing: 6) {
                    Group {
                        switch state {
                        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
                        case .running: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        }
                    }
                    .frame(width: 16, height: 16)
                    Text(verbatim: MailWords.step(step)).foregroundStyle(state == .waiting ? .secondary : .primary).lineLimit(1)
                }
            }
            failureWords.padding(.top, 4)
        }
    }

    /// Причина отказа и подсказка «как исправить».
    @ViewBuilder private var failureWords: some View {
        if form.failure == nil, !form.notice.isEmpty {
            Text(verbatim: form.notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(3)
        }
        if let failure = form.failure {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: form.failureTitle(failure)).fontWeight(.medium).fixedSize(horizontal: false, vertical: true).lineLimit(3)
                if !form.hint.isEmpty, form.hint != form.failureTitle(failure) {
                    Text(verbatim: form.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).lineLimit(5)
                }
            }
        }
    }
}
