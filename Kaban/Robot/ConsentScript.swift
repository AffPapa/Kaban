import WebKit

/// Закрытие окон согласия на куки: «Только необходимые» / «Отклонить». Один список подписей кнопок —
/// и для робота, и для обычных вкладок (настройка «Закрывать окна согласия на куки», по умолчанию выключена).
@MainActor
enum ConsentScript {
    /// Подписи кнопок «отказаться от необязательных куки» на частых языках. Только точное совпадение всей подписи.
    static let buttonPattern = #"^(only necessary|necessary only|use necessary cookies only|reject( all)?|decline( all)?|only essential|essential only|refuse|только необходимые|отклонить( все)?|отказаться|nur notwendige|alle ablehnen|ablehnen|refuser( tout)?|rifiuta( tutto)?|rechazar( todo)?|alleen noodzakelijke|weigeren)$"#

    /// Кнопка стоит в баннере о куки, а не в приглашении, заявке или заказе: рядом с ней говорится о куки или согласии.
    private static let bannerRule = #"""
        const ctx=/cookie|куки|consent|gdpr|datenschutz|согласи|персональн|privacy|конфиденциальн/i;
        // Вся страница и её общие блоки (тело, основная часть, блок с меню сайта или общим подвалом) — не баннер:
        // слово «конфиденциальность» в подвале не делает «Отклонить» в приглашении или заявке кнопкой о куки.
        function wide(n,e){if(n===document.body||n.tagName==='MAIN'||n.getAttribute('role')==='main')return true;
          if(n.querySelector('main,[role=main],nav,[role=navigation],[role=contentinfo]'))return true;
          for(const f of n.querySelectorAll('footer'))if(!f.contains(e))return true;return false;}
        function inBanner(e){let n=e.parentElement;for(let i=0;i<8&&n&&n!==document.documentElement;i++,n=n.parentElement){if(wide(n,e))return false;const t=n.innerText||'';if(t.length>4000)return false;if(ctx.test(t))return true;}return false;}
    """#

    /// Для робота: те же подписи и то же правило, один проход, ответ — нажал ли.
    static var robotSource: String {
        """
        (function(){const re=new RegExp(\(SiteNotifications.jsString(buttonPattern)),'i');
        \(bannerRule)
        const els=[...document.querySelectorAll('button,[role=button],a,input[type=button],input[type=submit]')];
        for(const e of els){const t=(e.innerText||e.value||e.getAttribute('aria-label')||'').trim().replace(/\\s+/g,' ');if(t.length<40&&re.test(t)&&inBanner(e)){e.click();return true;}}
        return false;})()
        """
    }

    /// Для обычных вкладок строже: кнопка «Отклонить» должна стоять внутри блока, где говорится о куки или согласии, —
    /// иначе можно нажать «Отклонить» в приглашении или заявке. Несколько попыток в первые секунды (баннеры появляются позже).
    /// Работает в отдельном мире скриптов: страница его не видит.
    static var tabSource: String {
        """
        (function(){if(window.__kabanConsent)return;window.__kabanConsent=1;
        const re=new RegExp(\(SiteNotifications.jsString(buttonPattern)),'i');
        \(bannerRule)
        function once(){const els=[...document.querySelectorAll('button,[role=button],a,input[type=button],input[type=submit]')];
        for(const e of els){const t=(e.innerText||e.value||e.getAttribute('aria-label')||'').trim().replace(/\\s+/g,' ');if(t.length<40&&re.test(t)&&inBanner(e)){e.click();return true;}}return false;}
        const waits=[0,600,1500,3000,5000];let i=0;
        function tick(){if(once())return;if(++i<waits.length)setTimeout(tick,waits[i]);}
        tick();})();
        """
    }

    static var isEnabled: Bool { BrowserApp.shared.settings.cookieBannerAutoClose }

    /// Скрипт для вкладок; nil — настройка выключена.
    static var userScript: WKUserScript? {
        guard isEnabled else { return nil }
        return WKUserScript(source: tabSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient)
    }
}
