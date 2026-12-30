// Вопросы сайта карточкой поверх вкладки: сообщения, ввод, доступ к месту и камере; лист входа на сайт.
import AppKit
import WebKit

// MARK: - Вопрос сайта внутри своей вкладки (alert/confirm/prompt, загрузка, камера, приложение, вход)

/// Что спрашивает вкладка. Первая кнопка — справа, `cancelIndex` — Esc и ответ при закрытии вкладки.
/// `defaultIndex` — кнопка Ввода. У вопросов о доступе (камера, загрузка, другое приложение) её нет (nil):
/// Ввод, нажатый в форме страницы за миг до вопроса, не должен ничего разрешить.
/// Вход на сайт (`.login`) карточкой не рисуется — это лист окна (`SiteLoginSheet`), его страница подделать не может.
struct TabQuestion {
    enum Input: Equatable { case none, text(String), login, checkbox(String, Bool) }
    var title: String
    var message: String
    var input: Input = .none
    var buttons: [String]
    var cancelIndex: Int?
    var defaultIndex: Int? = 0
}

struct TabAnswer {
    var button: Int
    var text = ""
    var password = ""
    var checked = false
    /// Вопрос снят без ответа человека (вкладку закрыли, ушли на другую страницу).
    var cancelled = false
}

/// «Вход на сайт» (HTTP-авторизация): лист окна, выезжает из-под панели с адресной строкой — вне области страницы,
/// поэтому страница не может нарисовать такой же и выманить пароль (карточку в своей области — могла бы).
/// Один лист на окно: он принадлежит вопросу открытой вкладки и закрывается, когда вопрос снят (вкладку закрыли,
/// «Назад», новая страница) — тогда ответ «Отмена».
@MainActor
final class SiteLoginSheet {
    let questionID: UUID
    let alert = NSAlert()
    let user = NSTextField(string: "")
    let password = NSSecureTextField(string: "")
    private weak var window: NSWindow?
    private var finished = false
    /// Лист уже показан окну (у запертого Kaban показ откладывается до возврата).
    private(set) var begun = false

    init(questionID: UUID, question: TabQuestion) {
        self.questionID = questionID
        alert.messageText = question.title
        alert.informativeText = question.message
        user.placeholderString = String(localized: "Имя пользователя")
        password.placeholderString = String(localized: "Пароль")
        let box = NSStackView.column([user, password])
        box.frame = NSRect(x: 0, y: 0, width: 260, height: 54)
        for f in [user, password] { f.fix(width: 260) }
        alert.accessoryView = box
        for t in question.buttons { alert.addButton(withTitle: t) }
        if let c = question.cancelIndex, alert.buttons.indices.contains(c) { alert.buttons[c].keyEquivalent = "\u{1b}" }
    }

