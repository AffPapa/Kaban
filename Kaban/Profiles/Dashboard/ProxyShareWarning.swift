import SwiftUI

/// Один прокси у нескольких профилей: сайты видят один адрес и могут связать аккаунты между собой.
/// Назначить занятый прокси можно (бывают общие мобильные прокси), но человек об этом узнаёт сразу и рядом видит
/// «Взять свободный»: в карточке и в листе «Новый профиль» — строкой под выбором прокси, в таблице — плашкой.
/// В сеть не ходит: «свободный рабочий» — по уже известным итогам проверок.
@MainActor
enum ProxyShare {
    struct Warning: Equatable {
        let proxyID: UUID
        /// Другие профили с этим прокси (не те, кому его назначают сейчас) — имена в порядке списка.
        let others: [String]
        /// Рабочие чаты с этим прокси. Вместе с `others` — не пусто.
        var chats: [String] = []

        @MainActor var text: String {
            if others.isEmpty { return String(localized: "Прокси уже стоит у аккаунта Telegram «\(chats[0])» — общий адрес может связать аккаунты") }
            return others.count == 1
                ? String(localized: "Прокси уже стоит в профиле «\(others[0])» — общий адрес может связать аккаунты")
                : String(localized: "Прокси уже стоит в профилях: \(ProxyUsage.summary(others)) — общий адрес может связать аккаунты")
        }
    }

    /// Предупреждение для прокси, который назначают профилям `ids` (пусто — профиль ещё не создан).
    /// nil — прокси не выбран, удалён или ни у кого другого не стоит. Один свободный прокси, который сами поставили
    /// сразу нескольким выделенным профилям, предупреждения не даёт: это сделано нарочно, и плашка «Вернуть» важнее.
    static func warning(proxyID: UUID?, assigningTo ids: [UUID]) -> Warning? {
        guard let proxyID, BrowserApp.shared.proxies.proxy(proxyID) != nil else { return nil }
        let mine = Set(ids)
        let others = BrowserApp.shared.profiles.profiles
            .filter { $0.proxyID == proxyID && $0.state != .pendingDeletion && !mine.contains($0.id) }
            .map(\.name)
        let chats = WorkChatStore.shared.chats.filter { $0.path == .proxy(proxyID) }.map(\.title)
        guard !(others.isEmpty && chats.isEmpty) else { return nil }
        return Warning(proxyID: proxyID, others: others, chats: chats)
    }

    /// Свободный рабочий прокси взамен занятого и чем он отличается от него.
    struct Free: Equatable {
        let proxy: ProxyRecord
        /// Той же страны не нашлось: у этого страна другая — сайт увидит смену страны.
        let otherCountry: Bool
        /// Того же проекта не нашлось: у этого другая пометка «Проект».
        let otherProject: Bool

        /// Страна прокси для кнопки и подсказки: «🇩🇪 Германия».
        var countryText: String { "\(proxy.flag) \(proxy.lastCountry.isEmpty ? proxy.lastCountryCode.uppercased() : proxy.lastCountry)" }
        var projectText: String {
            proxy.project.isEmpty ? String(localized: "без пометки «Проект»") : String(localized: "проект «\(proxy.project)»")
        }

        /// Надпись кнопки. Страна или проект другие — это написано прямо на кнопке, а не только в подсказке.
        @MainActor var title: String {
            if otherCountry { return String(localized: "Взять свободный: \(countryText)") }
            if otherProject { return String(localized: "Взять свободный: \(projectText)") }
            return ProxyShare.takeFreeTitle
        }

        /// Подсказка кнопки: какой прокси встанет и что в нём не так, как у занятого.
        var help: String {
            var lines = [String(localized: "Поставить свободный рабочий прокси: \(proxy.flag) \(proxy.display)")]
            if otherCountry { lines.append(String(localized: "Свободного рабочего прокси той же страны нет: у этого страна другая, сайт увидит смену страны.")) }
            if otherProject { lines.append(String(localized: "У этого прокси другая пометка «Проект»: \(projectText).")) }
            return lines.joined(separator: "\n")
        }
    }

    /// Свободный рабочий прокси взамен занятого: ни у одного профиля не стоит, последняя проверка прошла.
    /// Сначала той же страны и того же проекта, что занятый, потом той же страны, потом того же проекта, потом любой
    /// (`ProxyReplacement.pick`); среди равных — быстрый раньше медленного. nil — таких нет.
    static func freeChoice(insteadOf busy: UUID?) -> Free? {
        let app = BrowserApp.shared
        let usage = ProxyUsage.counts()
        let pool = app.proxies.proxies.enumerated()
            .filter { $0.element.lastStatus == "ok" && (usage[$0.element.id] ?? 0) == 0 && $0.element.id != busy }
            .sorted { ($0.element.lastLatencyMs ?? Int.max, $0.offset) < ($1.element.lastLatencyMs ?? Int.max, $1.offset) }
            .map(\.element)
        guard let pick = ProxyReplacement.pick(from: pool, insteadOf: app.proxies.proxy(busy)) else { return nil }
        return Free(proxy: pool[pick.index], otherCountry: pick.otherCountry, otherProject: pick.otherProject)
    }

    static func freeProxy(insteadOf busy: UUID?) -> ProxyRecord? { freeChoice(insteadOf: busy)?.proxy }

    static var takeFreeTitle: String { String(localized: "Взять свободный") }
    static var eachOwnTitle: String { String(localized: "Каждому свой") }
    static var noFreeText: String { String(localized: "Свободных рабочих прокси нет") }

