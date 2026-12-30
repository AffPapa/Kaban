// Предложить сохранить пароль и подставить его на страницу (⌘\, Touch ID).
import AppKit
import WebKit

@MainActor
enum PasswordPrompt {
    /// Для тестов: вместо полоски — сразу ответ. Только в отладочной сборке (в сборке для людей имени нет совсем).
    #if DEBUG
    nonisolated(unsafe) static var autoAnswer: Bool?
    #endif
    static var lastOffer: (host: String, username: String)?
    /// Сколько секунд полоска ждёт ответа и уходит сама («Не сейчас»).
    static let barLifetime: TimeInterval = 30

    static func barKey(_ tab: BrowserTab) -> String { "password.\(tab.id.uuidString)" }

    /// Предложить сохранить пароль: полоска под адресной строкой своей вкладки, страница работает дальше.
    /// «Никогда для этого сайта» — больше не предлагать на этом сайте в этом профиле.
    static func offerSave(profileID: UUID, host: String, username: String, password: String, tab: BrowserTab,
                          place: LoginPlace? = nil) {
        let store = BrowserApp.shared.passwords
        if store.isNeverSave(profileID, host: host) { return }
        lastOffer = (host, username)
        #if DEBUG
        if let a = autoAnswer { if a { _ = store.saveChecked(profileID, host: host, username: username, password: password, place: place) }; return }
        #endif
        guard let wc = tab.owner as? BrowserWindowController else { return }
        let site = PasswordStore.normalize(host)
        let who = username.isEmpty ? String(localized: "без имени пользователя") : username
        let bar = InfoBarView(key: barKey(tab), symbol: "key.fill", tint: .controlAccentColor,
                              text: String(localized: "Сохранить пароль для \(site)?"), detail: who, actions: [
            InfoBarAction(title: String(localized: "Сохранить"), primary: true) { [weak wc, weak tab] in
                // «Сохранён» — только если пароль точно лежит в Связке ключей.
                // Вместе с местом входа: место не записалось — пароль прежней службы на этом имени не подменяется.
                let saved = BrowserApp.shared.passwords.saveChecked(profileID, host: host, username: username, password: password, place: place) != nil
                if let tab, wc?.selectedTab === tab { wc?.addressBar.refreshKey(for: tab) }
                if saved {
                    Toast.show("Пароль сохранён в Связке ключей", in: wc?.window)
                } else {
                    Toast.show("Пароль не сохранён: Связка ключей не приняла запись", in: wc?.window, isError: true)
                }
            },
            InfoBarAction(title: String(localized: "Не сейчас")) {},
            InfoBarAction(title: String(localized: "Никогда для этого сайта")) {
                BrowserApp.shared.passwords.setNeverSave(profileID, host: host, true)
            },
        ], tab: tab)
        bar.toolTip = String(localized: "Пароль хранится в Связке ключей только для профиля «\(ProfileNameMask.name(.persistent(profileID)))».")
        wc.showInfoBar(bar, expireAfter: barLifetime)
    }
}

@MainActor
enum PasswordFill {
    /// Местные адреса, где пароль и код входа вставляются и без https.
    static let localHosts = ["127.0.0.1", "localhost", "::1"]

