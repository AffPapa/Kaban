import AppKit
import SwiftUI

// Что человек видит от экономии трафика (`TrafficSaver`): выключатель в карточке профиля и в шаблоне, выключатель
// прогрева в настройках, значок-лист в адресной строке окна профиля с меню «Показать картинки на этой странице».

/// Слова экономии трафика — одни и те же в карточке, шаблоне и меню значка.
enum TrafficSaverWords {
    static var toggle: String { String(localized: "Не загружать картинки и видео") }
    static var hint: String {
        String(localized: "Экономит платный трафик прокси: картинки и видеофайлы не скачиваются, видео не запускается само. Сайты видят, что картинки не загружались. Показать картинки на странице — значок листа в адресной строке.")
    }
    static var warmToggle: String { String(localized: "Прогревать без картинок и видео") }
    /// Подпись говорит о цене прямо: сайт видит, что картинки не загружались.
    static var warmHint: String {
        String(localized: "Экономит платный трафик прокси, но сайты увидят, что картинки не загружались: так ведёт себя автомат, а не человек. Для площадок, которые строго следят за поведением, не включайте.")
    }
    /// Правило экономии не собралось: экономии нет, хотя выключатель включён.
    static var broken: String {
        String(localized: "Экономия трафика сейчас не работает: правило не собралось. Картинки и видео загружаются как обычно. Перезапустите Kaban.")
    }
}

// MARK: - Карточка профиля

/// Выключатель «Не загружать картинки и видео» в карточке профиля (вкладка «Защита», рядом с прокси).
/// Пишется сразу, мимо «Сохранить»: настройка лежит не в записи профиля. У ещё не созданного профиля строки нет —
/// новым профилям её ставит шаблон.
struct TrafficSaverToggle: View {
    let profileID: UUID
    @StateObject private var tick = NoticeTick(.kabanTrafficSaverChanged)

    var body: some View {
        let _ = tick.value
        // «Показываться ли» решается при отрисовке, а не в `.onAppear`: пустая строка в форме не создаётся,
        // и её `.onAppear` не срабатывает — выключатель не появлялся никогда (см. `NoticeTick`).
        if BrowserApp.shared.profiles.profile(profileID) != nil {
            let on = TrafficSaver.shared.isOn(profileID)
            Toggle(isOn: Binding(get: { TrafficSaver.shared.isOn(profileID) }, set: { TrafficSaver.shared.setOn(profileID, $0) })) {
                Text(TrafficSaverWords.toggle)
                Text(TrafficSaverWords.hint)
                if on, TrafficSaver.shared.isBroken { Text(TrafficSaverWords.broken).foregroundStyle(.orange) }
            }
        }
    }
}

// MARK: - Настройки: прогрев

/// Выключатель «Прогревать без картинок и видео» (по умолчанию выключен) — в настройках рядом с «Прогревать новые профили».
struct WarmTrafficToggle: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        Toggle(isOn: live.binding({ TrafficSaver.shared.warmEnabled }, { TrafficSaver.shared.warmEnabled = $0 })) {
            Text(TrafficSaverWords.warmToggle)
            Text(TrafficSaverWords.warmHint).settingNote()
        }
    }
}

// MARK: - Значок в адресной строке

extension TrafficSaver {
    /// Значок экономии в адресной строке (чистая логика — проверяется тестами).
    struct Badge: Equatable {
        /// true — картинки и видео на этой странице не грузятся; false — показаны (исключение для страницы или сайта).
        var saving: Bool
        var symbol: String
        var label: String
        var tip: String
    }

    /// Значок для вкладки. nil — экономия у профиля выключена или во вкладке не сайт (стартовая, kaban://, ошибка).
    func badge(for tab: BrowserTab) -> Badge? {
        guard isOn(tab.ref), !tab.isStartPage, tab.errorPage.token == nil,
              ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") else { return nil }
        if blocks(tab, host: tab.host), isBroken {
            // Правило не собралось: значок не должен говорить «включена», когда картинки грузятся.
            return Badge(saving: false, symbol: "exclamationmark.triangle", label: String(localized: "Экономия трафика не работает"),
                         tip: TrafficSaverWords.broken)
        }
        if blocks(tab, host: tab.host) {
            return Badge(saving: true, symbol: "leaf.fill", label: String(localized: "Экономия трафика включена"),
                         tip: String(localized: "Экономия трафика: картинки и видео не загружаются.\nЩёлкните, чтобы показать их на этой странице."))
        }
        return Badge(saving: false, symbol: "leaf", label: String(localized: "Экономия трафика: на этой странице картинки показаны"),
                     tip: String(localized: "Экономия трафика включена, но на этой странице картинки и видео показаны.\nЩёлкните, чтобы изменить."))
    }

