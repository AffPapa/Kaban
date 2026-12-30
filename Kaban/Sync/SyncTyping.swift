// Вставка текста во все окна синхронизатора и чем она кончилась в каждом.
import AppKit
import WebKit

/// Чем кончилась вставка текста в одном окне.
enum SyncTypeOutcome: Equatable {
    case done, noField, secret, asking, lost, refused, stopped

    var title: String {
        switch self {
        case .done: String(localized: "Вставлено")
        case .noField: String(localized: "Такого поля нет")
        case .secret: String(localized: "Поле пароля или оплаты")
        case .asking: String(localized: "Открыт вопрос сайта")
        case .lost: String(localized: "Курсор ушёл из поля")
        case .refused: String(localized: "Сайт не принял текст")
        case .stopped: String(localized: "Остановлено")
        }
    }
}

extension SyncSession {
    private enum Field { case ok(ScenarioTarget), problem(String) }

    /// Поле, где стоит (или стоял последним) курсор главного окна.
    private func leaderField() async -> Field {
        guard let tab = leader?.selectedTab, tab.webViewIfLoaded != nil else { return .problem(String(localized: "В главном окне нет страницы")) }
        let r = await apply(["op": "where"], tab) as? [String: Any]
        switch (r?["kind"] as? String, ScenarioTarget(r?["t"], twin: true)) {
        case ("ok", let t?): return .ok(t)
        case ("pwd", _), ("pay", _): return .problem(String(localized: "В поля пароля, кода и оплаты Kaban ничего не вставляет"))
        case ("frame", _): return .problem(String(localized: "Поле внутри встроенной страницы — сюда вставить не получится"))
        default: return .problem(String(localized: "Поставьте курсор в поле главного окна"))
        }
    }

    /// Вставить каждому окну свой текст в поле, где стоит курсор главного. Возвращает причину отказа или nil.
    func insert(_ texts: [ObjectIdentifier: String]) async -> String? {
        guard isRunning, let l = leader else { return String(localized: "Синхронизация остановлена") }
        guard !isPaused else { return String(localized: "Синхронизация на паузе") }
        guard typingWaits.isEmpty else { return String(localized: "Прошлый текст ещё вставляется") }
        guard l.selectedTab?.pendingQuestion == nil else { return String(localized: "В главном окне открыт вопрос сайта") }
        let texts = texts.filter { !$0.value.isEmpty }
        guard !texts.isEmpty else { return String(localized: "Нечего вставлять") }
        let mine = epoch, asked = l.selectedTab
        let field: ScenarioTarget
        switch await leaderField() {
        case .problem(let why): return why
        case .ok(let t): field = t
        }
        // Пока спрашивали страницу, могли нажать «Стоп», паузу или «Вставить» ещё раз, запереть Kaban или сменить вкладку:
        // поле найдено в прежней вкладке, в другую его текст не идёт.
        guard let asked, holds(mine, asked), typingWaits.isEmpty else { return nil }
        let ids = Set(allWindows.map(ObjectIdentifier.init))
        typed = [:]
        typingWaits = ids.intersection(texts.keys)
        progress = SyncProgress(done: 0, total: typingWaits.count)

        let own = texts.filter { $0.key != ObjectIdentifier(l) }.mapValues { SyncAction.type(target: field, text: $0) }
        let round = SyncRound(own: own, tab: asked.id)
        if order == .together { broadcast(round) }
        if let text = texts[ObjectIdentifier(l)], let tab = l.selectedTab, tab === asked {
            // Печатает Kaban, а не человек: захват выключен, иначе текст главного окна разошёлся бы по остальным.
            holdsCapture = true
            _ = try? await tab.webViewIfLoaded?.evaluateJavaScript("window.__kabanSync&&__kabanSync(false);0", in: nil, contentWorld: .defaultClient)
            let outcome = holds(mine, tab) ? await type(text, into: field, tab: tab, epoch: mine) : .stopped
            if epoch == mine { holdsCapture = false }
            // «Прервать» отпускает захват сразу, а включить его в странице нужно и тогда.
            if leader === l { setCapture(true) }
            guard epoch == mine else { return nil }
            typingFinished(l, outcome)
        }
        if order == .inTurn { broadcast(round) }
        return nil
    }

    func typingFinished(_ wc: BrowserWindowController, _ outcome: SyncTypeOutcome) {
        guard typingWaits.remove(ObjectIdentifier(wc)) != nil else { return }
        typed[ObjectIdentifier(wc)] = outcome
        guard var p = progress else { return }
        p.done += 1
        progress = p.done >= p.total ? nil : p
    }

    /// Напечатать текст в поле родным вводом: страница получает те же события ввода, что от клавиатуры.
    func type(_ text: String, into field: ScenarioTarget, tab: BrowserTab, epoch mine: Int) async -> SyncTypeOutcome {
        func ask(_ op: String) async -> Any? { await apply(["op": op, "t": field.js], tab) }
        guard let input = tab.webView as? NSTextInputClient else { return .refused }
        // Страница могла ещё не дорисовать поле — даём ей две секунды.
        var aim: String?
        for attempt in 0..<8 {
            aim = await ask("aim") as? String
            if aim == "ok" || aim == "pwd" || aim == "pay" { break }
            if attempt < 7 { guard await nap(0.25...0.25, epoch: mine) else { return .stopped } }
        }
        guard holds(mine, tab) else { return .stopped }
        switch aim {
        case "ok": break
        case "pwd", "pay": return .secret
        default: return .noField
        }
        for piece in Self.pieces(text) {
            // Поле могло смениться прямо под рукой (сайт сам перевёл курсор) — в чужое поле не печатаем.
            switch await ask("still") as? String {
            case "ok": break
            case "pwd": return .secret
            default: return .lost
            }
            guard holds(mine, tab) else { return .stopped }
            input.insertText(piece, replacementRange: NSRange(location: NSNotFound, length: 0))
            guard await nap(0.02...0.07, epoch: mine) else { return .stopped }
        }
        return await ask("landed") as? Bool == true ? .done : .refused
    }

    /// Короткий текст печатается по букве, длинный — кусками, чтобы одно окно занимало не больше нескольких секунд.
    static func pieces(_ text: String) -> [String] {
        let chars = Array(text)
        let size = max(1, Int((Double(chars.count) / 60).rounded(.up)))
        return stride(from: 0, to: chars.count, by: size).map { String(chars[$0..<min($0 + size, chars.count)]) }
    }
}