    /// Местный адрес этого Mac: список выше и любое имя под «localhost» (оно всегда ведёт на этот же Mac).
    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        return localHosts.contains(h) || h.hasSuffix(".localhost")
    }

    /// Имя страницы для сверки внутри сценария страницы (`location.hostname`). Адреса не из латиницы и IPv6
    /// страница пишет иначе — для них сверки нет (пустая строка).
    static func scriptHost(_ host: String) -> String {
        let h = host.lowercased()
        return h.allSatisfy(\.isASCII) && !h.contains(":") ? h : ""
    }

    /// Вид соединения и порт страницы, как их пишет сама страница (`location.protocol` — «https:», `location.port` —
    /// «» у порта по умолчанию). Сценарий подстановки сверяет их вместе с именем: между последней проверкой программы
    /// и выполнением сценария вкладка могла уйти на тот же адрес по http или на другой порт — другой службе на том же
    /// имени пароль не достанется (находка 22 судьи, отчёт 29).
    static func scriptPlace(_ url: URL?) -> (scheme: String, port: String) {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return ("", "") }
        let usual = scheme == "https" ? 443 : 80
        let port = url.port.flatMap { $0 == usual ? nil : String($0) } ?? ""
        return (scheme + ":", port)
    }

    /// Вход сохранён для другого адреса того же сайта (поддомен или наоборот): спросить человека во вкладке, назвав
    /// оба адреса. Без ответа «Подставить» ничего не вставляется.
    static func confirmOtherAddress(_ l: LoginItem, page: String, tab: BrowserTab) async -> Bool {
        let other = BrowserApp.shared.passwords.otherPlace(l, page: tab.url)   // адрес тот же, порт или вид соединения другой
        let a = await tab.ask(otherAddressQuestion(saved: other?.saved ?? l.host, page: other?.page ?? PasswordStore.normalize(page)))
        return !a.cancelled && a.button == 0
    }

    static func otherAddressQuestion(saved: String, page: String) -> TabQuestion {
        TabQuestion(title: String(localized: "Подставить вход от другого адреса?"),
                    message: String(localized: "Вход сохранён для «\(saved)», а открыта страница «\(page)». Подставляйте, только если это один и тот же сайт."),
                    buttons: [String(localized: "Подставить"), String(localized: "Отмена")], cancelIndex: 1, defaultIndex: nil)
    }

    /// Заполнить форму входа на странице логином профиля (после Touch ID). Возвращает true, если заполнено.
    /// На шаге «введите код» (поля пароля нет, поле кода есть) то же действие вставляет код двухэтапного входа;
    /// после подстановки пароля код вставится сам, когда на этом же сайте появится поле кода (`OneTimeCodeFill`).
    @discardableResult
    static func fill(tab: BrowserTab, login: LoginItem? = nil, window: NSWindow?) async -> Bool {
        guard case .persistent(let pid) = tab.ref, let host = tab.url?.host else { return false }
        // Страница ошибки, kaban:// и пустое окно, в которое пишет чужой сайт, — не сайт из адресной строки.
        guard tab.canUsePasswords else {
            if let w = window { Toast.show("На этой странице пароль не заполняется", in: w) }
            return false
        }
        let store = BrowserApp.shared.passwords
        let found = store.find(pid, host: host)
        var chosen = login
        if chosen == nil {
            if found.count == 1 { chosen = found[0] }
            else if found.count > 1 {
                // Выбор должен сделать человек в окне этой вкладки.
                if let window, let wc = tab.owner as? BrowserWindowController, window === wc.window {
                    wc.addressBar.showLoginsMenu(found, for: tab)
                }
                return false
            }
        }
        guard let l = chosen else {
            // Своих входов у этого адреса нет, но есть входы другого адреса того же сайта: показываем меню, где адрес
            // каждой записи написан, — выбрать должен человек.
            if found.isEmpty, let window, !store.findRelated(pid, host: host).isEmpty,
               let wc = tab.owner as? BrowserWindowController, window === wc.window {
                wc.addressBar.showLoginsMenu([], for: tab)
                return false
            }
            if found.isEmpty, let w = window { Toast.show("Для \(PasswordStore.normalize(host)) нет сохранённых паролей", in: w) }
            return false
        }
        // Запись должна быть этого профиля и этого сайта. «Другой адрес того же сайта» — только после вопроса человеку.
        guard l.profileID == pid, let kind = SiteMatch.of(page: host, login: l.host) else { return false }
        if tab.url?.scheme == "http", !isLocal(host) {
            if let w = window { Toast.show("Страница без защиты (http) — пароль не вставлен", in: w) }
            return false
        }
        // Другой адрес того же сайта, другой порт или http вместо https — это может быть другая служба: сначала вопрос.
        let start = LoginPlace(tab.url), asks = kind == .related || store.otherPlace(l, page: tab.url) != nil
        // Метка документа (приём из Kaban Desk): после вопроса и Touch ID подставляем только в тот же документ.
        // Страницу перезагрузили или она сменилась под тем же адресом — нужна новая команда человека.
        let mark = UUID().uuidString
        _ = try? await tab.webView.callAsyncJavaScript("window.__kabanFillMark=m; return true", arguments: ["m": mark], in: nil, contentWorld: .defaultClient)
        if asks { guard await confirmOtherAddress(l, page: host, tab: tab) else { return false } }
        guard await PasswordStore.authenticate(String(localized: "заполнить пароль для \(l.host)")), let pwd = store.password(l) else { return false }
        let probe = await OneTimeCodeFill.probe(tab)
        // Пока ждали вопроса и Touch ID, страница могла уйти на другой адрес: подставляем только туда, где начали.
        // Пока ждали, Kaban заперли: запертая программа ничего на страницу не вставляет.
        guard !KabanLock.shared.isLocked else { return false }
        guard tab.canUsePasswords, let now = tab.url?.host, PasswordStore.normalize(now) == PasswordStore.normalize(host),
              LoginPlace(tab.url) == start, store.item(l.id)?.host == l.host else { return false }
        if tab.url?.scheme == "http", !isLocal(now) { return false }   // за время вопроса страница ушла на http
        let place = scriptPlace(tab.url)
        if probe.codeField, !probe.passwordField {
            // Шаг «введите код»: имя пользователя в поле кода не пишем — вставляем код входа этой записи.
            return await OneTimeCodeFill.fill(tab: tab, login: l, window: window, authenticated: true, confirmedHost: asks ? host : nil)
        }
        var args: [String: Any] = ["u": l.username, "p": pwd, "h": scriptHost(now), "s": place.scheme, "pt": place.port, "m": mark, "ah": ""]
        var answer = try? await tab.webView.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .defaultClient)
        if let target = foreignTarget(answer) {
            // Форма входа отправляет данные на другой адрес. Свой поддомен того же сайта — как обычно; иначе вопрос.
            if !isSameSite(target, page: now) {
                let a = await tab.ask(foreignFormQuestion(page: PasswordStore.normalize(now), target: target))
                guard !a.cancelled, a.button == 0 else { return false }
                guard !KabanLock.shared.isLocked, tab.canUsePasswords, let again = tab.url?.host,
                      PasswordStore.normalize(again) == PasswordStore.normalize(host), LoginPlace(tab.url) == start,
                      store.item(l.id)?.host == l.host else { return false }
            }
            args["ah"] = target
            answer = try? await tab.webView.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: .defaultClient)
        }
        if answer as? String == "stale" {
            if let w = window { Toast.show("Страница обновилась — нажмите ещё раз", in: w) }
            return false
        }
        let ok = answer as? Bool ?? false
        if ok {
            store.markUsed(l)
            // Выбран этот вход — ожидание кода от прежнего (другой аккаунт того же сайта) снимается в любом случае.
            OneTimeCodeFill.disarm(tab)
            // Код входа сам вписывается только на сайте записи; на другом адресе — отдельным действием человека.
            if !asks { OneTimeCodeFill.arm(tab: tab, login: l) }
        }
        return ok
    }

    /// Ответ сценария «форма отправляет данные на другой адрес»: сам адрес (имя с портом, «http://» впереди — если
    /// защищённая страница отправляет форму без защиты). nil — ответ другой.
    static func foreignTarget(_ answer: Any?) -> String? {
        guard let s = answer as? String, s.hasPrefix("foreign:") else { return nil }
        let t = String(s.dropFirst("foreign:".count))
        return t.isEmpty ? nil : t
    }

    /// Адрес отправки формы — тот же сайт, что и страница (поддомен своего сайта, как `accounts.` у входа): без вопроса.
    /// Другой порт и отправка без защиты своими не считаются.
    static func isSameSite(_ target: String, page: String) -> Bool {
        guard !target.contains(":"), !target.contains("/") else { return false }
        return SiteMatch.of(page: page, login: target) != nil
    }

    static func foreignFormQuestion(page: String, target: String) -> TabQuestion {
        TabQuestion(title: String(localized: "Форма отправит пароль на другой адрес"),
                    message: String(localized: "Страница «\(page)» отправляет форму входа на «\(target)». Подставляйте пароль, только если доверяете этому адресу."),
                    buttons: [String(localized: "Подставить"), String(localized: "Отмена")], cancelIndex: 1, defaultIndex: nil)
    }

    /// `m` — метка документа, поставленная до вопроса и Touch ID: в другом документе ответ «stale», ничего не вставлено.
    /// `ah` — адрес отправки формы, который уже разрешён; форма с другим чужим адресом отправки (у самой формы или у её
    /// кнопки, `formaction`) не заполняется, ответ — «foreign:адрес».
    /// `h` — имя страницы, для которой подстановка разрешена: страница с другим именем пароль не получит.
    /// `s` и `pt` — её вид соединения и порт (`scriptPlace`): та же проверка для http и другого порта.
    static let script = """
    if(h&&location.hostname.toLowerCase()!==h) return false;
    if(typeof s==='string'&&s&&(location.protocol!==s||location.port!==pt)) return false;
    const setVal=(el,v)=>{const d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');el.focus();d.set.call(el,v);
      el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));};
    const vis=(el)=>!!(el.offsetWidth||el.offsetHeight||el.getClientRects().length);
    const pw=Array.from(document.querySelectorAll('input[type=password]')).filter(vis);
    const target=pw[0];
    if(typeof m==='string'&&m&&window.__kabanFillMark!==m) return 'stale';
    if(target&&target.form){
      const okHost=(typeof ah==='string')?ah:'';
      const attr=(el,n)=>Element.prototype.getAttribute.call(el,n);
      const outs=[attr(target.form,'action')].concat(Array.from(Element.prototype.querySelectorAll.call(target.form,'[formaction]')).map(b=>attr(b,'formaction')));
      for(const a of outs){
        if(!a) continue;
        let t=null; try{t=new URL(a,document.baseURI);}catch(e){}
        if(!t||!/^https?:$/.test(t.protocol)) continue;
        const key=((location.protocol==='https:'&&t.protocol==='http:')?'http://':'')+t.host.toLowerCase();
        if(key!==location.host.toLowerCase()&&key!==okHost) return 'foreign:'+key;
      }
    }
    let user=null;
    const scope=(target&&target.form)||document;
    const cands=Array.from(scope.querySelectorAll('input')).filter(i=>/^(text|email|tel|)$/.test(i.type)&&vis(i));
    if(target){const before=cands.filter(i=>i.compareDocumentPosition(target)&Node.DOCUMENT_POSITION_FOLLOWING);user=before[before.length-1]||null;}
    else{user=cands.find(i=>/user|login|email|phone/i.test((i.name||'')+(i.id||'')+(i.autocomplete||'')))||cands[0]||null;}
    if(user&&u) setVal(user,u);
    if(target) setVal(target,p);
    return !!(target||user);
    """
}
