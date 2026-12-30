import AppKit
import WebKit

/// Запись: человек работает в окне профиля, а его действия складываются в шаги.
/// Значения паролей, кодов и полей оплаты сюда не приходят — на их месте шаг «остановиться и ждать человека».
@MainActor
final class ScenarioRecorder: ObservableObject {
    static let shared = ScenarioRecorder()

    @Published private(set) var steps: [ScenarioStep] = []
    @Published private(set) var isRecording = false
    /// Шаги кончились (`Scenario.maxSteps`): дальше не пишем и говорим об этом.
    @Published private(set) var isFull = false
    /// Действие, которое запись не берёт (клавиши страницы, прокрутка блока): окошко говорит об этом сразу, следующий шаг строку убирает.
    @Published private(set) var unrecorded: String?
    /// Чем кончилась последняя сохранённая запись: раздел предлагает проверить её там же, где записали.
    struct Outcome: Equatable { let scenario: UUID, profileID: UUID?, steps: Int, isFull: Bool }
    private(set) var last: Outcome?
    private(set) weak var window: BrowserWindowController?
    /// Только действия человека, а не самой страницы. Проверки нажимают скриптом и выключают это.
    var trustedOnly = true

    private weak var lastTab: BrowserTab?
    var lastPress = Date.distantPast   // тест сдвигает, чтобы не ждать
    /// Что страница сказала, уходя: ушла после нажатия (переход — следствие шага) или сама по себе.
    private var leftByPress: Bool?
    /// Сайт страницы, от которой пришло действие: его называет скрипт в отдельном мире, страница подделать не может.
    private var site = ""

    /// Почему в этом окне записывать нельзя; nil — можно.
    func refusal(for wc: BrowserWindowController?) -> String? {
        guard let wc else { return String(localized: "Откройте окно профиля и нажмите «Записать сценарий» в нём") }
        if wc.ref.isPrivate { return String(localized: "В частном окне сценарии не записываются") }
        if ScenarioRunner.shared.isRunning { return String(localized: "Сейчас идёт повтор сценария") }
        if wc.syncRole != .none { return String(localized: "Сначала остановите синхронизацию") }
        return nil
    }

    @discardableResult
    func start(in wc: BrowserWindowController?) -> Bool {
        guard KabanLock.shared.isOpen else { return false }
        if let why = refusal(for: wc) { Toast.show(verbatim: why, in: wc?.window ?? ControlCenter.window, isError: true); return false }
        guard let wc, !isRecording else { return false }
        window = wc
        steps = []
        cardFields = []
        saveFailed = false
        isFull = false
        unrecorded = nil
        lastPress = .distantPast
        leftByPress = nil
        lastTab = wc.selectedTab
        isRecording = true
        if let u = wc.selectedTab?.url { opened(u) }
        if let tab = wc.selectedTab { capture(tab) }
        ScenarioHUD.show()
        return true
    }

    /// Закончить: шаги становятся новым сценарием. nil — записывать было нечего.
    /// База не приняла запись (`saveFailed`) — тоже nil, но запись не закрыта и шаги целы: закончить можно ещё раз.
    @discardableResult
    func finish() -> Scenario? {
        guard isRecording else { return nil }
        let made = steps, full = isFull, profile = window?.ref.profileID, before = last
        saveFailed = false
        guard !made.isEmpty else { stop(); return nil }
        let s = Scenario(name: ScenarioStore.shared.freeName(), steps: made)
        last = Outcome(scenario: s.id, profileID: profile, steps: made.count, isFull: full)
        guard ScenarioStore.shared.save(s) else {
            last = before
            saveFailed = true
            Toast.show(verbatim: String(localized: "Сценарий не сохранился: база не приняла запись. Запись не закрыта — попробуйте закончить её ещё раз"),
                       in: window?.window ?? ControlCenter.window, isError: true)
            return nil
        }
        stop()
        return s
    }

    /// Последнее «Закончить» не сохранило сценарий: база отказала. Шаги на месте, запись идёт.
    private(set) var saveFailed = false
    /// Поля, в которых при этой записи был номер карты: всё, что в них набирают дальше, в запись не идёт.
    private var cardFields: [ScenarioTarget] = []

    /// Окно, в котором шла запись, закрыли: записывать больше нечего — сохраняем то, что есть.
    func windowClosed(_ wc: BrowserWindowController) {
        guard isRecording, window == nil || window === wc else { return }
        let made = finish()
        guard !saveFailed else { return }   // об отказе базы уже сказано; шаги целы — закончить запись можно из окошка записи
        Toast.show(verbatim: made.map { String(localized: "Окно закрыли — запись сохранена: «\($0.name)»") } ?? String(localized: "Окно закрыли — записывать было нечего"),
                   in: ControlCenter.isVisible ? ControlCenter.window : BrowserApp.shared.windows.controllers.last { $0 !== wc }?.window,
                   action: made.map { s in Toast.Action(String(localized: "Показать")) { ScenarioPaneModel.shared.recorded(s) } })
    }

