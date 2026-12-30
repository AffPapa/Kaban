// Панель сайтов в пульте (KK37): колонка справа от раздела пульта — ещё одно место показа общих страниц рядом с окнами
// профилей. Страницы профиля сюда не попадают (у пульта нет профиля), заметки — тоже. Полоса значков — `SidePanelStrip`
// без окна, раскладка и колонка — `PultSidePanelView.swift`.
//
// Правило «одна страница — одно место»: страница стоит в колонке окна профиля, в колонке пульта или (Telegram) в разделе
// «Telegram» пульта — только в одном. Открыли её здесь — она уходит оттуда (звонок или видео на весь экран переезд
// не переживут: страница остаётся, человеку сказано). Одно исключение: пока раздел «Telegram» показан на экране и в нём
// выбран этот аккаунт, колонка его не забирает — значок справа помечен «открыт слева» и ведёт в раздел.
import AppKit

extension WorkChatsModel {
    static let pultOpenKey = "workChats.pultOpen", pultPageKey = "workChats.pultPage"

    /// Страница стоит в колонке пульта: колонка открыта, выбрана она, и ни одно окно профиля её не держит.
    func pultHolds(_ id: UUID) -> Bool { pultOpen && pultColumn == id && place(id) == nil }

    /// Аккаунт Telegram, который раздел пульта показывает сейчас: раздел на экране, аккаунт выбран, колонка его не держит.
    func sectionHolds(_ id: UUID) -> Bool {
        store.chat(id)?.isTelegram == true && isPaneShown() && selected == id && place(id) == nil && !pultHolds(id)
    }

    /// Страница в колонке пульта (если колонка открыта и страница ещё есть).
    var pultPage: UUID? { pultOpen ? pultColumn.flatMap(store.chat)?.id : nil }

    /// Показать страницу в колонке пульта и открыть колонку. false — переезду мешает звонок или видео (у этой страницы
    /// или у той, что сейчас в колонке), страницы нет или её показывает раздел «Telegram».
    @discardableResult
    func showInPultColumn(_ id: UUID) -> Bool {
        guard store.chat(id) != nil, !sectionHolds(id) else { return false }
        let standing = pultPage
        let near = ControlCenter.window
        if let wc = place(id), isHeld(id, near: wc.window ?? near) { return false }
        if let standing, standing != id, isHeld(standing, near: near) { return false }
        if let wc = place(id) { unplace(id, from: wc) }
        if let standing, standing != id { releasePult(standing) }
        setPult(open: true, page: id)
        prepare(id)
        return true
    }

    /// Нажали значок на полосе пульта: открыть страницу в колонке; значок открытой страницы колонку закрывает.
    func togglePultPage(_ id: UUID) {
        if pultHolds(id) { closePultColumn(); return }
        if sectionHolds(id) { showSection(id); return }   // «открыт слева»: ведём в раздел
        showInPultColumn(id)
    }

    /// Человек закрывает колонку. false — в ней звонок или видео: колонка остаётся.
    @discardableResult
    func closePultColumn() -> Bool {
        guard pultOpen else { return true }
        if let id = pultPage {
            if isHeld(id, near: ControlCenter.window) { return false }
            releasePult(id)
        }
        setPult(open: false, page: pultColumn)
        return true
    }

    /// Колонку открыли без выбора страницы (кнопка, пустая колонка): последняя страница колонки, если она ещё есть и её
    /// не занял раздел, иначе пустая — человек выберет значком.
    func openPultColumn() {
        if let last = pultColumn.flatMap(store.chat)?.id, place(last) == nil, !sectionHolds(last), showInPultColumn(last) { return }
        setPult(open: true, page: nil)
    }

    /// Раздел «Telegram» забирает аккаунт из колонки пульта (вернулись в раздел, выбрали аккаунт в его списке).
    func takeFromPultColumn(_ id: UUID) {
        guard pultColumn == id else { return }
        releasePult(id)
        setPult(open: pultOpen, page: nil)
    }

    /// Страница уходит из колонки пульта: с этой минуты она не перед человеком, через полчаса уснёт.
    func releasePult(_ id: UUID) {
        if let wv = tab(id)?.webViewIfLoaded, wv.window === ControlCenter.window { wv.removeFromSuperview() }
        tab(id)?.lastActive = clock()
    }

    private func setPult(open: Bool, page: UUID?) {
        pultOpen = open
        pultColumn = page
        UserDefaults.standard.set(open, forKey: Self.pultOpenKey)
        UserDefaults.standard.set(page?.uuidString, forKey: Self.pultPageKey)
        revision += 1
    }
}

/// Полоса и колонка в пульте: показана ли полоса (отдельно от окон профилей) и общие слова.
@MainActor
enum PultSidePanel {
    /// Полоса значков у правого края пульта (Вид → «Панель сайтов» в пульте, ⌃⌘S, кнопка в строке окна).
    static var isShown: Bool {
        get { BrowserApp.shared.settings.showPultSidePanel }
        set {
            guard BrowserApp.shared.settings.showPultSidePanel != newValue else { return }
            BrowserApp.shared.settings.showPultSidePanel = newValue
            WorkChatsModel.shared.revision += 1   // раскладка пульта следит за моделью
        }
    }

    /// Показывать ли страницы пульту сейчас: полоса или колонка стоит на экране.
    static var isActive: Bool { ControlCenter.isVisible && (isShown || WorkChatsModel.shared.pultOpen) }

    /// Сколько места справа от содержимого пульта занимают полоса и колонка панели (колонка поверх содержимого не в счёт).
    /// Таблица профилей вычитает это, считая ширину карточки: всё правее таблицы иначе сошло бы за карточку.
    static var occupiedWidth: CGFloat = 0

    /// ⌃⌘S при пульте впереди: показать или спрятать полосу.
    static func toggleStrip() { isShown.toggle() }
}
