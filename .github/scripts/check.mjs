// 在云端 Mac 上打开测试版外壳，走一遍：没网、登录、关掉重开、断网重开、恢复联网。iPhone 上再走一遍录音，Mac 上再走菜单栏和关着窗口录音。
// 用法：node check.mjs ios <App 路径>，或 node check.mjs macos <App 路径>
import {execFile, spawn} from 'node:child_process';
import {appendFile, copyFile, mkdir, readdir, readFile, rename, rm, writeFile} from 'node:fs/promises';
import {connect} from 'node:net';
import {loadavg} from 'node:os';
import {join, resolve} from 'node:path';
import {setTimeout as sleep} from 'node:timers/promises';
import {promisify} from 'node:util';
import {startFixture} from './fixture.mjs';
import {recordingStages} from './record.mjs';
import {shellStages} from './shell.mjs';
import {macStages} from './mac.mjs';
import {galleryPages, todayStages} from './today.mjs';

const BUNDLE = 'xyz.haoduoyu.apple', PORT = 8797;
const [mode, app] = process.argv.slice(2);
const phone = mode === 'ios';
// iPhone 用登记过的测试域名，原因见 test-domain.sh。Mac 没有域名登记这条限制，用本机地址就行。
const origin = phone ? `https://haoduoyu.test:${PORT}` : `http://127.0.0.1:${PORT}`;
const certificate = phone ? {key: await readFile('certs/site.key'), cert: await readFile('certs/site.pem')} : null;
// 云端开着模拟器时机器很忙，手机给足 5 分钟；做到了就马上往下走。
const patience = phone ? 300_000 : 90_000;

const run = promisify(execFile);
// 模拟器刚开机的几分钟里，simctl 的每条命令都可能排队很久。上限只用来拦真的卡死，卡死时它连 SIGTERM 也不理。
const limit = minutes => ({maxBuffer: 64 * 1024 * 1024, timeout: minutes * 60_000, killSignal: 'SIGKILL'});
const simctl = async (...args) => (await run('xcrun', ['simctl', ...args], limit(15))).stdout.trim();
const oneLine = error => String(error?.message ?? error).trim().replace(/[\s|]+/g, ' ').slice(0, 400);

async function pickPhone() {
  const {devices} = JSON.parse(await simctl('list', 'devices', 'available', '-j'));
  const phones = Object.entries(devices).flatMap(([runtime, list]) => {
    const version = runtime.match(/iOS-(\d+)-(\d+)/)?.slice(1).map(Number);
    return version ? list.filter(device => device.name.startsWith('iPhone')).map(device => ({...device, version})) : [];
  }).sort((a, b) => b.version[0] - a.version[0] || b.version[1] - a.version[1]);
  // 先挑指明的那一版系统，再挑最新的。都要普通 iPhone：折叠屏 iPhone Duo 有两块屏，截图会报错。
  const plain = phones.filter(device => /^iPhone \d+$/.test(device.name));
  const best = plain.find(device => device.version.join('.') === process.env.HDY_PHONE_OS) ?? plain[0] ?? phones[0];
  if (!best) throw new Error('这台机器上没有可用的 iPhone 模拟器');
  return {udid: best.udid, label: `${best.name}，iOS ${best.version.join('.')} 模拟器`};
}

/** 模拟器刚开机时会把机器占满，等它缓下来再量，最多等 8 分钟。 */
async function calm() {
  for (const end = Date.now() + 480_000; loadavg()[0] > 12 && Date.now() < end;) await sleep(10_000);
  console.log('机器负载 ' + loadavg()[0].toFixed(1));
}

