// 录音走查。点的是网页上真的按钮。前几步的声音由测试版合成（HDY_FAKE_SOUND 是倍速），最后一步走真的麦克风代码。
// 网站收到的每一段，都和手机里的原声逐字节比。
import {execFile, spawn} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readFile, stat} from 'node:fs/promises';
import {setTimeout as sleep} from 'node:timers/promises';
import {promisify} from 'node:util';

const run = promisify(execFile);
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const must = (fine, otherwise) => { if (!fine) throw new Error(otherwise); };
const tap = selector => `const button = document.querySelector(${JSON.stringify(selector)}); button?.click(); return Boolean(button);`;
const look = `const bar = document.querySelector('#phone-pause'), read = selector => bar?.querySelector(selector)?.textContent ?? '';
  return {open: Boolean(bar), seconds: read('strong').split(':').reduce((sum, part) => sum * 60 + Number(part), 0), tip: read('span'),
    button: read('[data-phone=pause]'), choice: document.querySelector('#phone-choice')?.innerText ?? '', login: Boolean(document.querySelector('#login-form')),
    look: bar ? {clock: getComputedStyle(bar.querySelector(':scope > strong')).fontSize, header: getComputedStyle(bar.querySelector('header')).display,
      key: getComputedStyle(bar.querySelector('[data-phone=pause]')).width, top: bar.querySelector('header').getBoundingClientRect().top} : null};`;
const command = (action, id) => `window.HaoduoyuVoicePort.postMessage(JSON.stringify({type: 'lecture', action: '${action}', id: '${id}'})); return true;`;

async function start({ask, until}) {
  // 刚打开时录音授权可能还没核对完，点了会提示稍后再点。没打开录音界面就再点一次，和人的做法一样。
  await until('录音界面打开', () => ask(`if (!document.querySelector('#phone-pause')) document.querySelector('.nav-record')?.click();
    await new Promise(done => setTimeout(done, 2000)); return Boolean(document.querySelector('#phone-pause'));`));
}

const recorded = ({ask, until}, seconds) => until(`录过 ${seconds} 秒`, async () => (await ask(look)).seconds > seconds);

async function finish({ask, until}) {
  await ask(tap('[data-phone=finish]'));
  await until('问要存成什么', async () => (await ask(look)).choice.includes('录好了'));
}

async function choose({ask, until}, mode) {
  await until('选种类', () => ask(tap(`[data-phone=kind][data-mode=${mode}]`)));
  await until('点完成', () => ask(`const button = document.querySelector('[data-phone=done]');
    if (!button || button.disabled) return false; button.click(); return true;`));
}

/** 网站收齐以后，段数、时长、每一段的内容都要和手机里的一样。 */
async function arrived({site, until}, take) {
  const remote = await until('网站收齐', async () => {
    const {data} = await (await site.read('/recordings/' + take.id)).json();
    return ['done', 'failed'].includes(data?.status) ? data : `网站上现在是：${data?.status ?? '还没有'} ${data?.status_label ?? ''}`;
  }, found => typeof found === 'object');
  must(remote.duration_ms === take.saved, `时长对不上：手机 ${take.saved}，网站 ${remote.duration_ms}`);
  must(remote.segments.length === take.parts.length, `段数对不上：手机 ${take.parts.length}，网站 ${remote.segments.length}`);
  for (const [index, part] of take.parts.entries()) {
    const bytes = Buffer.from(await (await site.read(`/recordings/${take.id}/segments/${index + 1}/audio`)).arrayBuffer());
    must(sha(bytes) === part.sha, `第 ${index + 1} 段的内容和手机里的不一样`);
  }
  return remote;
}

