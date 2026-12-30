import Foundation

/// Скрипт-мост в отдельном мире: значок сайта, наличие полей пароля (для синхронизатора/паролей),
/// глушение звука. Сообщения приходят в BrowserTab через обработчик "kaban".
enum PageBridgeScript {
    /// Число непрочитанного: веб-версии Telegram вызывают открытую функцию `navigator.setAppBadge(число)`. Своя такая функция
    /// в мире страницы отдаёт мосту чата только число. Имя события странице неизвестно (`ShieldTokens`).
    static func chatBadgeSource(_ tokens: ShieldTokens) -> String {
        """
    (function(){
      const send = window.dispatchEvent.bind(window), Ev = MessageEvent, name = \(SiteNotifications.jsString(tokens.event("badge")));
      const put = (n)=>{ try{ send(new Ev(name, {data: Math.max(0, Math.min(1e6, Math.floor(Number(n)) || 0))})); }catch(e){} };
      const def = (k, f)=>{ try{ Object.defineProperty(navigator, k, {value: f, configurable: true, writable: true}); }catch(e){} };
      def('setAppBadge', function setAppBadge(n){ put(arguments.length ? n : 1); return Promise.resolve(); });
      def('clearAppBadge', function clearAppBadge(){ put(0); return Promise.resolve(); });
    })();
    """
    }

    /// Приёмник этого числа в мире программы.
    static func chatBadgeListener(_ tokens: ShieldTokens) -> String {
        """
    window.addEventListener(\(SiteNotifications.jsString(tokens.event("badge"))), (e)=>{
      try{ window.webkit.messageHandlers.kaban.postMessage({type:'badge', n: Number(e.data) || 0}); }catch(x){} });
    """
    }

    /// Мост сайта в панели (не Telegram), главный кадр, мир программы: адрес значка сайта и число непрочитанного по
    /// правилу известной службы (`SidePageUnread.rules`). Наружу уходят только адрес значка и число. Если страница
    /// сама ставит число (`setAppBadge`), правило молчит. Ноль — «правило ничего не нашло» (счёт возьмут из заголовка).
    @MainActor static func siteSource(_ tokens: ShieldTokens) -> String {
        """
    (function(){
      if (window.top !== window || window.__kabanSite) return; window.__kabanSite = true;
      const post = (m)=>{ try{ window.webkit.messageHandlers.kaban.postMessage(m); }catch(e){} };
      const icon = ()=>{ let l = null; try{ l = document.querySelector('link[rel~="icon" i], link[rel="apple-touch-icon" i]'); }catch(e){}
        post({type:'icon', href: l && l.href ? String(l.href).slice(0, 2000) : ''}); };
      icon(); window.addEventListener('load', icon);
      \(SidePageUnread.helpers)
      const rules = [\(SidePageUnread.script)];
      const host = location.hostname.toLowerCase();
      const rule = rules.find(r => r.h.some(h => host === h || host.endsWith('.' + h)));
      if (!rule) return;
      let own = false, last = -1, timer = 0;
      window.addEventListener(\(SiteNotifications.jsString(tokens.event("badge"))), ()=>{ own = true; });
      const run = ()=>{ timer = 0; if (own) return; let n = 0; try{ n = rule.f(q, sum, num); }catch(e){}
        n = (typeof n === 'number' && n > 0 && n < 10000) ? Math.floor(n) : 0;
        if (n !== last) { last = n; post({type:'unread', n: n}); } };
      const plan = ()=>{ if (!timer) timer = setTimeout(run, 1200); };
      try{ new MutationObserver(plan).observe(document.documentElement, {childList: true, subtree: true, characterData: true}); }catch(e){}
      plan();
    })();
    """
    }

    /// Начало моста: один раз на страницу, отправка в приложение и ссылка под правой кнопкой.
    private static let opening = """
    (function(){
      if (window.__kabanBridge) return; window.__kabanBridge = true;
      const post = (m)=>{ try{ window.webkit.messageHandlers.kaban.postMessage(m); }catch(e){} };
      document.addEventListener('contextmenu', (e)=>{ const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        post({type:'ctx', href: a ? a.href : ''}); }, true);
    """

