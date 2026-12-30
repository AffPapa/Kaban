// Вид страницы панели сайтов: «как на телефоне» или «как на компьютере» (KK27).
//
// Колонка панели узкая (360–640 точек), поэтому страница по умолчанию показывается как на телефоне.
// - Telegram: устройство не подменяется. Его веб-версия выбирает вид по ширине окна страницы: до 600 точек — одна
//   колонка, как в телефоне; шире — список и чат рядом. «Как на телефоне» держит страницу не шире 600 точек
//   (ширина колонки и нижний предел масштаба); хранилище, вход и строка браузера — как были.
// - Общий сайт: строка браузера телефона (заголовок запроса и `navigator.userAgent`) и скрипт, который согласует с ней
//   `navigator.platform`, число касаний и размеры экрана. Ширина страницы — ширина колонки: WebKit на Mac
//   `meta viewport` не читает, область просмотра равна ширине самой страницы.
// - Страница «только этого профиля»: по умолчанию устройство профиля; телефон — только руками и с предупреждением.
import AppKit
import SwiftUI
import WebKit

@MainActor
enum SidePageLook {
    /// Выбор «новые страницы открывать как на компьютере». Ключа нет — как на телефоне.
    static let newPagesKey = "sidePanel.newPagesDesktop"
    /// Страницы профилей, которым человек сам включил вид для телефона (номера записей).
    static let profilePhoneKey = "sidePanel.profilePhone"

    /// Шире этого веб-версия Telegram ставит список и чат рядом (правило её вёрстки `max-width: 600px`).
    static let telegramPhoneWidth = 600.0
    /// Мельче этого масштаба у Telegram «как на телефоне» нет: самая узкая колонка (360) стала бы шире 600 точек страницы.
    static let telegramZoomFloor = 0.67

    /// Вид новых общих страниц: true — как на телефоне.
    static var newPagesPhone: Bool {
        get { !UserDefaults.standard.bool(forKey: newPagesKey) }
        set { if newValue { UserDefaults.standard.removeObject(forKey: newPagesKey) } else { UserDefaults.standard.set(true, forKey: newPagesKey) } }
    }

    /// Наибольшая ширина колонки со страницей: Telegram «как на телефоне» не шире 600 точек самой страницы.
    static func maxWidth(_ c: WorkChat, zoom: Double) -> Double {
        guard c.isTelegram, c.mobile else { return WorkChat.maxWidth }
        return min(WorkChat.maxWidth, max(WorkChat.minWidth, (telegramPhoneWidth * zoom).rounded(.down)))
    }

    /// Скрипт «вида для телефона»: согласует с телефонной строкой браузера то, что страница читает о устройстве.
    /// Работает, только пока строка браузера страницы — телефона: во вкладке, которая получила скрипты страницы по
    /// наследству (окно, открытое сайтом), он ничего не меняет. Событий касания на Mac нет, и скрипт их не выдумывает:
    /// нажатия мыши приходят сайту как обычно.
    static let deviceScript = """
    (function () {
      'use strict';
      try { if (!/\\biPhone\\b/.test(navigator.userAgent)) return; } catch (e) { return; }
      var def = function (o, k, v) { try { Object.defineProperty(o, k, { get: function () { return v(); }, configurable: true, enumerable: true }); } catch (e) {} };
      var num = function (n) { return function () { return n; }; };
      def(Navigator.prototype, 'platform', function () { return 'iPhone'; });
      def(Navigator.prototype, 'maxTouchPoints', num(5));
      var W = 414, H = 896;
      [['width', W], ['availWidth', W], ['height', H], ['availHeight', H], ['availLeft', 0], ['availTop', 0]].forEach(function (p) {
        try { delete screen[p[0]]; } catch (e) {}
        def(Screen.prototype, p[0], num(p[1]));
      });
      def(window, 'outerWidth', function () { return window.innerWidth; });
      def(window, 'outerHeight', function () { return window.innerHeight; });
      ['screenX', 'screenY', 'screenLeft', 'screenTop'].forEach(function (k) { def(window, k, num(0)); });
      if (!('orientation' in window)) def(window, 'orientation', num(0));
    })();
    """

    // MARK: Слова

