// Mac 版自己的走查：菜单栏上的待办、不开窗口记一条、关了窗口 App 还在、录着音关窗口接着录。
// 点的是 App 里真的那几条路：菜单里的一行、记待办的小面板、窗口上的关闭按钮。全局快捷键云端按不了，只查登记上没有。
import {setTimeout as sleep} from 'node:timers/promises';

const must = (fine, otherwise) => { if (!fine) throw new Error(otherwise); };
/** 12:34 或 1:02:03 这样的时间，换成秒。 */
const seconds = clock => String(clock || '0').split(':').reduce((sum, part) => sum * 60 + (Number(part) || 0), 0);
const NOTE = '云端走查记的一条';

export const macStages = [
  {name: '5-mac-menu', after: '4-online-again', title: '菜单栏：有今天的待办，勾一条、记一条网站都收到；关了窗口 App 还在，再打开还是原来那一页',
    async act({ask, press, until, site, look}) {
      const items = async () => (await (await site.read('/todos')).json()).data.items;
      const menu = await until('菜单里有今天的待办', async () => {
        const rows = await press('menu');
        return site.todos.every(text => rows.some(row => row.includes(text))) ? rows : '菜单里现在是：' + [].concat(rows).join('｜');
      }, Array.isArray);
      for (const row of ['记一条待办', '开始录音', '打开好多鱼', '退出好多鱼']) must(menu.some(title => title.includes(row)), `菜单里少了“${row}”：` + menu.join('｜'));
      const keys = (await look()).hotkeys;
      must(keys === 'on', '全局快捷键没登记上：' + keys);

      // 在菜单里勾第一条：是 App 自己发给网站的，不经过网页。
      must(await press('tick', site.todos[0]) === true, '菜单里点不到这一条');
      await until('勾掉的那条网站收到了', async () => (await items()).find(item => item.text === site.todos[0])?.completed === true);
      const tick = site.calls.findLast(call => call.method === 'PATCH' && call.path.startsWith('/api/v1/todos/'));
      // 网页发的请求都自称 Mozilla，App 自己发的不是。
      must(tick?.status === 200 && !tick.agent.startsWith('Mozilla/'), '勾的那一下不是 App 自己发的：' + JSON.stringify(tick));
      await until('菜单里少了这一条', async () => !(await press('menu')).some(row => row.includes(site.todos[0])));

      // 不开窗口记一条：走的是快捷键弹出来的那块小面板。
      const added = await press('add', NOTE);
      must(added === true, '没记上：' + added);
      await until('记的那条网站收到了', async () => (await items()).some(item => item.text === NOTE && !item.completed));
      await until('菜单里有这一条', async () => (await press('menu')).some(row => row.includes(NOTE)));
      await until('网页上也有这一条', async () => (await look()).todos?.includes(NOTE) || '网页现在 ' + await ask(`return document.visibilityState;`), found => found === true);

      // 关掉窗口：App 不退，网页也不重来。
      await ask(`window.__kept = 'same page'; return true;`);
      await press('close');
      await until('窗口收起来了', async () => (await look()).window === false);
      await sleep(4000);
      const hidden = await look();
      must(hidden.window === false && hidden.phase === 'ready', '关了窗口以后不对：' + JSON.stringify({window: hidden.window, phase: hidden.phase}));
      // 窗口关着，菜单照样能用。
      must(await press('tick', site.todos[1]) === true, '窗口关着时，菜单里点不到待办');
      await until('窗口关着时勾的，网站也收到了', async () => (await items()).find(item => item.text === site.todos[1])?.completed === true);
      await press('open');
      await until('窗口又出来了', async () => (await look()).window === true);
      must(await ask(`return window.__kept ?? '';`) === 'same page', '再打开时网页重来了一遍');
    }},
  {name: '6-mac-record', after: '4-online-again', sound: 1, title: '录着音关掉窗口：录音接着走，菜单栏上有时间；点完成，窗口回来问存成什么',
    async act({ask, press, until, look, picture}) {
      await until('网页上有录音按钮', () => ask(`return Boolean(document.querySelector('[data-rl-action="nav-record"]'));`));
      // 刚打开时录音授权可能还没核对完，点了没反应就再点，和人的做法一样。
      let pressedAt = 0;
      await until('录起来了', async () => {
        const now = await look();
        if (now.recording && now.capture === 'active' && seconds(now.clock) >= 2) return now;
        // 再点一次会变成“完成”，所以隔久一点，而且只在确实没录起来时点。
        if (!now.recording && now.capture === 'none' && Date.now() - pressedAt > 15_000) { pressedAt = Date.now(); await press('record'); }
        return `现在是：${now.recording ? '在录' : '没在录'} ${now.recordStatus} ${now.clock}，麦克风 ${now.capture}，网页说 ${await ask(`return document.querySelector('.toast, [role=status]')?.innerText ?? '';`)}`;
      }, found => typeof found === 'object');
      await picture('6-mac-recording');
      await press('close');
      await until('窗口收起来了', async () => (await look()).window === false);
      const before = await look();
      await sleep(25_000);
      const after = await look();
      const walked = seconds(after.clock) - seconds(before.clock);
      must(after.window === false, '窗口自己又出来了');
      must(after.capture === 'active', '窗口关掉以后麦克风停了：' + after.capture);
      // 网页的表只在有声音进来时走：走了，就是声音一直在进来。
      must(after.recording && walked >= 20, `关着窗口的 25 秒里，录音只走了 ${walked} 秒（${after.recordStatus} ${before.clock} → ${after.clock}）`);
      must(after.bar.includes(after.clock), '菜单栏上没有录音时间：' + JSON.stringify(after.bar));
      const rows = await press('menu');
      must(rows.some(row => row.includes('完成录音')), '录着音时，菜单里没有“完成录音”：' + rows.join('｜'));

      // 从菜单点完成：窗口回来，网页问存成日记还是长录音。
      must(await press('record') === true, '没点到“完成”');
      const asked = await until('窗口回来，问存成什么', async () => {
        const now = await look(), sheet = await ask(`return document.querySelector('#rl-sheet-layer')?.innerText ?? '';`);
        return now.window && now.capture === 'none' && sheet.includes('录好了') ? {sheet} : `窗口 ${now.window}，麦克风 ${now.capture}，面板：${sheet.slice(0, 60)}`;
      }, found => typeof found === 'object');
      console.log('录完网页说：' + asked.sheet.replace(/\s+/g, ' ').slice(0, 80));
      await picture('6-mac-recorded');
      await until('菜单栏上的时间收走了', async () => !(await look()).bar.includes(':'));
      // 稍后再选：原声留在这台电脑上，下一步不受它影响。
      await ask(`document.querySelector('#rl-sheet-layer .rl-x[data-rl-action="kind-later"]')?.click(); return true;`);
    }},
];
