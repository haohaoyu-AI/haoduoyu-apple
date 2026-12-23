// 只在云端测试里用：跑好多鱼网站自己的服务端代码，数据库是临时的假数据，只监听本机。
// 账号和密码是网站仓库 tests/harness.mjs 里写明的测试假值。这里没有任何请求会发到正式网站。
import {createHash, generateKeyPairSync, randomBytes, randomUUID, sign} from 'node:crypto';
import http from 'node:http';
import https from 'node:https';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

const SKIP_REQUEST = new Set(['host', 'connection', 'content-length', 'transfer-encoding', 'keep-alive']);
const SKIP_RESPONSE = new Set(['content-encoding', 'content-length', 'transfer-encoding', 'set-cookie']);

/** origin 写到端口为止。给了 certificate（key 和 cert）就用 https。 */
export async function startFixture(webDir, origin, certificate) {
  const load = path => import(pathToFileURL(resolve(webDir, path)).href);
  const {fixture, USERNAME, PASSWORD} = await load('tests/harness.mjs');
  const {beijingDay} = await load('src/lib/time.mjs');
  const worker = (await load('dist/server/index.js')).default;
  const app = await fixture(null, {persist: false, origin});
  const owner = (await app.db.prepare('SELECT id FROM matrix_users LIMIT 1').first()).id;
  const archivist = generateKeyPairSync('ed25519');
  const env = {DB: app.db, SITE_ORIGIN: origin, LOGIN_REQUIRED: '1', PUBLIC_BUSINESS_MODE: '1',
    PUBLIC_BUSINESS_USER_ID: owner, PUBLIC_BUSINESS_ACCOUNT_IDS: '[]', DAILY_NOTES_OWNER_ID: owner, MEMOS_OWNER_ID: owner,
    RECORDING_LIBRARY: '1', DIARY_PAGE: '1', RECORDING_AUDIO: app.db, RECORDING_AI_HARD_FREE: '1',
    // 转文字和整理的模型换成固定的回答，不联网。
    RECORDING_FREE_AI: {run: async model => model.includes('whisper') ? {text: '今天讲供给和需求。'}
      : {response: JSON.stringify({title: '供给与需求', one_line: '从价格理解供需。', points: ['价格会影响购买意愿。'], outline: [{at: '00:00', text: '供给'}]})}},
    DIARY_TITLE_ARCHIVE_KEYS: JSON.stringify({archivist: archivist.publicKey.export({type: 'spki', format: 'der'}).subarray(-32).toString('base64')})};

  async function send(path, body, cookie) {
    const response = await worker.fetch(new Request(origin + path, {method: 'POST', body: JSON.stringify(body),
      headers: {'Content-Type': 'application/json', Origin: origin, 'X-Public-Business': '1', ...(cookie ? {Cookie: cookie} : {})}}), env);
    if (!response.ok) throw new Error(`假数据没写进去：${path} ${response.status} ${await response.text()}`);
    return response;
  }
  const session = await send('/api/v1/auth/login', {username: USERNAME, password: PASSWORD});
  const cookie = session.headers.getSetCookie()[0].split(';')[0];
  const todos = ['整理本周选题清单', '回复编辑的排期邮件', '下午三点对一下封面'];
  for (const text of todos) await send('/api/v1/todos', {id: randomUUID(), date: beijingDay(Date.now()), text}, cookie);

  /** 用登录后的身份读网站，看它到底收到了什么。 */
  const read = path => worker.fetch(new Request(origin + '/api/v1' + path, {headers: {Cookie: cookie}}), env);

  /** 网站自己的签名接口：搬运录音的程序、后台转文字的程序都走这里。body 是 undefined 就是 GET。 */
  async function signed(route, body) {
    const path = '/api/v1' + route, post = body !== undefined, bytes = post ? Buffer.from(JSON.stringify(body)) : null;
    const digest = post ? `sha-256=:${createHash('sha256').update(bytes).digest('base64')}:` : '', now = Math.floor(Date.now() / 1000);
    const parameters = `("@method" "@target-uri"${post ? ' "content-digest"' : ''});created=${now};expires=${now + 60};nonce="${randomBytes(16).toString('base64url')}"`
      + ';keyid="archivist";alg="ed25519";tag="recording-sync-v1"';
    const lines = [`"@method": ${post ? 'POST' : 'GET'}`, `"@target-uri": ${origin}${path}`, ...(post ? [`"content-digest": ${digest}`] : []), `"@signature-params": ${parameters}`];
    return worker.fetch(new Request(origin + path, {method: post ? 'POST' : 'GET', ...(post ? {body: bytes} : {}), headers: {...(post ? {'Content-Digest': digest} : {}),
      'Signature-Input': 'recording=' + parameters, Signature: `recording=:${sign(null, Buffer.from(lines.join('\n')), archivist.privateKey).toString('base64')}:`}}), env);
  }

  /** 替每天搬运录音的程序说一声“原声已经进云盘了”。 */
  async function archive(id, segments) {
    const response = await signed(`/recording-sync/${id}/archived`, {segments, drive_path: '好多鱼录音/合成测试'});
    if (!response.ok) throw new Error(`归档没被接受：${response.status} ${await response.text()}`);
  }

  /**
   * 开着登录的网站不当场转长录音：原声收齐后排队，等后台转文字的程序来取、把文字交回去。这里替它走一趟。
   * 还没排上队（没收齐、没点完成）回答 false。
   */
  async function transcribe(id) {
    const queue = await signed('/recording-sync/long-queue');
    if (!queue.ok) throw new Error(`转文字的队列没取到：${queue.status} ${await queue.text()}`);
    const job = (await queue.json()).data?.items?.find(item => item.id === id);
    if (!job) return false;
    const response = await signed(`/recording-sync/${id}/long-result`,
      {version: job.version, segments: job.segments.map(part => ({seq: part.seq, sha256: part.sha256, text: '今天讲供给和需求。'}))});
    if (!response.ok) throw new Error(`转好的文字没被接受：${response.status} ${await response.text()}`);
    return true;
  }

  const calls = [];
  /** 这些地址一请求就断线。 */
  const faults = new Set();
  async function handle(incoming, outgoing) {
    // 一到就记，办完再补结果：上一次打开时没办完的慢请求，不会算到下一步头上。
    const call = {method: incoming.method, path: incoming.url.split('?')[0], status: 0, agent: incoming.headers['user-agent'] ?? ''};
    calls.push(call);
    if (faults.has(call.path)) return incoming.socket.destroy();
    try {
      const chunks = [];
      for await (const chunk of incoming) chunks.push(chunk);
      const headers = new Headers();
      for (const [name, value] of Object.entries(incoming.headers)) if (!SKIP_REQUEST.has(name)) headers.set(name, String(value));
      const body = Buffer.concat(chunks);
      const response = await worker.fetch(new Request(new URL(incoming.url, origin),
        {method: incoming.method, headers, ...(body.length ? {body} : {})}), env);
      call.status = response.status;
      const out = {};
      for (const [name, value] of response.headers) if (!SKIP_RESPONSE.has(name)) out[name] = value;
      const cookies = response.headers.getSetCookie();
      if (cookies.length) out['set-cookie'] = cookies;
      outgoing.writeHead(response.status, out);
      outgoing.end(Buffer.from(await response.arrayBuffer()));
    } catch (error) {
      console.error(error);
      if (!outgoing.headersSent) outgoing.writeHead(500);
      outgoing.end();
    }
  }

  let server = null;
  return {
    username: USERNAME, password: PASSWORD, todos, calls, faults, read, archive, transcribe,
    async online() {
      if (server) return;
      server = certificate ? https.createServer(certificate, handle) : http.createServer(handle);
      await new Promise((done, fail) => server.once('error', fail).listen(Number(new URL(origin).port), '127.0.0.1', done));
    },
    // 断网：端口真的关掉，已有连接也断开。
    async offline() {
      if (!server) return;
      const closing = server;
      server = null;
      await new Promise(done => { closing.close(done); closing.closeAllConnections(); });
    },
    async close() {
      await this.offline();
      await app.mf.dispose();
    },
  };
}