    static var phone: String { String(localized: "Как на телефоне") }
    static var desktop: String { String(localized: "Как на компьютере") }
    static func title(phone on: Bool) -> String { on ? String(localized: "Вид: как на телефоне") : String(localized: "Вид: как на компьютере") }
    static var telegramNote: String { String(localized: "Telegram на телефоне — одна колонка; на компьютере список и чат рядом, если колонка шире 600 точек") }
    static var siteNote: String { String(localized: "На телефоне сайт получает строку браузера и экран телефона; страница откроется заново, вход останется") }
    static var asProfile: String { String(localized: "Как в профиле") }
    static var newPages: String { String(localized: "Новые страницы открывать") }
    /// Честная строка у страницы профиля: подмена на телефон расходится с устройством профиля. Окно входа, которое
    /// открывает сайт (вход через другую службу), — вкладка профиля с устройством профиля, а не телефона: решено
    /// 27.12.2026 оставить так и сказать об этом, а не подменять и там (в окне входа службе нужен тот же отпечаток, что у профиля).
    static var ownWarning: String { String(localized: "Сайт увидит телефон, а не устройство профиля — как второе устройство того же аккаунта. Окно входа откроется с устройством профиля") }
    static var ownMark: String { String(localized: "Вид для телефона — не устройство профиля") }
    static var pendingTitle: String { String(localized: "Теперь страницы открываются как на телефоне") }
    static var keepOld: String { String(localized: "Оставить прежний вид") }
    static var accept: String { String(localized: "Принять") }
    static var busy: String { String(localized: "Сначала закончите звонок или видео") }
}

// MARK: - Общие страницы

extension WorkChatsModel {
    /// Вид страницы: как на телефоне или как на компьютере. Telegram перестраивается на месте (меняется только
    /// наибольшая ширина колонки и масштаб): вход, черновик и прокрутка целы. Сайт открывается заново — строка
    /// браузера ставится до первой загрузки; хранилище и вход прежние. Звонок или видео на весь экран — отказ.
    func setMobile(_ id: UUID, _ on: Bool) {
        guard let c = store.chat(id), c.mobile != on || c.viewPending else { return }
        if c.mobile == on { store.update(id) { $0.viewPending = false }; revision += 1; return }   // выбор совпал с нынешним видом — только запомнить
        if !c.isTelegram, let t = tab(id), isCaptive(t) { Toast.show(verbatim: SidePageLook.busy, in: window(of: id)); return }
        if c.isTelegram {
            store.update(id) { $0.mobile = on; $0.viewPending = false }
            revision += 1
            if let t = tab(id) { applyZoom(t) }
            return
        }
        // Сайт откроется заново: набранный и не отправленный текст пропал бы — сначала вопрос. Отказ — вид прежний.
        SidePageReload.ifAgreed(tab(id), near: window(of: id)) { _ in
            guard self.store.update(id, { $0.mobile = on; $0.viewPending = false }) else { return }
            if self.tab(id) != nil { self.shut(id); self.reopen() } else { self.revision += 1 }
        }
    }

    /// Ответ на строку «Теперь страницы открываются как на телефоне» у страницы, добавленной до обновления:
    /// «Принять» — вид телефона (страница откроется заново, вход остаётся), «Оставить прежний вид» — компьютер, как было.
    func settleView(_ id: UUID, phone: Bool) {
        guard store.chat(id)?.viewPending == true else { return }
        setMobile(id, phone)
    }
}

// MARK: - Страницы профиля

extension ProfileSidePages {
    /// Вид для телефона у страницы профиля: только если человек включил его сам.
    func isPhone(_ id: UUID) -> Bool { (UserDefaults.standard.stringArray(forKey: SidePageLook.profilePhoneKey) ?? []).contains(id.uuidString) }

    /// Включить или выключить вид для телефона. Страница открывается заново (вход — в куках профиля, он остаётся);
    /// вкладки профиля не меняются: строка браузера и скрипт ставятся только этой странице. false — мешает звонок.
    @discardableResult
    func setPhone(_ id: UUID, _ on: Bool) -> Bool {
        guard panel(id) != nil, isPhone(id) != on else { return true }
        if let t = tab(id), isCaptive(t) { Toast.show(verbatim: SidePageLook.busy, in: window(of: id)?.window); return false }
        // Страница откроется заново: набранный и не отправленный текст пропал бы — сначала вопрос. Отказ — вид прежний.
        // false — ответа ещё нет (вопрос задан) или человек отказался; предупреждение о телефоне тогда покажем сами.
        return SidePageReload.ifAgreed(tab(id), near: window(of: id)?.window) { asked in
            guard self.panel(id) != nil, self.isPhone(id) != on else { return }
            self.notePhone(id, on)
            let shown = self.isOnScreen(id)
            self.shut(id)
            if shown { self.prepare(id) }
            if asked, on { Toast.show(verbatim: SidePageLook.ownWarning, in: self.window(of: id)?.window) }
        }
    }

    /// Запомнить вид страницы профиля, не трогая саму страницу (новая страница, уборка записи).
    func notePhone(_ id: UUID, _ on: Bool) {
        var ids = (UserDefaults.standard.stringArray(forKey: SidePageLook.profilePhoneKey) ?? []).filter { $0 != id.uuidString }
        if on { ids.append(id.uuidString) }
        if ids.isEmpty { UserDefaults.standard.removeObject(forKey: SidePageLook.profilePhoneKey) } else { UserDefaults.standard.set(ids, forKey: SidePageLook.profilePhoneKey) }
    }

