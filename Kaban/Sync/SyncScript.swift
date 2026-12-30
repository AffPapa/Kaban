import Foundation

/// Скрипт синхронизатора в отдельном мире (страница его не видит): захват действий ведущего и их повтор у ведомых.
enum SyncScript {
    static let source = #"""
(function(){
  if (window.__kabanSyncApply) return;
  const post=(m)=>{try{window.webkit.messageHandlers.kaban.postMessage(Object.assign({type:'sync'},m));}catch(e){}};
"""# + SecretField.js + PageFinder.js + #"""

  // Повторяется только сделанное человеком: нажатия и ввод, которые страница произвела сама (`el.click()`, свои события),
  // у повторяющих окон произведёт их собственная страница. `loose` — для проверок, где нажимает скрипт.
  let on=false, strict=true, entered=0;
  window.__kabanSync=(v,loose)=>{on=!!v; if(loose!==undefined) strict=!loose;};
  const live=(e)=>on&&(!strict||e.isTrusted);
  // Приметы элемента для окон-близнецов. Не вышло описать — примет нет: действие не должно пропасть молча из-за одной страницы.
  const marks=(el)=>{ try{ return describe(el,true); }catch(e){ return null; } };
  // Пока человек печатает в одном поле, приметы те же.
  let memo=null, memoT=null;
  const hint=(el)=>el===memo?memoT:(memo=el,memoT=marks(el));
  // Чистое место страницы: примет у него нет, такое нажатие повторяется по месту в окне.
  const blank=(el)=>!el||el===document.body||el===document.documentElement;
  document.addEventListener('pointerdown',()=>{ if(on) markSecrets(); },true);
  document.addEventListener('focusin',(e)=>{ if(!on) return; const k=secret(deep(e)); if(k) post({ev:'sensitive',kind:k}); },true);
  window.addEventListener('blur',()=>{ if(on) setTimeout(()=>{ if(on&&inFrame()) post({ev:'frame'}); },0); });
  let st=null;
  window.addEventListener('scroll',()=>{ if(!on) return; clearTimeout(st); st=setTimeout(()=>{
    const d=document.scrollingElement||document.documentElement; const mx=Math.max(1,d.scrollWidth-innerWidth), my=Math.max(1,d.scrollHeight-innerHeight);
    post({ev:'scroll',x:scrollX/mx,y:scrollY/my}); },120); },true);
  // Поле со своим текстом у каждого окна: правки главного окна затёрли бы чужие тексты, поэтому не повторяются,
  // пока поле не опустеет (сообщение отправлено или текст стёрт).
  let own=new WeakSet(), last=null, aim=null, before='', aimT=0;
  const editable=(el)=>isEdit(el)&&!el.disabled&&!el.readOnly&&(el.tagName!=='INPUT'||/^(text|search|email|url|tel|number|)$/.test((el.getAttribute('type')||'').toLowerCase()));
  document.addEventListener('focusin',(e)=>{ last=deep(e); memo=null; },true);
  document.addEventListener('beforeinput',(e)=>{ const el=host(e.target); if(own.has(el)&&!text(el).trim()) own.delete(el); },true);
  // Свой текст печатается в это поле: оно своё с первой буквы, а не с конца вставки — после «Прервать» в нём уже лежит
  // начало личного текста, и следующая правка человека не должна разнести его по остальным окнам. `aimT` — когда Kaban
  // последний раз готовился печатать (буква приходит сразу за ответом страницы): позже ввод в поле — уже человека.
  document.addEventListener('input',(e)=>{ if(aim&&Date.now()-aimT<400&&host(deep(e))===aim&&text(aim)!==before) own.add(aim);
    if(!live(e)) return; const el=deep(e); if(secret(el)) return;
    const h=host(el); if(own.has(h)){ if(text(h).trim()) return; own.delete(h); }
    if(el.type==='checkbox'||el.type==='radio') return;
    if('value' in el||el.isContentEditable) post({ev:'input',t:hint(el),value:text(el)}); },true);
  document.addEventListener('change',(e)=>{ if(!live(e)) return; const el=deep(e);
    if(el.type==='checkbox'||el.type==='radio') post({ev:'check',t:marks(el),checked:!!el.checked});
    else if(el.tagName==='SELECT'&&!secret(el)) post({ev:'input',t:marks(el),value:el.value}); },true);
  document.addEventListener('click',(e)=>{ if(!live(e)||e.metaKey) return; const raw=deep(e); if(raw&&(raw.type==='checkbox'||raw.type==='radio')) return;
    if(e.detail===0&&Date.now()-entered<300) return;                 // «нажатие» кнопки формы от Ввода в поле: его повторит сам Ввод
    const m={ev:'click',rx:e.clientX/innerWidth,ry:e.clientY/innerHeight,ex:0.5,ey:0.5};
    if(!blank(raw)){ const el=pressable(raw), r=el.getBoundingClientRect(), x=(e.clientX-r.left)/r.width, y=(e.clientY-r.top)/r.height; m.t=marks(el);
      if(x>=0&&x<=1&&y>=0&&y<=1){ m.ex=x; m.ey=y; } }                 // нажатие с клавиатуры точки не имеет — тогда середина
    post(m); },true);
  // Клавиша уходит вместе с модификаторами: Shift+Ввод в чате — новая строка, а не отправка. Ввод, которым человек
  // подтверждает набор иероглифов, клавишей страницы не считается.
  document.addEventListener('keydown',(e)=>{ if(!live(e)||e.isComposing||e.keyCode===229||!['Enter','Escape','Tab'].includes(e.key)) return; const el=host(deep(e));
    const mods=(e.shiftKey?'Shift+':'')+(e.ctrlKey?'Ctrl+':'')+(e.altKey?'Alt+':'')+(e.metaKey?'Meta+':'');
    if(e.key==='Enter'&&!mods&&el&&el.tagName==='INPUT'&&el.form&&isEdit(el)) entered=Date.now();
    if(!secret(el)) post({ev:'key',t:blank(el)?null:marks(el),key:mods+e.key}); },true);

  const under=(x,y)=>{ let e=document.elementFromPoint(x,y); while(e&&e.shadowRoot){ const n=e.shadowRoot.elementFromPoint(x,y); if(!n||n===e) break; e=n; } return e; };
  const within=(el,n)=>{ while(n&&n!==el) n=n.parentNode||n.host; return !!n; };
  // Где нажать: та же точка найденного элемента, что и в главном окне. top — что там сверху; пусто — элемент закрыт или не виден.
  // Нажимаемое в другом состоянии (уже нажато, уже раскрыто): нажатие дало бы обратное — пропуск.
  // Элемент закрыт, а на странице открыто окно, которое сайт сам назвал диалогом (`dialog`, `aria-modal`, `role=dialog`):
  // нажатия нет совсем, ни мышью, ни внутри страницы — под окном подтверждения человек нажать не мог бы. Баннер и шапка
  // без таких пометок не мешают: закрытый ими элемент нажимает сама страница (решение KK7).
  const modal=(el)=>[...document.querySelectorAll('dialog[open],[aria-modal="true"],[role=dialog],[role=alertdialog]')].some(d=>visible(d)&&!within(d,el));
  const point=(a)=>{ const el=find(a.t); if(!el) return null; if(a.t.twin&&clash(stateOf(el),a.t.twin.state)) return no('state',el); let r, x, y, top;
    const at=()=>{ r=el.getBoundingClientRect(); x=r.left+r.width*a.ex; y=r.top+r.height*a.ey; top=r.width>0&&r.height>0?under(x,y):null; return x>=0&&y>=0&&x<innerWidth&&y<innerHeight; };
    const mine=(t)=>!t||within(el,t)||within(t,el), free=()=>mine(top)||[...el.getClientRects()].slice(0,8).some(q=>mine(under(q.left+q.width/2,q.top+q.height/2)));
    if(!at()){ el.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'}); at(); }
    if(!free()&&modal(el)) return no('covered',el);
    return {el,top:top&&within(el,top)?top:null,x:x/innerWidth,y:y/innerHeight}; };
  window.__kabanSyncApply=(a)=>{ try{
    if(a.op==='scroll'){const d=document.scrollingElement||document.documentElement;scrollTo(a.x*Math.max(0,d.scrollWidth-innerWidth),a.y*Math.max(0,d.scrollHeight-innerHeight));return true;}
    if(a.op==='where'){ let el=document.activeElement; if((!el||el===document.body)&&last&&last.isConnected) el=last;
      if(inFrame()) return {kind:'frame'}; el=host(el);
      const k=secret(el); if(k) return {kind:k}; return editable(el)?{kind:'ok',t:describe(el,true)}:{kind:'none'}; }
    if(a.op==='aim'){ const el=host(find(a.t)); const k=secret(el); if(k) return k; if(!editable(el)) return 'none';
      if(document.activeElement!==el){ el.focus({preventScroll:false});
        try{ if('value' in el) el.setSelectionRange(el.value.length,el.value.length); else { const r=document.createRange(); r.selectNodeContents(el); r.collapse(false); const s=getSelection(); s.removeAllRanges(); s.addRange(r); } }catch(e){} }
      if(document.activeElement!==el) return 'none'; aim=el; before=text(el); aimT=Date.now(); return 'ok'; }
    if(a.op==='still'){ if(!aim||!aim.isConnected||document.activeElement!==aim) return 'lost'; aimT=Date.now(); return secret(aim)?'pwd':'ok'; }
    if(a.op==='landed'){ if(!aim) return false; const ok=text(aim)!==before; if(ok) own.add(aim); aim=null; return ok; }
    // Нажатие «как мышью» спрашивает точку; элемент закрыт другим — точки нет, нажмёт сама страница.
    if(a.op==='spot'){ const p=point(a); return p&&p.top?{x:p.x,y:p.y}:false; }
    if(a.op==='click'){ if(!a.t){ const t=under(a.rx*innerWidth,a.ry*innerHeight); if(!t) return false; tap(t); return true; }
      const p=point(a); if(!p) return why||false; if(p.el.disabled) return false; tap(p.top||p.el); return true; }
    // Не нашлось — ответом уходит причина (`why`), если она есть: «подпись другая», «число другое».
    const el=a.t?find(a.t):null;
    if(a.op==='input'){ if(!el) return why||false; const list=el.tagName==='SELECT', fits=()=>el.isConnected&&!secret(el)&&(list?el.tagName==='SELECT':isEdit(el));
      if(!fits()) return false;
      // В списке такого варианта нет или он закрыт: выбор остаётся прежним, а не пропадает.
      if(list&&!hasOption(el,a.value)) return false;
      // Сайт мог подменить поле прямо при получении курсора (обычное стало полем пароля, поле убрано): проверка заново.
      el.focus(); if(!fits()) return false;
      put(el,a.value); return !list||el.value===a.value; }
    // Галочка — только галочка: кнопка отправки с тем же `id` не нажимается. Итог — стало ли как в главном окне.
    if(a.op==='check'){ if(!el) return why||false; if(!/^(checkbox|radio)$/.test((el.type||'').toLowerCase())) return false;
      if(el.checked!==a.checked) el.click(); return el.checked===a.checked; }
    if(a.op==='key'){ const t=a.t?el:document.activeElement; if(!t) return a.t&&why||false; press(t,a.key); return true; }
  }catch(e){} return false; };
})();
"""#
}