    /// Уведомления сайта: событие «страница → приложение» и ответное «мост готов», см. `SiteNotifications`.
    private static func notifications(_ tokens: ShieldTokens) -> String {
        let out = SiteNotifications.jsString(tokens.event("ntf")), back = SiteNotifications.jsString(tokens.event("ntf-in"))
        return """
      window.addEventListener(\(out), (e)=>{ const d = String(e.lastEventId||'');
        try{ const ua = navigator.userActivation; if (ua && !ua.isActive && JSON.parse(d).t === 'ask') return; }catch(x){ return; }
        post({type:'ntf', data: d}); });
      try{ window.dispatchEvent(new MessageEvent(\(back), {lastEventId:'{"t":"ready"}'})); }catch(e){}
    """
    }

    /// Мост рабочего чата: ссылка под курсором и уведомления. Поля ввода (в них пароль и код входа) не трогает.
    static func chatSource(_ tokens: ShieldTokens) -> String {
        """
    \(opening)
      \(notifications(tokens))
    })();
    """
    }

    /// Мост вкладки. Имена событий, которыми с ним разговаривает скрипт защиты, — с приставкой меток вкладки
    /// (`ShieldTokens`): сайту они неизвестны, у каждой вкладки свои.
    static func source(_ tokens: ShieldTokens) -> String {
        let geoAskEvent = SiteNotifications.jsString(tokens.event("geo-ask"))
        return """
    \(opening)
      // Вход на сайт: имя и пароль при отправке формы — для предложения сохранить пароль.
      const loginOf = (root)=>{ const pw = Array.from((root||document).querySelectorAll('input[type=password]')).find(i=>i.value);
        if (!pw) return null;
        const scope = pw.form || document; const fields = Array.from(scope.querySelectorAll('input')).filter(i=>/^(text|email|tel|)$/.test(i.type) && i.value);
        const before = fields.filter(i=>i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
        const u = (before[before.length-1] || fields[0]); return {user: u ? u.value : '', pwd: pw.value}; };
      let lastSent = '';
      const sendLogin = (root)=>{ const l = loginOf(root); if (!l) return; const k = l.user+'|'+l.pwd.length+'|'+l.pwd; if (k===lastSent) return; lastSent = k;
        post({type:'login', user: l.user, pwd: l.pwd}); };
      document.addEventListener('submit', (e)=>sendLogin(e.target), true);
      document.addEventListener('click', (e)=>{ const b = e.target && e.target.closest ? e.target.closest('button,input[type=submit],[role=button]') : null;
        if (b) setTimeout(()=>sendLogin(b.form || document), 0); }, true);
      document.addEventListener('keydown', (e)=>{ if (e.key==='Enter' && e.target && e.target.type==='password') sendLogin(e.target.form || document); }, true);
      // Сайт спросил место, а решения человека по сайту ещё нет (знак от скрипта защиты; имя события сайту неизвестно).
      window.addEventListener(\(geoAskEvent), ()=>post({type:'geo-ask'}));
      // Уведомления сайта: запрос разрешения, показ и закрытие приходят строкой от скрипта защиты; «мост готов» — в ответ.
      // Запрос разрешения проходит только сразу после действия человека на странице: это проверяется здесь, в мире
      // приложения, — странице на слово не верим.
      \(notifications(tokens))
      if (window.top === window) {
        const icons = Array.from(document.querySelectorAll('link[rel~="icon"],link[rel="apple-touch-icon"],link[rel="shortcut icon"]'))
          .map(l=>({href:l.href,sizes:l.getAttribute('sizes')||''}));
        post({type:'page', icons: icons, hasPassword: !!document.querySelector('input[type=password]')});
      }
    })();
    """
    }
}