function phoneDriver({udid, label}, shots) {
  let data;
  return {
    label,
    async prepare() {
      console.log('正在启动：' + label);
      await simctl('bootstatus', udid, '-b');
      await calm();
      await simctl('keychain', udid, 'add-root-cert', resolve('certs/ca.pem'));
      await simctl('install', udid, app);
      await simctl('privacy', udid, 'grant', 'microphone', BUNDLE);
      data = await simctl('get_app_container', udid, BUNDLE, 'data');
    },
    // 上一次没关成时，不带 --terminate-running-process 只会把旧的那个 App 调到前面，不会重开。
    // 后面那个参数让 App 当作已经问过“允许通知”：模拟器里没人点那个系统弹框。
    launch: env => run('xcrun', ['simctl', 'launch', '--terminate-running-process', udid, BUNDLE, '-asked-notices', 'YES'],
      {...limit(15), env: {...process.env, ...Object.fromEntries(Object.entries(env).map(([key, value]) => ['SIMCTL_CHILD_' + key, String(value)]))}}),
    read: async name => JSON.parse(await readFile(join(data, 'Documents/probe', name + '.json'), 'utf8')),
    async write(name, value) {
      const target = join(data, 'Documents/probe', name + '.json');
      await writeFile(target + '.tmp', JSON.stringify(value));
      await rename(target + '.tmp', target);
    },
    /** 手机里现在存着的录音，新的在前。 */
    async takes() {
      const home = join(data, 'Library/Application Support/Recordings');
      const names = (await readdir(home)).filter(name => /^[0-9a-f-]{36}$/.test(name));
      const rows = await Promise.all(names.map(name => readFile(join(home, name, 'state.json'), 'utf8').then(JSON.parse)));
      return rows.sort((a, b) => b.startedAt - a.startedAt);
    },
    recording: (id, name) => join(data, 'Library/Application Support/Recordings', id, name),
    owner: () => readFile(join(data, 'Library/Application Support/Recordings/owner'), 'utf8'),
    /** 假装来电，或者挂断。合成的声音认这个文件。 */
    call: ringing => ringing ? writeFile(join(data, 'Documents/probe/interrupt'), '') : rm(join(data, 'Documents/probe/interrupt')),
    /** 像系统内存不够时那样，把网页那个进程关掉。模拟器里的它就是这台 Mac 上的一个普通进程。 */
    killPage: () => run('pkill', ['-9', '-f', 'com.apple.WebKit.WebContent'], limit(1)),
    leave: () => simctl('launch', udid, 'com.apple.Preferences'),
    back: () => simctl('launch', udid, BUNDLE),
    /** 下好了、还没交给人的文件。 */
    async downloads() {
      const folder = join(data, 'tmp/downloads');
      return (await readdir(folder, {recursive: true}).catch(() => [])).filter(name => name.includes('.'));
    },
    /** App 存给小组件的那一份。没登录就是空的。 */
    async today() {
      const folder = join((await simctl('get_app_container', udid, BUNDLE, 'groups')).split(/\s+/)[1], 'today');
      const gate = JSON.parse(await readFile(join(folder, 'session.json'), 'utf8'));
      return gate.signedOut ? null : JSON.parse(await readFile(join(folder, `today-${gate.epoch}.json`), 'utf8'));
    },
    /** 替人点系统界面，跑 Walk 里的一项。截图和屏幕清单带回来，文件名前面加上 prefix。 */
    async walk(test, prefix = '12-') {
      const began = Date.now();
      try {
        await run('xcodebuild', ['test-without-building', '-project', 'Haoduoyu.xcodeproj', '-scheme', 'HomeScreenWalk', '-destination', 'id=' + udid,
          '-derivedDataPath', 'build', '-parallel-testing-enabled', 'NO', '-only-testing', 'HomeScreenWalk/HomeScreenWalk/' + test], limit(15));
        console.log(`点系统界面：${test} 走通了，用了 ${Math.round((Date.now() - began) / 1000)} 秒`);
      } catch (error) {
        // xcodebuild 的报错开头全是命令本身。测试每一下点了什么、卡在哪一句都在它的输出里：留在日志里，原因只取测试自己说的那句。
        const output = `${error.stdout ?? ''}\n${error.stderr ?? ''}`;
        console.log(output.split('\n').filter(line => /^\s+t =\s|error:|^Test Case|^\*\* /.test(line)).slice(-200).join('\n'));
        throw new Error(`${test} 没走通：${output.match(/error: .*? : (.*)/)?.[1] ?? oneLine(error)}`);
      } finally {
        const home = await simctl('get_app_container', udid, 'xyz.haoduoyu.apple.walk.xctrunner', 'data').catch(() => '');
        const folder = join(home, 'Documents/walk');
        for (const name of await readdir(folder).catch(() => [])) await copyFile(join(folder, name), join(shots, prefix + name));
        // 取走就清掉：下一次带回来的只是那一次的，不会把别的步骤存的也算到它头上。
        if (home) await rm(folder, {recursive: true, force: true}).catch(() => {});
      }
    },
    picture: name => run('xcrun', ['simctl', 'io', udid, 'screenshot', join(shots, name + '.png')], limit(3)),
    async quit(leaveFirst) {
      // 真人关 App 之前总要先离开它，网页引擎也是在 App 退到后台时把登录凭证写进磁盘的。
      // 用“设置”顶到前面，不去启动桌面本身，有的系统版本那样会崩。
      if (leaveFirst) await simctl('launch', udid, 'com.apple.Preferences')
        .then(() => sleep(5000), error => console.log('没能先离开 App：' + oneLine(error)));
      await simctl('terminate', udid, BUNDLE).catch(error => console.log('没能关掉 App：' + oneLine(error)));
      if (leaveFirst) await simctl('terminate', udid, 'com.apple.Preferences').catch(() => {});
    },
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
      await new Promise((done, fail) => child.once('spawn', done).once('error', fail));
    },
    read: async name => JSON.parse(await readFile(join(shots, name + '.json'), 'utf8')),
    async write(name, value) {
      const target = join(shots, name + '.json');
      await writeFile(target + '.tmp', JSON.stringify(value));
      await rename(target + '.tmp', target);
    },
    picture: name => run('screencapture', ['-x', join(shots, name + '-screen.png')], limit(1)),
    async quit() {
      if (child.exitCode !== null || child.signalCode !== null) return;
      const gone = new Promise(done => child.once('exit', done));
      child.kill('SIGTERM');
      const late = setTimeout(() => child.kill('SIGKILL'), 10_000);
      await gone;
      clearTimeout(late);
    },
  };
}

