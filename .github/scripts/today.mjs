// 小组件和专注走查：App 存给小组件的内容对不对，锁屏计时在不在，再到桌面上真的放一个、点一下。
import {setTimeout as sleep} from 'node:timers/promises';

const must = (fine, otherwise) => { if (!fine) throw new Error(otherwise); };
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
  {name: '12-home-screen', after: '11-today', title: '桌面上放一个小组件，点圆圈勾完成（试验）', trial: true,
    async act({picture, device, site, until}) {
      const before = (await device.today()).rows.length;
      await device.walk('testPutTodayWidgetOnHomeScreen');
      await picture('12-home-screen');
      await device.walk('testTickInWidget');
      const tick = site.calls.findLast(call => call.method === 'PATCH' && call.path.startsWith('/api/v1/todos/'));
      must(tick?.status === 200 && tick.agent.startsWith('HaoduoyuWidgets/'), '网站没收到小组件勾的那一下：' + JSON.stringify(tick));
      await until('勾掉的不见了', async () => (await device.today()).rows.length === before - 1);
      await picture('12-ticked');
      await device.walk('testStartFocusInWidget');
      const start = site.calls.findLast(call => call.method === 'POST' && call.path === '/api/v1/focus/sessions');
      must(start?.status === 200 && start.agent.startsWith('Haoduoyu/'), '网站没收到开始专注：' + JSON.stringify(start));
      await picture('12-focusing');
      await device.back();
    }},
];

export const galleryPages = [1, 2, 3, 4, 5];
