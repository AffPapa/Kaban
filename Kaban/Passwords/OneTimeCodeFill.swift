// Код двухэтапного входа: вставить на страницу или скопировать.
import AppKit
import WebKit

/// Куда копируются данные аккаунта. Код входа, запасные коды и ключ настройки — как «скрытое», только на этом Mac
/// (`putConcealed`); почта и телефон — обычной строкой. Под тестами буфер свой, общий буфер владельца не трогается.
@MainActor
enum AccountClipboard {
    static var pasteboard: NSPasteboard = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        ? NSPasteboard.withUniqueName() : .general

    static func copyHidden(_ text: String) { pasteboard.putConcealed(text) }

    static func copyPlain(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// Подстановка кода двухэтапного входа в поле на странице. Только два пути:
/// 1) по действию человека — тот же ключ в адресной строке и ⌘\, что заполняет пароль (`PasswordFill.fill`),
///    и пункт «Код входа» в меню входов;
/// 2) сам — сразу после нашей же подстановки пароля, на том же сайте, пока не истекло `armWindow`.
/// Сам сайт подстановку вызвать не может: страница о ней не знает, сценарий живёт в отдельном мире (`.defaultClient`),
/// работает только в главном кадре, поле должно быть видимым. Код считается в момент вставки и нигде не хранится.
@MainActor
enum OneTimeCodeFill {
    /// Сколько секунд после подстановки пароля ждём поле кода на том же сайте.
    static var armWindow: TimeInterval = 90
    /// Как часто смотрим, не появилось ли поле кода (страница входа часто меняется без перехода).
    static var pollInterval: TimeInterval = 0.8
    /// Сколько раз код вставлен сам после пароля (для проверок).
    private(set) static var autoFilled = 0

    private struct Armed { let token: UUID; let task: Task<Void, Never> }
    private static var armed: [UUID: Armed] = [:]

    struct Probe: Equatable {
        /// На странице есть видимое поле для кода входа.
        var codeField = false
        /// На странице есть видимое поле пароля (кроме поля кода).
        var passwordField = false
    }

    // MARK: Сценарий страницы

    /// Поиск поля кода: `autocomplete="one-time-code"`, затем распространённые имена (otp, totp, 2fa, mfa,
    /// verification code, «код подтверждения»…), затем короткие имена (code, pin, token) у числового поля на странице
    /// без поля пароля, затем шесть–восемь полей «по одной цифре». Поля карты, почты, индекса и промокода не подходят.
    /// `mode`: `probe` — только посмотреть; `fill` — вписать `c`. `onlyEmpty` — не трогать поле, где уже что-то есть.
    /// `h` — сайт, для которого код: страница с другим именем код не получит.
    static let script = #"""
    const vis=(el)=>{if(!(el.offsetWidth||el.offsetHeight||el.getClientRects().length))return false;
      const s=getComputedStyle(el);return s.visibility!=='hidden'&&s.display!=='none';};
    const usable=(el)=>vis(el)&&!el.disabled&&!el.readOnly;
    const typeOf=(el)=>(el.getAttribute('type')||'text').toLowerCase();
    const ac=(el)=>(el.getAttribute('autocomplete')||'').toLowerCase().split(/\s+/).filter(Boolean);
    const inputs=Array.from(document.querySelectorAll('input')).filter(usable);
    const textish=inputs.filter(i=>/^(text|tel|number|password)$/.test(typeOf(i)));
    const isOTC=(el)=>ac(el).includes('one-time-code');
    const foreign=(el)=>ac(el).some(t=>/^(cc-|current-password|new-password|username|email|name|given-name|family-name|postal-code|street-address|address-|country|bday|tel|url|organization)/.test(t));
    const words=(el)=>{let s=[el.name,el.id,el.getAttribute('placeholder'),el.getAttribute('aria-label'),el.getAttribute('data-testid')].filter(Boolean).join(' ');
      try{for(const l of (el.labels||[])) s+=' '+(l.textContent||'').slice(0,80);}catch(e){}
      return s;};
    const strong=/otp|one[-_ ]?time|2fa|tfa|mfa|two[-_ ]?(factor|step)|twofactor|verif\w*[-_ ]?code|auth\w*[-_ ]?code|authenticator|passcode|approvals_code|login[-_ ]?code|pin[-_ ]?code|одноразов|код подтвержд|код из прилож|код провер|проверочн\S* код|двухфактор|двухэтап/i;
    const other=/card|cvv|cvc|csc|promo|coupon|zip|postal|invite|referr|captcha|купон|промокод|индекс/i;
    const weak=/^(code|pin|token|otc|challenge|verification|answer)$/i;
    const numeric=(el)=>{const im=(el.getAttribute('inputmode')||'').toLowerCase(),t=typeOf(el),p=el.getAttribute('pattern')||'',m=el.maxLength;
      return im==='numeric'||im==='decimal'||t==='tel'||t==='number'||/\\d|0-9/.test(p)||(m>=4&&m<=10);};
    let cand=textish.filter(isOTC);
    if(!cand.length) cand=textish.filter(i=>!foreign(i)&&strong.test(words(i))&&!other.test(words(i)));
    if(!cand.length&&!inputs.some(i=>typeOf(i)==='password'))
      cand=textish.filter(i=>!foreign(i)&&weak.test(i.name||i.id||'')&&numeric(i));
    const single=(list)=>list.filter(i=>i.maxLength===1);
    let cells=null;
    if(cand.length&&cand[0].maxLength===1){
      cells=single(Array.from((cand[0].form||document).querySelectorAll('input')).filter(usable));
    }else if(!cand.length){
      const group=single(textish.filter(i=>typeOf(i)!=='password'&&!foreign(i)));
      if(group.length>=6&&group.length<=8&&numeric(group[0])) cells=group;
    }
    const mine=(i)=>cand.includes(i)||(cells||[]).includes(i);
    const password=inputs.some(i=>typeOf(i)==='password'&&!mine(i));
    const found=cells?(cells.length>=6&&cells.length<=8):cand.length>0;
    if(mode==='probe') return {code:found,password:password};
    if(!found||!c) return 0;
    if(h&&location.hostname.toLowerCase()!==h) return 0;
    if(typeof s==='string'&&s&&(location.protocol!==s||location.port!==pt)) return 0;
    const setVal=(el,v)=>{const d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');el.focus();d.set.call(el,v);
      el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));};
    if(cells){
      if(cells.length!==c.length) return 0;
      if(onlyEmpty&&cells.some(i=>i.value)) return 0;
      cells.forEach((el,k)=>setVal(el,c[k]));
      return cells.length;
    }
    const target=cand[0];
    if(onlyEmpty&&target.value) return 0;
    if(target.maxLength>0&&target.maxLength<c.length) return 0;
    setVal(target,c);
    return 1;
    """#

    /// Что есть на странице: поле кода, поле пароля. Ничего не вписывает.
    static func probe(_ tab: BrowserTab) async -> Probe {
        let r = (try? await tab.webView.callAsyncJavaScript(script, arguments: ["mode": "probe", "c": "", "onlyEmpty": false, "h": ""],
                                                           in: nil, contentWorld: .defaultClient)) as? [String: Any]
        return Probe(codeField: r?["code"] as? Bool ?? false, passwordField: r?["password"] as? Bool ?? false)
    }

    /// Вписать код в поле кода. Возвращает число заполненных полей (0 — поля нет или в нём уже что-то есть).
    /// `host` — адрес страницы, для которой подстановка разрешена (его вернул `pageHost`), а не нынешний адрес вкладки.
    private static func insert(_ code: String, tab: BrowserTab, onlyEmpty: Bool, host: String) async -> Int {
        // Сайт проверяется ещё раз внутри самой страницы: между проверкой `pageHost` и выполнением сценария вкладка
        // могла уйти на другой адрес — тогда имя страницы не совпадёт с разрешённым и код не впишется.
        let expected = PasswordFill.scriptHost(host)
        // Вид соединения и порт — те, что у вкладки сейчас, по мнению программы (она их уже проверила): страница,
        // успевшая уйти на http или другой порт того же имени, код не получит.
        let place = tab.url?.host.map(PasswordStore.normalize) == PasswordStore.normalize(host) ? PasswordFill.scriptPlace(tab.url) : ("", "")
        let r = try? await tab.webView.callAsyncJavaScript(script, arguments: ["mode": "fill", "c": code, "onlyEmpty": onlyEmpty, "h": expected,
                                                                                "s": place.0, "pt": place.1],
                                                           in: nil, contentWorld: .defaultClient)
        return (r as? Int) ?? (r as? NSNumber)?.intValue ?? 0
    }

    // MARK: Правило «тот же сайт»

    /// Можно ли вставлять код записи `l` на странице вкладки: профиль тот же, страница — настоящий сайт
    /// (не ошибка, не kaban://, не чужое пустое окно), с защитой (https) или местная, и сайт — в точности сайт записи.
    /// Поддомен сайта записи не подходит: туда код идёт только по явному действию человека (`confirmedHost`).
    static func allowed(_ tab: BrowserTab, login l: LoginItem) -> Bool { pageHost(tab, login: l) != nil }

    /// Адрес страницы, на которой разрешено вставить код записи `l`; nil — нельзя.
    /// `confirmedHost` — другой адрес того же сайта, который человек только что подтвердил в вопросе вкладки.
    static func pageHost(_ tab: BrowserTab, login l: LoginItem, confirmedHost: String? = nil) -> String? {
        guard case .persistent(let pid) = tab.ref, pid == l.profileID, tab.canUsePasswords, let host = tab.url?.host else { return nil }
        if tab.url?.scheme == "http", !PasswordFill.isLocal(host) { return nil }
        guard BrowserApp.shared.passwords.item(l.id)?.host == l.host else { return nil }   // запись за это время не меняли и не удаляли
        switch SiteMatch.of(page: host, login: l.host) {
        case .exact where BrowserApp.shared.passwords.otherPlace(l, page: tab.url) == nil: return host
        case .exact, .related: return confirmedHost.map(PasswordStore.normalize) == PasswordStore.normalize(host) ? host : nil
        case nil: return nil
        }
    }

    /// Вкладка всё ещё там, где человек подтвердил адрес: то же имя, вид соединения и порт. `asked == nil` — вопроса
    /// здесь не задавали (адрес сверил вызывающий или подтверждать было нечего).
    static func samePlace(_ tab: BrowserTab, as asked: URL?) -> Bool {
        guard let asked else { return true }
        return tab.url?.host?.lowercased() == asked.host?.lowercased() && LoginPlace(tab.url) == LoginPlace(asked)
    }

    private static func window(of tab: BrowserTab) -> NSWindow? { (tab.owner as? BrowserWindowController)?.window }

    // MARK: По действию человека

    /// Вставить код входа записи в поле кода на странице. `authenticated` — владелец Mac уже подтвердил это действие
    /// (вызов из `PasswordFill.fill` после Touch ID). Поля не нашлось — плашка с кнопкой «Скопировать код».
    /// На другом адресе того же сайта (поддомен) — сначала вопрос во вкладке с обоими адресами (`confirmedHost` — уже спросили).
    @discardableResult
    static func fill(tab: BrowserTab, login l: LoginItem, window: NSWindow?, authenticated: Bool = false, confirmedHost: String? = nil) async -> Bool {
        let store = BrowserApp.shared.passwords
        var confirmed = confirmedHost
        // Человек подтверждает адрес целиком: имя, вид соединения и порт. Пока ждали ответа и Touch ID, вкладка могла
        // уйти на другой порт того же имени — это уже другая служба, её он не подтверждал.
        var asked: URL?
        if confirmed == nil, let host = tab.url?.host, let kind = SiteMatch.of(page: host, login: l.host), tab.canUsePasswords,
           kind == .related || store.otherPlace(l, page: tab.url) != nil,
           case .persistent(let pid) = tab.ref, pid == l.profileID {
            asked = tab.url
            guard await PasswordFill.confirmOtherAddress(l, page: host, tab: tab), samePlace(tab, as: asked) else { return false }
            confirmed = host
        }
        guard pageHost(tab, login: l, confirmedHost: confirmed) != nil else {
            Toast.show("На этой странице код входа не вставляется", in: window)
            return false
        }
        guard store.item(l.id)?.hasCode == true else {
            Toast.show("У этого входа нет ключа кодов входа — добавьте его в «Паролях»", in: window)
            return false
        }
        if !authenticated {
            guard await PasswordStore.authenticate(String(localized: "вставить код входа для \(l.host)")) else { return false }
        }
        // Пока ждали Touch ID, страница могла уйти на другой сайт (или на другой порт подтверждённого адреса).
        guard !KabanLock.shared.isLocked, samePlace(tab, as: asked), let host = pageHost(tab, login: l, confirmedHost: confirmed), let otp = store.oneTimeCode(l) else { return false }
        if await insert(otp.code(), tab: tab, onlyEmpty: false, host: host) > 0 {
            store.markUsed(l)
            Toast.show("Код входа вставлен", in: window)
            return true
        }
        Toast.show("На странице не нашлось поля для кода", in: window, action: Toast.Action(String(localized: "Скопировать код")) {
            // Код считается в момент щелчка: тот, что был при показе плашки, мог устареть.
            guard let fresh = BrowserApp.shared.passwords.oneTimeCode(l) else { return }
            AccountClipboard.copyHidden(fresh.code())
        })
        return false
    }

    /// Пункты «Код входа: имя» для меню входов у ключа в адресной строке — у записей с ключом кодов.
    static func menuItems(for list: [LoginItem], tab: BrowserTab, window: @escaping @MainActor () -> NSWindow?) -> [NSMenuItem] {
        list.filter(\.hasCode).map { l in
            let name = AddressBar.menuName(l)
            let item = ClosureMenuItem(plain: String(localized: "Код входа: \(name)")) { [weak tab] in
                guard let tab else { return }
                Task { @MainActor in await fill(tab: tab, login: l, window: window()) }
            }
            item.image = NSImage(systemSymbolName: "number.circle", accessibilityDescription: nil)
            return item
        }
    }

    // MARK: Сам — сразу после нашей подстановки пароля

    /// Мы только что подставили пароль записи `l`: ждать на том же сайте поле кода и вписать код в пустое поле.
    /// Ушли на другой сайт, закрыли вкладку или вышло время — больше не ждём. Вставляем один раз.
    /// «Тот же сайт» — в точности сайт записи: на поддомене сам код не вписывается никогда (находка судьи №3).
    static func arm(tab: BrowserTab, login l: LoginItem) {
        let store = BrowserApp.shared.passwords
        // Прежнее ожидание снимается всегда: выбран другой вход (пусть и без ключа кодов) — код прежнего аккаунта
        // в его форму уйти не должен.
        disarm(tab)
        guard store.item(l.id)?.hasCode == true, allowed(tab, login: l) else { return }
        let id = tab.id, token = UUID()
        let until = Date().addingTimeInterval(armWindow)
        let task = Task { @MainActor [weak tab] in
            defer { if armed[id]?.token == token { armed[id] = nil } }
            while !Task.isCancelled, Date() < until {
                try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                guard !Task.isCancelled, Date() < until, let tab, !tab.isClosed else { return }   // срок мог выйти, пока спали
                guard !KabanLock.shared.isLocked else { return }   // Kaban заперли — код сам уже не вставится
                guard tab.canUsePasswords else { continue }   // страница ещё грузится
                guard allowed(tab, login: l) else { return }   // другой сайт — код туда не идёт
                guard await probe(tab).codeField else { continue }
                guard !Task.isCancelled, !KabanLock.shared.isLocked, let host = pageHost(tab, login: l), let otp = store.oneTimeCode(l) else { return }
                if await insert(otp.code(), tab: tab, onlyEmpty: true, host: host) > 0 {
                    autoFilled += 1
                    store.markUsed(l)
                    Toast.show("Код входа вставлен", in: window(of: tab))
                    return
                }
            }
        }
        armed[id] = Armed(token: token, task: task)
    }

    /// Ждёт ли вкладка поле кода (для проверок).
    static func isArmed(_ tab: BrowserTab) -> Bool { armed[tab.id] != nil }

    static func disarm(_ tab: BrowserTab) {
        armed[tab.id]?.task.cancel()
        armed[tab.id] = nil
    }
}