/** 解开录音，切成一个个十分之一秒，数每一小块过零几次（音高乘 0.2），多响。 */
async function decode(file) {
  await run('afconvert', ['-f', 'WAVE', '-d', 'LEI16@16000', file, 'heard.wav']);
  const bytes = await readFile('heard.wav'), data = bytes.indexOf('data') + 8;
  const samples = new Int16Array(bytes.buffer.slice(bytes.byteOffset + data, bytes.byteOffset + bytes.length - (bytes.length - data) % 2));
  const blocks = [];
  for (let at = 0; at + 1600 <= samples.length; at += 1600) {
    let energy = 0, crossings = 0;
    for (let i = at; i < at + 1600; i++) {
      energy += samples[i] ** 2;
      if (i > 0 && samples[i] < 0 !== samples[i - 1] < 0) crossings++;
    }
    blocks.push({loud: Math.sqrt(energy / 1600), crossings});
  }
  return {seconds: samples.length / 16000, blocks};
}

/** 真麦克风那一步放的是 440 赫兹：哪里没声，哪里音高不对。odd 是出毛病的地方：第几秒、多响、过零几次。 */
async function listen(file) {
  const {seconds, blocks} = await decode(file), middle = blocks.slice(1, -1), loud = middle.map(block => Math.round(block.loud));
  return {seconds, windows: middle.length, silent: middle.filter(block => block.loud < 100).length,
    wrong: middle.filter(block => block.loud >= 100 && Math.abs(block.crossings - 88) > 6).length,
    loud: [Math.min(...loud), Math.max(...loud)],
    odd: middle.map((block, index) => [(index + 1) / 10, Math.round(block.loud), block.crossings]).filter(([, loud, crossings]) => loud < 100 || Math.abs(crossings - 88) > 6).slice(0, 40)};
}

/** 摸底用：没走通时，把录音界面、两边系统的声音日志都记下来。 */
async function inquire({ask, device}) {
  const tell = async (what, find) => console.log(`${what}：${await find().catch(error => '没看到，' + String(error?.message ?? error).slice(0, 300))}`);
  const lines = async (count, ...command) => '\n' + (await run(command[0], command.slice(1), {maxBuffer: 256 * 1024 * 1024, timeout: 120_000}).then(out => out.stdout, error => (error.stdout ?? '') + error.message)).split('\n').slice(-count).join('\n');
  await tell('录音界面', async () => JSON.stringify(await ask(look)));
  await tell('手机里存的', async () => JSON.stringify(await device.takes()));
  await tell('电脑的输入和输出', () => lines(5, 'bash', '-c', 'SwitchAudioSource -c -t input; SwitchAudioSource -c -t output'));
  await tell('模拟器里的日志', () => lines(120, 'xcrun', 'simctl', 'spawn', 'booted', 'log', 'show', '--last', '3m', '--style', 'compact', '--predicate',
    'process == "Haoduoyu" AND (subsystem CONTAINS[c] "audio" OR subsystem CONTAINS[c] "avf" OR subsystem CONTAINS[c] "tcc" OR category CONTAINS[c] "audio")'));
  await tell('电脑上的日志', () => lines(80, 'log', 'show', '--last', '3m', '--style', 'compact', '--predicate',
    '(process CONTAINS[c] "SimAudio" OR process CONTAINS[c] "SimulatorTrampoline" OR process == "coreaudiod" OR process == "tccd") AND (messageType == error OR messageType == fault OR eventMessage CONTAINS[c] "BlackHole" OR eventMessage CONTAINS[c] "Microphone")'));
}

/**
 * 合成的声音第 s 秒是 300 + 20 ×（s 除以 100 的余数）赫兹。听出这个文件从第几秒开始（毫秒，满 100 秒从头数），
 * 再每 20 秒查一次对不对得上：中间缺了、重了三成秒以上，后面就全对不上。
 */
async function track(file) {
  const {seconds, blocks} = await decode(file);
  const fits = (start, index) => Math.abs(blocks[index].crossings - 0.2 * (300 + 20 * (Math.floor((start + index * 100 + 50) / 1000) % 100))) <= 1.5;
  const count = (start, from, to) => { let right = 0; for (let index = from; index < to; index++) if (fits(start, index)) right++; return right; };
  let best = {start: 0, right: -1};
  for (let start = 0; start < 100_000; start += 20) {
    const right = count(start, 0, blocks.length);
    if (right > best.right) best = {start, right};
  }
  let worst = 1;
  for (let from = 2; from + 50 <= blocks.length; from += 200) {
    const to = Math.min(from + 200, blocks.length - 2);
    worst = Math.min(worst, count(best.start, from, to) / (to - from));
  }
  return {seconds, start: best.start, worst};
}