    /// Надпись кнопки плашки для плана замены: страна (или проект) сменится — это написано на самой кнопке.
    static func fixTitle(_ plan: ProxyReplacement.Plan, count: Int) -> String {
        let base = count == 1 ? takeFreeTitle : eachOwnTitle
        if !plan.otherCountry.isEmpty {
            if count == 1, let px = plan.pairs.first.flatMap({ BrowserApp.shared.proxies.proxy($0.proxy) }) {
                return Free(proxy: px, otherCountry: true, otherProject: false).title
            }
            return String(localized: "\(base): страна сменится у \(plan.otherCountry.count)")
        }
        if !plan.otherProject.isEmpty {
            if count == 1, let px = plan.pairs.first.flatMap({ BrowserApp.shared.proxies.proxy($0.proxy) }) {
                return Free(proxy: px, otherCountry: false, otherProject: true).title
            }
            return String(localized: "\(base): другой проект у \(plan.otherProject.count)")
        }
        return base
    }

    /// Прокси назначили из таблицы (меню строки, полоса массовых действий): если он теперь общий — плашка
    /// с предупреждением и кнопкой «Взять свободный» (нескольким профилям — «Каждому свой»). Кнопки нет, когда
    /// свободных рабочих прокси не осталось. Саму смену по-прежнему возвращает ⌘Z.
    @discardableResult
    static func noteAssigned(_ ids: [UUID], proxyID: UUID?, model: ProfilesModel) -> Warning? {
        guard !ids.isEmpty, let w = warning(proxyID: proxyID, assigningTo: ids) else { return nil }
        let plan = model.proxyReplacementPlan(ids, onlyDead: false)
        let action = plan.pairs.isEmpty ? nil : Toast.Action(fixTitle(plan, count: ids.count)) { takeFree(ids, model: model, shown: plan) }
        Toast.show(verbatim: w.text, in: Toast.controlCenterWindow, action: action, isError: true)
        return w
    }

    /// «Взять свободный»: каждому из профилей с общим прокси — свой свободный рабочий (сначала той же страны).
    /// Одна запись в базу, «Вернуть» — как у любой смены прокси. Возвращает число профилей, получивших свой прокси.
    ///
    /// `shown` — план, по которому была подписана кнопка. Пока плашка висела, свободные прокси могли разойтись: если
    /// теперь страна или проект сменятся у тех, кому кнопка этого не обещала, замена не делается — показывается новая
    /// плашка с новой подписью, и человек соглашается уже на новые условия.
    @discardableResult
    static func takeFree(_ ids: [UUID], model: ProfilesModel, shown: ProxyReplacement.Plan? = nil) -> Int {
        let plan = model.proxyReplacementPlan(ids, onlyDead: false)
        guard !plan.pairs.isEmpty else {
            Toast.show(verbatim: noFreeText, in: Toast.controlCenterWindow, isError: true)
            return 0
        }
        if let shown, !Set(plan.otherCountry).isSubset(of: shown.otherCountry) || !Set(plan.otherProject).isSubset(of: shown.otherProject) {
            let again = Toast.Action(fixTitle(plan, count: ids.count)) { takeFree(ids, model: model, shown: plan) }
            Toast.show(verbatim: String(localized: "Свободные прокси изменились — прокси не заменён. Проверьте новые условия на кнопке."),
                       in: Toast.controlCenterWindow, action: again, isError: true)
            return 0
        }
        let n = model.applyProxyPlan(plan)
        if let text = afterText(plan) { Toast.show(verbatim: text, in: Toast.controlCenterWindow, isError: true) }
        return n
    }
}

extension ProxyShare {
    /// Что сказать после «Взять свободный»: кому не хватило, у кого сменилась страна или проект. nil — всё как просили.
    static func afterText(_ plan: ProxyReplacement.Plan) -> String? {
        var parts: [String] = []
        if !plan.short.isEmpty {
            parts.append(String(localized: "Свободных рабочих прокси хватило не всем: общий остался у профилей: \(plan.short.count)"))
        }
        if !plan.otherCountry.isEmpty {
            parts.append(String(localized: "Прокси другой страны получили профили: \(plan.otherCountry.count) — той же страны свободных не было"))
        }
        if !plan.otherProject.isEmpty {
            parts.append(String(localized: "Прокси с другой пометкой «Проект» получили профили: \(plan.otherProject.count)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }
}

/// Строка под выбором прокси (карточка профиля, полная форма и лист «Новый профиль»): «Прокси уже стоит в профиле
/// «X» — общий адрес может связать аккаунты» и рядом «Взять свободный». Пока прокси свой — строки нет.
struct ProxyShareLine: View {
    /// Профиль, которому выбирают прокси; nil — профиль ещё не создан.
    let profileID: UUID?
    @Binding var selection: UUID?
    @ObservedObject private var proxies = ProxiesWindow.model

    var body: some View {
        let _ = proxies.tick
        if let w = ProxyShare.warning(proxyID: selection, assigningTo: profileID.map { [$0] } ?? []) {
            let free = ProxyShare.freeChoice(insteadOf: selection)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                Text(verbatim: w.text).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(free?.title ?? ProxyShare.takeFreeTitle) { if let free { selection = free.proxy.id } }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(free == nil)
                    .help(free?.help ?? ProxyShare.noFreeText)
            }
            .accessibilityElement(children: .contain)
        }
    }
}