const listening = () => new Promise(done => {
  const socket = connect(PORT, '127.0.0.1');
  socket.once('connect', () => { socket.destroy(); done(true); });
  socket.once('error', () => done(false));
});

const shots = resolve('artifacts');
await mkdir(shots, {recursive: true});
const site = await startFixture(resolve('web'), origin, certificate);
// 原生的“暂时连不上”盖着时，网页里可能还留着待办，那不算看得见。
const shown = state => state.phase !== 'failed' && state.workspace && !state.login;
const seesTodos = state => shown(state) && site.todos.every(text => state.todos?.includes(text));
const answered = (calls, path) => calls.some(call => call.path === path && call.status === 200);
const stages = [
  {name: '0-no-network', title: '第一次打开就没网：显示“暂时连不上”', online: false, settle: 3000,
    expect: state => state.phase === 'failed'},
  ...(phone ? [{name: '0-no-script', title: '第一次打开，网页到了脚本没到：也显示“暂时连不上”，不会一直转圈', online: true, fault: '/app.js', settle: 3000,
    expect: state => state.phase === 'failed' && state.problem === 'app.js'}] : []),
  {name: '1-login', title: '联网，在网页里登录', online: true, signIn: true, settle: 20_000,
    expect: state => shown(state) && state.submitted && state.serviceWorkerActive && state.caches > 0,
    also: calls => answered(calls, '/api/v1/auth/login') || '网站没收到登录',
    // 第一次登录后不用重开，小组件就要有内容、录音就要能用。只在这一步查得到：别的步骤都是重新打开过的。
    ...(phone ? {async act({until, device}) {
      await until('刚登录，小组件就有待办', async () => (await device.today())?.rows?.length > 0);
      await until('刚登录，录音就认得人', async () => Boolean(await device.owner()));
      await sleep(5000);
      if (!await device.today()) throw new Error('登录以后，小组件又变回了未登录');
    }} : {})},
  {name: '2-reopen', after: '1-login', title: '关掉重开：不用再登录，看到待办', online: true, settle: 8000,
    expect: state => seesTodos(state) && !state.submitted && state.controlled,
    // 网站每次联网打开待办页都会发一次 todo-carry，正好证明经过离线层的写入也被网站接受。
    also: calls => !answered(calls, '/api/v1/auth/me') ? '网站没认出登录'
      : answered(calls, '/api/v1/todo-carry') || '经过离线层的写入没被网站接受'},
  {name: '3-offline', after: '2-reopen', title: '断网重开：还能看到待办', online: false, settle: 5000,
    expect: state => seesTodos(state) && !state.submitted && state.controlled,
    also: calls => calls.length === 0 || '断网时仍有请求到了网站'},
  {name: '4-online-again', after: '2-reopen', title: '恢复联网重开：登录还在', online: true, settle: 3000,
    expect: state => seesTodos(state) && !state.submitted,
    also: calls => answered(calls, '/api/v1/auth/me') || '网站没认出登录'},
  ...(phone ? [{name: '5-unlisted', title: '对照：换成没登记的域名就打不开', online: true, settle: 3000,
    origin: `https://unlisted.test:${PORT}`,
    // WKErrorDomain 13 是 WKErrorNavigationAppBoundDomain：因为域名没登记被拦下，不是证书或网络问题。
    expect: state => state.phase === 'failed' && state.problem === 'WKErrorDomain 13',
    also: calls => calls.length === 0 || '没登记的域名也连上了网站'},
    ...[...shellStages, ...recordingStages, ...todayStages].map(stage => ({online: true, settle: 2000, expect: shown, ...stage}))]
    : macStages.map(stage => ({online: true, settle: 2000, expect: shown, ...stage}))),
];

