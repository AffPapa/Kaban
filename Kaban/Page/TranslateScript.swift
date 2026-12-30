/// Скрипт перевода страницы. Живёт в отдельном мире (`.defaultClient`): ни его имён, ни самого факта, что он есть, сайт не видит.
/// Ставится не на каждую страницу, а только когда человек попросил перевод.
///
/// Меняется одно — текст внутри уже существующих текстовых узлов. Узлы не заменяются, классы, `lang` и заголовок страницы
/// не трогаются: сайты на React от этого не ломаются, а «страница переведена на такой-то язык» нигде не написано.
/// Совсем скрыть перевод нельзя: сайт может прочитать собственный текст со страницы.
enum TranslateScript {
    /// Чего не переводим: код, поля ввода, правка текста на странице и то, что сам сайт просит не переводить.
    private static let skip = "script,style,noscript,template,code,pre,kbd,samp,tt,textarea,input,select,datalist,svg,math,canvas,object,iframe,"
        + "[translate=no],.notranslate,[contenteditable]:not([contenteditable=false])"

    /// Образец текста страницы для определения языка. `on` — страница уже переведена (вернулись кнопкой «Назад»).
    static let sample = """
    const SKIP = '\(skip)';
    const out = []; let long = 0, seen = 0;
    if (document.body) {
      const w = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {acceptNode: n =>
        n.nodeType === 1 ? (n.matches(SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP) : NodeFilter.FILTER_ACCEPT});
      while (w.nextNode() && seen++ < 4000 && long < 3000) {
        const t = w.currentNode.nodeValue.trim();
        if (t.length < 2 || !/\\p{L}/u.test(t)) continue;
        out.push(t.slice(0, 600)); if (t.length >= 20) long += Math.min(t.length, 600);
      }
    }
    // Длинные куски надёжнее коротких: язык меню и кнопок часто не тот, что у самой страницы.
    const big = out.filter(t => t.length >= 20);
    // `src` — с какого языка эту страницу переводили: после «Назад» язык уже переведённого текста — не исходный.
    return {on: !!(window.__kabanTr && window.__kabanTr.on), src: (window.__kabanTr && window.__kabanTr.src) || '', text: (long >= 200 ? big : out).join('\\n').slice(0, 4000)};
    """