    /// Меню значка: показать на странице, всегда показывать на сайте, выключить в профиле.
    func menu(for tab: BrowserTab) -> NSMenu {
        let m = NSMenu()
        let host = SiteSettingsStore.normalizedHost(tab.host)
        // Заголовок — по тому, что на странице на самом деле (как значок): при исключении картинки показаны.
        m.addItem(.header(blocks(tab, host: tab.host) ? String(localized: "Экономия трафика: картинки и видео не загружаются")
                                 : String(localized: "Экономия трафика: на этой странице картинки показаны")))
        let once = isShownOnce(tab, host: tab.host)
        // Сайт в «Всегда показывать» — исключение для страницы ничего не решает: «Снова не загружать» оставило бы
        // картинки включёнными. Пункта нет, выключается показ галочкой сайта ниже.
        if host.isEmpty || !showsAlways(tab.ref, host: host) { m.addItem(ClosureMenuItem(plain: once ? String(localized: "Снова не загружать на этой странице")
                                              : String(localized: "Показать картинки и видео на этой странице")) { [weak tab] in
            guard let tab else { return }
            TrafficSaver.shared.setShownOnce(tab, !once)
            TrafficSaver.shared.reload(tab)
        }) }
        if !host.isEmpty {
            let always = showsAlways(tab.ref, host: host)
            let item = ClosureMenuItem(plain: String(localized: "Всегда показывать на \(host)")) { [weak tab] in
                guard let tab else { return }
                TrafficSaver.shared.setShowsAlways(tab.ref, host: host, !always)
                TrafficSaver.shared.reapply(tab.ref)
                TrafficSaver.shared.reload(tab)
            }
            item.state = always ? .on : .off
            m.addItem(item)
        }
        if let pid = tab.ref.profileID {
            m.addItem(.separator())
            m.addItem(ClosureMenuItem(plain: String(localized: "Выключить экономию трафика в этом профиле")) { [weak tab] in
                TrafficSaver.shared.setOn(pid, false)
                if let tab { TrafficSaver.shared.reload(tab) }
            })
        }
        return m
    }

    /// Перезагрузить страницу с новым решением о картинках.
    func reload(_ tab: BrowserTab) {
        tab.resetBlockerState()
        tab.applyBlocker(host: tab.host)
        UnsentTextGuard.reload(tab)   // с набранным текстом — сначала вопрос
    }
}

/// Кнопка-значок экономии трафика в адресной строке: сама показывает своё меню.
final class TrafficBadgeButton: HitAreaButton {
    weak var bar: AddressBar?

    @objc func clicked() {
        guard let tab = bar?.controller?.selectedTab else { return }
        let menu = TrafficSaver.shared.menu(for: tab)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.minY - AddressBarStyle.menuDrop), in: self)
    }
}

extension AddressBar {
    /// Значок экономии (создаётся при первой надобности; у профилей без экономии его нет вовсе).
    var trafficButton: TrafficBadgeButton? { trailingIcons.arrangedSubviews.compactMap { $0 as? TrafficBadgeButton }.first }

    /// Виден ли значок экономии (для проверок).
    var trafficBadgeVisible: Bool { trafficButton.map { !$0.isHidden } ?? false }

    func refreshTraffic(for tab: BrowserTab) {
        guard let badge = TrafficSaver.shared.badge(for: tab) else {
            if let b = trafficButton, !b.isHidden { b.isHidden = true }
            return
        }
        let b = trafficButton ?? makeTrafficButton()
        b.image = .symbol(badge.symbol, badge.label, AddressBarStyle.shieldSymbol)
        b.contentTintColor = badge.saving ? .systemGreen : (badge.symbol == "exclamationmark.triangle" ? .systemOrange : AddressBarStyle.iconTint)
        b.toolTip = badge.tip
        b.setAccessibilityLabel(badge.label)
        if b.isHidden { b.isHidden = false }
    }

    private func makeTrafficButton() -> TrafficBadgeButton {
        let b = TrafficBadgeButton()
        b.bar = self
        Self.dressTrailing(b, b, #selector(TrafficBadgeButton.clicked))
        trailingIcons.insertArrangedSubview(b, at: 0)
        return b
    }
}