const microphone = (name, after) => ({name, after, title: '真的麦克风代码：切到后台接着录，声音不断',
  async act(tools) {
    const {ask, picture, device} = tools;
    const player = spawn('afplay', [process.env.HDY_LOOPBACK], {stdio: ['ignore', 'inherit', 'inherit']});
    player.once('exit', (code, signal) => console.log('放声音的停了：' + (signal ?? code)));
    try {
      await start(tools);
      await recorded(tools, 5);
      await picture('10-microphone');
      const [take] = await device.takes(), journal = device.recording(take.id, '1.aac-packets');
      await device.leave();
      await sleep(5000);
      const before = (await stat(journal)).size;
      await sleep(30_000);
      const after = (await stat(journal)).size;
      console.log(`切到后台 30 秒，多了 ${after - before} 字节`);
      // 每秒 15.6 个包、每个包 256 字节上下，30 秒大约 120 KB。
      must(after - before > 60_000, `切到后台以后没在录：30 秒只多了 ${after - before} 字节`);
      await device.back();
      await finish(tools);
      const [done] = await device.takes(), heard = await listen(device.recording(take.id, '1.m4a'));
      console.log('麦克风录到的：' + JSON.stringify(heard));
      must(Math.abs(heard.seconds * 1000 - done.parts[0].duration) < 200, `时长对不上：记的 ${done.parts[0].duration}，文件 ${heard.seconds * 1000}`);
      must(heard.seconds > 40, `只录到 ${heard.seconds} 秒`);
      must(heard.silent + heard.wrong <= heard.windows * 0.02, `有断音或杂音：${heard.silent} 处没声，${heard.wrong} 处音高不对，共 ${heard.windows} 处`);
      await ask(command('delete', take.id));
    } catch (error) {
      console.log('没走通：' + error.message);
      await inquire(tools);
      throw error;
    } finally { player.kill(); }
  }});

