// 在云端 Mac 上打开测试版外壳，走一遍：没网、登录、关掉重开、断网重开、恢复联网。
// 用法：node check.mjs boot（先把模拟器开起来）| ios <App 路径> | macos <App 路径>
import {execFile, spawn} from 'node:child_process';
import {appendFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {join, resolve} from 'node:path';
import {setTimeout as sleep} from 'node:timers/promises';
import {promisify} from 'node:util';
import {startFixture} from './fixture.mjs';

const BUNDLE = 'xyz.haoduoyu.apple';
const [mode, app] = process.argv.slice(2);
const run = promisify(execFile);
const simctl = async (...args) => (await run('xcrun', ['simctl', ...args], {maxBuffer: 64 * 1024 * 1024})).stdout.trim();

async function pickPhone() {
  const sdk = (await run('xcrun', ['--sdk', 'iphonesimulator', '--show-sdk-version'])).stdout.trim().split('.').map(Number);
  const {devices} = JSON.parse(await simctl('list', 'devices', 'available', '-j'));
  const runtimes = Object.keys(devices)
    .map(name => ({name, version: name.match(/iOS-(\d+)-(\d+)/)?.slice(1).map(Number)}))
    .filter(({version}) => version && (version[0] < sdk[0] || version[0] === sdk[0] && version[1] <= (sdk[1] ?? 0)))
    .sort((a, b) => b.version[0] - a.version[0] || b.version[1] - a.version[1]);
  for (const {name, version} of runtimes) {
    const phones = devices[name].filter(device => device.name.startsWith('iPhone'));
    const phone = phones.find(device => /^iPhone \d+$/.test(device.name)) ?? phones[0];
    if (phone) return {udid: phone.udid, label: `${phone.name}，iOS ${version.join('.')} 模拟器`};
  }
  throw new Error('这台机器上没有可用的 iPhone 模拟器');
}

function phoneDriver({udid, label}, shots) {
  let data;
  return {
    label,
    async prepare() {
      await simctl('bootstatus', udid, '-b');
      await simctl('install', udid, app);
      data = await simctl('get_app_container', udid, BUNDLE, 'data');
    },
    launch: env => run('xcrun', ['simctl', 'launch', udid, BUNDLE], {env: {...process.env,
      ...Object.fromEntries(Object.entries(env).map(([key, value]) => ['SIMCTL_CHILD_' + key, value]))}}),
    read: async name => JSON.parse(await readFile(join(data, 'Documents/probe', name + '.json'), 'utf8')),
    picture: name => simctl('io', udid, 'screenshot', join(shots, name + '.png')),
    quit: () => simctl('terminate', udid, BUNDLE).catch(error => console.log('App 已经不在运行：' + error.message)),
  };
}

function macDriver(shots) {
  let child;
  return {
    label: 'macOS 云端机器',
    async prepare() {},
    async launch(env) {
      child = spawn(join(app, 'Contents/MacOS/Haoduoyu'), [], {stdio: 'inherit', env: {...process.env, ...env, HDY_PROBE_DIR: shots}});
      child.once('exit', (code, signal) => console.log(`Mac 版退出：${signal ?? code}`));
    },
    read: async name => JSON.parse(await readFile(join(shots, name + '.json'), 'utf8')),
    picture: name => run('screencapture', ['-x', join(shots, name + '-screen.png')]),
    async quit() {
      if (child.exitCode !== null || child.signalCode !== null) return;
      const gone = new Promise(done => child.once('exit', done));
      child.kill('SIGTERM');
      await gone;
    },
  };
}

if (mode === 'boot') {
  const phone = await pickPhone();
  await simctl('boot', phone.udid);
  await appendFile(process.env.GITHUB_ENV, `HDY_PHONE=${JSON.stringify(phone)}\n`);
  console.log('正在启动：' + phone.label);
  process.exit(0);
}

const shots = resolve('artifacts', mode);
await mkdir(shots, {recursive: true});
const device = mode === 'ios' ? phoneDriver(JSON.parse(process.env.HDY_PHONE), shots) : macDriver(shots);
const site = await startFixture(resolve('web'));
const seesTodos = state => state.workspace && !state.login && site.todos.every(text => state.todos?.includes(text));
const asked = (calls, path) => calls.some(call => call.path === path && call.status === 200);
const stages = [
  {name: '0-no-network', title: '第一次打开就没网：显示“暂时连不上”', online: false, expect: state => state.phase === 'failed'},
  {name: '1-login', title: '联网，在网页里登录', online: true, signIn: true, settle: 12000,
    expect: state => state.submitted && state.workspace && !state.login && state.serviceWorkerActive && state.caches > 0,
    also: calls => asked(calls, '/api/v1/auth/login') || '网站没收到登录'},
  {name: '2-reopen', title: '关掉重开：不用再登录，看到待办', online: true, settle: 8000,
    expect: state => seesTodos(state) && !state.submitted && state.controlled,
    also: calls => asked(calls, '/api/v1/auth/me') || '网站没认出登录'},
  {name: '3-offline', title: '断网重开：还能看到待办', online: false, settle: 3000,
    expect: state => seesTodos(state) && !state.submitted && state.controlled,
    also: calls => calls.length === 0 || '断网时仍有请求到了网站'},
  {name: '4-online-again', title: '恢复联网重开：登录还在', online: true, settle: 3000,
    expect: state => seesTodos(state) && !state.submitted,
    also: calls => asked(calls, '/api/v1/auth/me') || '网站没认出登录'},
];

const results = [];
try {
  await device.prepare();
  for (const stage of stages) {
    await (stage.online ? site.online() : site.offline());
    const reachable = await fetch(site.origin).then(() => true, () => false);
    if (reachable !== stage.online) throw new Error('假数据网站的开关没生效');
    const before = site.calls.length;
    await device.launch({HDY_TEST_ORIGIN: site.origin, HDY_PROBE: stage.name,
      ...(stage.signIn ? {HDY_TEST_USER: site.username, HDY_TEST_PASSWORD: site.password} : {})});
    let state = null, passed = false;
    for (const deadline = Date.now() + 90000; !passed && Date.now() < deadline; await sleep(500)) {
      try { state = await device.read(stage.name); } catch { continue; }
      passed = Boolean(stage.expect(state));
    }
    // 等登录凭证和离线数据写进磁盘，再截图、关掉 App。
    if (passed) await sleep(stage.settle ?? 0);
    await device.picture(stage.name).catch(error => console.log('截图没成功：' + error.message));
    const calls = site.calls.slice(before);
    const verdict = passed ? stage.also?.(calls) ?? true : '页面没有到预期的样子';
    results.push({name: stage.name, title: stage.title, passed: verdict === true, reason: verdict === true ? '' : verdict, state,
      requests: calls.length});
    console.log(JSON.stringify(results.at(-1), null, 2));
    await device.quit();
    await sleep(1500);
  }
} finally {
  await writeFile(join(shots, 'result.json'), JSON.stringify({device: device.label, results, calls: site.calls}, null, 2));
  const rows = results.map(row => `| ${row.title} | ${row.passed ? '通过' : '没通过：' + row.reason} | ${
    row.state?.todosAfter > 0 ? (row.state.todosAfter / 1000).toFixed(1) + ' 秒' : '—'} |`);
  await appendFile(process.env.GITHUB_STEP_SUMMARY ?? join(shots, 'summary.md'),
    [`### ${mode === 'ios' ? 'iOS' : 'Mac'} 外壳（${device.label}）`, '', '| 步骤 | 结果 | 打开到看见待办 |', '|---|---|---|', ...rows, '',
      '用时是云端虚拟机上的，只能互相比较，不代表真机。', ''].join('\n'));
  await site.close();
}
process.exit(results.length === stages.length && results.every(row => row.passed) ? 0 : 1);
