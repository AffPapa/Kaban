import Foundation
import WebKit

/// Общий скрипт защиты страницы: подмена отпечатка и защита от утечек мимо прокси одним куском.
/// Одна функция `K` применяется к окну, к окнам фреймов (сразу при вставке фрейма в документ — даже пустой фрейм,
/// srcdoc и ещё не загруженный; см. раздел «фреймы» в конце) и к воркерам: Worker и SharedWorker запускаются через обёртку,
/// которая сначала выполняет тот же код, потом настоящий скрипт.
/// Ограничение WebKit: Service Worker обернуть нельзя (адрес должен быть настоящим файлом сайта) — поэтому в профилях
/// с прокси или маскировкой служба выключается (`ShieldOptions.serviceWorkersOff`). На сайтах со строгой CSP и
/// Trusted Types обёртку воркера не пускает сам сайт: там воркер настоящий, без подмены.
///
/// Скрипт живёт в мире страницы и поэтому странице не верит: всё, чем он пользуется, снято до её кода (правило — в начале `source`).
/// Списков сайтов в нём нет: «разрешено ли этому сайту» отвечает `ShieldAnswerScript` из мира приложения.
enum ShieldScript {
    /// Место для настроек защиты от утечек в скрипте отпечатка (заполняет `compose`).
    static let leakSlot = "null/*KABAN_LG*/"

    /// Место для выключателей вкладки (`ShieldOptions.json`): выключенный Service Worker, уведомления сайтов.
    static let optionsSlot = "null/*KABAN_OPT*/"

    /// Место для меток вкладки (`ShieldTokens`). Пока оно не заполнено, скрипт не делает ничего.
    static let tokenSlot = "null/*KABAN_SEC*/"

    /// Полный скрипт: fp и leak — JSON настроек или nil. Метки вкладки подставляет `compose`.
    static func make(fingerprintJSON fp: String?, leakJSON leak: String?, optionsJSON opt: String? = nil) -> String {
        "(function(){'use strict';(" + core + ")(window," + (fp ?? "null") + "," + (leak ?? leakSlot) + "," + tokenSlot + ",null," + (opt ?? optionsSlot) + ",null);})();"
    }

    /// Скрипт для вкладки: отпечаток профиля (готовый текст из `FingerprintScript.source`) + защита от утечек
    /// + выключатели вкладки + метки вкладки. nil — ставить нечего.
    static func compose(leak: LeakSettings?, fingerprintScript: String?, options: ShieldOptions = ShieldOptions(),
                        tokens: ShieldTokens = .fresh()) -> String? {
        let opt = options.json
        var out: String
        if let fp = fingerprintScript, !fp.isEmpty {
            out = fp
            if let leak { out = out.replacingOccurrences(of: leakSlot, with: LeakGuardScript.json(leak)) }
            if let opt { out = out.replacingOccurrences(of: optionsSlot, with: opt) }
        } else {
            guard leak != nil || opt != nil else { return nil }
            out = make(fingerprintJSON: nil, leakJSON: leak.map { LeakGuardScript.json($0) } ?? "null", optionsJSON: opt)
        }
        return out.replacingOccurrences(of: tokenSlot, with: tokens.json)
    }

    /// Текст скрипта для страниц: `source` без строк-комментариев. Считается один раз за запуск.
    static let core = withoutCommentLines(source)