export const recordingStages = [
  {name: '6-record', after: '2-reopen', title: '录音：暂停、继续、完成，每 5 分钟存一段', sound: 20,
    async act(tools) {
      const {ask, until, picture, device} = tools;
      await start(tools);
      // 网站的安全设置会丢掉写在标签里的样式，这里确认排版真的生效了，也没钻到状态栏底下。
      const {look: seen} = await ask(look);
      must(seen.clock === '42px' && seen.header === 'flex' && seen.key === '68px' && seen.top >= 18, '录音界面的排版没生效：' + JSON.stringify(seen));
      await recorded(tools, 320);
      await picture('6-record-running');
      await ask(tap('[data-phone=pause]'));
      const paused = await until('停下来', async () => { const now = await ask(look); return now.button === '继续' && now; });
      must(paused.tip.includes('课间休息'), '暂停后没有说明：' + paused.tip);
      await sleep(3000);
      must((await ask(look)).seconds === paused.seconds, '暂停以后还在走字');
      await picture('6-record-paused');
      await ask(tap('[data-phone=pause]'));
      await recorded(tools, paused.seconds + 60);
      await finish(tools);
      const [take] = await device.takes();
      must(take.ended && take.mode === 'pick' && take.parts.length >= 3, '手机里存的不对：' + JSON.stringify(take));
      must(take.parts.reduce((sum, part) => sum + part.duration, 0) === take.saved, '分段时长加起来对不上');
      // 逐段解开听：每一段里面不缺不重，满 5 分钟换文件的地方接得上，暂停以后没有把前面的又录一遍。
      const heard = [];
      for (const index of take.parts.keys()) heard.push(await track(device.recording(take.id, `${index + 1}.m4a`)));
      console.log('录到的：' + JSON.stringify(heard));
      for (const [index, part] of heard.entries()) {
        must(part.worst > 0.8, `第 ${index + 1} 段里有缺或有重：` + JSON.stringify(part));
        if (!index) continue;
        const jump = (part.start - heard[index - 1].start - take.parts[index - 1].duration % 100_000 + 200_150) % 100_000 - 150;
        const paused = index === take.parts.length - 1;
        must(jump >= -150 && jump <= (paused ? 80_000 : 150), `第 ${index} 段和第 ${index + 1} 段接不上，差 ${jump} 毫秒`);
      }
    }},
  {name: '6-interrupted', after: '6-record', title: '来电打断：停下并写明原因，挂断后自己接着录；录着被系统杀掉，重开接得上', sound: 20,
    async act(tools) {
      const {ask, until, picture, device, relaunch} = tools;
      // 上一步那条还在问要存成什么，先放一边。
      await until('稍后归类', () => ask(tap('[data-phone=later]')));
      await start(tools);
      await recorded(tools, 60);
      await device.call(true);
      const stopped = await until('停下来', async () => { const now = await ask(look); return now.button === '继续' && now; });
      must(stopped.tip.includes('被通话或其他应用打断了'), '没写明原因：' + stopped.tip);
      await picture('6-interrupted');
      await device.call(false);
      await until('自己接着录', async () => { const now = await ask(look); return now.button === '暂停' && now.seconds > stopped.seconds + 60; });
      const before = (await device.takes()).find(take => !take.ended);
      await relaunch();
      const again = await until('重开以后停在那里', async () => { const now = await ask(look); return now.button === '继续' && now; });
      must(again.tip.includes('上次中断，已保留录音'), '没写明原因：' + again.tip);
      must(again.seconds > stopped.seconds + 60, `被杀以后丢了一大截：${stopped.seconds} 秒之后又录过，重开只剩 ${again.seconds} 秒`);
      await ask(tap('[data-phone=pause]'));
      await recorded(tools, again.seconds + 60);
      await ask(tap('[data-phone=cancel-take]'));
      await until('问是不是不要', async () => (await ask(look)).choice.includes('不要这段？'));
      await ask(tap('[data-phone=discard]'));
      await until('删掉', async () => !(await device.takes()).some(take => take.id === before.id));
      await until('点归类', () => ask(`document.querySelector('.library-link')?.click(); await new Promise(done => setTimeout(done, 1500));
        const button = document.querySelector('#phone-uploads [data-phone=classify]'); button?.click(); return Boolean(button);`));
      await until('又问要存成什么', async () => (await ask(look)).choice.includes('录好了'));
    }},
  {name: '7-classify', after: '6-interrupted', title: '没选类别就关掉：重开接着问，选了才上传，网站收到的和原声一样，归档后手机里的才删', sound: 20,
    async act(tools) {
      const {ask, until, picture, device, site} = tools;
      await until('重开以后接着问', async () => (await ask(look)).choice.includes('录好了'));
      await picture('7-classify');
      const [take] = await device.takes();
      must(!site.calls.some(call => call.path.includes(take.id)), '还没选类别就传上去了');
      await choose(tools, 'long');
      // 开着登录的网站不当场转长录音，收齐后等后台的程序来取。替它取一趟、把文字交回去。
      await until('网站收齐原声、排上转文字的队', () => site.transcribe(take.id));
      const remote = await arrived(tools, take);
      must(remote.status === 'done' && remote.transcript, '网站没拿到文字：' + remote.status_label);
      // 手机那边也要记成“收齐了”，不能当成没传完，一直重试。
      const told = await until('手机记下网站收齐了', async () => { const [now] = await device.takes(); return now?.site && now; });
      must(!told.error && !told.blocked, '手机上写的不对：' + JSON.stringify(told));
      must((await device.takes()).length === 1, '还没归档，手机里的原声就没了');
      await site.archive(take.id, take.parts.map((part, index) => ({seq: index + 1, sha256: part.sha})));
      await ask(command('retry', take.id));
      await until('归档以后手机里的原声删掉', async () => (await device.takes()).length === 0);
    }},
  {name: '8-record-offline', after: '7-classify', title: '没网时录日记：先存手机，联网后自己传上去', online: false, sound: 20,
    async act(tools) {
      const {until, picture, device, site} = tools;
      await start(tools);
      await recorded(tools, 60);
      await finish(tools);
      await choose(tools, 'diary');
      const [take] = await device.takes();
      await until('试过、没传成', async () => (await device.takes())[0].error);
      must((await device.takes())[0].uploaded === 0, '没网却记成传过了');
      await picture('8-record-offline');
      await site.online();
      await arrived(tools, take);
    }},
  {name: '9-signed-out', after: '8-record-offline', title: '录着音退出登录：马上停下，记录不再显示，登回来接得上', sound: 20,
    async act(tools) {
      const {ask, until, device, site} = tools;
      await start(tools);
      await recorded(tools, 60);
      // 录着音换页，录音不能停，新页面要接着显示。
      await ask(`location.assign('/?page=settings&tab=security'); return true;`);
      await until('换页以后还在录', async () => { const now = await ask(look); return now.open && now.button === '暂停' && now.seconds > 60; });
      await until('点退出', () => ask(tap('[data-action=site-login-sign-out]')));
      await until('回到登录框', async () => { const now = await ask(look); return now.login && !now.open; });
      const kept = await until('录到的收好', async () => (await device.takes()).find(take => !take.ended && take.saved > 60_000));
      await sleep(3000);
      must((await device.takes()).find(take => take.id === kept.id).saved === kept.saved, '退出以后还在录');
      must(await device.owner() === '', '退出以后还记着原来的人');
      must(await device.today() === null, '退出以后小组件还留着内容');
      await ask(`const form = document.querySelector('#login-form');
        for (const [name, value] of Object.entries(${JSON.stringify({username: site.username, password: site.password})})) {
          form.elements[name].value = value;
          form.elements[name].dispatchEvent(new Event('input', {bubbles: true}));
        }
        form.requestSubmit(); return true;`);
      // 等不到的时候说清楚卡在哪一环：网页认不认人、手机认不认人、那段录音还在不在、再问一次出不出来。
      let tries = 0, nudged = '', stuck = '';
      await until('登回来接得上', async () => {
        const now = await ask(look);
        if (now.button === '继续') return now;
        if (++tries === 60) nudged = await ask(command('snapshot', '')) && '，已替网页再问过一次';
        const page = await ask(`const session = (() => { try { return JSON.parse(localStorage.getItem('haoduoyu.session.v1'))?.me; } catch { return null; } })();
          return {recorder: typeof window.__phoneRecorder, owner: Boolean(window.__recordingOwner?.()), saved: Boolean(session), scope: Boolean(session?.recordingScope),
            grant: Object.keys(localStorage).some(key => key.startsWith('haoduoyu:lecture:')), page: new URLSearchParams(location.search).get('page')};`);
        const takes = (await device.takes()).map(take => ({mine: take.id === kept.id, ended: Boolean(take.ended), saved: take.saved}));
        return stuck = `网页上 ${JSON.stringify({open: now.open, button: now.button, login: now.login, choice: now.choice.slice(0, 20)})}，网页认人 ${JSON.stringify(page)}，手机${await device.owner() ? '认得人' : '没认人'}，手机里 ${JSON.stringify(takes)}${nudged}`;
      }, found => typeof found === 'object');
      // 要测试替网页多问一次才出来，就是 App 登回来以后漏了一次通知，不能算过。
      must(!nudged, `登回来一分钟没接上，替网页再问一次才出来。问之前：${stuck}`);
      await finish(tools);
      await ask(command('delete', kept.id));
      await until('删掉', async () => !(await device.takes()).some(take => take.id === kept.id));
      await ask(`location.assign('/?page=todos'); return true;`);
    }},
  // 云端机器装了虚拟声卡才有这一步：电脑放出来的声音就是模拟器麦克风听到的。摸底时一轮录三遍，看稳不稳。
  ...(process.env.HDY_LOOPBACK ? [microphone('10-microphone', '9-signed-out'), microphone('10-microphone-b', '10-microphone'), microphone('10-microphone-c', '10-microphone-b')] : []),
];
