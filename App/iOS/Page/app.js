// 每个页面最先跑的一段：告诉网站“这里是 App”，并接通录音。{ORIGIN}、{VERSION}、{BUILT} 由 App 填。
(() => {
  if (window !== top || location.origin !== {ORIGIN} || Object.hasOwn(window, 'HaoduoyuApp')) return;
  const handler = window.webkit?.messageHandlers?.haoduoyu;
  if (!handler) return;
  // 每条消息都带上发出那一刻网页里登录的是谁，App 不用再回头问一次：回头问可能正赶上网页重开，问不到不等于退出了。
  Object.defineProperty(window, 'HaoduoyuVoicePort', {value: Object.freeze({
    postMessage(text) {
      let fields;
      try { fields = JSON.parse(text); } catch { return; }
      if (fields && typeof fields === 'object') handler.postMessage(JSON.stringify({...fields, pageOwner: window.__recordingOwner?.() ?? ''}));
    },
  })});
  Object.defineProperty(window, 'HaoduoyuApp', {value: Object.freeze({
    version: {VERSION}, buildTime: {BUILT}, releaseTime: {BUILT}, platform: 'ios',
    // 长录音归 App。按住说话用网站自己的录法，本机字幕还没做。
    nativeLecture: true, nativeTextOnly: true, nativeRecord: false, nativeRecordStream: false, localPreview: false,
  })});
  // 网站在别处退出、过期，或刚登录、刚改了待办，App 要马上知道。
  const send = fields => handler.postMessage(JSON.stringify({type: 'page', ...fields}));
  // 网页到了、脚本没下载下来（第一次打开时断了网），会一直转圈。告诉 App，换成“连不上”和重试。
  addEventListener('error', event => {
    if (event.target?.tagName === 'SCRIPT' && new URL(event.target.src, location.href).pathname === '/app.js') send({script: 'missing'});
  }, true);
  const original = window.fetch;
  window.fetch = async function (input, init) {
    const response = await original.call(this, input, init);
    const url = new URL(input?.url || input, location.href), path = url.pathname.replace('/api/v1', '');
    if (url.origin !== location.origin || path === url.pathname) return response;
    const method = (init?.method || input?.method || 'GET').toUpperCase();
    if (response.ok && method === 'POST' && /^\/auth\/sign-out(-everywhere)?$/.test(path)) send({login: 'lost'});
    else if (response.ok && method === 'POST' && /^\/auth\/(login|setup)$/.test(path)) send({login: 'check'});
    else if (response.status === 401) response.clone().json().then(body => {
      if (body?.error?.code === 'LOGIN_REQUIRED') send({login: 'lost'});
    }, () => {});
    if (response.ok && !['GET', 'HEAD'].includes(method) && /todo|focus|widget-settings/.test(path)) send({todos: 'changed'});
    return response;
  };
  window.dispatchEvent(new Event('haoduoyu-app-ready'));
})();
