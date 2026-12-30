import Foundation

/// Скрипт сценариев в отдельном мире (страница его не видит): запись действий человека и поиск элементов при повторе.
/// Ставится в страницу только на время записи или повтора — обычные страницы о нём не знают.
/// Поля пароля, кода и оплаты: наружу уходит только «здесь был пароль», само значение не читается нигде.
enum ScenarioScript {
    static let source = #"""
(function(){
  if (window.__kabanScn) return;
"""# + SecretField.js + PageFinder.js + #"""

  let on=false, strict=true, pressed=0, entered=0, scrollT=null, cur=null, before='', aimed=false, told=0, wheeled=0, over=null;
  const post=(m)=>{try{window.webkit.messageHandlers.kaban.postMessage(Object.assign({type:'scn',site:location.hostname},m));}catch(e){}};

  // ---- Запись ----
  const live=(e)=>on&&(!strict||e.isTrusted);
  const human=(el)=>{ const k=secret(el); if(k) post({ev:'human',kind:k}); return !!k; };
  // Чего запись не берёт (клавиши страницы, прокрутка блока), человек узнаёт в тот же миг, а не при повторе.
  const skip=(what)=>{ if(Date.now()-told>1500){ told=Date.now(); post({ev:'skip',what}); } };
  document.addEventListener('pointerdown',()=>{ if(on) markSecrets(); },true);
  document.addEventListener('focusin',(e)=>{ if(on) human(deep(e)); },true);
  document.addEventListener('click',(e)=>{ if(!live(e)) return; const raw=deep(e); pressed=Date.now();
    if(e.detail===0&&Date.now()-entered<300) return;               // «нажатие» кнопки формы от Ввода в поле
    const lab=raw.closest('label'), c=lab&&lab.control; if(c&&c!==raw&&/^(checkbox|radio)$/.test(c.type)) return;
    const el=pressable(raw);
    if(el.type==='file'||(c&&c.type==='file')){ post({ev:'file'}); return; }   // файл выбирает человек: при повторе — шаг «сделайте сами»
    if(human(el)) return; if(/^(checkbox|radio)$/.test(el.type||'')||el.tagName==='SELECT'||el.tagName==='OPTION') return;
    if(el===document.body||el===document.documentElement) return;
    // Ссылка с ⌘, Ctrl или Shift открывается в новой вкладке или окне, а повтор нажал бы её как обычную и увёл страницу.
    if((e.metaKey||e.ctrlKey||e.shiftKey)&&el.closest&&el.closest('a[href]')){ skip('newtab'); return; }
    post({ev:'click',t:describe(el)}); },true);
  document.addEventListener('input',(e)=>{ if(!live(e)) return; const el=host(deep(e)); if(!isEdit(el)||human(el)) return;
    post({ev:'input',t:describe(el),text:'value' in el?String(el.value):String(el.innerText||'')}); },true);
  document.addEventListener('change',(e)=>{ if(!live(e)) return; const el=deep(e);
    if(el.type==='checkbox'||el.type==='radio') post({ev:'check',t:describe(el),on:!!el.checked});
    else if(el.type==='file') post({ev:'file'});
    else if(el.tagName==='SELECT'){ if(human(el)) return; const o=el.selectedOptions[0]; post({ev:'choose',t:describe(el),text:o?norm(o.text):'',value:el.value}); } },true);
  document.addEventListener('keydown',(e)=>{ if(!live(e)||e.isComposing||e.shiftKey||e.metaKey) return; const el=host(deep(e));
    if(e.key==='Enter'){ pressed=Date.now(); if(!isEdit(el)) return; entered=Date.now(); if(secret(el)) return; post({ev:'key',t:describe(el),key:'Enter'}); }
    else if(e.key==='Escape'&&!secret(el)) post({ev:'key',key:'Escape'});
    // Стрелки в поле с подсказками и клавиши самой страницы (вне полей) не записываются.
    else if(!e.ctrlKey&&!e.altKey&&(isEdit(el)?/^Arrow(Up|Down)$/.test(e.key)&&el.tagName==='INPUT'&&el.type!=='number':e.key.length===1&&e.key!==' '&&el.tagName!=='SELECT')) skip('keys'); },true);
  document.addEventListener('wheel',(e)=>{ if(live(e)) wheeled=Date.now(); },{capture:true,passive:true});
  window.addEventListener('scroll',(e)=>{ if(!on) return; if(e.target!==document&&e.target!==window){ if(Date.now()-wheeled<500) skip('scroll'); return; } clearTimeout(scrollT); scrollT=setTimeout(()=>{ if(!on) return;
    const d=document.scrollingElement||document.documentElement; post({ev:'scroll',y:scrollY/Math.max(1,d.scrollHeight-innerHeight)}); },250); },true);
  // Вложенная страница: что человек делает в ней, отсюда не видно — запись говорит об этом сразу, а не молчит.
  // Шаг ставится, только если туда пришёл человек (указатель над ней): сайт, который сам переводит курсор в свою вставку, шага не добавляет.
  document.addEventListener('mouseover',(e)=>{ if(live(e)) over=deep(e); },true);
  window.addEventListener('blur',(e)=>{ pressed=0; if(live(e)) setTimeout(()=>{ if(on&&inFrame()&&over===document.activeElement) post({ev:'frame'}); },0); });
  window.addEventListener('beforeunload',()=>{ if(on) post({ev:'leave',pressed:pressed>0&&Date.now()-pressed<5000}); });

  // ---- Повтор ----
  // Наведение на элемент и всё, во что он вложен: меню, которое сайт открывает по наведению, иначе не появится.
  const hover=(el)=>{ const up=[]; for(let e=el;e&&e.nodeType===1;e=e.parentElement) up.unshift(e);
    for(const e of up){ if(!visible(e)) continue; const r=e.getBoundingClientRect(), o={bubbles:true,cancelable:true,composed:true,view:window,clientX:r.left+r.width/2,clientY:r.top+r.height/2}, own=Object.assign({},o,{bubbles:false});
      e.dispatchEvent(new PointerEvent('pointerover',o)); e.dispatchEvent(new MouseEvent('mouseover',o)); e.dispatchEvent(new PointerEvent('pointerenter',own)); e.dispatchEvent(new MouseEvent('mouseenter',own)); e.dispatchEvent(new MouseEvent('mousemove',o)); } };
  window.__kabanScn=(a)=>{ try{
    // Страница увела на другой сайт: сверка здесь же, в миг действия, — между вопросом и нажатием перехода не бывает.
    if(a.site&&a.site!==location.hostname&&!(a.sites||[]).includes(location.hostname)) return 'site '+location.hostname;
    if(a.op==='record'){ on=!!a.on; strict=a.strict!==false; if(on){ markSecrets(); post({ev:'start'}); } return 'ok'; }
    if(a.op==='scroll'){ const d=document.scrollingElement||document.documentElement; scrollTo({top:a.y*Math.max(0,d.scrollHeight-innerHeight),behavior:'smooth'}); return 'ok'; }
    // Числа ожидаемого текста значимы: «Заказ 202» — не «Заказ 101», «100 ₽» — не «200 ₽» и не «1100 ₽». Без цифр сверка мягче.
    if(a.op==='text'){ const b=norm(document.body?document.body.innerText:'').toLowerCase(), w=norm(a.text).toLowerCase();
      if(!/\d/.test(w)) return b.includes(w)||(bare(w)&&bare(b).includes(bare(w)))?'ok':'none';
      const tight=(s)=>s.replace(/[\s.,()•]+/g,' ').trim(), has=(x,y)=>{ if(!y) return false; for(let i=x.indexOf(y);i>=0;i=x.indexOf(y,i+1)){
        const j=i+y.length, pre=/\d/.test(x[i-1]||'')||(/\s/.test(x[i-1]||'')&&/\d/.test(x[i-2]||'')), post=/\d/.test(x[j]||'')||(/\s/.test(x[j]||'')&&/\d/.test(x[j+1]||''));
        if(!(/\d/.test(y[0])&&pre)&&!(/\d/.test(y[y.length-1])&&post)) return true; } return false; };
      return has(b,w)||has(tight(b),tight(w))?'ok':'none'; }
    if(a.op==='seen') return find(a.t)?'ok':'none';
    if(a.op==='still') return !cur||!cur.isConnected||(cur.getRootNode().activeElement!==cur)?'lost':secret(cur)?'secret':'ok';
    // Текст принят целиком, а не «поле изменилось»: поле на три знака из шести («part») дальше к отправке не идёт.
    // Знаки, пробелы и регистр сайт вправе переставить сам (маска телефона) — сверяются буквы и цифры по порядку.
    if(a.op==='landed'){ if(!cur) return 'none'; const now=norm(text(cur)), want=norm(a.text), sq=(s)=>s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu,''), w=sq(want);
      if(!aimed||now===want) return 'ok'; if(w) return sq(now).includes(w)?'ok':now===before?'none':'part'; return now!==before?'ok':'none'; }
    if(a.op==='key'&&!a.t){ press(document.activeElement||document.body,a.key); return 'ok'; }
    markSecrets();
    const el=find(a.t); if(!el){ const w=why, h=a.op==='click'&&find(a.t,true); if(h) hover(h); return w&&w.why==='num'?'num':'none'; } cur=el;   // спрятанный пункт меню: навели — к следующему вопросу он появится
    if(secret(el)) return 'secret';
    if(el.disabled||el.getAttribute('aria-disabled')==='true') return 'disabled';
    el.scrollIntoView({block:'center',inline:'nearest'});
    if(a.op==='aim'){ if(!isEdit(el)||el.readOnly) return 'none'; el.focus({preventScroll:true}); before=norm(text(el)); aimed=true;
      if('select' in el) el.select(); else { const r=document.createRange(); r.selectNodeContents(el); const s=getSelection(); s.removeAllRanges(); s.addRange(r); }
      return el.getRootNode().activeElement===el?'ok':'none'; }
    // Пункт — по подписи и значению вместе; одна подпись у нескольких пунктов без совпавшего значения — не выбираем наугад.
    if(a.op==='choose'){ const os=[...el.options], named=os.filter(x=>norm(x.text)===a.text), both=named.filter(x=>x.value===a.value);
      const o=both[0]||(named.length===1?named[0]:null)||(named.length?null:os.find(x=>x.value===a.value&&a.value!=='')); if(!o||o.disabled) return 'none';
      put(el,o.value); return el.selectedOptions[0]===o||el.value===o.value?'ok':'none'; }
    if(a.op==='check'){ if(el.checked!==a.on) el.click(); return el.checked===a.on?'ok':'none'; }
    if(a.op==='key'){ el.focus({preventScroll:true}); press(el,a.key); return 'ok'; }
    if(a.op==='click'){ if(a.t.state&&turned(el,a.t.state)) return 'ok';   // уже включено или раскрыто: нажатие выключило бы — шаг сделан
      hover(el); const r=el.getBoundingClientRect(), o={bubbles:true,cancelable:true,composed:true,view:window,clientX:r.left+r.width/2,clientY:r.top+r.height/2,button:0};
      el.dispatchEvent(new PointerEvent('pointerdown',o)); el.dispatchEvent(new MouseEvent('mousedown',o)); if(isEdit(el)) el.focus({preventScroll:true});
      el.dispatchEvent(new PointerEvent('pointerup',o)); el.dispatchEvent(new MouseEvent('mouseup',o)); tap(el); return 'ok'; }
  }catch(e){ return 'error'; } return 'none'; };
})();
"""#
}