    /// Контекст страницы профиля: тот же, что у вкладки окна; с видом для телефона — ещё строка браузера и скрипт
    /// устройства, и только у этой страницы (контекст — значение, вкладкам профиля он не достаётся).
    func look(_ ctx: TabContext, for id: UUID) -> TabContext {
        guard isPhone(id), !ctx.isUnavailable else { return ctx }
        var c = ctx
        c.userAgent = SidePageSite.phoneUserAgent
        c.deviceScript = SidePageLook.deviceScript
        return c
    }
}

// MARK: - Пункты меню

extension SidePageSiteMenu {
    /// «Вид: как на телефоне ▸» — выбор для этой страницы и для новых страниц. Что выбрано, видно в самом названии.
    static func lookItem(for c: WorkChat) -> NSMenuItem {
        let model = WorkChatsModel.shared, id = c.id, m = NSMenu()
        m.autoenablesItems = false
        func pick(_ key: String, _ title: String, on: Bool, _ action: @escaping @MainActor () -> Void) {
            let it = ClosureMenuItem(plain: title, action: action)
            it.identifier = NSUserInterfaceItemIdentifier(key)
            it.state = on ? .on : .off
            m.addItem(it)
        }
        pick("side.view.phone", SidePageLook.phone, on: c.mobile) { model.setMobile(id, true) }
        pick("side.view.desktop", SidePageLook.desktop, on: !c.mobile) { model.setMobile(id, false) }
        m.addItem(SidePanelStrip.note(c.isTelegram ? SidePageLook.telegramNote : SidePageLook.siteNote, key: "side.view.note"))
        m.addItem(.separator())
        m.addItem(SidePanelStrip.note(SidePageLook.newPages, key: "side.new"))
        pick("side.new.phone", SidePageLook.phone, on: SidePageLook.newPagesPhone) { SidePageLook.newPagesPhone = true }
        pick("side.new.desktop", SidePageLook.desktop, on: !SidePageLook.newPagesPhone) { SidePageLook.newPagesPhone = false }
        let it = NSMenuItem.parent(SidePageLook.title(phone: c.mobile), m, symbol: c.mobile ? "iphone" : "desktopcomputer")
        it.identifier = NSUserInterfaceItemIdentifier("side.view")
        return it
    }

    /// Пункты страницы профиля: «Вид для телефона» (галочка) и строка-предупреждение под ним.
    static func ownItems(for id: UUID) -> [NSMenuItem] {
        let pages = ProfileSidePages.shared, on = pages.isPhone(id)
        let it = ClosureMenuItem(title: "Вид для телефона") {
            if pages.setPhone(id, !on), !on { Toast.show(verbatim: SidePageLook.ownWarning, in: pages.window(of: id)?.window) }
        }
        it.identifier = NSUserInterfaceItemIdentifier("side.view")
        it.state = on ? .on : .off
        it.image = .symbol("iphone")
        return [it, SidePanelStrip.note(SidePageLook.ownWarning, key: "side.view.note")]
    }
}

// MARK: - Строка листа «Новая страница панели»

/// «Вид: как на телефоне / как на компьютере». Пока человек не выбрал: общая страница — по общему выбору для новых
/// страниц, страница профиля — устройство профиля. У страницы профиля телефон — с предупреждением под строкой.
struct SidePageLookRow: View {
    @Binding var phone: Bool?
    let own: Bool

    private var shown: Bool { phone ?? (own ? false : SidePageLook.newPagesPhone) }

    var body: some View {
        Picker("Вид", selection: Binding(get: { shown }, set: { phone = $0 })) {
            Text(verbatim: SidePageLook.phone).tag(true)
            Text(verbatim: own ? SidePageLook.asProfile : SidePageLook.desktop).tag(false)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("side.add.view")
        if own, shown {
            Label { Text(verbatim: SidePageLook.ownWarning).summaryLineText() } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(.callout).foregroundStyle(.orange)
        }
    }
}

/// Отметка в шапке колонки у страницы профиля с видом для телефона: сайт видит не устройство профиля.
struct SidePagePhoneMark: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "iphone").foregroundStyle(.orange).accessibilityHidden(true)
            Text(verbatim: SidePageLook.ownMark).lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(SidePageLook.ownWarning)
    }
}

/// Одна строка в шапке колонки у страницы, добавленной до обновления: вид сам не меняется, пока человек не ответит.
struct SidePageViewNotice: View {
    @ObservedObject var model: WorkChatsModel
    let id: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(verbatim: SidePageLook.pendingTitle).summaryLineText() } icon: { Image(systemName: "iphone") }
            HStack(spacing: 14) {
                Button(SidePageLook.keepOld) { model.settleView(id, phone: false) }.buttonStyle(.hitLink)
                Button(SidePageLook.accept) { model.settleView(id, phone: true) }.buttonStyle(.hitLink)
            }
        }
        .font(.callout).padding(.horizontal, 12).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
        .accessibilityIdentifier("side.view.pending")
    }
}
