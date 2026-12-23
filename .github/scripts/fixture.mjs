// 只在云端测试里用：跑好多鱼网站自己的服务端代码，数据库是临时的假数据，只监听本机。
// 账号和密码是网站仓库 tests/harness.mjs 里写明的测试假值。这里没有任何请求会发到正式网站。
import {randomUUID} from 'node:crypto';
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
  const env = {DB: app.db, SITE_ORIGIN: origin, LOGIN_REQUIRED: '1', PUBLIC_BUSINESS_MODE: '1',
    PUBLIC_BUSINESS_USER_ID: owner, PUBLIC_BUSINESS_ACCOUNT_IDS: '[]', DAILY_NOTES_OWNER_ID: owner, MEMOS_OWNER_ID: owner,
    RECORDING_LIBRARY: '1', DIARY_PAGE: '1'};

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

  const calls = [];
  async function handle(incoming, outgoing) {
    // 一到就记，办完再补结果：上一次打开时没办完的慢请求，不会算到下一步头上。
    const call = {method: incoming.method, path: incoming.url.split('?')[0], status: 0};
    calls.push(call);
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
    username: USERNAME, password: PASSWORD, todos, calls,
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
