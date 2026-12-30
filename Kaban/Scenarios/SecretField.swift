/// Поля пароля, кода входа и оплаты — одно правило для сценариев и синхронизатора. Кусок скрипта, который вставляется
/// внутрь их функций: `secret(el)` — 'pwd', 'pay' или '' (обычное поле); наружу значения полей отсюда не выходят.
enum SecretField {
    static let js = #"""
  const norm=(s)=>String(s||'').replace(/\s+/g,' ').trim();
  const tagOf=(el)=>el.tagName.toLowerCase();
  const isEdit=(el)=>!!el&&el.nodeType===1&&(el.isContentEditable||el.tagName==='TEXTAREA'||(el.tagName==='INPUT'&&!/^(checkbox|radio|button|submit|reset|image|file|range|color|hidden)$/.test((el.type||'').toLowerCase())));
  const deep=(e)=>{ const p=e.composedPath?e.composedPath():[]; return p[0]&&p[0].nodeType===1?p[0]:e.target; };
  const place=(el)=>{ const parts=[]; let e=el;
    while(e&&e.nodeType===1&&e!==document.documentElement){ let i=1,p=e; while((p=p.previousElementSibling)) if(p.tagName===e.tagName) i++; parts.unshift(tagOf(e)+':nth-of-type('+i+')'); e=e.parentElement; }
    return parts.join('>'); };
  // Поле, которое хоть раз было полем пароля, остаётся им и после «показать пароль».
  const wasSecret=new WeakSet(), spots=new Set();
  const all=(root,out)=>{ for(const el of root.querySelectorAll('*')){ out.push(el); if(el.shadowRoot) all(el.shadowRoot,out); } return out; };
  // Иные сайты по «показать пароль» ставят на то же место другое поле, бывает — с другим именем и `id`: помнится и само место.
  const spot=(el)=>place(el)+'|'+(el.getAttribute('name')||el.id||'');
  const mark=(el)=>{ wasSecret.add(el); spots.add(spot(el)); spots.add(place(el)); };
  const onSpot=(el)=>spots.size>0&&(spots.has(spot(el))||(el.tagName==='INPUT'&&spots.has(place(el))));
  // Большой блок — не подпись (и дорого считать). У того, что нажимают, меряется видимый текст: спрятанное внутри
  // кнопки подпись не выключает. null — подписи нет.
  const blockText=(el)=>{ if(el.textContent.length<=600) return norm(el.innerText);
    if(!(/^(BUTTON|A|SUMMARY)$/.test(el.tagName)||/^(button|link|menuitem|tab|option|switch)$/.test(el.getAttribute('role')||''))) return null;
    const v=norm(el.innerText); return v.length>600?null:v; };
  const markSecrets=()=>{ for(const el of all(document,[])) if(el.tagName==='INPUT'&&el.type==='password') mark(el); };
  const caption=(el)=>{
    let s=norm(el.getAttribute('aria-label')); if(s) return s;
    const by=el.getAttribute('aria-labelledby'); if(by){ s=norm(by.split(/\s+/).map(i=>{const x=el.getRootNode().getElementById&&el.getRootNode().getElementById(i);return x?x.innerText:'';}).join(' ')); if(s) return s; }
    if(el.labels&&el.labels.length){ s=norm(el.labels[0].innerText); if(s) return s; }
    if(isEdit(el)||el.tagName==='SELECT') return norm(el.getAttribute('placeholder')||el.getAttribute('data-placeholder')||el.getAttribute('aria-placeholder')||el.title);
    if(el.tagName==='INPUT') return norm(/^(submit|button|reset)$/.test(el.type)?el.value:(el.alt||el.title));
    s=blockText(el); if(s===null) return ''; if(s) return s;
    const img=el.querySelector('img[alt],svg[aria-label]'); return norm(el.title||(img&&(img.getAttribute('alt')||img.getAttribute('aria-label'))));
  };
  // Номер карты, разбитый на четыре поля по четыре цифры: имён у таких полей часто нет.
  const quad=(el)=>{ if(el.tagName!=='INPUT'||el.maxLength!==4) return false; let p=el.parentElement;
    for(let i=0;i<3&&p;i++,p=p.parentElement) if([...p.querySelectorAll('input')].filter(x=>x.maxLength===4).length>=4) return true;
    return false; };
  const secret=(el)=>{ if(!el||!el.tagName||!(isEdit(el)||el.tagName==='SELECT')) return '';
    const t=(el.type||'').toLowerCase(), ac=(el.getAttribute('autocomplete')||'').toLowerCase(), n=((el.name||'')+' '+(el.id||'')).toLowerCase();
    const c=(caption(el)+' '+(el.getAttribute('placeholder')||'')).toLowerCase();
    if(/(^|\s)cc-/.test(ac)||/card.?num|cardnumber|cvv|cvc|\bcsc\b|ccnum|expir|iban|routing|account.?number/.test(n)||/cvv|cvc|iban|card number|expir|номер карты|номер сч[её]та|срок действия/.test(c)
       ||/(^|\s)(mm|мм)\s?\/\s?(yy|гг)|([\dx•*]{4}\s){3}[\dx•*]{4}/.test(c)||quad(el)) return 'pay';
    if(el.tagName==='SELECT') return '';                            // месяц и год карты бывают списком; остальные списки — обычные
    if(t==='password') mark(el);
    // Составные имена («sms_otp», «userOtp») — по словам: подчёркивание и смена регистра тоже границы слова.
    const nw=((el.name||'')+' '+(el.id||'')).replace(/([a-z\d])([A-Z])/g,'$1 $2').replace(/[^A-Za-z\d]+/g,' ').toLowerCase();
    if(t==='password'||wasSecret.has(el)||onSpot(el)||/current-password|new-password|one-time-code/.test(ac)||/pass|парол|\bpin\b|totp|2fa|mfa|one.?time|otp.?(code|token|pin)|sms.?(code|otp|pin)/.test(n)||/\botp\b/.test(nw)
       ||/парол|password|passcode|passphrase|\bpin\b|\botp\b|пин-?код|sms.?код|смс.?код|одноразовый (код|пароль)|код (из|подтвер|вход|безоп|провер)|(verification|security|authentication|login|one.?time|backup|6.?digit|sms|otp|confirmation) code|seed phrase|private key/.test(c)) return 'pwd';
    // Поле с одной подписью «Код» — код входа; «Код страны», «Код купона» — обычные.
    if([caption(el),el.getAttribute('placeholder')||''].some(x=>/^(введите |ваш )?код:?$|^(enter (the |your )?)?code:?$/.test(norm(x).toLowerCase()))) return 'pwd';
    if(/(^|[^a-z])code([^a-z]|$)/.test(n)&&!/zip|post|promo|coupon|country|area|lang/.test(n)) return 'pwd';
    if(el.tagName==='INPUT'&&el.maxLength===1) return 'pwd';
    return ''; };
"""#
}
