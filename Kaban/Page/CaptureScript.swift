/// Скрипт полного снимка: прокручивает страницу по частям и потом возвращает всё как было. Живёт в отдельном мире.
///
/// На время съёмки у «плавающих» частей меняется вид: прилипающие (`sticky`) встают на своё место в тексте, а закреплённые
/// (`fixed`) — шапка, кнопка чата — видны один раз: верхние на первой части снимка, нижние на последней. Иначе они
/// повторились бы на каждом экране.
enum CaptureScript {
    static let begin = """
    const de = document.scrollingElement || document.documentElement;
    const frame = () => new Promise(r => { let done = false; const f = () => { if (!done) { done = true; r(); } };
      setTimeout(f, 150); requestAnimationFrame(() => requestAnimationFrame(f)); });
    const all = (root, visit) => { for (const el of root.querySelectorAll('*')) { visit(el); if (el.shadowRoot) all(el.shadowRoot, visit); } };
    // Прокручивается не сама страница, а её середина (кабинеты, почта) — снимаем содержимое этой части.
    let box = null;
    if (de.scrollHeight <= window.innerHeight + 4) {
      let best = window.innerWidth * window.innerHeight * 0.4;
      all(document, el => {
        if (el.scrollHeight <= el.clientHeight + 40) return;
        const area = el.clientWidth * el.clientHeight;
        if (area > best && /auto|scroll|overlay/.test(getComputedStyle(el).overflowY)) { best = area; box = el; }
      });
    }
    const top = () => box ? box.scrollTop : window.scrollY;
    const to = (y) => box ? box.scrollTo({top: y, left: box.scrollLeft, behavior: 'instant'}) : window.scrollTo({top: y, left: window.scrollX, behavior: 'instant'});
    const view = () => box ? box.clientHeight : window.innerHeight;
    const height = () => box ? box.scrollHeight : Math.max(de.scrollHeight, window.innerHeight);
    const start = top(), saved = new Map(), hidden = new Set(), seen = new Set(), bare = new Set();
    const set = (el, props) => {
      if (!seen.has(el)) { seen.add(el); if (!el.hasAttribute('style')) bare.add(el); }
      if (!saved.has(el)) saved.set(el, []);
      const list = saved.get(el);
      for (const k in props) { list.push([k, el.style.getPropertyValue(k), el.style.getPropertyPriority(k)]); el.style.setProperty(k, props[k], 'important'); }
    };
    const back = (el) => { const list = saved.get(el); saved.delete(el);
      if (!list) return;
      for (const [k, v, p] of list.reverse()) { if (v) el.style.setProperty(k, v, p); else el.style.removeProperty(k); } };
    const settle = (first, last) => {
      const h = window.innerHeight;
      all(document, el => {
        // Сама снимаемая часть и всё, в чём она лежит, — не «плавающая шапка»: спрятать их — получить пустые кадры.
        if (box && (el === box || el.contains(box))) return;
        const pos = getComputedStyle(el).position;
        if (pos === 'sticky') { set(el, {position: 'relative', top: 'auto', bottom: 'auto', left: 'auto', right: 'auto'}); return; }
        if (pos !== 'fixed') return;
        const r = el.getBoundingClientRect();
        if (r.width === 0 || r.height === 0) return;
        const upper = r.height > h * 0.8 || r.top + r.height / 2 < h / 2;
        const show = upper ? first : last;
        // Появляется сразу, без плавного проявления: иначе на снимке остался бы полупрозрачным.
        if (show) { if (hidden.delete(el)) { back(el); set(el, {transition: 'none'}); } }
        else if (!hidden.has(el)) { hidden.add(el); set(el, {transition: 'none', opacity: '0'}); }
      });
    };
    window.__kabanShot = {
      // Пройти страницу до конца: картинки, которые грузятся при прокрутке, должны успеть появиться.
      warm: async (limit, seconds) => {
        const until = Date.now() + seconds * 1000;
        for (let y = 0; y < Math.min(height(), limit) && Date.now() < until; y += view()) { to(y); await frame(); }
        const images = [...document.images].filter(i => !i.complete && i.getBoundingClientRect().width > 0);
        const wait = Promise.all(images.map(i => new Promise(r => { i.addEventListener('load', r, {once: true}); i.addEventListener('error', r, {once: true}); })));
        await Promise.race([wait, new Promise(r => setTimeout(r, 4000))]);
        to(0); await frame();
        return height();
      },
      go: async (y, first, last) => {
        to(y); await frame();
        if (!(first && last)) { settle(first, last); await frame(); }
        return top();
      },
      // Место и размер снимаемой части в точках страницы.
      place: () => { if (!box) return {x: 0, y: 0, w: window.innerWidth, h: window.innerHeight, iw: window.innerWidth, top: top(), all: height()};
        const r = box.getBoundingClientRect();
        return {x: r.left + box.clientLeft, y: r.top + box.clientTop, w: box.clientWidth, h: box.clientHeight, iw: window.innerWidth, top: top(), all: height()}; },
      end: () => { for (const el of [...saved.keys()]) back(el);
        for (const el of bare) if (el.getAttribute('style') === '') el.removeAttribute('style');   // не было — и нет
        to(start); delete window.__kabanShot; }
    };
    return true;
    """
    static let warm = "return await window.__kabanShot.warm(limit, seconds);"
    static let go = "return await window.__kabanShot.go(y, first, last);"
    static let place = "return window.__kabanShot.place();"
    static let end = "if (window.__kabanShot) window.__kabanShot.end(); return true;"
}
