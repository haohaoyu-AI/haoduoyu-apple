// 网页和外壳之间的那一层，iPhone 和 Mac 都用。每个页面最先跑，和录音没有关系：录音没接上时它也在。
// 两处大写的占位（网站地址、外壳设置）由 App 填，只能各出现一次。网站有 CSP，这里只用 DOM 和 CSSOM，不写内联样式和内联脚本。
(() => {
  'use strict';
  if (window !== top || location.origin !== {ORIGIN} || window.__haoduoyuShell) return;
  const inbox = window.webkit?.messageHandlers?.haoduoyuPage;
  if (!inbox) return;
  const setup = {SHELL}, phone = setup.platform === 'ios', root = document.documentElement;
  const post = (action, fields = {}) => { try { inbox.postMessage({action, ...fields}); } catch { /* 外壳正在关 */ } };

  // ---- 页面现在是什么样 ----
  const view = () => {
    const app = document.getElementById('app');
    if (!app || app.getAttribute('aria-hidden') === 'true' || document.getElementById('site-login-wait')) return 'waiting';
    if (document.getElementById('init-retry')) return 'error';
    if (document.querySelector('#main.minimal-login #login-form')) return 'login';
    if (document.querySelector('#main.minimal-login')) return 'setup';
    return document.querySelector('.shell[data-user] #main') ? 'workspace' : 'waiting';
  };
  const meta = name => document.querySelector(`meta[name="${name}"]`)?.content ?? '';
  const report = () => ({view: view(), shell: meta('haoduoyu-shell-version'), build: meta('haoduoyu-web-build'),
    color: meta('theme-color'), nav: getComputedStyle(root).getPropertyValue('--color-nav-solid').trim()});
  let told = '';
  const tell = () => {
    const now = report(), text = JSON.stringify(now);
    if (text !== told) { told = text; post('state', now); }
  };
  // 网页的脚本或样式没取到，页面会一直停在等待标志上。
  addEventListener('error', event => {
    const node = event.target;
    if (node?.localName === 'script' || node?.localName === 'link' && node.rel === 'stylesheet') post('broken', {part: node.localName});
  }, true);

  // ---- 视口、字号、键盘、轻震（只有 iPhone）----
  const fixViewport = () => {
    const tag = document.querySelector('meta[name="viewport"]');
    if (tag && !tag.content.includes('user-scalable')) tag.content += ', maximum-scale=1, user-scalable=no';
  };
  const textSize = percent => { root.style.webkitTextSizeAdjust = percent === 100 ? '' : percent + '%'; };
  let keyboardOpen = false;
  const hideNav = () => {
    const nav = document.querySelector('.mobile-nav');
    if (!nav || (nav.style.display === 'none') === keyboardOpen) return;
    if (keyboardOpen) nav.style.setProperty('display', 'none', 'important'); else nav.style.removeProperty('display');
  };
  const keyboard = open => { keyboardOpen = Boolean(open); hideNav(); };
  // WebKit 没有 navigator.vibrate。补上以后，网页自己的开关「触摸时轻震」照样管用。
  if (phone && !('vibrate' in navigator)) Object.defineProperty(Navigator.prototype, 'vibrate', {configurable: true, writable: true, value(pattern) {
    const list = (Array.isArray(pattern) ? pattern : [pattern]).map(Number);
    if (list.some(ms => !(ms >= 0))) return false;
    if (list.some(ms => ms > 0)) post('haptic', {kind: list.length > 1 ? 'alarm' : 'touch'});
    return true;
  }});

  // ---- 设置页里 App 自己的卡片。网页重画会清空位置，每次变化都看一眼，缺了才补 ----
  let cards = setup.cards ?? [];
  const cardNode = card => {
    const section = document.createElement('section'), title = document.createElement('h2');
    section.id = 'apple-card-' + card.id;
    section.className = 'card panel';
    section.dataset.appleCard = JSON.stringify(card);
    title.textContent = card.title;
    section.append(title);
    for (const row of card.rows) {
      const line = document.createElement(row.kind === 'button' ? 'button' : 'p');
      line.textContent = row.text;
      if (row.kind === 'hint') line.className = 'hint';
      if (row.kind === 'button') {
        line.type = 'button';
        line.className = 'btn';
        line.addEventListener('click', () => post('card', {card: card.id, row: row.id}));
      }
      section.append(line);
    }
    return section;
  };
  const placeCards = () => {
    for (const card of cards) {
      const slot = document.querySelector(`[data-client-slot="${card.slot}"]`), old = document.getElementById('apple-card-' + card.id);
      if (old && old.parentNode === slot && old.dataset.appleCard === JSON.stringify(card)) continue;
      if (old && old.parentNode === slot) old.replaceWith(cardNode(card));
      else { old?.remove(); slot?.append(cardNode(card)); }
    }
  };
  const setCards = next => { cards = next; placeCards(); };

  // ---- 网页一变就重看一遍，连着变只看一次 ----
  let looking = false;
  const look = () => {
    looking = false;
    if (phone) { fixViewport(); hideNav(); }
    placeCards();
    tell();
  };
  new MutationObserver(() => { if (!looking) { looking = true; setTimeout(look, 60); } })
    .observe(document, {subtree: true, childList: true, attributes: true, attributeFilter: ['aria-hidden', 'data-skin', 'content', 'data-user']});

  // ---- 网页自己用麦克风（按住说话、Mac 上的录音）----
  let asking = 0, stream = null;
  const devices = navigator.mediaDevices, openMic = devices?.getUserMedia;
  if (typeof openMic === 'function') devices.getUserMedia = function (...args) {
    const request = openMic.apply(devices, args);
    asking++;
    request.then(given => { asking--; stream = given; }, error => { asking--; if (error?.name === 'NotAllowedError') post('mic-denied'); });
    return request;
  };
  // 按住说话时锁屏、来电、叫 Siri，系统会收走手指。网页把这当成取消，说过的全丢；已经在录就改成「松手」，照常保存。
  // 手指已经上滑到「松手取消」的，网页自己记着，照样取消。
  if (phone) addEventListener('pointercancel', event => {
    const button = event.target?.closest?.('#app-voice-button');
    if (!button || !stream?.getAudioTracks().some(track => track.readyState === 'live')) return;
    event.stopImmediatePropagation();
    button.dispatchEvent(new PointerEvent('pointerup', {bubbles: true, pointerId: event.pointerId, pointerType: event.pointerType,
      isPrimary: event.isPrimary, clientX: event.clientX, clientY: event.clientY}));
  }, true);

  // ---- 连着点几个下载时一个一个来，不然后一个会顶掉前一个 ----
  const clickNow = HTMLElement.prototype.click, downloads = [];
  let downloading = false, dropped = false, nextDownload = () => {};
  // 归档过的长录音，网页是一段一段取回来再点下载的，中间隔好几秒。还在取就先不收尾，不然一段弹一次。
  const fetchNow = window.fetch;
  let fetching = 0;
  window.fetch = function (input, init) {
    const answer = fetchNow.call(this, input, init);
    if (/^bytes=\d+-$/.test(init?.headers?.Range ?? '')) { // 只有取归档原声时这样要
      fetching++;
      const over = () => setTimeout(() => { fetching--; }, 4000);
      answer.then(over, over);
    }
    return answer;
  };
  const runDownloads = async () => {
    while (downloads.length || fetching > 0) {
      if (!downloads.length) {
        post('downloads', {left: 0, more: true});
        await new Promise(next => setTimeout(next, 300));
        continue;
      }
      post('downloads', {left: downloads.length, more: fetching > 0});
      const {url, name} = downloads.shift(), link = document.createElement('a');
      link.href = url;
      link.download = name;
      const started = new Promise(resolve => { nextDownload = resolve; setTimeout(resolve, 1500); });
      clickNow.call(link);
      await started;
    }
    downloading = dropped = false;
    post('downloads', {left: 0, more: false});
  };
  Object.defineProperty(HTMLAnchorElement.prototype, 'click', {configurable: true, writable: true, value() {
    const ours = this.hasAttribute('download') && (this.href.startsWith(location.origin + '/') || this.href.startsWith('blob:' + location.origin + '/'));
    if (!ours) { clickNow.call(this); return; }
    if (dropped) return;
    downloads.push({url: this.href, name: this.download});
    if (!downloading) { downloading = true; setTimeout(runDownloads); }
  }});

  // ---- 网站发了新版 ----
  const shells = async update => {
    const page = meta('haoduoyu-shell-version');
    const registration = await navigator.serviceWorker?.getRegistration('/').catch(() => null);
    if (!registration) return {page, active: '', installing: false};
    if (update) await registration.update().catch(() => {});
    registration.waiting?.postMessage({type: 'HAODUOYU_SHELL_ACTIVATE'});
    let active = '';
    try {
      if (await caches.has('haoduoyu-shell-clients-v1')) {
        const record = await (await caches.open('haoduoyu-shell-clients-v1')).match(location.origin + '/__haoduoyu_sw_internal__/active');
        const version = record ? (await record.json()).version : '';
        if (/^[a-f0-9]{64}$/.test(version ?? '') && await caches.has('haoduoyu-shell-v1-' + version)) active = version;
      }
    } catch { /* 读不到就当没有新版 */ }
    return {page, active, installing: Boolean(registration.installing || registration.waiting)};
  };
  // 空串表示现在可以重新载入，不会丢东西；否则是要等的原因。
  const blocker = async () => {
    if (asking > 0) return 'recording';
    const locks = await navigator.locks?.query?.().catch(() => null);
    if ([...(locks?.held ?? []), ...(locks?.pending ?? [])].some(lock => String(lock.name).startsWith('haoduoyu-recording:'))) return 'recording';
    if (document.querySelector('#rl-rec-layer,#rl-sheet-layer,#rl-dialog-layer,#phone-pause,#phone-choice,.is-recording,.is-transcribing')) return 'recording';
    if (downloading) return 'downloading';
    if (document.getElementById('overlay')?.childElementCount ||
      [...document.querySelectorAll('[aria-modal="true"],dialog[open],.popover')].some(node => node.getClientRects().length)) return 'dialog';
    if ([...document.querySelectorAll('audio,video')].some(media => !media.paused && !media.ended)) return 'playing';
    const active = document.activeElement, kinds = ['text', 'search', 'url', 'email', 'tel', 'number', 'password', 'textarea'];
    if ([...document.querySelectorAll('input,textarea')].some(field => kinds.includes(field.type) && field.value.trim() &&
      (field === active || field.value !== field.defaultValue))) return 'typing';
    if (active?.isContentEditable && active.textContent.trim()) return 'typing';
    const leave = new Event('beforeunload', {cancelable: true});
    dispatchEvent(leave);
    return leave.defaultPrevented ? 'busy' : '';
  };
  // 和网站自己的「有新版本」按钮一样：先让各页把草稿存好。返回 true 才能重新载入；不载入了要叫 resume。
  let resume = () => {};
  const flush = async () => {
    const pending = [], failures = [];
    let open = true;
    const detail = Object.freeze({
      waitUntil(promise) { if (!open) throw new Error('REFRESH_WAIT_CLOSED'); pending.push(Promise.resolve(promise)); },
      onFailure(callback) {
        if (!open || typeof callback !== 'function') throw new Error('REFRESH_FAILURE_CALLBACK_INVALID');
        failures.push(callback);
      }
    });
    dispatchEvent(new CustomEvent('haoduoyu:before-refresh', {detail}));
    open = false;
    resume = () => { for (const callback of failures.splice(0)) try { callback(new Error('REFRESH_CANCELLED')); } catch { /* 逐个恢复 */ } };
    const results = await Promise.race([Promise.allSettled(pending), new Promise(done => setTimeout(done, 5000, null))]);
    if (results?.every(row => row.status === 'fulfilled')) return true;
    resume();
    return false;
  };

  if (phone) textSize(setup.textPercent ?? 100);
  Object.defineProperty(window, '__haoduoyuShell', {value: Object.freeze({report, keyboard, textSize, setCards, shells, blocker, flush,
    resume: () => resume(), downloadStarted: () => nextDownload(),
    // 人点了“取消”：这一批后面的都不要了，网页还在取的那几段也不要。
    dropDownloads: () => { downloads.length = 0; dropped = downloading; },
    // 先收录音界面，再走网站自己的返回。false 表示已经在首页。
    back: () => (window.__phoneRecorderBack?.() || window.__haoduoyuBack?.()) === true})});
  post('start');
})();
