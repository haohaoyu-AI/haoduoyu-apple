// 外壳走查：弹框、下载、麦克风、返回、设置页里的版本卡片。
import {setTimeout as sleep} from 'node:timers/promises';

const must = (fine, otherwise) => { if (!fine) throw new Error(otherwise); };

export const shellStages = [
  {name: '5-shell', after: '4-online-again', title: '确认框和改名框、一次下几个文件、网页用麦克风、返回、版本卡片',
    async act({ask, press, until, picture, device, look}) {
      const asks = async (code, answer, text) => {
        // 弹框一出来网页就整个停住。晚半秒再弹，“已经安排好了”这句回答才来得及先送出来。
        await ask(`setTimeout(() => { window.said = JSON.stringify(${code}); }, 500); return true;`);
        await until('弹出来', async () => (await look()).question);
        await press(answer, text);
        return until('网页收到回答', async () => { const said = await ask('const said = window.said; window.said = undefined; return said;'); return said && {said}; });
      };
      must((await asks(`confirm('确定删除标签“甲”吗？')`, 'yes')).said === 'true', '点“好”，网页没收到');
      must((await asks(`confirm('确定删除标签“甲”吗？')`, 'no')).said === 'false', '点“取消”，网页没收到');
      must((await asks(`prompt('改个名字', '旧名字')`, 'yes', '新名字')).said === '"新名字"', '改名没收到');
      must((await asks(`prompt('改个名字', '旧名字')`, 'yes', '')).said === '""', '空名字也该算回答');
      must((await asks(`prompt('改个名字', '旧名字')`, 'no')).said === 'null', '取消改名没收到');

      must(await ask(`return (await navigator.mediaDevices.getUserMedia({audio: true})).getAudioTracks().length;`) === 1, '网页用不了麦克风');

      await ask(`for (const name of ['甲', '乙', '丙']) { const link = document.createElement('a'); link.href = '/api/v1/export'; link.download = name + '.csv'; link.click(); } return true;`);
      await until('三个文件下好，一起弹出来', async () => (await look()).sheet);
      const files = await device.downloads();
      must(files.length === 3, '应该有三个文件，实际是：' + files.join('、'));
      await picture('5-share');
      await press('away');
      await until('收起来以后临时文件删掉', async () => (await device.downloads()).length === 0);

      // 归档过的长录音，网页是一段一段取的，中间隔几秒：也要等齐了一次交，不能一段弹一次。
      await ask(`(async () => { for (const name of ['一', '二', '三']) {
        const part = await (await fetch('/api/v1/export', {headers: {Range: 'bytes=0-'}, cache: 'no-store'})).blob();
        await new Promise(done => setTimeout(done, 2000));
        const link = document.createElement('a'); link.href = URL.createObjectURL(part); link.download = name + '.csv'; link.click();
      } })(); return true;`);
      await until('三段取齐，一起弹出来', async () => (await look()).sheet);
      const parts = await device.downloads();
      must(parts.length === 3, '三段应该一起交，实际是：' + parts.join('、'));
      await press('away');
      await until('又收起来了', async () => (await device.downloads()).length === 0);

      await ask(`location.assign('/?page=settings&tab=about'); return true;`);
      await until('版本卡片', () => ask(`return document.querySelector('#apple-card-version')?.innerText.includes('（') ?? false;`));
      await picture('5-about');
      await press('back');
      await until('返回到待办', () => ask(`return Boolean(document.querySelector('#todo-form'));`));
    }},
  {name: '5-killed', after: '4-online-again', title: '网页在后台被系统关掉：回来还在原来那一页',
    async act({ask, until, device, look}) {
      const place = `return document.querySelector('.shell[data-user] #main') ? new URLSearchParams(location.search).get('page') : '';`;
      await ask(`location.assign('/?page=notes'); return true;`);
      await until('打开碎碎念', async () => await ask(place) === 'notes' && (await look()).phase === 'ready');
      await device.leave();
      await sleep(3000);
      await device.killPage();
      await sleep(2000);
      await device.back();
      await until('回来还在碎碎念', async () => await ask(place) === 'notes' && (await look()).phase === 'ready');
    }},
];