    /// Убирает строки, которые целиком комментарий (после пробелов сразу `//`). Кода не разбирает: хвостовые комментарии
    /// и `//` внутри строк, адресов и регулярных выражений остаются как есть. Поэтому в `source` нельзя: текст в обратных
    /// кавычках и `/* */` на несколько строк, перенос строки через `\` — за этим следит `ShieldTrimKK8Tests`.
    static func withoutCommentLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// Исходник с пояснениями. В страницу уходит `core`: комментарии здесь русские, а с ними WebKit держит весь текст
    /// по два байта на знак и разбирает их в каждой странице и каждом вложенном окне. Пояснение к строке кода пишется
    /// отдельной строкой над ней, а не в хвосте: хвост остался бы в тексте для страниц.
    static let source = #"""
function K(G,FP,LG,SEC,BASE,OPT,X){'use strict';
// G — глобальный объект (окно, окно фрейма или воркер). FP — отпечаток, LG — защита от утечек, BASE — настоящий адрес воркера.
// SEC — метки вкладки: [знак «окно уже защищено», приставка имён событий моста]. У каждой вкладки они свои, сайт их не знает.
// OPT — выключатели вкладки: sw — Service Worker выключен; ntf — уведомления сайтов работают; ntfw — ответ о разрешении внутри воркера.
// X — только для окна фрейма, которое защищает родитель до прихода документа: via — окно связи с мостом, ua — «человек
// только что действовал» родителя, st — разрешение уведомлений, geo — место разрешено.
// Списков сайтов здесь нет вовсе: «разрешено ли этому сайту» отвечает мир приложения (`ShieldAnswerScript`), и только про сайт самой страницы.
//
// ПРАВИЛО ЭТОГО КОДА. Страница может подменить всё, до чего дотягивается: любые глобальные имена (Object, Array, Event…),
// любые методы и свойства чужих прототипов (call, apply, forEach, indexOf, then, addEventListener, длина массива…),
// обход массивов (for-of, «...», разбор [a,b]=) и поля Object.prototype, в которые «проваливается» чтение и запись
// отсутствующего свойства. Поэтому здесь:
//  1) всё нужное снимается с G один раз, в самом начале, до кода страницы, и дальше зовётся только из своих переменных;
//  2) чужие методы зовутся «развёрнутыми» (uc) или через ap — без обращения к .call/.apply;
//  3) свои объекты настроек, описания свойств, обработчики Proxy и ответы событий — без прототипа (NO), свои списки — без
//     прототипа (LI); списки, которые читает сам движок (части Blob, порты), отдаются своим обходом (seq);
//  4) нет for-of, «...» в вызовах и разбора массивов; нет имён Object, Array, Math, Map, String, Reflect, JSON, Promise…
//     без «G.» — когда эта функция защищает окно фрейма, такие имена принадлежат окну родителя, а его страница уже работала.
// Читать в любой момент можно только то, что страница подменить не в силах: G.document, G.location (и её поля), событие.isTrusted.
if(!SEC)return;
const FnP=G.Function.prototype,MARK=SEC[0],EVP=SEC[1];let FTS;
// Знак окна предъявляется только своему окну и только экземпляру, который поставил сам WebKit (X нет). Окну, которое
// защищает родитель (X есть), знак не предъявляется вовсе: код страницы мог сработать в нём раньше защиты, подменить
// toString и получить знак как this. «Уже защищено» там решает родитель, не спрашивая само окно (см. shielded ниже).
try{FTS=FnP.toString;if(!X&&FTS.call(MARK)===MARK){
  // Окно уже защищено (защитил родитель при вставке фрейма), а документ в нём новый: наблюдатели — на новый документ.
  try{if(typeof G.document==='object')FTS.call(MARK+'+doc');}catch(e){}return;}}catch(e){}
if(typeof FTS!=='function')return;
// --- всё, чем пользуется код ниже: снято сейчас
const O=G.Object,R=G.Reflect,M=G.Math,Str=G.String,Num=G.Number,ArrC=G.Array,PX=G.Proxy,SPc=G.Promise,MapC=G.Map,WMc=G.WeakMap,WSc=G.WeakSet;
const ap=R.apply,RC=R.construct,uc=FnP.bind.bind(FnP.call),U=(f)=>typeof f==='function'?uc(f):null;
const oc=O.create,gPO=O.getPrototypeOf,sPO=O.setPrototypeOf,dP=O.defineProperty,gOPD=O.getOwnPropertyDescriptor,gOPN=O.getOwnPropertyNames,oFreeze=O.freeze,oAssign=O.assign;
const hasOwn=uc(O.prototype.hasOwnProperty),isArr=ArrC.isArray,arrOf=ArrC.of,arrFrom=ArrC.from,fts=uc(FTS);
// объект без прототипа
const NO=()=>oc(null);
// свой список без прототипа: запись по номеру не уходит в чужой сеттер
const LI=()=>{const a=[];sPO(a,null);return a;};
const nz=(o)=>{if(o&&typeof o==='object'){sPO(o,null);return o;}return null;};
// описание свойства, без прототипа
const D=(o,k)=>{const d=gOPD(o,k);return d?sPO(d,null):undefined;};
const dval=(v,w,e,c)=>{const d=NO();d.value=v;d.writable=w;d.enumerable=e;d.configurable=c;return d;};
const dacc=(g,s,e,c)=>{const d=NO();d.get=g;d.set=s;d.enumerable=e;d.configurable=c;return d;};
const each=(l,f)=>{for(let i=0;i<l.length;i++)f(l[i],i);};
const cpArgs=(a)=>{const b=LI();for(let i=0;i<a.length;i++)b[i]=a[i];return b;};
const ownerOf=(o,k)=>{while(o&&!hasOwn(o,k))o=gPO(o);return o;};
// родная функция чтения свойства, развёрнутая: getOf(прототип, имя)(объект)
const getOf=(P,k)=>{try{const o=ownerOf(P,k),d=o&&D(o,k);return d&&typeof d.get==='function'?uc(d.get):null;}catch(e){return null;}};
const SymIt=G.Symbol.iterator;
// Список для движка (части Blob, порты события): обход свой, а не Array.prototype[Symbol.iterator], который страница может подменить.
const seq=(l)=>{const s=NO(),it=NO();let i=0;it.next=()=>{const r=NO();if(i<l.length){r.done=false;r.value=l[i++];}else{r.done=true;r.value=undefined;}return r;};s[SymIt]=()=>it;return s;};
const SPr=Str.prototype,sIdx=uc(SPr.indexOf),sSlice=uc(SPr.slice),sLow=uc(SPr.toLowerCase),sTrim=uc(SPr.trim),sPad=uc(SPr.padStart),sCode=uc(SPr.charCodeAt);
const sHas=(s,x)=>sIdx(s,x)>=0,sStarts=(s,x)=>sSlice(s,0,x.length)===x;
const rxExec=uc(G.RegExp.prototype.exec),rxT=(re,s)=>{re.lastIndex=0;return rxExec(re,s)!==null;};
const rxRep=(re,s,fn)=>{let out='',last=0,m;re.lastIndex=0;
  while((m=rxExec(re,s))!==null){out+=sSlice(s,last,m.index)+fn(m);last=m.index+m[0].length;if(m[0]==='')re.lastIndex++;}
  return out+sSlice(s,last);};
const split=(s,sep)=>{const l=LI();let i=0;for(;;){const j=sIdx(s,sep,i);if(j<0){l[l.length]=sSlice(s,i);return l;}l[l.length]=sSlice(s,i,j);i=j+sep.length;}};
const wmGet=uc(WMc.prototype.get),wmSet=uc(WMc.prototype.set),wmHas=uc(WMc.prototype.has),wmDel=uc(WMc.prototype.delete),wsAdd=uc(WSc.prototype.add),wsHas=uc(WSc.prototype.has);
const mGet=uc(MapC.prototype.get),mSet=uc(MapC.prototype.set),mHas=uc(MapC.prototype.has),mDel=uc(MapC.prototype.delete),mClear=uc(MapC.prototype.clear),mEach=uc(MapC.prototype.forEach);
const mMax=M.max,mMin=M.min,mFloor=M.floor,mAbs=M.abs,mRound=M.round,imul=M.imul,mRand=M.random;
const JSs=G.JSON.stringify,JSp=G.JSON.parse,J=(v)=>JSs(v===undefined?null:v);
const pThen=uc(SPc.prototype.then),pResF=SPc.resolve,pRejF=SPc.reject,pResolve=(v)=>ap(pResF,SPc,[v]),pReject=(e)=>ap(pRejF,SPc,[e]);
const sT=G.setTimeout,cT=G.clearTimeout,later=(f,ms)=>ap(sT,G,[f,ms]),unlater=(t)=>{ap(cT,G,[t]);};
const TEc=G.TypeError,URLc=G.URL,dateNow=G.Date.now,ORIGIN=G.origin;
const ETp=G.EventTarget&&G.EventTarget.prototype,aEL=ETp&&uc(ETp.addEventListener),dE=ETp&&uc(ETp.dispatchEvent);
const Evc=G.Event,MEc=G.MessageEvent,evStop=Evc&&uc(Evc.prototype.stopImmediatePropagation),evPrevent=Evc&&uc(Evc.prototype.preventDefault);
const leiGet=MEc&&getOf(MEc.prototype,'lastEventId'),meData=MEc&&getOf(MEc.prototype,'data'),mePorts=MEc&&getOf(MEc.prototype,'ports');
const uHref=URLc&&getOf(URLc.prototype,'href'),uOrigin=URLc&&getOf(URLc.prototype,'origin'),uProto=URLc&&getOf(URLc.prototype,'protocol');
const canc=NO();canc.cancelable=true;const onceOpt=NO();onceOpt.once=true;const obsAll=NO();obsAll.childList=true;obsAll.subtree=true;
// Узлов за раз больше этого — быстрее один раз спросить документ, чем каждый узел.
const MANY=64;
FP=nz(FP);LG=nz(LG);OPT=nz(OPT);X=nz(X);
const isWin=typeof G.document==='object'&&G.document!==null;
// только в окне: узлы документа
const DOCp=isWin&&G.Document?G.Document.prototype:null,ELp=isWin&&G.Element?G.Element.prototype:null,NDp=isWin&&G.Node?G.Node.prototype:null;
const MOc=isWin?G.MutationObserver:null,moObs=MOc&&uc(MOc.prototype.observe),moDisc=MOc&&uc(MOc.prototype.disconnect),mrAdded=isWin&&G.MutationRecord?getOf(G.MutationRecord.prototype,'addedNodes'):null;
const nlLen=isWin&&G.NodeList?getOf(G.NodeList.prototype,'length'):null,gNT=NDp&&getOf(NDp,'nodeType'),gBase=NDp&&getOf(NDp,'baseURI'),gLN=ELp&&getOf(ELp,'localName'),elRemove=ELp&&uc(ELp.remove),elSet=ELp&&uc(ELp.setAttribute);
const qsaD=DOCp&&U(DOCp.querySelectorAll),qsaE=ELp&&U(ELp.querySelectorAll),qsaF=isWin&&G.DocumentFragment?U(G.DocumentFragment.prototype.querySelectorAll):null,gAttr=ELp&&U(ELp.getAttribute);
const HREF0=isWin?null:(()=>{try{return BASE||G.location.href;}catch(e){return BASE||'';}})();
const baseHref=()=>{try{return isWin?gBase(G.document):HREF0;}catch(e){return BASE||'';}};
// Окно связи с мостом приложения и «человек только что действовал»: свои, а у окна, защищённого родителем до прихода
// документа (моста в нём нет), — родительские.
const VIA=(X&&X.via)||G;
const UA0=X&&X.via?X.ua:(isWin?(()=>{try{return G.navigator.userActivation||null;}catch(e){return null;}})():null);
const uaGet=isWin&&G.UserActivation?getOf(G.UserActivation.prototype,'isActive'):null;
// Уведомления сайтов — только в окне с защищённым адресом (на http Safari и сам отвечает «отказано»); свои страницы не трогаем.
const NTF=!!(OPT&&OPT.ntf)&&isWin&&G.isSecureContext===true&&typeof G.Notification==='function'&&(()=>{try{return G.location.protocol!=='kaban:';}catch(e){return true;}})();
// В профиле без прокси и маскировки скрипт стоит только ради уведомлений: где они не работают, не меняется ничего.
if(!FP&&!LG&&!(OPT&&(OPT.sw||OPT.ntfw))&&!NTF)return;
// --- подменённые функции выглядят как родные: имя, длина, без prototype, тот же toString — и из другого фрейма тоже
const NS=new WMc();
const REDOC=MARK+'+doc',docHooks=LI();
// Ошибка, прошедшая через подменённую функцию: строки этого скрипта из её следа убираются — как будто функция родная.
const SRC='user-script:',rxLoc=/@(.*):(\d+):(\d+)$/,rxPos=/:\d+:\d+$/;
const tidy=(e)=>{try{if(e&&typeof e==='object'){const sd=D(e,'stack'),st=sd&&sd.value;
  if(typeof st==='string'&&sHas(st,SRC)){const ls=split(st,'\n');let out='',n=0,first='';
    for(let i=0;i<ls.length;i++){const l=ls[i];if(sHas(l,SRC))continue;out+=(n++?'\n':'')+l;if(!first&&rxT(rxPos,l))first=l;}
    e.stack=out;
    const su=D(e,'sourceURL');if(su&&typeof su.value==='string'&&sHas(su.value,SRC)){const m=rxExec(rxLoc,first);
      if(m){e.sourceURL=m[1];e.line=+m[2];e.column=+m[3];}else{delete e.sourceURL;delete e.line;delete e.column;}}}}}catch(x){}return e;};
const nat=(n)=>'function '+n+'() {\n    [native code]\n}';
const fix=(f)=>{try{if(gPO(f)!==FnP)sPO(f,FnP);}catch(e){}return f;};
// Подмена отвечает на toString, имя и длину тем же, чем родная функция (текст — с неё самой, а не собранный по имени).
const natLike=(f,o)=>{try{wmSet(NS,f,wmGet(NS,o)||fts(o));const n=D(o,'name'),l=D(o,'length');
  if(n)dP(f,'name',dval(n.value,false,false,true));if(l)dP(f,'length',dval(l.value,false,false,true));}catch(e){}return f;};
const toStr=fix(({toString(){
  if(this===MARK)return MARK;
  if(this===REDOC){for(let i=0;i<docHooks.length;i++){try{docHooks[i]();}catch(e){}}return MARK;}
  const s=wmGet(NS,this);if(s!==undefined)return s;
  // функция из другого фрейма: спрашиваем toString её собственного мира (у конструкторов цепочка идёт через EventTarget и т.п.)
  if(typeof this==='function'){try{let p=gPO(this);
    for(let i=0;p&&i<16;i++,p=gPO(p)){if(p===FnP)break;const c=typeof p==='function'&&p.constructor;
      if(c&&c.prototype===p&&c.name==='Function'){const t=p.toString;if(typeof t==='function'&&t!==toStr)return ap(t,this,[]);break;}}}catch(e){}}
  try{return fts(this);}catch(e){throw tidy(e);}}}).toString);
wmSet(NS,toStr,nat('toString'));
try{dP(FnP,'toString',dval(toStr,true,false,true));}catch(e){}
const asNative=(impl,name,len)=>{const f=fix(({[name](...a){try{return ap(impl,this,a);}catch(e){throw tidy(e);}}})[name]);
  try{dP(f,'length',dval(len,false,false,true));}catch(e){}wmSet(NS,f,nat(name));return f;};
// fn(объект, родноеЧтение) — родное чтение уже развёрнуто: og(объект)
const getterRaw=(obj,prop,fn)=>{try{const o=ownerOf(obj,prop);if(!o)return;const d=D(o,prop);if(!d||!d.get)return;const og=uc(d.get);
  const g=fix(D({get [prop](){try{return fn(this,og);}catch(e){throw tidy(e);}}},prop).get);
  natLike(g,d.get);
  dP(o,prop,dacc(g,d.set,d.enumerable,d.configurable));}catch(e){}};
// fn(родноеЗначение, объект)
const getter=(obj,prop,fn)=>getterRaw(obj,prop,(self,og)=>fn(og(self),self));
// fn(объект, новоеЗначение) — что записать на самом деле
const setter=(P,prop,fn)=>{const d=D(P,prop);if(!d||typeof d.set!=='function')return;const os=uc(d.set);
  const f=fix(D({set [prop](v){try{os(this,fn(this,v));}catch(e){throw tidy(e);}}},prop).set);
  natLike(f,d.set);dP(P,prop,dacc(d.get,f,d.enumerable,d.configurable));};
// wrap(o, raw): o — родной метод, развёрнутый: o(объект, …); raw — он же как есть (для ap(raw, объект, arguments))
const method=(obj,name,wrap)=>{try{const o=ownerOf(obj,name);if(!o)return;const d=D(o,name);const orig=d&&d.value;if(typeof orig!=='function')return;
  const f=natLike(asNative(wrap(uc(orig),orig),name,orig.length),orig);dP(o,name,dval(f,d.writable,d.enumerable,true));}catch(e){}};
// Обработчик Proxy — без прототипа: иначе «ловушки» get/has/… страница подложила бы через Object.prototype и достала родной конструктор.
const H=(c,a)=>{const h=NO();
  if(c)h.construct=function(T,args,NT){try{return c(T,args,NT);}catch(e){throw tidy(e);}};
  if(a)h.apply=function(T,th,args){try{return a(T,th,args);}catch(e){throw tidy(e);}};return h;};
const wrapCtor=(owner,name,h)=>{try{const T0=owner&&owner[name];if(typeof T0!=='function')return null;
  const P=new PX(T0,h);wmSet(NS,P,wmGet(NS,T0)||fts(T0));
  const pd=D(T0,'prototype');if(pd&&pd.value)dP(pd.value,'constructor',dval(P,true,false,true));
  const d=D(owner,name);
  dP(owner,name,dval(P,d?d.writable!==false:true,d?!!d.enumerable:false,true));return P;}catch(e){return null;}};

// ================= ответы мира приложения =================
// «Разрешено ли этому сайту» скрипт спрашивает у мира приложения событием, которое можно отменить: отменили — «да».
// Имя события сайту неизвестно; отвечающий сам берёт сайт страницы у WebKit, поэтому узнать можно только про свой сайт.
// Кто из двух (этот скрипт или ответчик) окажется в документе раньше — не важно: ответчик, появившись, даёт знак «hello».
const askApp=(what)=>{try{return !dE(G,new Evc(EVP+':q-'+what,canc));}catch(e){return false;}};
const answers=LI();
let geoOK=!!(X&&X.geo);
const sync=()=>{if(!askApp('here'))return;for(let i=0;i<answers.length;i++){try{answers[i]();}catch(e){}}};
const hello=()=>{try{aEL(G,EVP+':hello',sync);}catch(e){}sync();};
const APP=isWin&&!!aEL&&!!Evc&&!!EVP;
if(APP)docHooks[docHooks.length]=hello;

// ================= защита от утечек мимо прокси =================
// Что искать в узлах, попадающих в документ (смотрит раздел «фреймы»): object и embed заводят окна, остальное добавляет
// и обезвреживает защита от подсказок: tame — узел, tameHTML — готовый HTML.
let SEL='object,embed',tame=null,tameHTML=null;
if(LG){
  if(LG.dns&&isWin){
    // S — к строке, как движок: у Symbol — ошибка
    const S=(v)=>`${v}`,isLink=(n)=>{try{return gLN(n)==='link';}catch(e){return false;}};
    // Слово-подсказка уходит, остальное («icon dns-prefetch») и сам узел остаются: на место удалённого узла сайт мог рассчитывать.
    const hint=/(^|\s)(dns-prefetch|preconnect|prerender|prefetch)(?=\s|$)/gi,noHint=(s)=>rxT(hint,s)?sTrim(rxRep(hint,s,()=>' ')):s;
    // Правила «загрузить заранее» (Safari 27.3+): узел с ними снимается. Где движок их не знает, это обычные данные — не трогаем.
    const SCc=G.HTMLScriptElement,spec=(()=>{try{return SCc.supports('speculationrules')===true;}catch(e){return false;}})();
    SEL+=',link[rel]';if(spec)SEL+=',script[type="speculationrules" i]';
    tame=(n,l)=>{if(l==='link'){const r=gAttr(n,'rel')||'',s=noHint(r);if(s!==r)elSet(n,'rel',s);}
      else if(spec&&l==='script'&&sLow(gAttr(n,'type')||'')==='speculationrules'){elSet(n,'type','text/plain');elRemove(n);}};
    // Готовый HTML (innerHTML, document.write…): движок читает подсказку при вставке, наблюдатель уже опоздал бы.
    const word=/dns-prefetch|preconnect|prerender|prefetch/i,tag=/<link(?=[\s\/])(?:[^>"']|"[^"]*"|'[^']*')*>/gi,relIn=/([\s"'\/]rel\s*=\s*)("[^"]*"|'[^']*'|[^\s"'>]+)/i;
    tameHTML=(h)=>typeof h==='string'&&rxT(word,h)?rxRep(tag,h,m=>{const t=m[0],r=rxExec(relIn,t);if(!r)return t;
      const q=r[2][0]==='"'||r[2][0]==="'",v=q?sSlice(r[2],1,-1):r[2],c=noHint(v);
      return c===v?t:sSlice(t,0,r.index)+r[1]+'"'+c+'"'+sSlice(t,r.index+r[0].length);}):h;
    // Имя и значение приводятся к строке один раз (и в том же порядке, что у движка): объект со своим toString
    // не увидит лишнего обращения.
    // мало аргументов — ошибку скажет движок
    method(ELp,'setAttribute',(o,raw)=>function(k,v){if(arguments.length<2)return ap(raw,this,arguments);
      if(isLink(this)){k=S(k);v=S(v);if(sLow(k)==='rel')v=noHint(v);}return o(this,k,v);});
    method(ELp,'setAttributeNS',(o,raw)=>function(ns,k,v){if(arguments.length<3)return ap(raw,this,arguments);
      if(isLink(this)){if(ns!=null)ns=S(ns);k=S(k);v=S(v);if(k==='rel')v=noHint(v);}return o(this,ns,k,v);});
    // Готовый узел свойства (setAttributeNode): слово убирается из него до вставки.
    const ATp=G.Attr&&G.Attr.prototype,atName=ATp&&getOf(ATp,'name'),atVal=ATp&&getOf(ATp,'value'),atD=ATp&&D(ATp,'value'),atSet=atD&&U(atD.set);
    const byNode=(any)=>(o,raw)=>function(a){try{if((any||isLink(this))&&atName(a)==='rel'){const v=atVal(a),s=noHint(v);if(s!==v)atSet(a,s);}}catch(e){}
      return ap(raw,this,arguments);};
    if(atSet){each(['setAttributeNode','setAttributeNodeNS'],n=>method(ELp,n,byNode(false)));
      // чей это список свойств, по нему самому не видно — смотрим только на имя
      if(G.NamedNodeMap)each(['setNamedItem','setNamedItemNS'],n=>method(G.NamedNodeMap.prototype,n,byNode(true)));
      // …и запись в узел, который уже стоит у ссылки: attr.value = '…'.
      const own=getOf(ATp,'ownerElement');setter(ATp,'value',(self,v)=>atName(self)==='rel'&&isLink(own(self))?noHint(S(v)):v);
      // …и та же запись унаследованными свойствами узла: attr.nodeValue = '…', attr.textContent = '…'. Остальным узлам
      // (текст, элементы) значение уходит как есть; null у узла свойства — пустая строка, её пишет сам движок.
      if(NDp&&gNT)each(['nodeValue','textContent'],k=>setter(NDp,k,(self,v)=>{let t=0;try{t=gNT(self);}catch(e){}
        return t===2&&v!=null&&atName(self)==='rel'&&isLink(own(self))?noHint(S(v)):v;}));}
    // То же для записи link.rel = '…': иначе подсказка сработала бы раньше, чем наблюдатель увидит вставленный узел.
    const LKp=G.HTMLLinkElement&&G.HTMLLinkElement.prototype;
    if(LKp)setter(LKp,'rel',(self,v)=>noHint(Str(v)));
    // И для списка слов link.relList. Чей список, по нему самому не видно, поэтому запоминается, что отдано ссылкам.
    const TLp=G.DOMTokenList&&G.DOMTokenList.prototype;
    if(LKp&&TLp){const rels=new WSc(),one=(t)=>noHint(t)==='',tlHas=uc(TLp.contains),tlDel=uc(TLp.remove);
      getterRaw(LKp,'relList',(self,og)=>{const l=og(self);wsAdd(rels,l);return l;});
      method(TLp,'add',(o,raw)=>function(){if(!wsHas(rels,this))return ap(raw,this,arguments);
        const a=LI();for(let i=0;i<arguments.length;i++){const t=S(arguments[i]);if(t===''||!one(t))a[a.length]=t;}return ap(raw,this,a);});
      method(TLp,'toggle',(o,raw)=>function(t,on){if(!arguments.length||!wsHas(rels,this))return ap(raw,this,arguments);
        t=S(t);const add=on===undefined?!tlHas(this,t):!!on;return add&&t!==''&&one(t)?true:on===undefined?o(this,t):o(this,t,on);});
      method(TLp,'replace',(o,raw)=>function(a,b){if(arguments.length<2||!wsHas(rels,this))return ap(raw,this,arguments);
        a=S(a);b=S(b);if(b===''||!one(b))return o(this,a,b);const had=tlHas(this,a);tlDel(this,a);return had;});
      setter(TLp,'value',(self,v)=>wsHas(rels,self)?noHint(S(v)):v);}
  }
  // WebTransport ходит по UDP мимо прокси: убираем всё семейство (и в воркерах) — как в Safari, где его ещё нет
  if(LG.wt){try{const ks=gOPN(G);for(let i=0;i<ks.length;i++){if(sStarts(ks[i],'WebTransport')){try{delete G[ks[i]];}catch(e){}}}}catch(e){}}
  // Ключи доступа: объекты остаются, как в Safari; запрос отвечает «пользователь отменил»
  if(LG.wa&&isWin){
    const CC=G.CredentialsContainer&&G.CredentialsContainer.prototype,DEx=G.DOMException;
    if(CC)each(['get','create'],n=>method(CC,n,(o,raw)=>function(opt){if(opt&&typeof opt==='object'&&'publicKey' in opt)
      return pReject(new DEx('This request has been cancelled by the user.','NotAllowedError'));return ap(raw,this,arguments);}));
    const PKC=G.PublicKeyCredential;
    if(PKC)each(['isUserVerifyingPlatformAuthenticatorAvailable','isConditionalMediationAvailable'],n=>method(PKC,n,()=>function(){return pResolve(false);}));
  }
  // WebRTC остаётся на месте (у Safari он есть всегда), но адресов не собирает: без серверов STUN/TURN и только «relay».
  // Настройки отдаются движку объектом без прототипа со своими полями: ни геттер, ни сеттер из Object.prototype страницы
  // до них не дотянется. iceServers — своё поле со значением undefined, то есть «серверов нет» (массив движок обходил бы
  // обходом массивов, который страница может подменить).
  if(LG.rtc&&isWin&&typeof G.RTCPeerConnection==='function'){
    const RP=G.RTCPeerConnection.prototype,user=new WMc();
    const safe=(c)=>{const o=NO();if(c&&typeof c==='object')oAssign(o,c);
      dP(o,'iceServers',dval(undefined,true,true,true));dP(o,'iceTransportPolicy',dval('relay',true,true,true));return o;};
    method(RP,'setConfiguration',(o)=>function(c){const r=o(this,safe(c));if(c&&typeof c==='object')wmSet(user,this,c);return r;});
    method(RP,'getConfiguration',(o)=>function(){const r=o(this);const u=wmGet(user,this);
      try{dP(r,'iceTransportPolicy',dval((u&&u.iceTransportPolicy)||'all',true,true,true));
        dP(r,'iceServers',dval(ap(arrFrom,ArrC,[(u&&u.iceServers)||arrOf(),(s)=>oAssign(O(),s)]),true,true,true));}catch(e){}return r;});
    wrapCtor(G,'RTCPeerConnection',H((T,a,NT)=>{const c=a.length?a[0]:undefined;const pc=RC(T,[safe(c)],NT);if(c&&typeof c==='object')wmSet(user,pc,c);return pc;}));
  }
}

// ================= Service Worker: в профиле с прокси или маскировкой службы выключены =================
// Подменить значения внутри службы нельзя, поэтому её не дают поставить: регистрация отвечает так же, как WebKit
// при незагрузившемся скрипте службы (TypeError «Script … load failed», только своё свойство message) —
// сайт уходит в свой запасной путь. Чужой адрес и прочие заведомые отказы отвечает сам движок.
if(OPT&&OPT.sw&&G.ServiceWorkerContainer){
  const SC=G.ServiceWorkerContainer.prototype,ctl=getOf(SC,'controller');
  // «это настоящий объект служб»: родное чтение свойства на чужом объекте бросает ошибку
  const mine=(t)=>{try{ctl(t);return true;}catch(e){return false;}};
  const never=new SPc(()=>{});let sn=0;
  method(SC,'register',(o,raw)=>function(u){
    if(!mine(this)||!arguments.length)return ap(raw,this,arguments);
    let abs;try{const Uo=new URLc(Str(u),baseHref()),pr=uProto(Uo);
      if((pr!=='http:'&&pr!=='https:')||uOrigin(Uo)!==ORIGIN)return ap(raw,this,arguments);abs=uHref(Uo);}catch(e){return ap(raw,this,arguments);}
    return new SPc((res,rej)=>{later(()=>{const e=new TEc('Script '+abs+' load failed');
      try{delete e.line;delete e.column;delete e.sourceURL;delete e.stack;}catch(x){}rej(e);},25+(sn++*37)%60);});});
  method(SC,'getRegistration',(o,raw)=>function(){return mine(this)?pResolve(undefined):ap(raw,this,arguments);});
  method(SC,'getRegistrations',(o,raw)=>function(){return mine(this)?pResolve(arrOf()):ap(raw,this,arguments);});
  getterRaw(SC,'ready',(self,og)=>mine(self)?never:og(self));
  getterRaw(SC,'controller',(self,og)=>mine(self)?null:og(self));
}
// Страница «Что видит сайт» (только kaban://, сайтам не видно): что включено в этом профиле.
if(isWin){try{if(G.location.protocol==='kaban:'){const v=O();v.sw=!!(OPT&&OPT.sw);v.fp=!!FP;v.leak=!!LG;dP(G,'kabanShield',dval(oFreeze(v),false,false,true));}}catch(e){}}

// ================= уведомления сайтов =================
// У WKWebView объект Notification есть, но на запрос разрешения он сразу отвечает «отказано», а показа нет. Здесь
// разрешение отвечает как в Safari («не решено», пока человек не ответил), запрос уходит в карточку вопроса вкладки
// (до самого WebKit он не доходит — иначе тот навсегда записал бы «отказано»), показ — в уведомления
// macOS. Связь с приложением — события окна с именем, которого сайт не знает (их слушает мост в своём мире):
// данные идут строкой в поле lastEventId — оно одинаково читается в обоих мирах. Родные функции и события сохранены
// до кода страницы. Свойства, имена и toString — как у родных: объект и прототип остаются настоящими.
// Чего нет: события «показано», «нажали» и «закрыли» создаёт скрипт, поэтому у них isTrusted=false (у Safari — true).
const permName=(st)=>st==='default'?'prompt':st;
// Разрешение — свойство-значение самого Notification (так его отдаёт WebKit): пишем значение тем же видом свойства.
const permSet=(Nf,st)=>{try{dP(Nf,'permission',dval(st,false,true,true));}catch(e){}};
// navigator.permissions отвечает тем же, что Notification.permission («notifications» и «push» — одно разрешение).
const permHook=(cur)=>{const PSp=G.PermissionStatus&&G.PermissionStatus.prototype,PRp=G.Permissions&&G.Permissions.prototype;if(!PSp||!PRp)return;
  const ours=new WSc(),psName=getOf(PSp,'name');
  getterRaw(PSp,'state',(self,og)=>wsHas(ours,self)?permName(cur()):og(self));
  // Чьё это разрешение — по родному имени у самого ответа: запрос страницы (d.name) второй раз не читается.
  method(PRp,'query',(o,raw)=>function(d){const p=ap(raw,this,arguments);
    if(psName)return pThen(p,s=>{try{const n=psName(s);if(n==='notifications'||n==='push')wsAdd(ours,s);}catch(e){}return s;});
    let hit=false;try{const n=!!d&&d.name;hit=n==='notifications'||n==='push';}catch(e){}
    return hit?pThen(p,s=>{try{wsAdd(ours,s);}catch(e){}return s;}):p;});};
let ntfNow=null;
if(NTF){
  const N0=G.Notification,NP=N0.prototype,repErr=G.reportError;
  const tGet=getOf(NP,'title'),bGet=getOf(NP,'body'),gGet=getOf(NP,'tag'),sGet=getOf(NP,'silent');
  // «Человек только что действовал на странице» — по окну связи: у пустого фрейма это состояние общее с родителем.
  // (Мост в своём мире проверяет то же ещё раз и странице не верит.)
  const active=()=>{try{return UA0&&uaGet?!!uaGet(UA0):true;}catch(e){return true;}};
  // Чьё решение: сайта этого окна — его сообщает мир приложения; окну, защищённому родителем, достаётся нынешний ответ родителя (сайт тот же).
  let state=(X&&X.st)||'default';
  // «Не решено» WebKit отвечает и сам; решение человека записываем значением свойства.
  const setState=(st)=>{state=st;permSet(N0,st);};if(state!=='default')permSet(N0,state);
  ntfNow=()=>state;
  const OUT=EVP+':ntf',IN=EVP+':ntf-in',RID=sSlice(Str(mRand()),2,12);
  let ready=VIA!==G,seqN=0,askID=null,asking=false,q=LI();const waiting=LI();
  const emit=(s)=>{try{const d=NO();d.lastEventId=s;dE(VIA,new MEc(OUT,d));}catch(e){}};
  // До прихода моста (он ставится в конце разбора документа) сообщения ждут в очереди.
  const send=(o)=>{const s=J(o);if(ready)emit(s);else if(q.length<32)q[q.length]=s;};
  const mk=(t,id)=>{const o=NO();o.t=t;o.id=id;return o;};
  const live=new MapC(),ids=new WMc(),order=LI();let head=0;
  const fire=(n,type,can)=>{try{dE(n,can?new Evc(type,canc):new Evc(type));}catch(e){}};
  const soon=(f)=>{later(f,0);};
  // Решение сменилось — сообщаем вложенным окнам того же сайта (чужой сайт недоступен: там своё решение).
  const down=(st)=>{try{const o=NO();o.t='state';o.state=st;const d=NO();d.lastEventId=J(o);
    for(let i=0;i<64;i++){const w=G[i];if(!w)break;try{dE(w,new MEc(IN,d));}catch(e){}}}catch(e){}};
  const learn=(st)=>{if(st!==state){setState(st);down(st);}};
  answers[answers.length]=()=>learn(askApp('na')?'granted':askApp('nd')?'denied':'default');
  const onIn=(e)=>{let m;try{m=nz(JSp(leiGet(e)));}catch(x){return;}if(!m)return;const t=m.t,st=m.state;
    if(t==='ready'){if(ready)return;ready=true;const l=q;q=LI();for(let i=0;i<l.length;i++)emit(l[i]);return;}
    if(t==='perm'){if((st==='granted'||st==='denied')&&!m.soft)learn(st);
      if(m.id!==askID)return;askID=null;asking=false;const l=cpArgs(waiting);waiting.length=0;
      const v=(st==='granted'||st==='denied')?st:'default';for(let i=0;i<l.length;i++){try{l[i](v);}catch(x){}}return;}
    if(t==='state'){if(st==='granted'||st==='denied'||st==='default')learn(st);return;}
    const n=mGet(live,m.id);if(!n)return;
    if(t==='click')fire(n,'click',true);
    else if(t==='closed'){mDel(live,m.id);fire(n,'close',false);}};
  const listen=()=>{try{aEL(VIA,IN,onIn);}catch(e){}};listen();docHooks[docHooks.length]=listen;
  // Запрос разрешения. Как в Safari: уже решено — тот же ответ; без действия человека на странице — «отказано»
  // (само разрешение остаётся «не решено»); иначе — вопрос человеку во вкладке. Сначала старый обратный вызов, потом обещание.
  method(N0,'requestPermission',(o,raw)=>function(cb){
    if(cb!==undefined&&cb!==null&&typeof cb!=='function')return ap(raw,this,arguments);
    return new SPc((res)=>{
      const done=(v)=>{if(typeof cb==='function'){try{cb(v);}catch(e){try{ap(repErr,G,[e]);}catch(x){}}}res(v);};
      if(state!=='default'){soon(()=>done(state));return;}
      if(!active()){soon(()=>done('denied'));return;}
      waiting[waiting.length]=done;
      if(!asking){asking=true;askID=RID+':'+(++seqN);send(mk('ask',askID));}});});
  // Показ. Объект создаёт сам WebKit (он же проверяет аргументы). Своего разрешения у WebKit нет, поэтому он пришлёт
  // событие «ошибка»: наш обработчик стоит первым и гасит его; вместо него — «показано». Нет разрешения человека —
  // ничего не трогаем: ошибка от WebKit та же, что у Safari.
  const fill=(o,n)=>{try{o.title=Str(tGet(n));o.body=Str(bGet(n));o.tag=Str(gGet(n));o.silent=sGet?sGet(n)===true:false;}catch(e){}return o;};
  const adopt=(n)=>{const id=RID+':'+(++seqN);mSet(live,id,n);wmSet(ids,n,id);order[order.length]=id;
    if(order.length-head>64){mDel(live,order[head]);order[head++]=0;}
    let eaten=false;try{aEL(n,'error',(e)=>{if(!eaten&&e.isTrusted){eaten=true;evStop(e);}});}catch(e){}
    send(fill(mk('show',id),n));soon(()=>{if(mHas(live,id))fire(n,'show',false);});};
  wrapCtor(G,'Notification',H((T,a,NT)=>{const n=RC(T,a,NT);if(state==='granted'){try{adopt(n);}catch(e){}}return n;}));
  method(NP,'close',(o,raw)=>function(){const id=wmGet(ids,this);if(id===undefined||!mHas(live,id))return ap(raw,this,arguments);
    mDel(live,id);send(mk('close',id));const n=this;soon(()=>fire(n,'close',false));});
  // Уведомление через зарегистрированную службу сайта (окно): показываем так же; нажатие просто открывает вкладку.
  const SRp=G.ServiceWorkerRegistration&&G.ServiceWorkerRegistration.prototype,srScope=SRp&&getOf(SRp,'scope');
  if(SRp&&srScope&&typeof SRp.showNotification==='function')method(SRp,'showNotification',(o,raw)=>function(){
    let own=false;try{if(state==='granted'&&arguments.length>0){srScope(this);own=true;}}catch(e){}
    if(!own)return ap(raw,this,arguments);
    const a0=arguments[0],a1=arguments[1];
    return new SPc((res,rej)=>{let n;try{n=RC(N0,a1===undefined?[a0]:[a0,a1]);}catch(e){rej(tidy(e));return;}
      send(fill(mk('show',RID+':'+(++seqN)),n));res(undefined);});});
  permHook(()=>state);
}
// В воркере страницы: разрешение отвечает тем же, что в окне на момент запуска воркера.
if(!isWin&&OPT&&OPT.ntfw&&typeof G.Notification==='function'){const ws=Str(OPT.ntfw);
  if(ws!=='default')permSet(G.Notification,ws);permHook(()=>ws);}

// ================= отпечаток =================
if(FP){
const C=FP;
const rnd=(a)=>{a=(a+0x6D2B79F5)>>>0;let t=a;t=imul(t^(t>>>15),t|1);t^=t+imul(t^(t>>>7),t|61);return((t^(t>>>14))>>>0);};
const h32=(s,x)=>rnd((C.seed^imul(x+1,0x9E3779B1)^s)>>>0);
const NavP=(G.Navigator||G.WorkerNavigator||O).prototype;
const IntlO=G.Intl,ODTF=IntlO&&IntlO.DateTimeFormat;

// --- экран и окно: «экран» не меньше окна, окно целиком на экране
if(isWin){
  const gOW=getOf(G,'outerWidth'),gOH=getOf(G,'outerHeight');
  const oW=()=>{try{return gOW(G)||0;}catch(e){return 0;}},oH=()=>{try{return gOH(G)||0;}catch(e){return 0;}};
  const sw=()=>mMax(C.w,oW()),sh=()=>mMax(C.h,oH()+C.mb);
  const ScP=G.Screen.prototype;
  getter(ScP,'width',()=>sw());getter(ScP,'height',()=>sh());
  getter(ScP,'availWidth',()=>sw());getter(ScP,'availHeight',()=>sh()-C.mb);
  getter(ScP,'availLeft',()=>0);getter(ScP,'availTop',()=>C.mb);
  const cx=(v)=>mMax(0,mMin(+v||0,sw()-oW())),cy=(v)=>mMax(0,mMin(+v||0,sh()-oH()));
  getter(G,'screenX',cx);getter(G,'screenLeft',cx);getter(G,'screenY',cy);getter(G,'screenTop',cy);
  getter(G,'devicePixelRatio',()=>C.dpr);
  const cmp=(p,a,v)=>p==='min-'?a>=v:p==='max-'?a<=v:a==v;
  const tf=(ok)=>ok?'(min-width:0px)':'(max-width:0px)';
  const unit=(v,u)=>u==='dpi'?v/96:u==='dpcm'?v*2.54/96:v;
  const lo=(x)=>sLow(x||'');
  const MQL=G.MediaQueryList&&G.MediaQueryList.prototype,mMedia=MQL&&getOf(MQL,'media'),mqSrc=new WMc();
  const rxDPR=/\(\s*(-webkit-)?(min-|max-)?device-pixel-ratio\s*:\s*([\d.]+)\s*\)/gi,rxRes=/\(\s*(min-|max-)?resolution\s*:\s*([\d.]+)\s*(dppx|dpi|dpcm|x)\s*\)/gi,
    rxDev=/\(\s*(min-|max-)?device-(width|height)\s*:\s*(\d+)px\s*\)/gi;
  method(G,'matchMedia',(mm,raw)=>function(q){if(!arguments.length)return ap(raw,this,arguments);const src=Str(q);
    let s=rxRep(rxDPR,src,m=>tf(cmp(lo(m[2]),C.dpr,+m[3])));
    s=rxRep(rxRes,s,m=>tf(cmp(lo(m[1]),C.dpr,unit(+m[2],lo(m[3])))));
    s=rxRep(rxDev,s,m=>tf(cmp(lo(m[1]),lo(m[2])==='width'?sw():sh(),+m[3])));
    const r=mm(this,s);
    if(s!==src&&mMedia){try{wmSet(mqSrc,r,mMedia(mm(this,src)));}catch(e){}}
    return r;});
  if(MQL)getter(MQL,'media',(v,self)=>wmHas(mqSrc,self)?wmGet(mqSrc,self):v);
}

// --- процессор и язык (в окне и в воркере)
// число ядер — только при ручной настройке; иначе настоящее: его же видят воркеры на сайтах со строгой CSP
if(typeof C.cores==='number')getter(NavP,'hardwareConcurrency',()=>C.cores);
let LOC=C.lang||undefined,TZ=C.tz||'';
// Пояс или язык, которых движок не знает (опечатка в ручной настройке, старая запись), не подменяются вовсе — остаются
// как в macOS. Иначе первая же дата бросила бы RangeError: и на странице, и здесь — а всё, что стоит ниже (место, шум,
// воркеры, окна фреймов), осталось бы без защиты.
if(ODTF){
  if(TZ){try{const o=NO();o.timeZone=TZ;new ODTF('en-US',o);}catch(e){TZ='';}}
  if(LOC){try{new ODTF(LOC);}catch(e){LOC=undefined;}}
}
if(LOC){const langs=oFreeze(arrOf(LOC));getter(NavP,'language',()=>LOC);getter(NavP,'languages',()=>langs);}
const noLoc=(v)=>v===undefined||(isArr(v)&&v.length===0);
const defLoc=(b)=>{if(LOC&&noLoc(b.length?b[0]:undefined))b[0]=LOC;return b;};
if(LOC&&IntlO){
  each(['NumberFormat','Collator','PluralRules','ListFormat','RelativeTimeFormat','Segmenter','DisplayNames','DurationFormat'],n=>{
    wrapCtor(IntlO,n,H((T,a,NT)=>RC(T,defLoc(cpArgs(a)),NT),(n==='NumberFormat'||n==='Collator')?(T,th,a)=>ap(T,th,defLoc(cpArgs(a))):null));});
  const loc=(P,n,i)=>{if(P)method(P,n,(o,raw)=>function(){const a=cpArgs(arguments);
    if(noLoc(a.length>i?a[i]:undefined)){while(a.length<i)a[a.length]=undefined;a[i]=LOC;}return ap(raw,this,a);});};
  loc(Num.prototype,'toLocaleString',0);loc(G.BigInt&&G.BigInt.prototype,'toLocaleString',0);loc(SPr,'localeCompare',1);
  loc(SPr,'toLocaleUpperCase',0);loc(SPr,'toLocaleLowerCase',0);
}
// Настройки даты — объект без прототипа со своими полями: «timeZone» из Object.prototype страницы сюда не попадёт.
const fixDT=(b)=>{defLoc(b);if(TZ){const o=NO();oAssign(o,b.length>1?b[1]:undefined);if(o.timeZone===undefined)o.timeZone=TZ;b[1]=o;}return b;};
if((LOC||TZ)&&ODTF){
  wrapCtor(IntlO,'DateTimeFormat',H((T,a,NT)=>RC(T,fixDT(cpArgs(a)),NT),(T,th,a)=>ap(T,th,fixDT(cpArgs(a)))));
  each(['toLocaleString','toLocaleDateString','toLocaleTimeString'],n=>method(G.Date.prototype,n,(o)=>function(l,opt){const b=LI();b[0]=l;b[1]=opt;fixDT(b);return o(this,b[0],b[1]);}));
}

// --- часовой пояс: чтение, создание и изменение дат в выбранном поясе
if(TZ&&ODTF){
  const OD=G.Date,DP=OD.prototype;
  const gt=uc(DP.getTime),setT=uc(DP.setTime),oUTC=OD.UTC,oParse=OD.parse,oTZO=uc(DP.getTimezoneOffset),f2p=uc(ODTF.prototype.formatToParts);
  const uFY=uc(DP.getUTCFullYear),uMo=uc(DP.getUTCMonth),uDt=uc(DP.getUTCDate),uDay=uc(DP.getUTCDay),uH=uc(DP.getUTCHours),uMi=uc(DP.getUTCMinutes),uS=uc(DP.getUTCSeconds);
  const fo=NO();fo.timeZone=TZ;fo.hourCycle='h23';fo.year='numeric';fo.month='numeric';fo.day='numeric';fo.hour='numeric';fo.minute='numeric';fo.second='numeric';
  const no=NO();no.timeZone=TZ;no.timeZoneName='long';
  const fmt=new ODTF('en-US',fo),nameFmt=new ODTF('en-US',no);
  const memo=new MapC();let memoN=0;
  const off=(t)=>{if(t!==t)return NaN;const k=mFloor(t/900000);const m=mGet(memo,k);if(m!==undefined)return m;
    const s=k*900000;const p=NO(),ps=f2p(fmt,new OD(s));for(let i=0;i<ps.length;i++){const x=ps[i];p[x.type]=x.value;}
    const u=oUTC(+p.year,+p.month-1,+p.day,(+p.hour)%24,+p.minute,+p.second);const r=mRound((s-u)/60000);
    if(memoN>4096){mClear(memo);memoN=0;}mSet(memo,k,r);memoN++;return r;};
  const fromLocal=(L)=>{if(L!==L)return NaN;let t=L+off(L)*60000;t=L+off(t)*60000;return t;};
  const toLocal=(t)=>t-off(t)*60000;
  const parts=(d)=>new OD(toLocal(gt(d)));
  // Пояс указан в самой строке — в конце или перед названием в скобках, как в toString(): «… GMT+0900 (Japan Standard Time)».
  const hasZone=/(Z|[+-]\d\d:?\d\d|\bGMT\b|\bUTC\b|\b[ECMP][SD]T\b)\s*(\([^()]*\)\s*)?$/i,isoDateOnly=/^\d{4}-\d\d-\d\d$/;
  const parseLocal=(str)=>{const s=sTrim(Str(str));const t=oParse(s);if(t!==t||rxT(hasZone,s)||rxT(isoDateOnly,s))return t;
    return fromLocal(t-oTZO(new OD(t))*60000);};
  const pad=(n)=>sPad(Str(n),2,'0');
  const gmt=(t)=>{const o=-off(t);return 'GMT'+(o>=0?'+':'-')+pad(mFloor(mAbs(o)/60))+pad(mAbs(o)%60);};
  const longName=(t)=>{try{const ps=f2p(nameFmt,new OD(t));for(let i=0;i<ps.length;i++){if(ps[i].type==='timeZoneName')return ps[i].value;}}catch(e){}return TZ;};
  const Dn=['Sun','Mon','Tue','Wed','Thu','Fri','Sat'],Mn=['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  const timeStr=(t)=>{const p=new OD(toLocal(t));return pad(uH(p))+':'+pad(uMi(p))+':'+pad(uS(p))+' '+gmt(t)+' ('+longName(t)+')';};
  const dateStr=(t)=>{const p=new OD(toLocal(t));return Dn[uDay(p)]+' '+Mn[uMo(p)]+' '+pad(uDt(p))+' '+uFY(p);};
  const isDate=(a)=>{try{gt(a);return true;}catch(e){return false;}};
  const ND=new PX(OD,H((T,args,NT)=>{const n=args.length;
      if(n===0)return RC(T,[],NT);
      if(n===1){let a=args[0];
        // Объект, который превращается в строку (new String('…') и т. п.), движок разобрал бы в настоящем поясе Mac:
        // превращаем сами (один раз, как движок) и разбираем в поясе профиля.
        if(a!==null&&(typeof a==='object'||typeof a==='function')&&!isDate(a)){const r=a+0;a=typeof r==='string'?sSlice(r,0,r.length-1):r;}
        return RC(T,[typeof a==='string'?parseLocal(a):a],NT);}
      const v=LI();for(let i=0;i<n;i++)v[i]=Num(args[i]);
      // переданное, но негодное число (NaN, undefined) — негодная дата, как у движка; ноль — только на месте пропущенного
      return RC(T,[fromLocal(oUTC(v[0],v[1],n>2?v[2]:1,n>3?v[3]:0,n>4?v[4]:0,n>5?v[5]:0,n>6?v[6]:0))],NT);},
    ()=>{const t=dateNow();return dateStr(t)+' '+timeStr(t);}));
  wmSet(NS,ND,fts(OD));
  try{dP(DP,'constructor',dval(ND,true,false,true));}catch(e){}
  try{dP(OD,'parse',dval(asNative(function(s){return parseLocal(s);},'parse',1),true,false,true));}catch(e){}
  try{dP(G,'Date',dval(ND,true,false,true));}catch(e){}
  method(DP,'getTimezoneOffset',()=>function(){return off(gt(this));});
  each([['getFullYear','getUTCFullYear'],['getMonth','getUTCMonth'],['getDate','getUTCDate'],['getDay','getUTCDay'],['getHours','getUTCHours'],['getMinutes','getUTCMinutes'],['getSeconds','getUTCSeconds'],['getMilliseconds','getUTCMilliseconds']],
    pr=>{const ou=uc(DP[pr[1]]);method(DP,pr[0],()=>function(){const t=gt(this);if(t!==t)return NaN;return ou(parts(this));});});
  each([['setFullYear','setUTCFullYear'],['setMonth','setUTCMonth'],['setDate','setUTCDate'],['setHours','setUTCHours'],['setMinutes','setUTCMinutes'],['setSeconds','setUTCSeconds'],['setMilliseconds','setUTCMilliseconds']],
    pr=>{const l=pr[0],ou=DP[pr[1]];method(DP,l,()=>function(){let t=gt(this);
      if(t!==t){if(l!=='setFullYear')return NaN;t=0;}const p=new OD(toLocal(t));ap(ou,p,arguments);return setT(this,fromLocal(gt(p)));});});
  method(DP,'getYear',()=>function(){const t=gt(this);if(t!==t)return NaN;return uFY(parts(this))-1900;});
  method(DP,'toString',(o)=>function(){const t=gt(this);if(t!==t)return o(this);return dateStr(t)+' '+timeStr(t);});
  method(DP,'toTimeString',(o)=>function(){const t=gt(this);if(t!==t)return o(this);return timeStr(t);});
  method(DP,'toDateString',(o)=>function(){const t=gt(this);if(t!==t)return o(this);return dateStr(t);});
  // document.lastModified — местное время «ММ/ДД/ГГГГ чч:мм:сс»: пересчитываем в пояс профиля
  if(DOCp)getter(DOCp,'lastModified',(v)=>{try{const t=oParse(v);if(t!==t)return v;const p=new OD(toLocal(t));
    return pad(uMo(p)+1)+'/'+pad(uDt(p))+'/'+sPad(Str(uFY(p)),4,'0')+' '+pad(uH(p))+':'+pad(uMi(p))+':'+pad(uS(p));}catch(e){return v;}});
}

// --- геопозиция: настоящие классы ответа. Место получает только сайт, которому человек разрешил геопозицию
// (это сообщает мир приложения); остальным — «доступ запрещён», как при запрете сайту в Safari. Без согласия места нет.
const GEO=isWin?(()=>{try{return G.navigator.geolocation||null;}catch(e){return null;}})():null;
if(GEO&&typeof C.lat==='number'&&typeof C.lon==='number'&&G.GeolocationPosition&&G.GeolocationCoordinates){
  answers[answers.length]=()=>{geoOK=askApp('geo');};
  const GPp=G.GeolocationPosition.prototype,GCp=G.GeolocationCoordinates.prototype,geoP=gPO(GEO);
  const fake=new WMc(),CK=['latitude','longitude','accuracy','altitude','altitudeAccuracy','heading','speed'];let n=0,wid=0;const watches=new MapC();
  const bLat=((h32(7,1)%1000)-500)/1e5,bLon=((h32(7,2)%1000)-500)/1e5,bAcc=35+h32(7,3)%40;
  const mkPos=()=>{n++;const j=(k)=>((h32(9,k*7919+n)%100)-50)/1e7;
    const c=oc(GCp),cf=NO();cf.latitude=C.lat+bLat+j(1);cf.longitude=C.lon+bLon+j(2);cf.accuracy=bAcc+(h32(9,n)%5);
    cf.altitude=null;cf.altitudeAccuracy=null;cf.heading=null;cf.speed=null;wmSet(fake,c,cf);
    const p=oc(GPp),pf=NO();pf.coords=c;pf.timestamp=dateNow();wmSet(fake,p,pf);return p;};
  const faked=(P,k)=>getterRaw(P,k,(self,og)=>{const f=wmGet(fake,self);return f?f[k]:og(self);});
  each(CK,k=>faked(GCp,k));each(['coords','timestamp'],k=>faked(GPp,k));
  const cJSON=(f)=>{const r=O();each(CK,k=>{dP(r,k,dval(f[k],true,true,true));});return r;};
  const hasCJ=typeof GCp.toJSON==='function';
  if(hasCJ)method(GCp,'toJSON',(o)=>function(){const f=wmGet(fake,this);return f?cJSON(f):o(this);});
  if(typeof GPp.toJSON==='function')method(GPp,'toJSON',(o)=>function(){const f=wmGet(fake,this);if(!f)return o(this);const r=O();
    dP(r,'coords',dval(hasCJ?cJSON(wmGet(fake,f.coords)):f.coords,true,true,true));dP(r,'timestamp',dval(f.timestamp,true,true,true));return r;});
  const need=(ok,name)=>{if(typeof ok!=='function')throw new TEc('Argument 1 (\'successCallback\') to Geolocation.'+name+' must be a function');};
  const GEp=G.GeolocationPositionError&&G.GeolocationPositionError.prototype,OP=O.prototype;
  if(GEp)each(['code','message'],k=>faked(GEp,k));
  const denied=()=>{const e=oc(GEp||OP),f=NO();f.code=1;f.message='User denied Geolocation';wmSet(fake,e,f);return e;};
  // «спросили место без разрешения» — знак для мира приложения (имя события сайту неизвестно): там можно показать вопрос.
  // Событие и его отправка — родные, снятые до кода страницы: подменённые страницей Event и dispatchEvent имени не увидят.
  const asked=()=>{try{dE(VIA,new Evc(EVP+':geo-ask'));}catch(e){}};
  const answer=(ok,err,id)=>later(()=>{if(id)mDel(watches,id);if(geoOK)ok(mkPos());else{asked();if(typeof err==='function')err(denied());}},40+h32(8,n+(id||0))%200);
  method(geoP,'getCurrentPosition',()=>function(ok,err){need(ok,'getCurrentPosition');answer(ok,err,0);});
  method(geoP,'watchPosition',()=>function(ok,err){need(ok,'watchPosition');const id=++wid;mSet(watches,id,answer(ok,err,id));return id;});
  // разрешение отвечает тем же: «granted» только там, где человек разрешил
  const PSp=G.PermissionStatus&&G.PermissionStatus.prototype,PRp=G.Permissions&&G.Permissions.prototype;
  if(PSp&&PRp){getterRaw(PSp,'state',(self,og)=>{const f=wmGet(fake,self);return f?f.state:og(self);});
    const psName=getOf(PSp,'name'),own=(s)=>{try{const f=NO();f.state=geoOK?'granted':'denied';wmSet(fake,s,f);}catch(e){}return s;};
    // как и у уведомлений: по родному имени разрешения у ответа, запрос страницы второй раз не читается
    method(PRp,'query',(o,raw)=>function(d){const p=ap(raw,this,arguments);
      if(psName)return pThen(p,s=>{let geo=false;try{geo=psName(s)==='geolocation';}catch(e){}return geo?own(s):s;});
      let geo=false;try{geo=!!d&&d.name==='geolocation';}catch(e){}
      return geo?pThen(p,own):p;});}
  method(geoP,'clearWatch',()=>function(id){const t=mGet(watches,id);if(t!==undefined){unlater(t);mDel(watches,id);}});
}

// --- шум холста: только «рисунок» (текст, края, градиенты); сплошная заливка остаётся чистой.
// Длина и содержимое массива точек читаются родными функциями: подменённые страницей «length» и «data» шум не выключат.
const TAp=gPO(G.Uint8Array.prototype),taLen=getOf(TAp,'length'),taTag=getOf(TAp,G.Symbol.toStringTag);
// d — массив байтов, шум в отрезке [s0, s0+len)
const noise=(d,w,salt,s0,len)=>{if(!(w>0))return 0;const W=w*4,idx=LI();
  for(let i=0;i<len;i+=4){const px=i>>2;const r=h32(salt,px*31+w);if((r&63)!==0||d[s0+i+3]===0)continue;
    const x=px%w,b=s0+i;let diff=false;
    for(let k=0;k<4&&!diff;k++){const j=k===0?(x>0?i-4:-1):k===1?(x<w-1?i+4:-1):k===2?i-W:i+W;if(j<0||j>=len)continue;
      const a=s0+j;if(d[a]!==d[b]||d[a+1]!==d[b+1]||d[a+2]!==d[b+2]||d[a+3]!==d[b+3])diff=true;}
    if(!diff)continue;const c=r>>>6&3;if(c<3)idx[idx.length]=b+c;}
  for(let k=0;k<idx.length;k++)d[idx[k]]^=1;return idx.length;};
if(C.nc){
  const K2=G.CanvasRenderingContext2D,KO=G.OffscreenCanvasRenderingContext2D,IDp=G.ImageData&&G.ImageData.prototype;
  const idData=IDp&&getOf(IDp,'data'),idW=IDp&&getOf(IDp,'width');
  const gid2=K2&&U(K2.prototype.getImageData),gidO=KO&&U(KO.prototype.getImageData);
  const noisy=(img)=>{try{const d=idData(img);return noise(d,idW(img),1,0,taLen(d));}catch(e){return 0;}};
  each([K2,KO],Xc=>{if(Xc)method(Xc.prototype,'getImageData',(o,raw)=>function(){const img=ap(raw,this,arguments);noisy(img);return img;});});
  // копия холста с шумом; не холст или пустой — как есть (ошибку скажет сам движок)
  const copier=(cW,cH,mk,gctx,draw,gid,put)=>(cv)=>{try{const w=cW(cv),h=cH(cv);if(!w||!h)return cv;const t=mk(w,h),x=gctx(t,'2d');
    draw(x,cv,0,0);const img=gid(x,0,0,w,h);if(!noisy(img))return cv;put(x,img,0,0);return t;}catch(e){return cv;}};
  if(isWin&&G.HTMLCanvasElement&&K2&&DOCp){const HC=G.HTMLCanvasElement.prototype,wd=D(HC,'width'),hd=D(HC,'height'),setW=uc(wd.set),setH=uc(hd.set),mkEl=uc(DOCp.createElement);
    const copy=copier(uc(wd.get),uc(hd.get),(w,h)=>{const t=mkEl(G.document,'canvas');setW(t,w);setH(t,h);return t;},uc(HC.getContext),uc(K2.prototype.drawImage),gid2,uc(K2.prototype.putImageData));
    method(HC,'toDataURL',(o,raw)=>function(){return ap(raw,copy(this),arguments);});
    method(HC,'toBlob',(o,raw)=>function(){return ap(raw,copy(this),arguments);});}
  if(G.OffscreenCanvas&&gidO){const OC=G.OffscreenCanvas,OCp=OC.prototype;
    const copy=copier(getOf(OCp,'width'),getOf(OCp,'height'),(w,h)=>new OC(w,h),uc(OCp.getContext),uc(KO.prototype.drawImage),gidO,uc(KO.prototype.putImageData));
    method(OCp,'convertToBlob',(o,raw)=>function(){return ap(raw,copy(this),arguments);});}
}
// --- шум WebGL: только байтовые массивы RGBA и только прочитанная область
if(C.nw){each([G.WebGLRenderingContext,G.WebGL2RenderingContext],Xc=>{if(!Xc)return;
  method(Xc.prototype,'readPixels',(o,raw)=>function(x,y,w,h,f,t,dst,off){const r=ap(raw,this,arguments);
    try{const tag=taTag(dst);if((tag==='Uint8Array'||tag==='Uint8ClampedArray')&&f===0x1908){const s=typeof off==='number'?off:0;const c=mMin(taLen(dst)-s,w*h*4);
      if(c>0)noise(dst,w,3,s,c);}}catch(e){}return r;});});}
// --- шум звука: добавка 1e-6…9e-6 (заметна во Float32), тишина остаётся тишиной
if(C.na&&G.AudioBuffer){
  const done=new WSc(),AB=G.AudioBuffer.prototype,gcd=uc(AB.getChannelData);
  const noisy=(buf,ch)=>{const d=gcd(buf,ch);if(!wsHas(done,d)){wsAdd(done,d);const c=taLen(d);
    for(let i=h32(5,ch)%53;i<c;i+=53){const v=d[i];if(v===0)continue;const r=h32(5,i+ch*7919);d[i]=v+((r&1)?1:-1)*(1+(r>>>1)%9)*1e-6;}}return d;};
  method(AB,'getChannelData',()=>function(ch){return noisy(this,ch);});
  method(AB,'copyFromChannel',(o,raw)=>function(dest,ch){noisy(this,ch);return ap(raw,this,arguments);});
  // Движок заполняет не больше frequencyBinCount значений: хвост более длинного массива остаётся как был.
  if(G.AnalyserNode){const fbc=getOf(G.AnalyserNode.prototype,'frequencyBinCount');
    method(G.AnalyserNode.prototype,'getFloatFrequencyData',(o,raw)=>function(a){ap(raw,this,arguments);let c=taLen(a);try{if(fbc)c=mMin(c,fbc(this));}catch(e){}
      for(let i=0;i<c;i+=13)a[i]=a[i]+((h32(6,i)%200)-100)*1e-5;});}
}
}

// ================= воркеры: тот же код до скрипта страницы =================
const swOff=!!(OPT&&OPT.sw);
if(FP||LG||swOff){
  // Текст настроек для воркера собирается один раз, сейчас. Меток вкладки в тексте обёртки нет: у каждой обёртки своя,
  // случайная (её же обёртка шлёт при отказе), — прочитав текст обёртки, страница не узнает ни знака окна, ни имён событий моста.
  // Подменные координаты в воркер не передаются: геопозиции в воркере нет, а текст обёртки воркер может прочитать.
  const FPs=FP?(()=>{const c=NO();oAssign(c,FP);delete c.lat;delete c.lon;return J(c);})():J(FP),LGs=J(LG);
  let src=null;const core=()=>src||(src=fts(K));
  const wopt=()=>{let n=ntfNow?ntfNow():'';if(n==='default')n='';return (swOff||n)?'{'+(swOff?'"sw":1':'')+(swOff&&n?',':'')+(n?'"ntfw":"'+n+'"':'')+'}':'null';};
  const pre=(base,tok)=>'('+core()+')(self,'+FPs+','+LGs+',['+J(tok)+',""],'+J(base)+','+wopt()+',null);\n';
  // Родные Blob, URL, createObjectURL, JSON, encodeURIComponent, Reflect.construct, Map и таймеры — сохранены до кода
  // страницы: подменённые сайтом, они не должны увидеть текст защиты или адрес обёртки воркера.
  const BlobC=G.Blob,enc=G.encodeURIComponent,dec=G.decodeURIComponent,cURL=URLc&&URLc.createObjectURL,rURL=URLc&&URLc.revokeObjectURL;
  const blobSize=BlobC&&getOf(BlobC.prototype,'size'),blobType=BlobC&&getOf(BlobC.prototype,'type');
  const blobs=new MapC(),rxMedia=/^(image|video|audio|font)\//i;
  if(cURL&&G.Worker){
    // «это Blob» — родным чтением размера: на чужом объекте оно бросает ошибку
    method(URLc,'createObjectURL',(o,raw)=>function(b){const u=ap(raw,this,arguments);
      try{if(blobSize(b)<8388608&&!rxT(rxMedia,blobType(b)))mSet(blobs,u,b);}catch(e){}return u;});
    method(URLc,'revokeObjectURL',(o,raw)=>function(u){try{mDel(blobs,Str(u));}catch(e){}return ap(raw,this,arguments);});
  }
  const tjs=NO();tjs.type='text/javascript';
  const mkURL=(parts,keep)=>{const u=ap(cURL,URLc,[new BlobC(seq(parts),tjs)]);if(!keep)later(()=>{try{ap(rURL,URLc,[u]);}catch(e){}},60000);return u;};
  // Адрес обёртки. Содержимое blob:/data: известно — защита и скрипт одним куском (нужно только то же, что и
  // настоящему воркеру: worker-src). Верхний 'use strict' такого скрипта перестаёт быть директивой — на работу почти не влияет.
  // Адрес сайта — защита, потом importScripts; не загрузился (CSP script-src, 404) — сообщаем странице и запускаем настоящий.
  // Знак отказа — своя случайная метка обёртки: воркер шлёт её сообщением, общий воркер (своего postMessage у него нет) —
  // по служебному каналу с этим именем.
  const toks=new MapC(),CR=G.crypto,rndID=CR&&U(CR.randomUUID);let tokN=0;
  const newTok=()=>{let r='';try{r=rndID?rndID(CR):Str(mRand());}catch(e){r=Str(mRand());}return (++tokN)+':'+r;};
  const tryImport=(u,fail)=>'try{importScripts('+J(u)+');}catch(e){if(typeof DOMException!=="undefined"&&e instanceof DOMException&&e.name==="NetworkError"){'
    +'if(typeof postMessage==="function"){postMessage('+J(fail)+');close();}else if(typeof BroadcastChannel==="function"){new BroadcastChannel('+J(fail)+').postMessage(1);}else throw e;}else throw e;}\n';
  const TDc=G.TextDecoder,tdDecode=TDc&&U(TDc.prototype.decode),atobF=G.atob,U8=G.Uint8Array,rxB64=/;base64$/i;
  const dataText=(u)=>{const i=sIdx(u,',');if(i<0)return null;const head=sSlice(u,5,i),body=sSlice(u,i+1);
    try{if(rxT(rxB64,head)){const bin=ap(atobF,G,[body]),c=bin.length,by=new U8(c);for(let k=0;k<c;k++)by[k]=sCode(bin,k);return tdDecode(new TDc(),by);}
      return dec(body);}catch(e){return null;}};
  const wrapURL=(spec,opts,keep)=>{
    const abs=uHref(new URLc(Str(spec),baseHref()));
    const mod=!!(opts&&typeof opts==='object'&&opts.type==='module');
    const sch=sLow(sSlice(abs,0,sIdx(abs,':')+1)),tok=newTok();
    // Модуль: защита — отдельным модулем, первым в списке. Одним куском нельзя: модули, которые скрипт подключает
    // через import, движок выполняет раньше его собственного текста — они увидели бы настоящие пояс и язык.
    if(sch==='data:'){const t=dataText(abs);if(t===null)return null;const dj='data:text/javascript;charset=utf-8,';
      if(mod)return dj+enc('import '+J(dj+enc(pre(abs,tok)))+';\nimport '+J(abs)+';\n');
      return dj+enc(pre(abs,tok)+t);}
    if(sch==='blob:'){const b=mGet(blobs,abs);if(b){
      if(mod)return mkURL(['import '+J(mkURL([pre(abs,tok)],keep))+';\nimport '+J(mkURL([b],keep))+';\n'],keep);
      return mkURL([pre(abs,tok),b],keep);}}
    else if(sch==='http:'||sch==='https:'){if(uOrigin(new URLc(abs))!==ORIGIN)return null;}
    else return null;
    const p=pre(abs,tok);
    if(mod)return mkURL(['import '+J(mkURL([p],keep))+';\nimport '+J(abs)+';\n'],keep);
    const url=mkURL([p,tryImport(abs,tok+':fail')],keep);mSet(toks,url,tok+':fail');if(!keep)later(()=>{mDel(toks,url);},60000);return url;};
  // Обёртку не пустили (CSP без blob:, Trusted Types) или скрипт не загрузился внутри — запускаем настоящий воркер
  // и пересылаем события; сообщения, отправленные до этого, повторяем.
  let blocked=false;const redirect=new WMc(),pend=new WMc();
  const Wk=G.Worker,WKp=Wk&&Wk.prototype,wPost=WKp&&WKp.postMessage;
  const EEc=G.ErrorEvent,EEp=EEc&&EEc.prototype,eeMsg=EEp&&getOf(EEp,'message'),eeFile=EEp&&getOf(EEp,'filename'),eeLine=EEp&&getOf(EEp,'lineno'),eeCol=EEp&&getOf(EEp,'colno'),eeErr=EEp&&getOf(EEp,'error');
  // «это событие ошибки скрипта»: родное чтение message на другом событии бросает ошибку
  const isEE=(e)=>{try{eeMsg(e);return true;}catch(x){return false;}};
  const meInit=(ev,ports)=>{const d=NO();d.data=meData(ev);if(ports)d.ports=seq(mePorts(ev)||LI());return d;};
  const errCopy=(ev)=>{if(!isEE(ev))return new Evc('error',canc);const d=NO();d.message=eeMsg(ev);d.filename=eeFile(ev);d.lineno=eeLine(ev);d.colno=eeCol(ev);d.error=eeErr(ev);d.cancelable=true;return new EEc('error',d);};
  const watch=(w,T,a,NT,fail)=>{const st=NO();st.started=false;st.queue=LI();wmSet(pend,w,st);
    const tm=later(()=>{st.queue=null;},30000);
    const fallback=(csp)=>{if(wmHas(redirect,w))return;if(csp)blocked=true;const q=st.queue;st.queue=null;unlater(tm);
      let alt;try{alt=RC(T,a,NT);}catch(err){dE(w,new Evc('error'));return;}
      wmSet(redirect,w,alt);
      aEL(alt,'message',ev=>{dE(w,new MEc('message',meInit(ev,true)));});
      aEL(alt,'messageerror',ev=>{dE(w,new MEc('messageerror',meInit(ev,false)));});
      aEL(alt,'error',ev=>{if(!dE(w,errCopy(ev)))evPrevent(ev);});
      if(q)for(let i=0;i<q.length;i++){try{ap(wPost,alt,q[i]);}catch(err){}}};
    aEL(w,'message',e=>{if(fail&&meData(e)===fail){evStop(e);fallback(false);return;}
      if(!st.started&&!wmHas(redirect,w)){st.started=true;st.queue=null;unlater(tm);}});
    aEL(w,'error',e=>{if(st.started||wmHas(redirect,w))return;
      if(isEE(e)){st.started=true;st.queue=null;unlater(tm);return;}
      evStop(e);fallback(true);});};
  if(Wk){
    method(WKp,'postMessage',(o,raw)=>function(){const alt=wmGet(redirect,this);if(alt)return ap(raw,alt,arguments);const st=wmGet(pend,this);if(st&&st.queue)st.queue[st.queue.length]=cpArgs(arguments);return ap(raw,this,arguments);});
    method(WKp,'terminate',(o)=>function(){const alt=wmGet(redirect,this);if(alt)o(alt);return o(this);});}
  // Общий воркер: тот же запасной путь. Отказ приходит событием error на объекте (обёртку не пустили, не собрался
  // модуль) или по служебному каналу (скрипт не загрузился внутри обёртки). Порт настоящего воркера подставляется
  // под порт, который уже отдан странице; сообщения, отправленные до этого, повторяются.
  const pRedirect=new WMc(),pQueue=new WMc(),sPend=new MapC(),BCc=G.BroadcastChannel,bcClose=BCc&&U(BCc.prototype.close);
  const portGet=G.SharedWorker?getOf(G.SharedWorker.prototype,'port'):null;
  const MP=G.MessagePort&&G.MessagePort.prototype,mpPost=MP&&MP.postMessage,mpStart=MP&&U(MP.start);
  const sFallback=(rec)=>{if(rec.done)return;rec.done=true;try{mSet(rec.cache,rec.key,0);}catch(e){}
    const w=rec.w,wp=portGet(w),q=wmGet(pQueue,wp);wmDel(pQueue,wp);
    let alt;try{alt=RC(rec.T,rec.a,rec.NT);}catch(err){dE(w,new Evc('error'));return;}
    const altP=portGet(alt);wmSet(pRedirect,wp,altP);
    aEL(altP,'message',ev=>{dE(wp,new MEc('message',meInit(ev,true)));});
    aEL(altP,'messageerror',ev=>{dE(wp,new MEc('messageerror',meInit(ev,false)));});
    aEL(alt,'error',()=>{dE(w,new Evc('error',canc));});
    mpStart(altP);
    if(q)for(let i=0;i<q.length;i++){try{ap(mpPost,altP,q[i]);}catch(err){}}};
  const watchShared=(w,T,a,NT,cache,key,u)=>{const rec=NO();rec.w=w;rec.T=T;rec.a=a;rec.NT=NT;rec.cache=cache;rec.key=key;rec.done=false;
    const wp=portGet(w);wmSet(pQueue,wp,LI());later(()=>{wmDel(pQueue,wp);},30000);
    const fail=mGet(toks,u);
    if(fail&&BCc){const l=mGet(sPend,fail);if(l)l[l.length]=rec;else{const nl=LI();nl[0]=rec;mSet(sPend,fail,nl);
      try{const ch=new BCc(fail);aEL(ch,'message',()=>{try{bcClose(ch);}catch(e){}const pl=mGet(sPend,fail);mDel(sPend,fail);
        if(pl)for(let i=0;i<pl.length;i++)sFallback(pl[i]);});}catch(e){}}}
    aEL(w,'error',e=>{if(rec.done)return;evStop(e);blocked=true;sFallback(rec);});};
  if(MP&&portGet){
    method(MP,'postMessage',(o,raw)=>function(){const alt=wmGet(pRedirect,this);if(alt)return ap(raw,alt,arguments);const q=wmGet(pQueue,this);if(q&&q.length<64)q[q.length]=cpArgs(arguments);return ap(raw,this,arguments);});
    method(MP,'close',(o)=>function(){const alt=wmGet(pRedirect,this);if(alt)o(alt);return o(this);});}
  // Trusted Types: сайт передаёт объект TrustedScriptURL или держит политику «default» — адрес обёртки попал бы
  // в функцию сайта или в отчёт о нарушении. Там обёртку не пробуем вовсе: сразу настоящий воркер, без следа.
  const TTF=G.trustedTypes,TTP=G.TrustedTypePolicyFactory&&G.TrustedTypePolicyFactory.prototype;
  const ttIs=TTP&&U(TTP.isScriptURL),ttDP=TTP&&getOf(TTP,'defaultPolicy');
  const ttOn=(x)=>{try{if(!TTF)return false;if(ttIs&&ttIs(TTF,x))return true;if(ttDP&&ttDP(TTF))return true;}catch(e){}return false;};
  // CSP из тега <meta> видна заранее: Trusted Types или правило для воркеров без blob: — обёртку не пробуем.
  // CSP из заголовка ответа скрипту страницы не видна; там остаётся одна попытка (её событие о нарушении гасим ниже).
  const rxCSP=/^content-security-policy$/i,rxWord=/\S+/g,rxBlob=/^blob:$/i;
  const wordsOf=(s)=>{const l=LI();let m;rxWord.lastIndex=0;while((m=rxExec(rxWord,s))!==null)l[l.length]=m[0];return l;};
  const metaStrict=()=>{if(!qsaD||!gAttr||!nlLen)return false;try{const ms=qsaD(G.document,'meta[http-equiv]');
    for(let i=0,c=nlLen(ms);i<c;i++){if(!rxT(rxCSP,sTrim(Str(gAttr(ms[i],'http-equiv')))))continue;
      const d=NO(),ps=split(Str(gAttr(ms[i],'content')||''),';');
      for(let j=0;j<ps.length;j++){const t=wordsOf(ps[j]),k=t.length?sLow(t[0]):'';if(k&&!d[k])d[k]=t;}
      if(d['require-trusted-types-for'])return true;
      const ws=d['worker-src']||d['child-src']||d['script-src']||d['default-src'];
      if(ws){let blob=false;for(let j=1;j<ws.length;j++){if(rxT(rxBlob,ws[j]))blob=true;}if(!blob)return true;}}}catch(e){}return false;};
  // Событие о нарушении от нашей попытки странице не показываем (отчёт на адрес report-uri, если он задан, уходит всё равно).
  let tries=0;const tried=new MapC();
  const SVp=G.SecurityPolicyViolationEvent&&G.SecurityPolicyViolationEvent.prototype,svSample=SVp&&getOf(SVp,'sample'),svURI=SVp&&getOf(SVp,'blockedURI');
  if(svSample&&svURI&&aEL){try{aEL(G,'securitypolicyviolation',e=>{try{
    const smp=Str(svSample(e)||''),i=sIdx(smp,'|blob:'),uri=svURI(e);let ours=false;
    if(uri==='trusted-types-sink'&&i>=0){const pfx=sSlice(smp,i+1);mEach(tried,(v,k)=>{if(sStarts(k,pfx))ours=true;});}
    else if(uri==='blob'&&tries>0){tries--;ours=true;}
    if(ours)evStop(e);}catch(x){}},true);}catch(e){}}
  const wrapW=(name,shared)=>{const cache=new MapC();
    wrapCtor(G,name,H((T,a,NT)=>{
      if(!a.length||blocked||!cURL)return RC(T,a,NT);
      if(ttOn(a[0])||metaStrict())return RC(T,a,NT);
      // Адрес приводится к строке один раз, здесь (ошибку его toString движок бросил бы такую же): дальше — и обёртке,
      // и настоящему воркеру на запасном пути — идёт уже строка, объект страницы второй раз не спрашивают.
      const s0=Str(a[0]);a=cpArgs(a);a[0]=s0;
      let u=null,key='';try{const o1=a.length>1?a[1]:undefined;key=s0+'|'+(o1&&o1.type);u=shared?mGet(cache,key):undefined;
        if(u!==0&&!u){u=wrapURL(s0,o1,shared);if(shared&&u)mSet(cache,key,u);}}catch(e){u=null;}
      // 0 — этот общий воркер уже ушёл на запасной путь
      if(!u)return RC(T,a,NT);
      const b=cpArgs(a);b[0]=u;let w;const data=sStarts(u,'data:');
      if(!data){tries++;mSet(tried,u,1);later(()=>{if(tries>0)tries--;mDel(tried,u);},3000);}
      try{w=RC(T,b,NT);}catch(e){blocked=true;return RC(T,a,NT);}
      if(!data){if(!shared)watch(w,T,a,NT,mGet(toks,u)||null);else if(portGet&&MP)watchShared(w,T,a,NT,cache,key,u);}
      return w;}));};
  wrapW('Worker',false);wrapW('SharedWorker',true);
}

// --- внутри воркера: настоящий адрес вместо адреса обёртки
if(!isWin&&BASE){
  if(rxT(/^https?:/i,BASE)){
    const isURL=(x)=>{try{uHref(x);return true;}catch(e){return false;}};
    const abs=(x)=>{try{return (typeof x==='string'||(x!==null&&typeof x==='object'&&isURL(x)))?uHref(new URLc(Str(x),BASE)):x;}catch(e){return x;}};
    const first=(a)=>{const b=cpArgs(a);if(b.length)b[0]=abs(b[0]);return b;};
    method(G,'importScripts',(o,raw)=>function(){const b=cpArgs(arguments);for(let i=0;i<b.length;i++)b[i]=abs(b[i]);return ap(raw,this,b);});
    method(G,'fetch',(o,raw)=>function(){return ap(raw,this,first(arguments));});
    wrapCtor(G,'Request',H((T,a,NT)=>RC(T,first(a),NT)));
    if(G.XMLHttpRequest)method(G.XMLHttpRequest.prototype,'open',(o,raw)=>function(){const b=cpArgs(arguments);if(b.length>1)b[1]=abs(b[1]);return ap(raw,this,b);});
    each(['WebSocket','EventSource'],n=>wrapCtor(G,n,H((T,a,NT)=>RC(T,first(a),NT))));
  }
  if(G.WorkerLocation){try{const Uo=new URLc(BASE),LP=G.WorkerLocation.prototype,UP=URLc.prototype,v=NO(),ks=['href','protocol','host','hostname','port','pathname','search','hash'];
    each(ks,k=>{v[k]=getOf(UP,k)(Uo);});
    each(ks,k=>getter(LP,k,()=>v[k]));
    method(LP,'toString',()=>function(){return v.href;});}catch(e){}}
}

// --- фреймы. Окно фрейма с адресом (src, srcdoc) до прихода документа — «начальное пустое»: WebKit скрипты
// приложения туда не ставит, а страница достаёт его сразу — по номеру (window[N]), по имени, через frames,
// contentWindow, event.source. Перехватить сам доступ по номеру нельзя, поэтому окно защищается в момент появления:
// сразу после любой вставки в документ (appendChild, innerHTML, document.write и т. д.), после разбора HTML
// (наблюдатель срабатывает до следующего скрипта страницы) и при чтении length/frames. Потом WebKit либо оставляет
// это же окно новому документу (защита уже на месте), либо создаёт новое и ставит скрипт сам.
// Делается там, где есть что прятать (прокси, маскировка, выключенные службы). В профиле без них скрипт стоит только
// ради уведомлений — там методы вставки в документ остаются нетронутыми.
if(isWin&&(FP||LG||swOff)){
  // «Это окно уже видели» — по его объекту location: он свой у каждого окна и странице не подменить (в отличие от Function).
  const seen=new WSc(),far=new WSc();
  // «Это окно уже защитил другой экземпляр этого скрипта» (родитель родителя, соседний фрейм того же сайта): тогда
  // Function.prototype.toString в нём — наша подмена. Её узнают по тексту, который отдаёт НАША родная toString; сама
  // функция окна не вызывается, и знак вкладки ей не предъявляется — код окна мог сработать раньше защиты, подменить
  // toString и получить знак как this, а вернув его — отменить защиту. Свойства окна
  // читаются «описанием свойства»: ловушка чтения, поставленная страницей на Function, не срабатывает.
  // Подделать текст может только страница, уже державшая голое окно, — ей эта проверка ничего нового не даёт.
  const TSRC=fts(toStr);
  const shielded=(w)=>{try{const f=D(w,'Function'),fv=f&&f.value,p=typeof fv==='function'?D(fv,'prototype'):null,pv=p&&p.value,
    t=pv&&(typeof pv==='object'||typeof pv==='function')?D(pv,'toString'):null,tv=t&&t.value;
    return typeof tv==='function'&&fts(tv)===TSRC;}catch(e){return false;}};
  // «Чужой сайт» — по location окна: чтение её адреса у окна другого сайта бросает ошибку, а подменить это свойство
  // страница не может (оно своё у каждого окна и не перенастраивается).
  // чужой сайт: там свой скрипт
  const ensure=(w)=>{let Lc;try{Lc=w.location;void Lc.href;}catch(e){try{wsAdd(far,w);}catch(x){}return;}
    if(Lc===null||typeof Lc!=='object'||Lc===G.location||wsHas(seen,Lc))return;wsAdd(seen,Lc);
    // В окне с настоящим документом уже стоят и этот скрипт, и ответчик мира приложения: ответчик отзывается на событие,
    // имя которого сайту неизвестно.
    try{if(!dE(w,new Evc(EVP+':q-here',canc)))return;}catch(e){}
    if(shielded(w))return;
    // Защищаем всегда — даже если код страницы уже успел поработать в этом окне: «уже защищено» решаем сами (выше).
    // Вложенному окну — только готовые ответы для этого сайта и выключатели; настройки — объекты без прототипа.
    try{const x=NO();x.via=VIA;x.ua=UA0;x.st=ntfNow?ntfNow():'';x.geo=geoOK;K(w,FP,LG,SEC,null,OPT,x);}catch(e){}};
  const own=(P,n)=>!!P&&hasOwn(P,n);
  const lenGet=getOf(G,'length'),gOD=getOf(NDp,'ownerDocument'),gDV=getOf(DOCp,'defaultView'),gRS=getOf(DOCp,'readyState');
  const sweep=(W)=>{try{const n=lenGet?lenGet(W):4096;for(let i=0;i<n;i++){const w=W[i];if(w===undefined)break;if(!wsHas(far,w))ensure(w);}}catch(e){}};
  // object и embed заводят окно не при вставке, а при раскладке страницы. Раскладку страница может вызвать сама
  // (offsetWidth и т. п.) и тут же взять окно по номеру — поэтому после вставки такого элемента и после смены его
  // адреса раскладка делается сразу здесь: окно появляется раньше, чем его увидит страница.
  const gDE=getOf(DOCp,'documentElement'),gOW=G.HTMLElement&&getOf(G.HTMLElement.prototype,'offsetWidth');
  const PL=/<\s*(object|embed)/i;
  const isPlug=(l)=>l==='object'||l==='embed',plugEl=(x)=>{try{return isPlug(gLN(x));}catch(e){return false;}};
  // Один вопрос узлу и всему, что внутри: подсказки обезвредить, про object и embed — сказать «есть».
  const look=(x)=>{let pl=false;const one=(n)=>{const l=gLN(n);if(isPlug(l))pl=true;else if(tame)tame(n,l);};
    try{const t=gNT(x);if(t===1)one(x);const q=t===1?qsaE:t===9?qsaD:t===11?qsaF:null;if(!q)return false;
      const l=q(x,SEL);for(let i=0,c=nlLen(l);i<c;i++)one(l[i]);return pl;}catch(e){return true;}};
  const isPl=(x)=>typeof x==='string'?rxT(PL,x):x===null||typeof x!=='object'?false:look(x);
  // после вставки: окна этого документа и документа, в который вставили (узел мог быть из соседнего окна того же сайта)
  // Обычной раскладки мало: окно object и embed заводится в отложенной части раскладки, а сразу её выполняет только
  // обращение к свойству самого элемента (так WebKit готовит элемент к работе со скриптом). Поэтому у каждого object
  // и embed документа спрашивается своё свойство, которого нет, — родным «описанием свойства», без похода по цепочке
  // прототипов: странице это не видно (и подложенный в цепочку Proxy ничего не узнает), а окно появляется сейчас.
  const wake=(d)=>{try{const l=qsaD(d,'object,embed');for(let i=0,c=nlLen(l);i<c;i++){try{gOPD(l[i],'x');}catch(e){}}gOW(gDE(d));}catch(e){}};
  const swept=(n,pl)=>{let d=null,w=null;try{if(gOD&&gDV){d=gOD(n)||n;w=gDV(d);}}catch(e){}
    if(pl)wake(d||G.document);
    sweep(G);if(w&&w!==G)sweep(w);};
  // Что вставка НЕ закрывает (в одном скрипте не закрыть): окно защищается, когда родная
  // вставка вернулась. Код страницы, который движок запускает внутри самой вставки, видит окно нового фрейма с адресом
  // (src, srcdoc) до защиты: connectedCallback и конструктор своего элемента, встроенный <script> во вставляемом куске,
  // <script> в тексте document.write. Пустой фрейм (без адреса) этим не задет: его документ WebKit создаёт сразу и сам
  // ставит в него скрипт до события load (сторож — SecurityQ1Tests.testFrameWindowInsideLoadHandlerIsMasked).
  // Такой код не получает знак вкладки и не может отменить защиту окна: после вставки она встаёт всегда (см. ensure).
  // html — строки среди аргументов это разметка, а не текст.
  const ins=(P,names,html)=>each(names,n=>{if(own(P,n))method(P,n,(o,raw)=>function(){let pl=false,a=arguments;
    if(html&&tameHTML){a=cpArgs(a);for(let i=0;i<a.length;i++)a[i]=tameHTML(a[i]);}
    for(let i=0;i<a.length;i++)if(isPl(a[i]))pl=true;
    try{return ap(raw,this,a);}finally{swept(this,pl);}});});
  const P_=(c)=>c&&c.prototype;
  ins(NDp,['appendChild','insertBefore','replaceChild']);
  ins(ELp,['append','prepend','replaceChildren','moveBefore','before','after','replaceWith','insertAdjacentElement']);ins(ELp,['insertAdjacentHTML','setHTMLUnsafe'],true);
  ins(DOCp,['append','prepend','replaceChildren','moveBefore']);ins(DOCp,['write','writeln','execCommand'],true);
  ins(P_(G.DocumentFragment),['append','prepend','replaceChildren','moveBefore']);
  ins(P_(G.ShadowRoot),['setHTMLUnsafe'],true);
  ins(P_(G.CharacterData),['before','after','replaceWith']);
  ins(P_(G.DocumentType),['before','after','replaceWith']);
  ins(P_(G.Range),['insertNode','surroundContents']);ins(P_(G.Range),['createContextualFragment'],true);
  const setAfter=(P,prop,plug)=>{try{if(!own(P,prop))return;const d=D(P,prop);if(!d||!d.set)return;const os=uc(d.set);
    const st=fix(D({set [prop](v){if(!plug&&tameHTML)v=tameHTML(v);const pl=plug||isPl(v);try{os(this,v);}catch(e){throw tidy(e);}finally{swept(this,pl);}}},prop).set);
    natLike(st,d.set);
    dP(P,prop,dacc(d.get,st,d.enumerable,d.configurable));}catch(e){}};
  setAfter(ELp,'innerHTML');setAfter(ELp,'outerHTML');
  setAfter(P_(G.ShadowRoot),'innerHTML');
  // смена адреса или вида у object и embed: окно заводится при следующей раскладке — делаем её сразу
  each(['data','type'],k=>setAfter(P_(G.HTMLObjectElement),k,true));
  each(['src','type'],k=>setAfter(P_(G.HTMLEmbedElement),k,true));
  each(['setAttribute','removeAttribute','toggleAttribute'],k=>method(ELp,k,(o,raw)=>function(){
    try{return ap(raw,this,arguments);}finally{if(plugEl(this))swept(this,true);}}));
  if(lenGet)getterRaw(G,'length',(self,og)=>{sweep(G);return og(self);});
  getterRaw(G,'frames',(self,og)=>{sweep(G);return og(self);});
  each([G.HTMLIFrameElement,G.HTMLFrameElement,G.HTMLObjectElement,G.HTMLEmbedElement],E=>{if(!E)return;const p=E.prototype;
    if(own(p,'contentWindow'))getter(p,'contentWindow',(v)=>{if(v)ensure(v);return v;});
    if(own(p,'contentDocument'))getter(p,'contentDocument',(v)=>{if(v)try{ensure(gDV(v));}catch(e){}return v;});
    if(own(p,'getSVGDocument'))method(p,'getSVGDocument',(o,raw)=>function(){const v=ap(raw,this,arguments);if(v)try{ensure(gDV(v));}catch(e){}return v;});});
  method(G,'open',(o,raw)=>function(){const w=ap(raw,this,arguments);if(w)ensure(w);return w;});
  // document.open(адрес, имя, свойства) — тот же window.open другим входом: отдаёт окно, а не документ
  method(DOCp,'open',(o,raw)=>function(){const n=arguments.length,w=ap(raw,this,arguments);if(n>2&&w)ensure(w);return w;});
  // Узлы из самого HTML — один наблюдатель: пока документ разбирается, каждый новый узел ещё и повод проверить окна
  // (до следующего скрипта страницы); после разбора он остаётся, только если есть что обезвреживать.
  const watchDoc=()=>{try{const d=G.document;let loading=gRS(d)==='loading';if(!loading){look(d);sweep(G);if(!tame)return;}
    const mo=new MOc(ms=>{let pl=false;
      if(ms.length>MANY)pl=look(d);else for(let i=0;i<ms.length;i++){const a=mrAdded(ms[i]);for(let j=0,c=nlLen(a);j<c;j++)if(look(a[j]))pl=true;}
      if(loading)swept(d,pl);});
    moObs(mo,d,obsAll);
    if(loading)aEL(d,'DOMContentLoaded',()=>{loading=false;sweep(G);if(tame)look(d);else moDisc(mo);},onceOpt);}catch(e){}};
  watchDoc();docHooks[docHooks.length]=watchDoc;
}
// Первый вопрос миру приложения — когда все, кому нужен ответ, уже записались.
if(APP)hello();
}
"""#
}

/// Метки вкладки для скрипта защиты. Две независимые случайные строки:
/// `mark` — знак «это окно уже защищено» (им скрипт узнаёт себя в окне фрейма), `events` — приставка имён событий,
/// которыми скрипт защиты разговаривает с миром приложения (мост и `ShieldAnswerScript`).
/// Свои у каждой вкладки (у всплывающего окна — те же, что у открывшей его: контроллер скриптов у них общий) и живут
/// вместе с её контроллером скриптов. Общей метки на всё приложение нет: узнав метки одной вкладки, сайт ничего
/// не узнаёт о других вкладках и профилях.
struct ShieldTokens: Equatable, Sendable {
    let mark: String
    let events: String

    static func fresh() -> ShieldTokens { ShieldTokens(mark: random(), events: random()) }

    private static func random() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// Для скрипта страницы: [знак окна, приставка событий]. Строки — только цифры и буквы a–f, кавычить нечего.
    var json: String { "[\"" + mark + "\",\"" + events + "\"]" }

    /// Имя события моста с этой приставкой: `geo-ask`, `ntf`, `ntf-in`, `hello`, `q-…`.
    func event(_ name: String) -> String { events + ":" + name }

    private final class Box { let tokens = ShieldTokens.fresh() }
    @MainActor private static let table = NSMapTable<WKUserContentController, Box>.weakToStrongObjects()

    /// Метки вкладки с этим контроллером скриптов: заводятся при первом обращении и не меняются, пока он жив.
    @MainActor static func of(_ ucc: WKUserContentController) -> ShieldTokens {
        if let b = table.object(forKey: ucc) { return b.tokens }
        let b = Box()
        table.setObject(b, forKey: ucc)
        return b.tokens
    }
}

/// Настройки вкладки для общего скрипта защиты: то, что зависит не от отпечатка, а от профиля и сайта.
struct ShieldOptions: Equatable, Sendable {
    /// Service Worker выключен (профиль с прокси или маскировкой): регистрация отвечает отказом.
    var serviceWorkersOff = false
    /// Сайты, которым человек разрешил геопозицию: только они получают место из отпечатка.
    var geoAllowedHosts: [String] = []
    /// Уведомления сайтов: nil — блока уведомлений нет вовсе; иначе — сайты, которым человек разрешил и запретил уведомления
    /// (остальным страница отвечает «не решено», как Safari).
    var notifications: (allowed: [String], denied: [String])? = nil

    static func == (a: ShieldOptions, b: ShieldOptions) -> Bool { a.json == b.json && a.answersJSON == b.answersJSON }

    /// Выключатели для скрипта в мире страницы; nil — настроек нет. Списков сайтов здесь нет: страница не должна
    /// видеть, каким ещё сайтам профиль что-то разрешил или запретил.
    var json: String? {
        var parts: [String] = []
        if notifications != nil { parts.append("\"ntf\":1") }
        if serviceWorkersOff { parts.append("\"sw\":1") }
        return parts.isEmpty ? nil : "{" + parts.joined(separator: ",") + "}"
    }

    /// Списки сайтов для ответчика в мире приложения (`ShieldAnswerScript`): geo — геопозиция разрешена,
    /// na и nd — уведомления разрешены и запрещены. До страницы они не доходят.
    var answersJSON: String {
        let n = notifications
        let o: [String: Any] = ["geo": geoAllowedHosts.map { $0.lowercased() }.sorted(),
                                "na": (n?.allowed ?? []).map { $0.lowercased() }.sorted(),
                                "nd": (n?.denied ?? []).map { $0.lowercased() }.sorted()]
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// Ответчик скрипта защиты. Живёт в мире приложения (сайт до него не дотягивается), ставится в начале документа во все
/// кадры. Скрипт защиты спрашивает его событием окна, которое можно отменить (имя сайту неизвестно): отменил — «да».
/// Сайт страницы ответчик берёт сам — у адреса кадра, а у кадра без адреса (пустой, srcdoc) — у ближайшего родителя.
/// Поэтому страница может узнать решение только про свой сайт, а списки сайтов профиля в её мир не попадают.
enum ShieldAnswerScript {
    static func source(tokens: ShieldTokens, options: ShieldOptions) -> String {
        """
        (function(){'use strict';
        const EV="\(tokens.events)",L=\(options.answersJSON);
        let h='',p='';try{h=location.hostname||'';p=location.protocol||'';}catch(e){}
        try{let w=window;for(let i=0;!h&&i<8&&w.parent&&w.parent!==w;i++){w=w.parent;h=w.location.hostname||'';p=w.location.protocol||'';}}catch(e){}
        h=String(h).toLowerCase();
        // Решение об уведомлениях действует только на защищённой странице (https) или на местном адресе этого Mac.
        const ok=p==='https:'||(p==='http:'&&(h==='localhost'||h==='127.0.0.1'||h==='[::1]'||h.endsWith('.localhost')));
        h=h.replace(/^www\\./,'');
        const has=(l)=>ok&&!!h&&Array.isArray(l)&&l.indexOf(h)>=0;
        // Место — только сайту, которому человек разрешил, имя в имя (как решение хранится в настройках сайтов):
        // поддомен — другой сайт со своим вопросом.
        const geo=!!h&&Array.isArray(L.geo)&&L.geo.indexOf(h)>=0;
        const on=(n,yes)=>window.addEventListener(EV+':q-'+n,(e)=>{if(yes)e.preventDefault();});
        on('here',true);on('geo',geo);on('na',has(L.na));on('nd',has(L.nd));
        try{window.dispatchEvent(new Event(EV+':hello'));}catch(e){}
        })();
        """
    }
}
