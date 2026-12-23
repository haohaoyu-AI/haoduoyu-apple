// 录音界面。网页只管显示和收手势，麦克风、时钟、文件和上传都归 App。
// 移植自安卓 5.4.0 的 shell-recorder.js。和安卓不一样的地方都标了「iOS」，别的行为要保持一致。
(() => {
  const port = window.HaoduoyuVoicePort;
  if (!port || window !== top) return;
  const find = selector => document.querySelector(selector);
  const command = (action, fields = {}) => port.postMessage(JSON.stringify({type:'lecture', action, ...fields}));
  let owner, take, timer, selected, choosing, opening, confirmed = new Set();
  let stopAllowedAt = 0;
  let lastToggle, cancelId, collapsed = false, levelAt = -Infinity;
  const closedSilent = new Set(); // Takes without sound that Back put aside until the next page load.
  const calm = window.matchMedia?.('(prefers-reduced-motion: reduce)');
  // 现在登录的是谁。对不上的一个字都不显示，也不发命令。
  window.__recordingOwner = () => {
    try {
      const me = JSON.parse(localStorage.getItem('haoduoyu.session.v1'))?.me;
      return me?.login === true && /^[0-9a-f]{64}$/.test(me.recordingScope || '') ? me.recordingScope : '';
    } catch { return ''; }
  };
  // iOS：网站的 CSP 是 style-src 'self'，写在 HTML 里的 style="" 会被浏览器丢掉。样式一律用 CSSOM 设。
  const dress = (root, styles) => {
    for (const [selector, css] of Object.entries(styles))
      for (const node of root.querySelectorAll(selector)) node.style.cssText = css;
  };

  // iOS：全屏录音页或选类别的面板开着时，App 关掉左缘侧滑返回，不让底下的网页自己换页。
  let overlayOpen = false;
  function tellOverlay() {
    const now = Boolean(find('#phone-choice,#phone-remove') || (take && !collapsed && find('#phone-pause')));
    if (now === overlayOpen) return;
    overlayOpen = now;
    command('overlay', {open:now});
  }
  const clock = ms => new Date(ms).toISOString().slice(ms >= 3600000 ? 11 : 14, 19);
  const put = (element, text) => { if (element && element.textContent !== text) element.textContent = text; };
  const TOP = 'calc(18px + env(safe-area-inset-top))'; // iOS：网页画到了状态栏下面，要自己让开。
  function paint() {
    const button = find('.nav-record');
    if (!take) return;
    if (button) {
      button.classList.add('is-recording');
      const status = take.finishing ? '保存中' : take.paused ? '已暂停' : '录音中';
      let label = button.querySelector('.nav-record-status');
      if (!label) {
        label = document.createElement('span');
        label.className = 'nav-record-status';
        button.prepend(label);
      }
      put(label, status);
      put(button.querySelector('.nav-label'), clock(take.duration_ms));
      button.setAttribute('aria-label', status + ' ' + clock(take.duration_ms) + '，点按展开录音');
    }
    let bar = find('#phone-pause');
    if (!bar) {
      bar = document.createElement('div');
      bar.id = 'phone-pause';
      bar.className = 'card';
      bar.style.cssText = 'position:fixed;z-index:9999;inset:0;box-sizing:border-box;display:flex;flex-direction:column;gap:14px;padding:' + TOP +
        ' 20px calc(22px + env(safe-area-inset-bottom));border:0;border-radius:0;background:var(--bg,#fffcf6);color:var(--text,#282725);text-align:center';
      // 元素的先后和 id 不能改：网站 mobile.css 按 #phone-pause > header、strong、span、div:last-child 排版。
      bar.innerHTML = '<header><button class="btn" data-phone="collapse">收起</button><b>新录音</b>' +
        '<button class="btn" data-phone="captions" aria-controls="phone-words" aria-expanded="true"></button></header>' +
        '<div><div id="phone-words"></div></div>' +
        '<button class="btn" data-phone="retry-captions">重试转写</button>' +
        '<div id="phone-level" aria-hidden="true">' + '<i></i>'.repeat(21) + '</div>' +
        '<strong></strong><span></span>' +
        '<div><button class="btn" data-phone="cancel-take">取消</button>' +
        '<button class="btn" data-phone="pause"></button>' +
        '<button class="btn" data-phone="finish">完成</button></div>';
      dress(bar, {
        'header': 'display:flex;align-items:center;justify-content:space-between',
        ':scope > div:nth-of-type(1)': 'flex:1;min-height:0;overflow:hidden',
        '#phone-words': 'height:100%;max-height:40vh;white-space:pre-wrap;overflow-wrap:anywhere;overflow:auto;text-align:left;font-size:19px;line-height:1.85',
        '#phone-level': 'display:flex;justify-content:center;align-items:center;gap:3px;height:20px;color:#db673b;contain:content',
        '#phone-level i': 'width:3px;height:2px;background:currentColor;border-radius:2px;transition:' + (calm?.matches ? 'none' : 'height .12s linear'),
        ':scope > strong': 'font:500 42px/1.1 ui-monospace,monospace',
        ':scope > span': 'font-size:13px',
        ':scope > div:last-child': 'display:flex;justify-content:space-between;align-items:center',
        '[data-phone=pause]': 'border-radius:50%;width:68px;height:68px;padding:0;background:#c64e2a;color:white',
      });
      // iOS：手指在录音页上拖动时，底下的网页不跟着滚。只有字幕那一块可以滚。
      // 从左边缘开始的不拦：那是侧滑返回，拦下了 App 就收不到。
      let fromEdge = false;
      bar.addEventListener('touchstart', event => { fromEdge = event.touches[0].clientX < 30; }, {passive:true});
      bar.addEventListener('touchmove', event => {
        if (!fromEdge && !event.target.closest('.live-cap-window,#phone-words')) event.preventDefault();
      }, {passive:false});
      document.body.append(bar);
    }
    bar.style.display = collapsed ? 'none' : 'flex';
    put(bar.querySelector(':scope > strong'), clock(take.duration_ms));
    put(bar.querySelector(':scope > span'), take.tip || (take.mode === 'pick' && navigator.onLine === false
      ? '原声先存手机，选好类别并联网后才上传。' : take.paused ? '已存手机' : '可锁屏录音'));
    // Between pushes from the phone, or when it cannot push, one step per snapshot as before.
    if (take.paused || take.finishing || performance.now() - levelAt > 300) paintLevel(bar);
    const pause = bar.querySelector('[data-phone=pause]');
    put(pause, take.paused ? '继续' : '暂停');
    pause.disabled = take.finishing;
    paintWords(bar);
    tellOverlay();
  }
  function paintLevel(bar) {
    const bars = bar.querySelector('#phone-level').children;
    if (take.paused || take.finishing) {
      for (const line of bars) line.style.height = '2px';
      return;
    }
    for (let j = 0; j < bars.length - 1; j++) bars[j].style.height = bars[j + 1].style.height;
    bars[bars.length - 1].style.height = Math.min(20, 2 + Math.sqrt(take.level || 0) / 2) + 'px';
  }
  function paintWords(bar) {
    const toggle = bar.querySelector('[data-phone=captions]'), retry = bar.querySelector('[data-phone=retry-captions]');
    const words = bar.querySelector('#phone-words');
    // iOS：App 没有本机字幕时 captions 是 null。不给收起文字的开关，只说一句录完会怎样。
    toggle.style.visibility = take.captions ? '' : 'hidden';
    if (!take.captions) {
      retry.style.display = 'none';
      put(words, take.paused ? '已暂停' : '原声正在录。录完选好种类，网站会转成文字。');
      return;
    }
    put(toggle, words.hidden ? '展开文字' : '收起文字');
    toggle.setAttribute('aria-expanded', String(!words.hidden));
    retry.style.display = words.hidden || take.paused || take.finishing || !(take.captions.unavailable || take.captions.unheard) ? 'none' : '';
    const text = take.captions.text || '';
    const message = take.paused ? '已暂停' : take.captions.unavailable
      ? '本机暂无法实时转写，原声继续录制' : take.captions.recovering
      ? '正在恢复转写，原声继续录制' : take.captions.unheard
      ? '还没听出新的文字，原声继续录制' : !text ? '正在听，等待本机转写…' : '';
    const follow = words.scrollHeight - words.scrollTop - words.clientHeight < 24;
    put(words, [text, message].filter(Boolean).join('\n'));
    if (follow) words.scrollTop = words.scrollHeight;
  }
  function resetClock() {
    find('#phone-pause')?.remove();
    const button = find('.nav-record');
    if (!button || !take) return;
    button.classList.remove('is-recording');
    button.querySelector('.nav-record-status')?.remove();
    put(button.querySelector('.nav-label'), '录音');
    button.setAttribute('aria-label', '开始录音');
  }

  function ask(row, dropping = false) {
    let sheet = find('#phone-choice');
    if (!sheet) {
      sheet = document.createElement('div');
      sheet.id = 'phone-choice';
      document.body.append(sheet);
    }
    const kinds = [['diary','日记','当天日记',row.parts <= 24],['long','长录音','录音库',true]];
    if (choosing?.id !== row.id) selected = null;
    choosing = row;
    sheet.innerHTML = dropping
      ? '<div class="rl-backdrop"></div><div class="rl-dialog rl-drop" role="alertdialog"><h3>不要这段？</h3><p>删除后无法找回。</p><div class="rl-actions"><button class="btn" data-phone="cancel">取消</button><button class="btn rl-solid-danger" data-phone="discard">确认丢弃</button></div></div>'
      : '<div class="rl-backdrop"></div><div class="rl-sheet rl-entry rl-after" role="dialog" aria-modal="true"><div class="rl-grab"></div>' +
        '<div class="rl-sheet-head"><h2>' + (row.saved ? '录好了 · ' + clock(row.saved) : '未录到声音') + '</h2></div>' +
        (row.saved ? '<p class="rl-after-note">原声已存手机，选好类别并联网后才上传。</p>' +
          '<button class="btn" data-phone="listen">回听本机原声</button><div class="rl-kinds rl-kinds-two">' +
          kinds.map(([mode,name,note,ok]) => '<button class="rl-kind' + (mode === selected ? ' is-on' : '') +
            '" data-phone="kind" data-mode="' + mode + '" aria-pressed="' + (mode === selected) + '"' + (ok ? '' : ' disabled') +
            '><b>' + name + '</b><small>' + (ok ? note : '分段过多') + '</small></button>').join('') + '</div>' : '') +
        '<div class="rl-after-acts"><button class="btn" data-phone="drop">丢弃</button>' +
        (row.saved ? '<button class="btn" data-phone="later">稍后归类</button><button class="btn primary" data-phone="done"' + (selected ? '' : ' disabled') + '>完成</button>' : '') + '</div></div>';
    tellOverlay();
  }
  let pendingUploads = [], hintTimer;
  // iOS：长录音开着麦克风时，网页不能再开一次。App 那边也会拒绝，但网页只会说成没有权限，所以先在这里说明白。
  const media = navigator.mediaDevices, openMicrophone = media?.getUserMedia;
  if (openMicrophone) media.getUserMedia = wanted => {
    if (!take || take.paused) return openMicrophone.call(media, wanted);
    hint('请先结束底栏录音');
    return Promise.reject(new DOMException('recording', 'NotAllowedError'));
  };
  function hint(text) {
    let box = find('#phone-record-hint');
    if (!box) {
      box = document.createElement('div');
      box.id = 'phone-record-hint';
      box.className = 'card';
      box.setAttribute('role', 'status');
      box.style.cssText = 'position:fixed;z-index:10001;left:50%;transform:translateX(-50%);width:max-content;max-width:92vw;padding:10px 14px;pointer-events:none';
      document.body.append(box);
    }
    // iOS：录音页开着时放高一点，不压住暂停键。
    box.style.bottom = 'calc(' + (take && !collapsed ? 200 : 86) + 'px + env(safe-area-inset-bottom))';
    put(box, text);
    clearTimeout(hintTimer);
    hintTimer = setTimeout(() => box.remove(), 3200);
  }

  // Keep the phone's queue outside the site's list. The site treats phone rows as long recordings
  // and may replace its entire list on refresh.
  function showUploads() {
    const body = find('#notes-recordings .rl-body');
    let panel = find('#phone-uploads');
    if (!pendingUploads.length || !body || owner !== window.__recordingOwner()) {
      panel?.remove();
      return;
    }
    const key = JSON.stringify(pendingUploads.map(row => [row.id, row.mode, row.status_label, row.problem]));
    if (panel?.dataset.state === key) return;
    panel?.remove();
    panel = document.createElement('section');
    panel.id = 'phone-uploads';
    panel.dataset.state = key;
    panel.setAttribute('aria-label', '手机待传录音');
    for (const row of pendingUploads) {
      const card = document.createElement('div');
      card.className = 'card';
      card.dataset.id = row.id;
      card.style.cssText = 'display:flex;align-items:center;justify-content:space-between;gap:8px;padding:10px 12px;margin-bottom:8px';
      const label = document.createElement('span');
      label.style.flex = '1';
      label.textContent = row.mode === 'pick' ? '待归类 · ' + row.business_day + ' · ' + clock(row.saved) : '日记 · ' + row.business_day +
        ' · ' + clock(row.duration_ms) + ' · ' + row.status_label;
      card.append(label);
      const act = (name, text) => {
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'btn';
        button.style.flex = 'none';
        button.dataset.phone = name;
        button.textContent = text;
        card.append(button);
      };
      if (row.mode === 'pick') act('classify', '归类');
      else if (row.problem) {
        act('retry', '重试');
        act('remove', '删除'); // iOS：安卓在这里没有删除，网站上删掉的日记会一直留着一张卡。
      }
      panel.append(card);
    }
    body.before(panel);
  }
  let removing = null;
  function askRemove(row) {
    removing = row;
    let sheet = find('#phone-remove');
    if (!row) { sheet?.remove(); tellOverlay(); return; }
    if (!sheet) {
      sheet = document.createElement('div');
      sheet.id = 'phone-remove';
      document.body.append(sheet);
    }
    sheet.innerHTML = '<div class="rl-backdrop"></div><div class="rl-dialog rl-drop" role="alertdialog"><h3>删除这条录音？</h3><p>' +
      (row.created ? '手机原声会删除，网站已收到的内容会在最近删除里保留 30 天。' : '手机原声删除后不能找回。') +
      '</p><div class="rl-actions"><button class="btn" data-phone="remove-no">先不删</button><button class="btn rl-solid-danger" data-phone="remove-yes">删除</button></div></div>';
    tellOverlay();
  }

  function reset() {
    clearTimeout(timer);
    resetClock();
    owner = take = choosing = opening = null;
    stopAllowedAt = 0;
    lastToggle = null;
    confirmed.clear();
    pendingUploads = [];
    removing = null;
    find('#phone-uploads')?.remove();
    find('#phone-record-hint')?.remove();
    find('#phone-choice')?.remove();
    find('#phone-remove')?.remove();
    tellOverlay();
  }
  window.addEventListener('haoduoyu:lecture-reset', reset);
  if (typeof BroadcastChannel === 'function') {
    const login = new BroadcastChannel('haoduoyu-site-login');
    login.onmessage = event => {
      if (event.data === 'signed-out') { reset(); command('logout', {siteLoginLost:true}); }
    };
    window.addEventListener('pagehide', () => login.close(), {once:true});
  }
  window.addEventListener('storage', () => {
    if (owner && owner !== window.__recordingOwner()) { reset(); command('logout'); }
  });
  window.__phoneCaption = (id, captions) => {
    const bar = find('#phone-pause');
    if (!take || take.id !== id || take.paused || take.finishing || !bar || document.hidden ||
        owner !== window.__recordingOwner() || find('#login-form')) return;
    take.captions = captions;
    if (!collapsed) paintWords(bar);
  };
  // The level and the clock alone, pushed about ten times a second. False stops the pushes
  // until a snapshot asks for them again.
  window.__phoneLevel = (id, level, ms) => {
    const bar = find('#phone-pause');
    if (!take || take.id !== id || take.paused || take.finishing || collapsed || !bar || document.hidden ||
        calm?.matches || owner !== window.__recordingOwner() || find('#login-form')) return false;
    levelAt = performance.now();
    take.level = level;
    take.duration_ms = Math.max(take.duration_ms, ms);
    put(bar.querySelector(':scope > strong'), clock(take.duration_ms));
    put(find('.nav-record .nav-label'), clock(take.duration_ms));
    paintLevel(bar);
    return true;
  };
  // Back never discards. Saved audio waits in the library, as 稍后归类 does.
  function choiceBack() {
    const sheet = find('#phone-choice');
    if (!choosing) sheet.remove();
    else if (sheet.querySelector('.rl-drop')) ask(choosing);
    else if (choosing.saved) command('defer', {id:choosing.id});
    else {
      // Nothing to classify. Leave the files alone and ask again on the next start.
      closedSilent.add(choosing.id);
      choosing = null;
      sheet.remove();
      hint('这次没录到声音，下次打开时再处理');
    }
    tellOverlay();
  }
  window.__phoneRecorderBack = () => {
    if (find('#phone-remove')) { askRemove(null); return true; }
    if (find('#phone-choice')) { choiceBack(); return true; }
    if (!take || collapsed || !find('#phone-pause')) return false;
    collapsed = true;
    paint();
    return true;
  };
  let early = 0;
  window.__phoneRecorder = snapshot => {
    if (!snapshot || snapshot.owner !== window.__recordingOwner() || find('#login-form')) {
      reset();
      // iOS：刚登录时，App 的通知可能比网页收起登录框、存好登录身份早到。这一条只能作废，
      // 过半秒再问 App 一次（最多十秒），不然没录完的那段要等换页才显示。App 没认人时不会回答。
      if (snapshot && early++ < 20) timer = setTimeout(() => command('snapshot'), 500);
      return;
    }
    early = 0;
    if (owner && owner !== snapshot.owner) reset();
    owner = snapshot.owner;
    const rows = snapshot.rows;
    pendingUploads = rows.filter(row => !row.active && (row.mode === 'diary' || row.deferred && row.mode === 'pick') &&
      (!row.site || row.problem));
    if (choosing && pendingUploads.some(row => row.id === choosing.id))
      hint(pendingUploads.some(row => row.id === choosing.id && row.mode === 'pick')
        ? '原声已存手机，可在录音库归类' : '原声已留在手机，上传进度见录音库');
    if (snapshot.message) hint(snapshot.message); // iOS：安卓用系统的 Toast，这里用同一个提示条。
    if (removing && !rows.some(row => row.id === removing.id && row.problem)) askRemove(null);
    showUploads();
    const active = rows.find(row => row.active);
    if (!active || active.id !== take?.id) {
      resetClock();
      collapsed = false;
      // A restored paused draft already has saved audio and no start gesture.
      // A new take may initially look paused with zero saved audio. Protect
      // that first snapshot too, even when startup outlasted the retry window.
      stopAllowedAt = active && !(active.paused && active.saved > 0) ? performance.now() + 600 : 0;
    }
    take = active;
    if (take) {
      opening = null;
      if (snapshot.open) collapsed = false;
      paint();
    }
    const pending = !take && rows.find(row => !row.active && row.mode === 'pick' && !row.deferred && !closedSilent.has(row.id));
    if (!pending) { choosing = null; find('#phone-choice')?.remove(); }
    else if (choosing?.id !== pending.id) ask(pending, pending.id === cancelId);
    // The site assumes every phone row is a long recording. Only send those cards to its
    // renderer. Refresh the library when other modes reach the site.
    window.__haoduoyuLecture?.({...snapshot, message:undefined, rows:rows.filter(row => !row.active && row.mode === 'long')});
    if (rows.some(row => row.site && !confirmed.has(row.id)) && find('#notes-recordings .rl-list')) {
      const reload = document.createElement('button');
      reload.dataset.rlAction = 'reload';
      reload.hidden = true;
      document.body.append(reload);
      reload.click();
      reload.remove();
    }
    confirmed = new Set(rows.filter(row => row.site).map(row => row.id));
    tellOverlay();
    clearTimeout(timer);
    if (!document.hidden && (take || rows.some(row => !row.site && !row.blocked && row.mode !== 'pick')))
      timer = setTimeout(() => command('snapshot', {level:Boolean(take && !take.paused && !collapsed && !calm?.matches)}),
        take ? 500 : 2500);
  };
  // A browser may synthesize a click after a short drag, even back on the key.
  // Record the entire gesture. Keyboard and accessibility clicks have no pointer.
  let press;
  window.addEventListener('pointerdown', event => {
    // iOS：网站不知道 App 正在录，按住说话会去开麦克风，被拒绝以后只会说手机没给权限。先在这里拦下说清楚。
    if (take && !take.paused && event.target.closest?.('#app-voice-button')) {
      event.preventDefault();
      event.stopImmediatePropagation();
      hint('正在录音，先结束这条再按住说话');
      return;
    }
    if (!event.isPrimary) { if (press) press.cancelled = true; return; }
    const key = event.target.closest?.('.nav-record,[data-phone=pause],[data-phone=finish],[data-phone=cancel-take]');
    press = {key, id:event.pointerId, x:event.clientX, y:event.clientY, take:take?.id, paused:take?.paused};
  }, true);
  function track(event) {
    if (!press?.key || event.pointerId !== press.id) return;
    const rect = press.key.getBoundingClientRect();
    const x = event.clientX, y = event.clientY;
    if (event.type === 'pointercancel' || Math.hypot(x - press.x, y - press.y) > 8 ||
        x < rect.left || x >= rect.right || y < rect.top || y >= rect.bottom) press.cancelled = true;
  }
  for (const type of ['pointermove','pointerup','pointercancel']) window.addEventListener(type, track, true);
  window.addEventListener('click', event => {
    const button = event.target.closest?.('[data-phone],.nav-record,[data-rl-action="lecture-start"]');
    if (!button) return;
    // Even before the first grant the website can paint a cached diary button.
    // Consume that gesture now. Never replay it after a later bind.
    event.preventDefault();
    event.stopImmediatePropagation();
    if (event.detail && press && (press.key || button.matches('.nav-record,[data-phone=pause],[data-phone=finish],[data-phone=cancel-take]')) &&
        (press.key !== button || press.cancelled || press.take !== take?.id)) return;
    if (button.dataset.phone === 'pause' && event.detail && press && press.paused !== take?.paused) return;
    if (!owner || owner !== window.__recordingOwner()) {
      hint('录音还没准备好，请稍后再点一次');
      return;
    }
    const action = button.dataset.phone;
    if (take && (action === 'collapse' || button.matches('.nav-record'))) {
      collapsed = action === 'collapse';
      paint();
      return;
    }
    if (take && (action === 'finish' || action === 'cancel-take')) {
      if (take.finishing || performance.now() < stopAllowedAt) return;
      // Seal first. Discard still needs explicit confirmation in the chooser.
      cancelId = action === 'cancel-take' ? take.id : null;
      command('finish', {id:take.id});
      return;
    }
    if (action === 'captions' && take) {
      const words = find('#phone-words');
      words.hidden = !words.hidden;
      paint();
      if (!words.hidden) words.scrollTop = words.scrollHeight;
      return;
    }
    if (action === 'retry-captions' && take) {
      command('retry-captions', {id:take.id});
      return;
    }
    if (action === 'later' && choosing) {
      command('defer', {id:choosing.id});
      return;
    }
    if (action === 'classify' && !take) {
      const id = button.closest('#phone-uploads [data-id]')?.dataset.id;
      command('classify', {id});
      return;
    }
    if (action === 'retry') {
      const id = button.closest('#phone-uploads [data-id]')?.dataset.id;
      if (pendingUploads.some(row => row.id === id && row.problem)) {
        button.disabled = true;
        command('retry', {id});
      }
      return;
    }
    if (action === 'remove') {
      const id = button.closest('#phone-uploads [data-id]')?.dataset.id;
      askRemove(pendingUploads.find(row => row.id === id && row.problem) || null);
      return;
    }
    if (action === 'remove-no') { askRemove(null); return; }
    if (action === 'remove-yes') {
      if (removing) command('delete', {id:removing.id, version:removing.version || 0});
      askRemove(null);
      return;
    }
    if (action === 'pause' && take) {
      // A fast reply flips the button, a slow reply leaves it unchanged.
      // Guard both directions across redraws, without waiting for a reply to retry.
      const now = performance.now(), id = take.id;
      if (take.finishing || (lastToggle?.id === id && now < lastToggle.until)) return;
      command(take.paused ? 'resume' : 'pause', {id});
      lastToggle = {id, until:now + 500};
    } else if (choosing) {
      const id = choosing.id;
      if (action === 'listen') command('listen', {id});
      if (action === 'kind') { selected = button.dataset.mode; ask(choosing); }
      if (action === 'drop' || action === 'cancel') ask(choosing, action === 'drop');
      if (action === 'discard') command('delete', {id});
      if (action === 'done' && selected) command('choose', {id, mode:selected});
    } else if (!action) {
      if (take) {
        collapsed = false;
        paint();
      } else if (!opening && !find('.app-voice-button.is-recording,#rl-rec-layer,#rl-sheet-layer')) {
        const id = opening = crypto.randomUUID();
        find('#main audio')?.pause();
        command('start', {id});
        setTimeout(() => { if (opening === id) opening = null; }, 1500);
      }
    }
  }, true);
  document.addEventListener('DOMContentLoaded', () => {
    const css = [...document.styleSheets].find(s => s.href && new URL(s.href).origin === location.origin);
    css?.insertRule('.rl-lecture-entry{display:none!important}');
    // The old outbox can be unsafe to leave when even its guard cannot be
    // written. Keep the site's alert visible without covering recorder controls.
    css?.insertRule('#rl-held-notice{z-index:10000!important}');
    let notice;
    function reserveNotice() {
      const bar = find('#phone-pause');
      if (!bar) return;
      const bottom = notice?.getBoundingClientRect().bottom || 0;
      bar.style.paddingTop = bottom ? 'max(' + TOP + ', ' + (Math.ceil(bottom) + 8) + 'px)' : TOP;
    }
    const size = window.ResizeObserver && new ResizeObserver(reserveNotice);
    let previousBar;
    new MutationObserver(() => {
      const next = find('#rl-held-notice'), bar = find('#phone-pause');
      if (next !== notice || previousBar !== bar) {
        size?.disconnect();
        notice = next;
        previousBar = bar;
        if (notice) size?.observe(notice);
        reserveNotice();
      }
      if (take && find('.nav-record') && !find('.nav-record-status')) paint();
      if (pendingUploads.length && !find('#phone-uploads')) showUploads();
    })
      .observe(document.body, {childList:true, subtree:true});
  });
})();