// 提交说明里写着 [走查 6-record 9] 时，只走点名的几步和它们之前必须走的，好快点看到结果。这样的一轮永远不算通过。
const only = process.env.HDY_ONLY?.match(/\[走查 ([^\]]+)\]/)?.[1].split(/[\s,，、]+/).filter(Boolean);
if (only) {
  const chosen = new Set(stages.filter(stage => only.some(name => stage.name.startsWith(name))).map(stage => stage.name));
  for (const stage of stages.toReversed()) if (chosen.has(stage.name) && stage.after) chosen.add(stage.after);
  stages.splice(0, stages.length, ...stages.filter(stage => chosen.has(stage.name)));
  console.log('这一轮只走：' + stages.map(stage => stage.name).join('、'));
}

let asked = Date.now(), probing = '';
/** 在 App 的网页里跑一段脚本，等它的回答。给了 native 就不碰网页，替人点原生的东西。 */
async function ask(code, native) {
  const id = ++asked;
  await device.write('ask', {id, code, ...(native ? {native} : {})});
  for (const end = Date.now() + 60_000; Date.now() < end; await sleep(200)) {
    const answer = await device.read('answer').catch(() => null);
    if (answer?.id !== id) continue;
    if (answer.error) throw new Error('网页里出错：' + oneLine(answer.error));
    return answer.value;
  }
  // 说清楚是哪一句没回答、当时 App 是什么样，不然只能猜。
  const state = await device.read(probing).catch(() => null);
  throw new Error(`${native ? `点“${native}”` : '网页'}一分钟没有回答：${oneLine(code).slice(0, 80)}；当时 ${JSON.stringify(state && {phase: state.phase, view: state.view, question: state.question, elapsed: state.elapsed})}`);
}

/** 反复看，直到看到想要的。给了 found，就由它说看到的算不算；不算的那句话留着，等不到时一起报出来。 */
async function until(what, check, found = Boolean) {
  let last;
  for (const end = Date.now() + patience; Date.now() < end; await sleep(500)) {
    try { last = await check(); } catch (error) { last = '出错：' + oneLine(error); continue; }
    if (found(last)) return last;
  }
  throw new Error(`没等到“${what}”${typeof last === 'string' ? '，' + last : ''}`);
}

let device = null, trouble = '';
const results = [];
const save = () => writeFile(join(shots, 'result.json'),
  JSON.stringify({device: device?.label, trouble, results, calls: site.calls}, null, 2));

