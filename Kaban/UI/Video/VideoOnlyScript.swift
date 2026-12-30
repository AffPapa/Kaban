import Foundation

/// Режим «только видео» на странице: скрипт в нашем мире (`.defaultClient`) и лист стилей с одной меткой.
/// Главное видео (или кадр с плеером) растягивается на всю страницу, остальное скрывается; возврат снимает метки —
/// страница не перезагружается. Скрипт работает в главном кадре: видео в кадре с того же сайта находит сам,
/// плеер в кадре с чужого сайта растягивает целиком (внутрь чужого кадра не заглядывает).
enum VideoOnlyScript {
    /// Общая часть: поиск главного видео, метки, снятие. Состояние — `window.__kabanVideo` в нашем мире (сайту не видно).
    private static let library = """
    const MARK='kaban-vo',ANC='kaban-vo-anc',TARGET='kaban-vo-target',MEDIA='kaban-vo-media',STYLE='kaban-vo-style';
    const CSS=`
    html.${MARK},html.${MARK}>body{overflow:hidden!important;background:#000!important}
    html.${MARK} .${ANC}{transform:none!important;filter:none!important;-webkit-backdrop-filter:none!important;backdrop-filter:none!important;perspective:none!important;contain:none!important;container-type:normal!important;will-change:auto!important;overflow:visible!important;opacity:1!important;visibility:visible!important;clip-path:none!important;-webkit-mask:none!important;z-index:2147483647!important}
    html.${MARK} .${TARGET}{position:fixed!important;inset:0!important;left:0!important;top:0!important;right:0!important;bottom:0!important;width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;min-width:0!important;min-height:0!important;margin:0!important;padding:0!important;border:0!important;border-radius:0!important;transform:none!important;z-index:2147483647!important;background:#000!important;visibility:visible!important;opacity:1!important}
    html.${MARK} video.${TARGET},html.${MARK} .${TARGET} video.${MEDIA}{object-fit:contain!important}
    html.${MARK} .${TARGET} video.${MEDIA}{width:100%!important;height:100%!important;left:0!important;top:0!important;max-width:none!important;max-height:none!important;transform:none!important}
    html.${MARK} body *:not(.${ANC}):not(.${TARGET}):not(.${TARGET} *){visibility:hidden!important}
    `;
    const PLAYERS='#movie_player,.html5-video-player,.video-player__container,[data-a-target="video-player"],.video-js,.jwplayer,.plyr,.shaka-video-container,.dplayer,.bitmovinplayer-container,.flowplayer,[data-testid="videoPlayer"]';
    const KNOWN=/youtube|youtu\\.be|vimeo|twitch|rutube|vk\\.com\\/video_ext|vkvideo|ok\\.ru\\/videoembed|dailymotion|player|embed|video/i;
    function area(e){const r=e.getBoundingClientRect();return Math.max(0,r.width)*Math.max(0,r.height)}
    function collect(doc,out,depth){
      let list=[];try{list=doc.querySelectorAll('video')}catch(e){return}
      list.forEach(v=>out.push(v));
      if(depth<3)doc.querySelectorAll('iframe').forEach(f=>{let d=null;try{d=f.contentDocument}catch(e){}if(d)collect(d,out,depth+1)});
    }
    function collectShadow(doc,out){
      let n=0;const walk=root=>{for(const e of root.querySelectorAll('*')){if(++n>30000)return;if(e.shadowRoot){e.shadowRoot.querySelectorAll('video').forEach(v=>out.push(v));walk(e.shadowRoot)}}};
      walk(doc);
    }
    function score(v){
      const a=area(v);
      if(!(v.readyState>0||v.videoWidth>0||v.currentSrc||v.srcObject))return -1;
      if(a<64*64&&!(v.videoWidth>0))return -1;
      return (!v.paused&&!v.ended)?a*4+1e6:a;
    }
    function mainVideo(){
      const all=[];collect(document,all,0);if(!all.length)collectShadow(document,all);
      let best=null,bs=-1;for(const v of all){const s=score(v);if(s>bs){bs=s;best=v}}
      return best;
    }
    function mainFrame(any){
      let best=null,bs=-1;
      for(const f of document.querySelectorAll('iframe')){
        let own=null;try{own=f.contentDocument}catch(e){}
        if(own)continue;
        const a=area(f),r=f.getBoundingClientRect();if(r.width<200||r.height<110)continue;
        const known=KNOWN.test(f.src||'')||f.hasAttribute('allowfullscreen')||/autoplay|encrypted-media|fullscreen/.test(f.getAttribute('allow')||'');
        if(!known&&!any)continue;
        const s=a*(known?4:1);if(s>bs){bs=s;best=f}
      }
      return best;
    }
    /// Что растягивать вместо голого видео: плеер сайта (с его кнопками) или сам элемент.
    function boxFor(v){
      let host=v;for(let r=host.getRootNode();r&&r.host;r=host.getRootNode())host=r.host;   // видео в теневом дереве — берём его внешний элемент
      if(host!==v)return host;
      const p=v.closest(PLAYERS);
      if(p&&area(p)>0&&area(p)<=Math.max(area(v),1)*3)return p;
      return v;
    }
    function style(doc){
      if(doc.getElementById(STYLE))return;
      const s=doc.createElement('style');s.id=STYLE;s.textContent=CSS;(doc.head||doc.documentElement).appendChild(s);
    }
    function mark(el,st){
      const doc=el.ownerDocument;style(doc);st.docs.add(doc);
      doc.documentElement.classList.add(MARK);el.classList.add(TARGET);
      for(let p=el.parentElement;p&&p!==doc.documentElement;p=p.parentElement)p.classList.add(ANC);
      const fe=doc.defaultView&&doc.defaultView.frameElement;
      if(fe)mark(fe,st);                                                                   // кадр-предок растягиваем так же в его документе
    }
    function apply(st){
      const m=st.media,t=st.target;
      if(m&&m!==t&&m.ownerDocument===t.ownerDocument&&t.contains(m))m.classList.add(MEDIA);
      if(m&&m===t&&!m.hasAttribute('controls')){m.setAttribute('controls','');st.controls=true}
      mark(t,st);
    }
    function clear(st){
      if(st.obs)st.obs.disconnect();
      for(const doc of st.docs){
        try{
          doc.documentElement.classList.remove(MARK);
          doc.querySelectorAll('.'+ANC+',.'+TARGET+',.'+MEDIA).forEach(e=>e.classList.remove(ANC,TARGET,MEDIA));
          const s=doc.getElementById(STYLE);if(s)s.remove();
          if(doc.defaultView)doc.defaultView.dispatchEvent(new Event('resize'));
        }catch(e){}
      }
      if(st.controls&&st.media)st.media.removeAttribute('controls');
    }
    function watch(st){
      // Сайт при перерисовке может снять наши метки — возвращаем.
      st.obs=new MutationObserver(()=>{
        if(window.__kabanVideo!==st||!st.target.isConnected)return;
        if(!document.documentElement.classList.contains(MARK)||!st.target.classList.contains(TARGET))apply(st);
      });
      st.obs.observe(document.documentElement,{attributes:true,attributeFilter:['class']});
      st.obs.observe(st.target,{attributes:true,attributeFilter:['class']});
    }
    function enter(anyFrame){
      if(window.__kabanVideo){clear(window.__kabanVideo);window.__kabanVideo=null}
      const v=mainVideo();let st=null;
      if(v)st={media:v,target:boxFor(v),docs:new Set(),controls:false};
      else{const f=mainFrame(anyFrame);if(f)st={media:null,target:f,docs:new Set(),controls:false}}
      if(!st)return null;
      const r=st.target.getBoundingClientRect();st.w=r.width;st.h=r.height;               // размеры до растягивания — пропорции плеера в чужом кадре
      apply(st);watch(st);window.__kabanVideo=st;
      window.dispatchEvent(new Event('resize'));
      return st;
    }
    function report(st){
      const m=st.media;
      const w=m&&m.videoWidth>0?m.videoWidth:st.w,h=m&&m.videoHeight>0?m.videoHeight:st.h;
      return {ok:true,kind:m?'video':'frame',w:w||16,h:h||9,paused:m?(m.paused||m.ended):null};
    }
    """