    /// Бросить запись, ничего не сохраняя.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        for tab in window?.tabs ?? [] {
            tab.webViewIfLoaded?.evaluateJavaScript("window.__kabanScn&&__kabanScn({op:'record',on:false});0", in: nil, in: .defaultClient) { _ in }
        }
        window = nil
        steps = []
        ScenarioHUD.refresh()
    }

    private func capture(_ tab: BrowserTab) {
        tab.webViewIfLoaded?.evaluateJavaScript(ScenarioScript.source + ";__kabanScn({op:'record',on:true,strict:\(trustedOnly)});0", in: nil, in: .defaultClient) { _ in }
    }

    /// Человек перешёл в другую вкладку окна: она уже загружена, «ready» от неё не придёт — включаем запись на ней сейчас.
    /// И на той, где запись уже шла: пока её не было видно, она могла перезагрузиться (её «ready» тогда пропущен),
    /// и в новом документе скрипта записи нет. Включение повторное безвредно: скрипт ставится один раз на документ.
    func tabShown(_ tab: BrowserTab, in wc: BrowserWindowController) {
        guard isRecording, window === wc else { return }
        capture(tab)
    }

    /// Страница загрузилась (сообщение «ready» синхронизатора приходит с каждой).
    func pageReady(_ tab: BrowserTab) {
        guard isRecording, let wc = window, wc.tabs.contains(where: { $0 === tab }), wc.selectedTab === tab else { return }
        capture(tab)
        let press = Date().timeIntervalSince(lastPress) < 5
        let consequence = tab === lastTab ? (leftByPress ?? press) : press
        leftByPress = nil
        lastTab = tab
        // Переход после нажатия (или после входа, который сделал человек) при повторе случится сам.
        guard !consequence, steps.last?.kind != .human, let u = tab.url else { return }
        opened(u)
    }

    private func opened(_ u: URL) {
        guard Scenario.address(u.absoluteString) != nil else { return }
        switch SensitiveURL.reason(u) {
        case .login?: add(ScenarioStep(.human, value: "pwd"))
        case .payment?: add(ScenarioStep(.human, value: "pay"))
        case nil:
            if steps.last?.kind == .open { steps.removeLast() }   // промежуточный адрес не нужен
            add(ScenarioStep(.open, text: u.absoluteString))
        }
    }

    private func add(_ s: ScenarioStep) {
        if s.kind == .human, steps.last?.kind == .human { return }
        guard steps.count < Scenario.maxSteps else { isFull = true; return }
        var s = s
        if s.target != nil { s.site = site }
        unrecorded = nil
        steps.append(s)
    }

    /// Сообщение скрипта страницы.
    func handle(_ m: [String: Any], from tab: BrowserTab) {
        guard isRecording, KabanLock.shared.isOpen, let wc = window, wc.selectedTab === tab, let ev = m["ev"] as? String else { return }
        if ev == "leave" { leftByPress = m["pressed"] as? Bool ?? false; return }
        // Человек сам перешёл в другую вкладку — при повторе она откроется по адресу.
        if ev != "start", tab !== lastTab { lastTab = tab; if let u = tab.url { opened(u) } }
        // Приметы близнецов из сообщения запись не берёт; отпечаток скрытых чисел закрывается секретом установки тут же.
        var t = ScenarioTarget(m["t"])
        t?.seal = ScenarioSeal.seal((m["t"] as? [String: Any])?["num"], in: BrowserApp.shared.secrets)
        site = m["site"] as? String ?? ""
        switch ev {
        case "human":
            add(ScenarioStep(.human, value: m["kind"] as? String == "pay" ? "pay" : "pwd"))
        case "frame", "file":
            add(ScenarioStep(.human, value: ev))
        case "skip":
            unrecorded = m["what"] as? String == "scroll" ? String(localized: "Это действие не записывается: прокрутка внутри блока. Записывается прокрутка всей страницы")
                : m["what"] as? String == "newtab" ? String(localized: "Это действие не записывается: ссылка, открытая в новой вкладке (⌘-щелчок). Откройте её обычным щелчком или перейдите в новую вкладку — запишется её адрес")
                : String(localized: "Это действие не записывается: стрелки и клавиши страницы. Выберите нужное мышью")
        case "click":
            guard let t else { return }
            lastPress = Date()
            add(ScenarioStep(.click, target: t))
        case "input":
            guard let t else { return }
            let raw = m["text"] as? String ?? ""
            typed(Self.literal(raw), card: Self.containsCard(raw), into: t)
            dropSplitCard()
        case "choose":
            guard let t else { return }
            replaceLast(.choose, ScenarioStep(.choose, target: t, text: m["text"] as? String ?? "", value: m["value"] as? String ?? ""))
        case "check":
            guard let t else { return }
            replaceLast(.check, ScenarioStep(.check, target: t, on: m["on"] as? Bool ?? false))
        case "key":
            lastPress = Date()
            add(ScenarioStep(.key, target: t, text: m["key"] as? String == "Escape" ? "Escape" : "Enter"))
        case "scroll":
            replaceLast(.scroll, ScenarioStep(.scroll, y: min(max(m["y"] as? Double ?? 0, 0), 1)))
        default: break
        }
    }

    private func replaceLast(_ kind: ScenarioStep.Kind, _ s: ScenarioStep) {
        if let l = steps.last, l.kind == kind, l.target.map({ a in s.target.map(a.isSame) ?? false }) ?? (s.target == nil) { steps.removeLast() }
        add(s)
    }

    /// Номер карты, набранный в несколько полей подряд: по отдельности куски — обычные цифры.
    private func dropSplitCard() {
        var digits = "", n = 0
        for s in steps.reversed() {
            guard s.kind == .input, (3...6).contains(s.text.count), s.text.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            digits = s.text + digits
            n += 1
            guard n > 1, Self.looksLikeCard(digits) else { continue }
            steps.removeLast(n)
            add(ScenarioStep(.human, value: "pay"))
            return
        }
    }

    private func typed(_ text: String, card: Bool, into t: ScenarioTarget) {
        // Похоже на номер карты — не храним, даже если поле обычное.
        // Поле с номером карты остаётся «оплатой» до конца записи: дописали точку или стёрли цифру — в запись не идёт
        // ничего; набранное в этом поле раньше (куски номера) из записи убирается.
        if card || cardFields.contains(where: { $0.isSame(t) }) {
            if !cardFields.contains(where: { $0.isSame(t) }) { cardFields.append(t) }
            steps.removeAll { $0.kind == .input && $0.target?.isSame(t) == true }
            add(ScenarioStep(.human, value: "pay"))
            return
        }
        if let l = steps.last, let lt = l.target, lt.isSame(t) {
            switch l.kind {
            case .click: steps.removeLast()          // щелчок в поле перед набором: при повторе поле найдётся само
            case .input:
                steps[steps.count - 1].text = text
                return
            case .key:
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }   // отправили — поле опустело
                // Ввод в большом поле — новая строка, а не отправка.
                if steps.count > 1, steps[steps.count - 2].kind == .input, steps[steps.count - 2].target?.isSame(t) == true,
                   text.hasPrefix(steps[steps.count - 2].text), text.dropFirst(steps[steps.count - 2].text.count).first?.isNewline == true {
                    steps.removeLast()
                    steps[steps.count - 1].text = text
                    return
                }
            default: break
            }
        }
        add(ScenarioStep(.input, target: t, text: text))
    }

    /// Набранное человеком повторяется буква в букву: скобки и обратная черта — просто знаки (`TextVariants`).
    static func literal(_ s: String) -> String {
        s.reduce(into: "") { out, c in if "{}\\".contains(c) { out.append("\\") }; out.append(c) }
    }

    /// Номер карты внутри текста («оплатил картой 4111 1111 1111 1111.»): группы цифр подряд через пробел или дефис,
    /// вместе 13–19 цифр с верной контрольной суммой. Сверяются только целые группы — случайное длинное число не в счёт.
    static func containsCard(_ s: String) -> Bool {
        var groups: [String] = [], cur = "", sep = false
        func hit() -> Bool {
            for i in groups.indices {
                var d = ""
                for g in groups[i...] {
                    d += g
                    if d.count > 19 { break }
                    if d.count >= 13, looksLikeCard(d) { return true }
                }
            }
            return false
        }
        for c in s {
            if c.isASCII, c.isNumber { cur.append(c); sep = false; continue }
            if !cur.isEmpty { groups.append(cur); cur = "" }
            let joins = (c == " " || c == "-" || c == "\u{A0}") && !sep && !groups.isEmpty
            if joins { sep = true; continue }
            if hit() { return true }
            groups = []
            sep = false
        }
        if !cur.isEmpty { groups.append(cur) }
        return hit()
    }

    /// 13–19 цифр с верной контрольной суммой.
    static func looksLikeCard(_ s: String) -> Bool {
        let d = s.filter { !$0.isWhitespace && $0 != "-" }
        guard (13...19).contains(d.count), d.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let sum = d.reversed().enumerated().reduce(0) { r, x in
            let n = x.element.wholeNumberValue ?? 0
            return r + (x.offset % 2 == 1 ? (n > 4 ? n * 2 - 9 : n * 2) : n)
        }
        return sum % 10 == 0
    }
}