    static let engine = """
    if (!window.__kabanTr) {
      const SKIP = '\(skip)';
      const known = new WeakMap();   // узел → {o: как было, t: перевод или null, n: сколько раз переводили}
      let refs = [], waiting = new Set(), order = [], orderY = -1, sent = new Map(), nextID = 1, idle = false, timer = 0, observer = null;
      const T = window.__kabanTr = {on: false, src: '', room: 20000};

      const inSkipped = (el) => { for (let e = el; e; ) { if (e.closest(SKIP)) return true; const r = e.getRootNode(); e = r && r.host ? r.host : null; } return false; };
      // Текст за это время оказался там, где не переводим (блок начали править прямо на странице).
      const skipped = (n) => { const p = n.parentElement || (n.parentNode && n.parentNode.host); return !!p && inSkipped(p); };
      const add = (n) => {
        const v = n.nodeValue;
        if (v.length < 2 || !/\\p{L}/u.test(v)) return;
        let e = known.get(n);
        if (e) {
          if (v === e.t || waiting.has(n)) return;      // наша же запись или уже в очереди
          if (e.n > 50) return;                         // сайт упорно возвращает своё — не спорим
          e.o = v; e.t = null;
        } else { e = {o: v, t: null, n: 0}; known.set(n, e); refs.push(new WeakRef(n)); }
        waiting.add(n); orderY = -1;
        if (idle && !timer) timer = setTimeout(() => { timer = 0; idle = false; try { window.webkit.messageHandlers.kaban.postMessage({type: 'tr'}); } catch (e) {} }, 120);
      };
      const collect = (root) => {
        if (root.nodeType === 3) { if (root.parentElement && !inSkipped(root.parentElement)) add(root); return; }
        if (root.nodeType !== 1 && root.nodeType !== 11) return;
        if (root.nodeType === 1 && inSkipped(root)) return;
        const enter = (el) => { if (el.shadowRoot) { observer.observe(el.shadowRoot, WATCH); collect(el.shadowRoot); } };
        if (root.nodeType === 1) enter(root);
        const w = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {acceptNode: n =>
          n.nodeType === 1 && n.matches(SKIP) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT});
        while (w.nextNode()) { const n = w.currentNode; if (n.nodeType === 3) add(n); else enter(n); }
      };
      const WATCH = {subtree: true, childList: true, characterData: true};

      // Сначала то, что на экране, потом ниже, потом выше, спрятанное (меню, вкладки) — последним.
      const sort = () => {
        const h = window.innerHeight, list = [];
        for (const n of waiting) {
          const p = n.parentElement || (n.parentNode && n.parentNode.host);
          if (!n.isConnected || !p) { waiting.delete(n); known.delete(n); continue; }
          const r = p.getBoundingClientRect();
          const band = r.width === 0 || r.height === 0 ? 3 : r.bottom > 0 && r.top < h ? 0 : r.top >= h ? 1 : 2;
          list.push([band * 1e8 + Math.min(Math.abs(r.top), 1e7), n]);
        }
        list.sort((a, b) => a[0] - b[0]);
        order = list.map(x => x[1]).reverse(); orderY = window.scrollY;
      };
      // Значки-шрифты: «menu» или «close» в них — не слово, а рисунок.
      const isIcon = (n) => { const p = n.parentElement; return !!p && /icon|symbol|awesome|glyph/i.test(getComputedStyle(p).fontFamily.split(',')[0]); };

      T.start = () => {
        if (T.on) return true;
        T.on = true; idle = false;
        observer = new MutationObserver((records) => {
          for (const r of records) {
            if (r.type === 'characterData') { if (r.target.nodeType === 3) collect(r.target); }
            else for (const n of r.addedNodes) collect(n);
          }
        });
        observer.observe(document.documentElement, WATCH);
        if (document.body) collect(document.body);
        return true;
      };
      T.next = (count, chars) => {
        if (!T.on) return [];
        if (orderY < 0 || Math.abs(window.scrollY - orderY) > window.innerHeight / 2) sort();
        const out = []; let size = 0;
        while (order.length && out.length < count && size < chars) {
          const n = order.pop(), e = known.get(n);
          if (!waiting.delete(n) || !e) continue;
          if (skipped(n)) { known.delete(n); continue; }
          e.o = n.nodeValue;
          const text = e.o.trim();
          if (!text || isIcon(n)) continue;
          const id = nextID++;
          sent.set(id, [n, e.o]); out.push([id, text]); size += text.length;
        }
        idle = out.length === 0;
        return out;
      };
      T.apply = (pairs) => {
        if (!T.on) return 0;
        let done = 0;
        for (const [id, text] of pairs) {
          const was = sent.get(id); sent.delete(id);
          if (!was) continue;
          const [n, before] = was, e = known.get(n);
          if (!e || n.nodeValue !== before) continue;   // пока переводили, сайт написал другое — оно уже снова в очереди
          if (skipped(n)) { known.delete(n); continue; }   // пока переводили, блок начали править
          const s = e.o.length - e.o.trimStart().length, t = e.o.trimEnd().length;
          e.t = e.o.slice(0, s) + text + e.o.slice(t); e.n++;
          if (e.t !== e.o) n.nodeValue = e.t;
          done++;
        }
        // Переведённый узел, временно убранный со страницы, остаётся в списке: вернётся — «Показать оригинал» должен его найти.
        if (refs.length > T.room) refs = refs.filter(r => { const n = r.deref(); if (!n) return false; if (n.isConnected) return true;
          const e = known.get(n); if (e && e.t !== null) return true; known.delete(n); waiting.delete(n); return false; });
        return done;
      };
      T.stop = () => {
        T.on = false; idle = false;
        if (observer) { observer.disconnect(); observer = null; }
        if (timer) { clearTimeout(timer); timer = 0; }
        let back = 0;
        for (const r of refs) {
          const n = r.deref(), e = n && known.get(n);
          if (e && e.t !== null && n.nodeValue === e.t) { if (e.t !== e.o) n.nodeValue = e.o; back++; }
          if (n) known.delete(n);
        }
        refs = []; waiting = new Set(); order = []; orderY = -1; sent = new Map();
        return back;
      };
    }
    """

    /// `src` — язык страницы до перевода: запоминается в самой странице (см. `sample`).
    static let start = engine + "\nif (typeof src === 'string') window.__kabanTr.src = src;\nreturn window.__kabanTr.start();"
    static let next = "return window.__kabanTr ? window.__kabanTr.next(count, chars) : [];"
    static let apply = "return window.__kabanTr ? window.__kabanTr.apply(pairs) : 0;"
    static let stop = "return window.__kabanTr ? window.__kabanTr.stop() : 0;"
}