async function walk(stage) {
  site.faults.clear();
  if (stage.fault) site.faults.add(stage.fault);
  await (stage.online ? site.online() : site.offline());
  if (await listening() !== stage.online) throw new Error('假数据网站的开关没生效');
  const before = site.calls.length;
  probing = stage.name;
  let state = null, broken = '';
  const look = async () => { try { state = await device.read(stage.name); } catch { /* 还没写出来 */ } };
  const asExpected = () => Boolean(state && stage.expect(state));
  const served = () => stage.also?.(site.calls.slice(before)) ?? true;
  const launch = () => device.launch({HDY_TEST_SITE_ORIGIN: (stage.origin ?? origin) + '/', HDY_PROBE: stage.name,
    ...(stage.sound ? {HDY_FAKE_SOUND: stage.sound} : {}),
    ...(stage.signIn ? {HDY_TEST_USER: site.username, HDY_TEST_PASSWORD: site.password} : {})});
  try { await launch(); } catch (error) { broken = 'App 没能打开：' + oneLine(error); }
  for (const end = Date.now() + patience; !broken && Date.now() < end; await sleep(500)) {
    await look();
    if (asExpected() && (stage.act || served() === true)) break;
  }
  // 要动手的步骤等网页真的出来再动：还在加载时网页会自己换一次页面，这时候问它的话会跟着旧页面一起没了。
  if (!broken && stage.act) for (const end = Date.now() + 30_000; asExpected() && state.phase !== 'ready' && Date.now() < end; await sleep(500)) await look();
  if (!broken && stage.act && asExpected()) {
    // 直接杀掉再打开，和被系统关掉、没电是一回事。
    const relaunch = async () => { await device.quit(false); await launch(); };
    const press = (button, text = '') => ask(text, button);
    try { await stage.act({ask, press, until, device, site, relaunch, look: () => device.read(stage.name), picture: device.picture}); } catch (error) { broken = oneLine(error); }
    // 没走通也再看一眼，留下的是出事时的样子，不是刚开始的样子。
    if (broken) await look();
  }
  if (!broken && asExpected()) {
    // 等登录凭证和离线数据写进磁盘，再看一眼：中途退出、跳回登录框、换成“连不上”的，都不算通过。
    await sleep(stage.settle);
    await look();
    const seen = state.elapsed;
    for (const end = Date.now() + patience; state.elapsed === seen && Date.now() < end; await sleep(500)) await look();
    if (state.elapsed === seen) broken = 'App 中途停了';
  }
  await device.picture(stage.name).catch(error => console.log('截图没成功：' + oneLine(error)));
  const requests = site.calls.slice(before);
  // 手机上 App 到了前台才去打开网页。有系统弹框盖着时它一直到不了：把屏幕上有什么记下来，不然只能猜。
  const covered = phone && !broken && !asExpected() && state?.front === false;
  if (covered) await device.walk('testLook', stage.name + '-').catch(error => console.log('没能把屏幕记下来：' + oneLine(error)));
  const verdict = broken || (asExpected() ? served() : state?.login ? '停在登录框' : covered ? 'App 没到前台，多半有系统弹框盖着' : '页面没有到预期的样子');
  await device.quit(stage.signIn);
  await sleep(1500);
  return {name: stage.name, title: stage.title, passed: verdict === true, reason: verdict === true ? '' : verdict, state, requests};
}

try {
  device = phone ? phoneDriver(await pickPhone(), shots) : macDriver(shots);
  await device.prepare();
  if (phone && (!only || only.includes('gallery'))) for (const page of galleryPages) {
    await device.launch({HDY_WIDGET_GALLERY: page});
    await sleep(6000);
    await device.picture('gallery-' + page).catch(error => console.log('截图没成功：' + oneLine(error)));
  }
  for (const stage of stages) {
    const ready = !stage.after || results.find(row => row.name === stage.after)?.passed, began = Date.now();
    results.push({...(ready ? await walk(stage) : {name: stage.name, title: stage.title, passed: false, reason: '前一步没通过，没有走'}), trial: Boolean(stage.trial)});
    console.log(JSON.stringify(results.at(-1), null, 2));
    console.log(`${results.at(-1).passed ? '通过' : '没通过'}：${stage.name}，用了 ${Math.round((Date.now() - began) / 1000)} 秒`);
    // 试验的步骤没通过不拦着，但要让人在结果页上一眼看到，不能只躺在日志里。
    if (results.at(-1).trial && !results.at(-1).passed) console.log(`::warning title=试验步骤没通过::${stage.name}：${results.at(-1).reason}`);
    await save(); // 每一步做完就存，后面卡住也留得下。
  }
} catch (error) {
  trouble = oneLine(error);
  console.error(error);
} finally {
  await save();
  const rows = results.map(row => `| ${row.title} | ${row.passed ? '通过' : '没通过：' + row.reason} | ${
    row.state?.todosAfter > 0 ? (row.state.todosAfter / 1000).toFixed(1) + ' 秒' : '—'} |`);
  const note = phone
    ? '测试用的是登记过的测试域名 haoduoyu.test，和正式域名走同一条登记规则。正式版登记的是 haoduoyu.xyz，由编译检查核对。'
    : '网页画面看 *-page.png，“连不上”提示看 *-screen.png：从外面截图时，网页那块可能是白的（actions/runner-images#15565）。';
  await appendFile(process.env.GITHUB_STEP_SUMMARY ?? join(shots, 'summary.md'), [
    `### ${phone ? 'iOS' : 'Mac'} 外壳（${device?.label ?? '没能启动'}）`, '',
    ...(trouble ? [`**中途出错：** ${trouble}`, ''] : []),
    '| 步骤 | 结果 | 打开到看见待办 |', '|---|---|---|', ...rows, '',
    note, '', '用时是云端虚拟机上的，只能互相比较，不代表真机。', '', ''].join('\n'));
  await Promise.race([site.close(), sleep(10_000)]);
}
// 标了“试验”的不算数：系统界面换个版本就可能点不到，先看它稳不稳。
process.exit(!trouble && !only && results.length === stages.length && results.every(row => row.passed || row.trial) ? 0 : 1);