    /// Найти, есть ли что показывать (страницу не меняет): `{ok, kind}`.
    static let probe = library + """
    const v=mainVideo();if(v)return {ok:true,kind:'video'};
    return mainFrame(anyFrame)?{ok:true,kind:'frame'}:{ok:false};
    """

    /// Включить режим: `{ok, kind: 'video'|'frame', w, h, paused}` или `{ok:false}`. Аргумент `anyFrame` —
    /// на странице что-то играет, значит годится и кадр, не похожий на известный плеер.
    static let enter = library + """
    const st=enter(anyFrame);return st?report(st):{ok:false};
    """

    /// Состояние раз в секунду; если сайт убрал плеер и поставил новый — режим включается заново.
    static let status = library + """
    let st=window.__kabanVideo;
    // Прошлый опрос плеера не нашёл (сайт убрал его на миг) и состояние пусто: ищем снова, а не отказываем до конца срока.
    if(!st){st=enter(anyFrame);return st?report(st):{ok:false}}
    if(!st.target.isConnected||(st.media&&!st.media.isConnected)){st=enter(anyFrame);return st?report(st):{ok:false}}
    if(!document.documentElement.classList.contains(MARK)||!st.target.classList.contains(TARGET))apply(st);
    return report(st);
    """

    /// Пауза/пуск главного видео: `true` — теперь на паузе, `false` — играет, `null` — видео в чужом кадре (решает приложение).
    static let toggle = """
    const st=window.__kabanVideo;const m=st&&st.media;if(!m)return null;
    if(want===null?(m.paused||m.ended):!want){try{await m.play()}catch(e){}}else m.pause();
    return m.paused||m.ended;
    """

    /// Снять режим: метки, лист стилей и наши `controls` убираются, страница остаётся как была.
    static let exit = library + """
    const st=window.__kabanVideo;if(st){clear(st);window.__kabanVideo=null}
    document.querySelectorAll('.'+ANC+',.'+TARGET+',.'+MEDIA).forEach(e=>e.classList.remove(ANC,TARGET,MEDIA));
    document.documentElement.classList.remove(MARK);const s=document.getElementById(STYLE);if(s)s.remove();
    return true;
    """
}
