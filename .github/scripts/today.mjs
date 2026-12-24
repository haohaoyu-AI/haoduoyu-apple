// 小组件和专注走查：App 存给小组件的内容对不对，锁屏计时在不在，再到桌面上真的放一个、点一下。
import {setTimeout as sleep} from 'node:timers/promises';

const must = (fine, otherwise) => { if (!fine) throw new Error(otherwise); };
/** 小组件上点一下，十几秒里网站就该收到。等不到就是没点着，不用等满五分钟。check 不成时回答一句话，说看到了什么。 */
async function soon(what, check) {
  for (const end = Date.now() + 40_000; ; await sleep(500)) {
    const found = check();
    if (found === true) return;
    if (Date.now() > end) throw new Error(`没等到“${what}”，${found}`);
  }
}
const post = (path, body) => `const response = await fetch('/api/v1${path}', {method: 'POST', body: JSON.stringify(${JSON.stringify(body)}),
  headers: {'Content-Type': 'application/json', 'X-Public-Business': '1'}}); const answer = await response.json();
  if (!response.ok) throw new Error(JSON.stringify(answer)); return answer.data;`;

export const todayStages = [
  {name: '11-today', after: '2-reopen', title: '小组件的内容跟着网页走：登录、勾待办、定时专注',
    async act({ask, until, picture, device, site}) {
      const first = await until('App 给小组件存好待办', async () => { const today = await device.today(); return today?.rows?.length > 0 && today; });
      must(site.todos.every(text => first.rows.some(row => row.text === text)), '存的待办不对：' + JSON.stringify(first.rows));
      // 在网页里勾第一条。
      await ask(`document.querySelector('#todo-items input[type=checkbox]')?.click(); return true;`);
      await until('小组件那份也少了一条', async () => (await device.today()).rows.length === first.rows.length - 1);
      // 在网页里开始 25 分钟专注，切到别的 App，灵动岛上要有计时。
      const session = await ask(post('/focus/sessions', {id: crypto.randomUUID(), planned_minutes: 25, device: '苹果手机'}));
      await until('小组件那份有了专注', async () => (await device.today()).focus?.id === session.id);
      await sleep(3000);
      await device.leave();
      await sleep(6000);
      await picture('11-island');
      await device.back();
      await ask(post(`/focus/sessions/${session.id}/finish`, {version: session.version, device: '苹果手机'}));
      await until('专注结束', async () => !(await device.today()).focus);
    }},
  {name: '12-home-screen', after: '11-today', title: '桌面上放一个小组件，点圆圈勾完成，再开始专注（试验）', trial: true,
    async act({ask, picture, device, site, until, relaunch}) {
      // 看请求自称是谁，就知道是谁发的：小组件自称 HaoduoyuWidgets，App 自称转过码的“好多鱼”，网页自称 Mozilla。
      const sent = (mark, who, wanted) => {
        const calls = site.calls.slice(mark).filter(wanted);
        return calls.some(call => call.status === 200 && call.agent.startsWith(who + '/')) || '这期间网站收到的是：' + JSON.stringify(calls);
      };
      const before = (await device.today()).rows.length;
      await device.walk('testPutTodayWidgetOnHomeScreen');
      await picture('12-home-screen');
      let mark = site.calls.length;
      await device.walk('testTickInWidget');
      await soon('网站收到小组件勾的那一下', () => sent(mark, 'HaoduoyuWidgets', call => call.method === 'PATCH' && call.path.startsWith('/api/v1/todos/')));
      await until('勾掉的不见了', async () => (await device.today()).rows.length === before - 1);
      await picture('12-ticked');
      mark = site.calls.length;
      await device.walk('testStartFocusInWidget');
      // 开始专注是系统叫 App 在后台办的，不是小组件自己办。
      await soon('网站收到开始专注', () => sent(mark, encodeURIComponent('好多鱼'), call => call.method === 'POST' && call.path === '/api/v1/focus/sessions'));
      await picture('12-focusing');
      // 点桌面的这段时间 App 一直在后台，可能已经被系统关掉、换成了不带探针的那个。重新打开，看网页还在。
      await relaunch();
      await until('回到 App，待办还在', () => ask(`return Boolean(document.querySelector('#todo-form'));`));
    }},
];

export const galleryPages = [1, 2, 3, 4, 5];
