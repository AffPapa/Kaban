/// Поиск элемента страницы — один для сценариев и синхронизатора. Кусок скрипта, вставляется после `SecretField.js`:
/// `describe(el)` — приметы элемента, `find(t)` — элемент по приметам. Сначала роль и подпись, потом метка для проверок,
/// имя и постоянный `id`; место на странице — последняя примета. Значения полей отсюда наружу не выходят.
///
/// Правило смысла (KK19). `id`, имя, путь и место только выбирают среди одинаковых по смыслу, сами смысла не дают.
/// 1. Числа в подписи значимы у всего, что нажимают (не у полей): «Купить 100» и «Купить 200» — разные элементы.
///    Число может отличаться только у счётчика в скобках («Корзина (3)» и «Корзина (5)»), когда такая подпись одна.
///    Число от четырёх цифр в приметах закрыто («•») и сверяется по отпечатку: у синхронизатора он живёт в памяти,
///    в записи сценария лежит закрытый секретом установки (`ScenarioSeal`). Отпечатка нет — такой элемент не берётся.
/// 2. У кнопок (`button`, `switch`, `menuitem`, `tab`, `option`) другая подпись — другая кнопка («Подписаться» и
///    «Отписаться»). Исключение — окно-близнец со страницей на другом языке (`lang` страницы или письменность подписи):
///    там кнопка берётся по метке, имени, `id` или пути.
/// 3. У ссылок, простых блоков и полей текст — это содержимое (письмо в списке, имя аккаунта, подсказка с именем
///    собеседника), у каждого профиля оно своё: с другой подписью они ищутся по своим приметам, как раньше.
/// 4. Нажимаемое в другом состоянии (`aria-pressed` и подобные) синхронизатор пропускает (`SyncScript`).
/// 5. Сверяется подпись целиком (KK25): и та, что длиннее 80 знаков, и видимый текст, когда он отличается от названия
///    (`aria-label`). Видимое главнее: число, которого нет в названии, значимо; у кнопок значимы и слова видимого текста.
///    В приметы идёт только начало каждой части (80 знаков); остальное сверяется по отпечатку, как закрытое число.
/// Почему не нашлось — в `why`; подпись в нём без почты и длинных чисел.
enum PageFinder {
    static let js = #"""
  // Почта, коды и длинные числа с подписи нажатого места наружу не попадают; поиску они и не нужны.
  const veil=(s)=>s.replace(/[^\s@<>()]+@[^\s@<>()]+/g,'•').replace(/\d(?:[\s.\-()]{0,2}\d){3,}/g,'•');
  const bare=(s)=>s.toLowerCase().replace(/[\d\s.,()•]+/g,' ').trim();
  const key=(s)=>{ const v=veil(norm(s)); return bare(v)||v.toLowerCase(); };
  // Числа подписи: почта не в счёт; loose — без счётчика в скобках. Из скрипта выходит только отпечаток: у синхронизатора он
  // живёт в памяти, у сценария программа тут же закрывает его секретом установки (`ScenarioSeal`).
  const digits=(s,loose)=>((loose?s.replace(/[(\[][\d\s.,•]*[)\]]/g,' '):s).replace(/[^\s@<>()]+@[^\s@<>()]+/g,' ').match(/\d+/g)||[]).join('.');
  const fp=(s)=>{ let h=2166136261; for(let i=0;i<s.length;i++){ h^=s.charCodeAt(i); h=Math.imul(h,16777619); } return (h>>>0).toString(36); };
  const script=(s)=>{ const m=s.match(/[A-Za-z\u00C0-\u024F]|[\u0400-\u04FF]|[\u0370-\u03FF]|[\u0590-\u05FF]|[\u0600-\u06FF]|[\u0900-\u097F]|[\u0E00-\u0E7F]|[\u3040-\u30FF\u4E00-\u9FFF]|[\uAC00-\uD7AF]/);
    if(!m) return ''; const c=m[0].charCodeAt(0); return c<0x250?'lat':c<0x400?'gr':c<0x500?'cyr':c<0x600?'he':c<0x700?'ar':c<0x980?'hi':c<0xE80?'th':c<0xAC00?'cjk':'ko'; };
  const pageLang=()=>(document.documentElement.getAttribute('lang')||'').toLowerCase().split(/[-_]/)[0];
  const stateOf=(el)=>['aria-pressed','aria-checked','aria-selected','aria-expanded'].map(a=>el.getAttribute(a)||'').join('|');
  const clash=(a,b)=>{ const x=a.split('|'), y=(b||'').split('|'); return x.some((v,i)=>v&&y[i]&&v!==y[i]); };
  // Переключатель уже в другом положении, чем был при записи (нажат, отмечен, раскрыт): нажатие вернуло бы его назад.
  // `aria-selected` не в счёт: выбор нажатием не снимается.
  const turned=(el,was)=>{ const x=stateOf(el).split('|'), y=String(was||'').split('|'); return [0,1,3].some(i=>x[i]&&y[i]&&x[i]!==y[i]); };
  const field=(r)=>/^(textbox|searchbox|spinbutton|combobox|listbox|checkbox|radio|slider)$/.test(r);
  const host=(el)=>{ while(el&&el.isContentEditable&&el.parentElement&&el.parentElement.isContentEditable) el=el.parentElement; return el; };
  // Подпись целиком — название (`aria-label` и подобное) и видимый текст, если он другой: видимое главнее названия, числа
  // и слова сверяются по обоим. Из скрипта выходит только начало каждой части — 80 знаков без почты и длинных чисел.
  const shown=(el)=>isEdit(el)||/^(INPUT|SELECT|TEXTAREA)$/.test(el.tagName)?'':(blockText(el)||'');
  const full=(el)=>{ const c=caption(el), v=shown(el); return [c,v&&v!==c?v:'']; };
  const short=(s)=>{ const v=veil(s); return v.length>80?v.slice(0,79)+'…':v; };
  const label=(el)=>short(caption(el));
  // Смысл полной подписи одной строкой: все числа обеих частей и слова, которые не поместились в начало.
  const sig=(a,loose)=>digits(a.join(' '),loose)+'~'+a.map(x=>bare(veil(x).slice(79))).join('~');
  const roleOf=(el)=>{ const r=el.getAttribute('role'); if(r) return r.split(' ')[0];
    const t=el.tagName, k=(el.type||'').toLowerCase();
    if(t==='A'&&el.hasAttribute('href')) return 'link';
    if(t==='BUTTON'||t==='SUMMARY'||(t==='INPUT'&&/^(submit|button|reset|image)$/.test(k))) return 'button';
    if(t==='INPUT'&&(k==='checkbox'||k==='radio')) return k;
    if(t==='SELECT') return 'combobox';
    return isEdit(el)?'textbox':''; };
  const clickable='a[href],button,summary,select,input,textarea,[role=button],[role=link],[role=menuitem],[role=tab],[role=option],[role=switch],[role=checkbox],[role=radio],[onclick]';
  // Что нажал человек: поле, иначе ближайшая кнопка или ссылка вокруг значка, иначе само место.
  const pressable=(raw)=>{ const el=host(raw); return isEdit(el)?el:raw.closest(clickable)||raw; };
  const testid=(el)=>['data-testid','data-test-id','data-test','data-qa','data-cy'].map(a=>el.getAttribute(a)).find(Boolean)||'';
  const steadyID=(s)=>s&&!/\d{3,}|^[:_]|radix|react|ember|mui/i.test(s)?s:'';
  const visible=(el)=>{ if(!el.isConnected) return false; const r=el.getBoundingClientRect(); if(r.width<1||r.height<1) return false; const c=getComputedStyle(el); return c.visibility!=='hidden'&&c.display!=='none'; };
  // Одинаковые по роли (или по виду элемента, если роли нет); обёртка с тем же текстом, что и вложенный элемент, не считается.
  const kin=(t,hid)=>all(document,[]).filter(el=>(t.role?roleOf(el)===t.role:tagOf(el)===t.tag&&!roleOf(el))&&(hid||visible(el)));
  const inner=(l)=>l.filter(a=>!l.some(b=>b!==a&&a.contains(b)));
  // Путь от ближайшего предка с id — примета только для страниц-близнецов синхронизатора: id у сайта бывает свой в каждом окне.
  const path=(el)=>{ const parts=[]; let e=el;
    while(e&&e.nodeType===1&&e!==document.documentElement){ if(e.id){ parts.unshift('#'+e.id); break; }
      let i=1,p=e; while((p=p.previousElementSibling)) if(p.tagName===e.tagName) i++; parts.unshift(tagOf(e)+':nth-of-type('+i+')'); e=e.parentElement; }
    return parts.join('>'); };
  const describe=(el,twin)=>{ const a=full(el), g=sig(a), t={tag:tagOf(el),role:roleOf(el),label:short(a[0]),text:short(a[1]),name:el.getAttribute('name')||'',test:testid(el),dom:steadyID(el.id),place:place(el),sel:twin?path(el):''};
    const alike=t.label?inner(kin(t).filter(x=>key(label(x))===key(t.label))):[];
    const same=field(t.role)?alike:alike.filter(x=>sig(full(x))===g); t.count=same.length; t.nth=Math.max(0,same.indexOf(el));
    if(twin) t.twin={num:fp(g),out:fp(sig(a,true)),dig:fp(digits(a.join(' '))),dout:fp(digits(a.join(' '),true)),alike:String(alike.length),lang:pageLang(),state:stateOf(el)};
    else if(!field(t.role)&&shut(t)) t.num=[fp(g),fp(sig(a,true))];
    // Запись сценария помнит, в каком состоянии было нажимаемое (`aria-pressed` и подобные): уже включённое не выключается.
    if(!twin){ const st=stateOf(el); if(st.replace(/\|/g,'')) t.state=st; }
    return t; };
  // В приметах видно не всё (число закрыто «•», подпись обрезана «…»): сверить такой элемент можно только по отпечатку.
  const shut=(t)=>[t.label,t.text||''].some(x=>/•|…$/.test(x));
  const firm=(r)=>/^(button|switch|menuitem|menuitemcheckbox|menuitemradio|tab|option)$/.test(r);
  const marksOf=(t)=>[x=>t.test&&testid(x)===t.test, x=>t.name&&x.getAttribute('name')===t.name, x=>t.dom&&x.id===t.dom, x=>t.sel&&path(x)===t.sel];
  const pick=(list,t)=>{ let l=inner(list); if(l.length<2) return l[0]||null;
    for(const f of marksOf(t)){ const n=l.filter(f); if(n.length===1) return n[0]; if(n.length) l=n; }
    if(l.length!==t.count){ const p=l.find(x=>place(x)===t.place); if(p) return p; }
    return l[t.nth||0]||null; };
  // Путь выбирает только среди той же роли: галочка с тем же `id`, что у кнопки отправки, — не та же вещь.
  const byPath=(t)=>t.sel&&all(document,[]).find(x=>tagOf(x)===t.tag&&roleOf(x)===t.role&&path(x)===t.sel)||null;
  // Числа те же: по отпечатку (окно-близнец или запись сценария со скрытым числом), иначе по самой подписи. Скрытое число
  // без отпечатка (шаг записан раньше, запись с другого Mac) сверить нечем — элемент с числом за «•» своим не считается.
  // Без отпечатка берётся и элемент, у которого скрыта только почта («Войти как •»): числа за «•» у него нет, сверять нечего.
  const mailOnly=(a)=>a.every(x=>veil(x).length<=80&&!veil(x.replace(/[^\s@<>()]+@[^\s@<>()]+/g,' ')).includes('•'));
  const sameNum=(x,t,loose)=>{ const m=t.twin||t.seal, a=full(x), g=sig(a,loose); return m?fp(g)===(loose?m.out:m.num):(!shut(t)||mailOnly(a))&&g===sig([t.label,t.text||''],loose); };
  // Страница на другом языке: сказано самой страницей или видно по письменности подписи.
  const foreign=(t,x)=>{ const a=t.twin&&t.twin.lang, b=pageLang(); if(a&&b&&a!==b) return true; const p=script(t.label), q=script(label(x)); return !!p&&!!q&&p!==q; };
  let why=null;
  const no=(w,x)=>{ const a=x?full(x):[]; why={why:w,seen:short(a[1]||a[0]||'')}; return null; };
  const find=(t,hid)=>{ why=null; const k=kin(t,hid), fld=field(t.role);
    if(t.label){ let alike=k.filter(x=>key(label(x))===key(t.label));
      if(alike.length&&fld) return pick(alike,t);
      // Название то же, а видимый текст кнопки другой («Подписаться» стало «Отписаться» под одним `aria-label`) — другая кнопка.
      if(alike.length&&firm(t.role)&&typeof t.text==='string'){ const l=alike.filter(x=>key(short(full(x)[1]))===key(t.text));
        if(!l.length) return no('label',inner(alike)[0]); alike=l; }
      if(alike.length){ const same=alike.filter(x=>sameNum(x,t));
        if(same.length) return pick(same,t);
        const l=inner(alike); if(l.length===1&&(!t.twin||t.twin.alike==='1')&&sameNum(l[0],t,true)) return l[0];
        return no('num',l[0]); }
      // Другая подпись — другая кнопка («Подписаться» стало «Отписаться»): сценарий её не нажимает никогда,
      // синхронизатор — только на странице другого языка, по своей примете или пути.
      if(firm(t.role)){ if(!t.twin) return null;
        const e=[x=>t.test&&testid(x)===t.test, x=>t.name&&x.getAttribute('name')===t.name, x=>t.dom&&x.id===t.dom].map(f=>k.find(f)).find(Boolean)||byPath(t);
        // Перевод меняет слова, но не сумму: «Купить 100» и «Buy 200» — разные кнопки (счётчик в скобках не в счёт).
        const d=(x,loose)=>fp(digits(full(x).join(' '),loose));
        return e?(!foreign(t,e)?no('label',e):t.twin.dig&&d(e)!==t.twin.dig&&d(e,true)!==t.twin.dout?no('num',e):e):null; } }
    if(t.test){ const l=k.filter(x=>testid(x)===t.test); if(l.length) return pick(l,t); }
    if(t.name){ const l=k.filter(x=>x.getAttribute('name')===t.name); if(l.length) return pick(l,t); }
    if(t.dom){ const e=k.find(x=>x.id===t.dom); if(e) return e; }
    if(t.sel) return byPath(t);
    if(t.label||t.test||t.name||t.dom) return null;
    return k.find(x=>place(x)===t.place)||null; };
  // Курсор ушёл во вложенную страницу: её действий главная страница не видит.
  const inFrame=()=>{ const a=document.activeElement; return !!a&&/^I?FRAME$/.test(a.tagName); };
  // Нажатие внутри страницы; у значка (svg) своего click() нет — ему уходит событие.
  const tap=(el)=>{ if(el.click) el.click(); else el.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,composed:true,view:window})); };
  const text=(el)=>'value' in el?String(el.value):String(el.innerText||'');
  // Есть ли у списка такой вариант и можно ли его выбрать: иначе список остался бы без выбора.
  const hasOption=(el,v)=>[...el.options].some(o=>o.value===v&&!o.disabled&&!(o.parentElement&&o.parentElement.disabled));
  // Значение полю так, чтобы его увидел и сайт, который хранит значение у себя (React и подобные).
  const put=(el,v)=>{ const d='value' in el&&Object.getOwnPropertyDescriptor(el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:el.tagName==='SELECT'?HTMLSelectElement.prototype:HTMLInputElement.prototype,'value');
    if(d&&d.set) d.set.call(el,v); else if('value' in el) el.value=v; else el.innerText=v; el.dispatchEvent(new Event('input',{bubbles:true})); el.dispatchEvent(new Event('change',{bubbles:true})); };
  // Клавиша элементу, с модификаторами («Shift+Enter»). Ввод без модификаторов в поле формы отправляет её, если страница
  // не отменила нажатие, — как браузер: нажатием кнопки отправки, а без кнопки — самой отправкой. Ровно один раз.
  const press=(el,name)=>{ const mods=String(name).split('+'), k=mods.pop(), o={key:k,code:k,bubbles:true,cancelable:true,composed:true,
      shiftKey:mods.includes('Shift'),ctrlKey:mods.includes('Ctrl'),altKey:mods.includes('Alt'),metaKey:mods.includes('Meta')}; if(k==='Enter') o.keyCode=o.which=13;
    const go=el.dispatchEvent(new KeyboardEvent('keydown',o)); el.dispatchEvent(new KeyboardEvent('keyup',o));
    if(go&&k==='Enter'&&!mods.length&&el.form&&el.tagName==='INPUT'&&isEdit(el)){ const b=[...el.form.elements].find(x=>x.type==='submit');
      if(b){ if(!b.disabled) b.click(); } else if(el.form.requestSubmit) el.form.requestSubmit(); else el.form.submit(); } };
"""#
}