/// Правило числа непрочитанного для известной службы — по её разметке. Правила свои и короткие; чужой код не взят.
/// Настоящих страниц при написании не было: уверенность по каждой службе — в `docs/redesign/записки/KK13.md`.
/// `js` — тело функции от `q` (первый элемент по селектору), `sum` (сумма чисел в подходящих элементах без детей)
/// и `num` (число из текста); возвращает число или null, если своей разметки на странице нет.
struct SidePageUnreadRule {
    let name: String
    /// Имя сайта службы (и всё, что на него оканчивается).
    let hosts: [String]
    let js: String
}

@MainActor
enum SidePageUnread {
    /// Помощники правил: `q` — первый элемент по селектору; `num` — число из текста («12», «99+»), иначе 0;
    /// `sum` — сумма таких чисел в подходящих элементах без детей (не больше 400 элементов).
    static let helpers = """
    const q = (s)=>document.querySelector(s);
          const num = (t)=>{ const m = /^\\s*(\\d{1,4})\\+?\\s*$/.exec(String(t == null ? '' : t)); return m ? Number(m[1]) : 0; };
          const sum = (s)=>{ let n = 0, k = 0; for (const e of document.querySelectorAll(s)) { if (++k > 400) break; if (!e.firstElementChild) n += num(e.textContent); } return n; };
    """

    /// Telegram здесь нет нарочно: его веб-версия ставит число сама (`setAppBadge`) — это первая ступень.
    /// Меняется только в тестах (правило службы — на адрес стенда).
    static var rules: [SidePageUnreadRule] = [
        // WhatsApp: в списке чатов у непрочитанного чата — метка с числом.
        .init(name: "WhatsApp", hosts: ["web.whatsapp.com"], js: "return q('#pane-side') ? sum('#pane-side [role=\"gridcell\"] span[aria-label]') : null"),
        // Discord: числа упоминаний на значках серверов и личных сообщений в левой полосе.
        .init(name: "Discord", hosts: ["discord.com"], js: "return q('[class*=\"guilds\"]') ? sum('[class*=\"guilds\"] [class*=\"numberBadge\"]') : null"),
        // Slack: числа у каналов и личных сообщений в боковом списке.
        .init(name: "Slack", hosts: ["app.slack.com"], js: "return q('.p-channel_sidebar') ? sum('.p-channel_sidebar__badge') : null"),
        // VK: счётчик у пункта «Мессенджер» в левом меню.
        .init(name: "VK", hosts: ["vk.com", "web.vk.me"], js: "return q('#l_msg') ? sum('#l_msg .left_count') : null"),
        // Gmail: число у «Входящих» в списке папок, иначе — из подписи ссылки.
        .init(name: "Gmail", hosts: ["mail.google.com"],
              js: "const a = q('a[href$=\"#inbox\"]'); if (!a) return null; const row = a.closest('.aim, .TO'), b = row && row.querySelector('.bsU'); return b ? num(b.textContent) : num(((a.getAttribute('aria-label') || '').match(/\\d+/) || [''])[0])"),
        // Instagram: число на ссылке «Сообщения».
        .init(name: "Instagram", hosts: ["instagram.com"], js: "return q('a[href^=\"/direct/inbox\"]') ? sum('a[href^=\"/direct/inbox\"] span, a[href^=\"/direct/inbox\"] div') : null"),
    ]

    /// Правила для вставки в скрипт страницы: `{h: [имена], f: function(q, sum, num){…}}`.
    static var script: String {
        rules.map { r in
            let hosts = r.hosts.map { SiteNotifications.jsString($0) }.joined(separator: ",")
            return "{h:[\(hosts)],f:function(q,sum,num){\(r.js)}}"
        }.joined(separator: ",")
    }

    static func rule(for host: String?) -> SidePageUnreadRule? {
        let h = (host ?? "").lowercased()
        return rules.first { $0.hosts.contains { h == $0 || h.hasSuffix("." + $0) } }
    }
}