    /// Показать листом окна; `answer` — ровно один раз, если лист не закрыли через `dismiss()`.
    /// Kaban скрыт или заперт — лист на экран не выходит (убранному окну AppKit вывел бы его отдельным окном с именем
    /// сайта): он появится после возврата, если вопрос к тому времени не снят.
    func begin(in window: NSWindow, answer: @escaping (TabAnswer) -> Void) {
        self.window = window
        guard KabanLock.shared.gate(nil, ask: false, later: { [weak self, weak window] in
            guard let self, let window, !self.finished, !self.begun else { return }
            self.begin(in: window, answer: answer)
        }) else { waitingAnswer = answer; watchLock(); return }
        dropLockWatch()
        begun = true
        alert.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self, !self.finished else { return }
                self.finished = true
                let i = r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                answer(TabAnswer(button: i, text: self.user.stringValue, password: self.password.stringValue))
            }
        }
        alert.window.initialFirstResponder = user
        alert.window.makeFirstResponder(user)
    }

    /// Запас на случай, когда очередь отложенных действий замка (не больше 30) вытеснила показ листа: после возврата
    /// лист всё равно выходит — иначе сайт ждал бы ответа вечно, а окно считало бы лист показанным.
    private var lockWatch: NSObjectProtocol?
    private var waitingAnswer: ((TabAnswer) -> Void)?

    private func watchLock() {
        guard lockWatch == nil else { return }
        lockWatch = NotificationCenter.default.addObserver(forName: .kabanLockChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, KabanLock.shared.isOpen else { return }
                let answer = self.waitingAnswer
                self.dropLockWatch()
                // Отложенные действия замка идут сразу после этого уведомления; сюда доходим, только если среди них листа не было.
                guard let answer else { return }
                Task { @MainActor in
                    guard let window = self.window, !self.finished, !self.begun else { return }
                    self.begin(in: window, answer: answer)
                }
            }
        }
    }

    private func dropLockWatch() {
        if let lockWatch { NotificationCenter.default.removeObserver(lockWatch) }
        lockWatch = nil
        waitingAnswer = nil
    }

    /// Вопрос снят без человека: убрать лист, ответа не давать (вкладка уже ответила «Отмена»).
    func dismiss() {
        dropLockWatch()
        guard !finished else { return }
        finished = true
        if begun { window?.endSheet(alert.window, returnCode: .abort) }
    }

    /// Нажать кнопку (для проверок).
    func press(_ index: Int) {
        guard let w = window, begun else { return }
        w.endSheet(alert.window, returnCode: NSApplication.ModalResponse(NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
    }
}

/// Затемнение поверх страницы своей вкладки и карточка вопроса. Остальные вкладки окна работают.
@MainActor
final class TabQuestionView: NSView {
    let question: TabQuestion
    var questionID: UUID?
    /// Ввод и Esc нажимают кнопки карточки, только пока её вкладка рабочая: в соседней половине человек печатает своё,
    /// и его Ввод не должен ответить этому сайту.
    var takesKeys = true { didSet { if takesKeys != oldValue { assignKeys() } } }
    private let onAnswer: (TabAnswer) -> Void
    private let card = NSVisualEffectView()
    private var field: NSTextField?
    private var check: NSButton?
    private(set) var buttons: [NSButton] = []
    private var labels: [NSTextField] = []

    init(question: TabQuestion, onAnswer: @escaping (TabAnswer) -> Void) {
        self.question = question
        self.onAnswer = onAnswer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        translatesAutoresizingMaskIntoConstraints = false

        card.material = .popover
        card.blendingMode = .withinWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.masksToBounds = true
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(question.title)
        place(card, top: 56, centerX: 0)

        let title = NSTextField.label(question.title, .boldSystemFont(ofSize: 13), wraps: true)
        title.preferredMaxLayoutWidth = 332
        labels = [title]
        var rows: [NSView] = [title]
        if !question.message.isEmpty {
            let msg = NSTextField.label(question.message, .systemFont(ofSize: 13), cut: .byTruncatingTail, wraps: true)
            msg.isSelectable = true
            msg.preferredMaxLayoutWidth = 332
            msg.maximumNumberOfLines = 14
            rows.append(msg)
            labels.append(msg)
        }
        switch question.input {
        case .none: break
        case .text(let v):
            let f = NSTextField(string: v)
            field = f; rows.append(f)
        case .login: break   // вход на сайт карточкой не рисуется: полей пароля в области страницы нет (см. `SiteLoginSheet`)
        case .checkbox(let t, let on):
            let c = NSButton(checkboxWithTitle: t, target: nil, action: nil)
            c.state = on ? .on : .off
            check = c; rows.append(c)
        }
        // Кнопки справа налево: главная — крайняя справа (как в листах macOS).
        var btnViews: [NSView] = [NSView()]
        for (i, t) in question.buttons.enumerated().reversed() {
            let b = NSButton(title: t, target: self, action: #selector(pressed(_:)))
            b.tag = i
            b.bezelStyle = .push
            buttons.insert(b, at: 0)
            btnViews.append(b)
        }
        let btnRow = NSStackView.row(btnViews)
        rows.append(btnRow)

        let stack = NSStackView.column(rows, spacing: 10)
        stack.setCustomSpacing(16, after: rows[rows.count - 2])
        card.place(stack, top: 20, leading: 24, bottom: 18, trailing: 24)
        let cardWidth = card.widthAnchor.constraint(equalToConstant: 380)
        cardWidth.priority = NSLayoutConstraint.Priority(490)   // уступает половине у́же карточки и не раздвигает её
        NSLayoutConstraint.activate([
            card.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
            cardWidth,
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
        ])
        for v in [btnRow, field].compactMap({ $0 }) { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        for l in labels { l.squeeze(480) }
        assignKeys()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func assignKeys() {
        for (i, b) in buttons.enumerated() {
            b.keyEquivalent = !takesKeys ? "" : i == question.defaultIndex ? "\r" : i == question.cancelIndex ? "\u{1b}" : ""
        }
    }

    /// Половина окна уже карточки: карточка сжимается, текст переносится на лишнюю строку.
    override func layout() {
        let w = min(332, max(120, bounds.width - 24 - 48))
        for l in labels where l.preferredMaxLayoutWidth != w {
            l.preferredMaxLayoutWidth = w
        }
        super.layout()
    }

    /// Поставить фокус: поле ввода или сам вопрос (Ввод — кнопка по умолчанию, если есть; Esc — отмена), чтобы клавиши не уходили странице.
    func focus() {
        if let field { window?.makeFirstResponder(field) } else { window?.makeFirstResponder(self) }
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: if let d = question.defaultIndex { answer(d) }   // Ввод (у вопросов о доступе — ничего)
        case 53: cancelOperation(nil)                            // Esc
        default: break                                           // остальное странице не отдаём
        }
    }

    /// Страница под затемнением не получает ни нажатий, ни прокрутки.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { if let c = question.cancelIndex { answer(c) } }

    /// Ответить кнопкой (для проверок и клавиш).
    func answer(_ index: Int) {
        onAnswer(TabAnswer(button: index, text: field?.stringValue ?? "", checked: check?.state == .on))
    }

    /// Ввести текст в поле (для проверок).
    func setText(_ s: String) { field?.stringValue = s }

    @objc private func pressed(_ sender: NSButton) { answer(sender.tag) }
}

// MARK: - Вопрос о геопозиции (профиль с маскировкой)

/// Сайт спросил место, а решения человека по этому сайту ещё нет. Маскировка в таком случае отвечает сайту отказом
/// и даёт знак (событие `geo-ask` с приставкой меток вкладки → мост страницы → сюда). Спрашиваем один раз во вкладке сайта:
/// «Разрешить» — сайт будет получать место из маскировки профиля (не настоящее), страница обновляется, чтобы решение
/// подействовало; «Запретить» — сайт больше не спрашивает. Решение меняется в «Защите на этом сайте» → «Геопозиция».
@MainActor
enum GeoQuestion {
    private static let asking = NSHashTable<BrowserTab>.weakObjects()

    /// Кого спрашивать: сайт кадра, который просил место (http/https); nil — спрашивать не о чем.
    static func host(tab: BrowserTab, frame: WKFrameInfo?) -> String? {
        if let o = frame?.securityOrigin {
            return ["http", "https"].contains(o.protocol.lowercased()) && !o.host.isEmpty ? o.host : nil
        }
        guard let u = tab.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
        return u.host
    }

    static func question(host: String) -> TabQuestion {
        TabQuestion(title: String(localized: "Сайт «\(host)» просит геопозицию"),
                    message: String(localized: "Он получит место из маскировки профиля, а не настоящее. После разрешения страница обновится."),
                    buttons: [String(localized: "Разрешить"), String(localized: "Запретить")], cancelIndex: 1, defaultIndex: nil)
    }

    static func requested(by tab: BrowserTab, frame: WKFrameInfo?) {
        // Место из маскировки есть только в профиле с маскировкой; без неё этот путь не работает.
        guard tab.context.fingerprintScript != nil, let host = host(tab: tab, frame: frame), !asking.contains(tab) else { return }
        let store = BrowserApp.shared.siteSettings
        guard store.permission(tab.ref, host: host, .location) == .ask else { return }
        asking.add(tab)
        Task { @MainActor [weak tab] in
            guard let tab else { return }
            defer { asking.remove(tab) }
            // Вкладку закрыли раньше, чем дошла очередь: закрытие уже сняло её вопросы, новый остался бы без ответа.
            guard !tab.isClosed else { return }
            let a = await tab.ask(question(host: host))
            guard !a.cancelled else { return }   // вкладку закрыли или ушли со страницы — решения нет, спросим в другой раз
            let allow = a.button == 0
            store.setPermission(tab.ref, host: host, .location, allow ? .allow : .deny)
            SiteData.refreshScripts(tab.ref)   // и страницам панели сайтов: вопрос мог прийти оттуда
            if allow { tab.reload(fromOrigin: false) }   // скрипты страницы берут решение при загрузке
        }
    }
}
