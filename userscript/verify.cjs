// 在隔离的 Chromium 页面中验证原生菜单交互与第三方画质增强/异常回退逻辑，不连接真实 B 站或解析服务。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { chromium } = require('playwright-core');

const SCRIPT_PATH = __dirname + '/bili-quality.user.js';

test('画质偏好只跟随原生菜单确认的手动选择', async (t) => {
  const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  await page.route('**/*', (route) => route.fulfill({
    contentType: 'text/html',
    body: '<video></video><ul class="bpx-player-ctrl-quality-menu"></ul>',
  }));
  await page.addInitScript({ path: SCRIPT_PATH });
  await page.goto('https://www.bilibili.com/video/BVexample/');
  page.setDefaultTimeout(3000);
  const render = (part, values, vip = false) => page.evaluate(({ part, values, vip }) => {
    history.replaceState(null, '', '?p=' + part);
    const menu = document.querySelector('ul');
    const prefix = 'bpx-player-ctrl-quality-';
    menu.innerHTML = (vip ? `
      <li class="${prefix}vip-vision-group-item-title" data-value="122">
        <span class="${prefix}vip-vision-badge">大会员</span>
      </li>
      <li class="${prefix}vip-vision-group"><ul>
        <li class="${prefix}vip-vision-group-item" data-value="120">4K</li>
      </ul></li>` : '') + values.map((q) => `
      <li class="${prefix}${vip ? 'vip-vision-' : ''}menu-item ${q === 0 ? 'bpx-state-active' : ''}"
          data-value="${q}"><span>${q}</span></li>`).join('');
    window.clicks = [];
    menu.onclick = (event) => {
      const item = event.target.closest('[data-value]');
      window.clicks.push(Number(item.dataset.value));
      if (item.dataset.value === '64') return; // 原生播放器拒绝切换
      menu.querySelector('.bpx-state-active').classList.remove('bpx-state-active');
      item.classList.add('bpx-state-active');
    };
  }, { part, values, vip });
  const choose = (q) => page.click(`[data-value="${q}"] span`);
  const active = (q) => page.waitForSelector(`.bpx-state-active[data-value="${q}"]`);
  const clicks = () => page.evaluate(() => window.clicks);

  await render(1, [120, 80, 0]);
  await page.waitForTimeout(700);
  assert.deepEqual(await clicks(), []);
  await choose(120);
  await active(120);
  await page.reload();
  await render(1, [120, 80, 0]);
  await active(120);
  await render(2, [80, 64, 0]);
  await active(80);
  await choose(64);
  await page.waitForTimeout(300);
  await render(3, [120, 80, 64, 0]);
  await active(120);
  const resetToDefault = () => page.evaluate(() => {
    document.querySelector('.bpx-state-active').classList.remove('bpx-state-active');
    document.querySelector('[data-value="80"]').classList.add('bpx-state-active');
    document.querySelector('video').dispatchEvent(new Event('loadedmetadata'));
  });
  await resetToDefault();
  await active(120);
  assert.deepEqual(await clicks(), [120, 120]);
  await resetToDefault();
  assert.deepEqual(await clicks(), [120, 120]);
  await render(4, [32, 16, 0], true);
  await active(32);
  assert.deepEqual(await clicks(), [32]);
  await page.evaluate(() => {
    const old = document.querySelector('ul');
    const replacement = old.cloneNode(false);
    replacement.innerHTML = `
      <li data-value="120"><span class="bpx-player-ctrl-quality-badge-bigvip">大会员</span></li>
      <li data-value="80"><span class="bpx-player-ctrl-quality-badge-needlogin">登录即享</span></li>
      <li data-value="32">480P</li>
      <li data-value="0" class="bpx-state-active"><span>自动</span></li>`;
    replacement.onclick = (event) => {
      replacement.querySelector('.bpx-state-active').classList.remove('bpx-state-active');
      event.target.closest('li').classList.add('bpx-state-active');
    };
    old.replaceWith(replacement);
  });
  await active(32);
  await choose(0);
  await active(0);
  await render(5, [120, 80, 0]);
  await page.waitForTimeout(700);
  assert.deepEqual(await clicks(), []);
  assert.deepEqual(errors, []);
});

test('UGC 第三方画质补充：拦截 playinfo/fetch/XHR、还原 mirrorcos、去锁与缓存复用', async (t) => {
  const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));

  await page.route('https://www.bilibili.com/**', (route) => route.fulfill({
    contentType: 'text/html',
    body: '<video></video><ul class="bpx-player-ctrl-quality-menu"></ul>',
  }));
  await page.route('https://api.bilibili.com/x/web-interface/nav*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      code: 0,
      data: {
        isLogin: true,
        mid: 123456,
        vipStatus: 0,
        vipType: 0,
        vip: { status: 0, type: 0 },
        level_info: { current_level: 5 },
        money: 12.5,
        ip_region: '上海',
        uname: 'test_user',
        face: 'https://i0.hdslb.com/face.jpg',
      },
    }),
  }));
  await page.route('https://api.bilibili.com/x/player/wbi/v2*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      code: 0,
      data: {
        vip: { status: 0, type: 0 },
      },
    }),
  }));
  await page.route('https://api.bilibili.com/x/player/wbi/playurl*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      code: 0,
      message: '0',
      data: {
        quality: 80,
        accept_quality: [127, 120, 80],
        accept_description: ['8K', '4K', '1080P'],
        support_formats: [
          { quality: 127, new_description: '8K', need_vip: true },
          { quality: 120, new_description: '4K', need_vip: true },
          { quality: 80, new_description: '1080P' },
        ],
        dash: {
          video: [{ id: 80, codecs: 'avc1', baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/80.m4s' }],
          audio: [{ id: 30280, baseUrl: 'https://upos-sz-mirrorcos.bilivideo.com/a1.m4s' }],
        },
      },
    }),
  }));

  await page.addInitScript(() => {
    window.__gmCalls = [];
    window.GM_cookie = {
      list(_details, cb) {
        cb([
          { name: 'SESSDATA', value: 'mock_sess' },
          { name: 'bili_jct', value: 'mock_csrf' },
        ], null);
      },
    };
    window.GM_xmlhttpRequest = (opts) => {
      const body = JSON.parse(opts.data);
      window.__gmCalls.push({ url: opts.url, body });
      if (opts.url.endsWith('/api/bzusta')) {
        setTimeout(() => opts.onload({ status: 200, responseText: JSON.stringify({ code: 0, message: 'ok' }) }), 10);
        return;
      }
      if (opts.url.endsWith('/api/bzview2')) {
        setTimeout(() => opts.onload({
          status: 200,
          responseText: JSON.stringify({
            code: 0,
            message: 'ok',
            data: {
              quality: 120,
              accept_quality: [127, 120, 80],
              accept_description: ['8K', '4K', '1080P'],
              support_formats: [
                { quality: 127, new_description: '8K', need_vip: true },
                { quality: 120, new_description: '4K', need_vip: true },
                { quality: 80, new_description: '1080P' },
              ],
              dash: {
                video: [
                  { id: 120, codecs: 'hev1', baseUrl: 'https://upos-sz-mirrorcosov.bilivideo.com/120.m4s' },
                  { id: 80, codecs: 'avc1', baseUrl: 'https://upos-sz-mirrorcosov.bilivideo.com/80_ext.m4s' },
                ],
                audio: [{ id: 30251, baseUrl: 'https://upos-sz-mirrorcosov.bilivideo.com/hires.m4s' }],
              },
            },
          }),
        }), 15);
      }
    };
  });
  await page.addInitScript({ path: SCRIPT_PATH });
  await page.goto('https://www.bilibili.com/video/BV1test/');

  const result = await page.evaluate(async () => {
    localStorage.setItem('piliplus.preferredQuality', '120');

    // 验证 __playinfo__ 缺失高画质时返回 undefined，无缺失时保留原对象
    window.__playinfo__ = {
      data: {
        support_formats: [{ quality: 120, need_vip: true }, { quality: 80 }],
        dash: { video: [{ id: 80 }] },
      },
    };
    const hiddenWhenMissing = window.__playinfo__ === undefined;

    window.__playinfo__ = {
      data: {
        support_formats: [{ quality: 80 }],
        dash: { video: [{ id: 80 }] },
      },
    };
    const keptWhenComplete = window.__playinfo__?.data?.dash?.video?.[0]?.id === 80;

    // 验证 /x/player/wbi/v2 与 /x/web-interface/nav 放行播放器 VIP 拦截，避免弹充值框
    const v2Json = await (await fetch('https://api.bilibili.com/x/player/wbi/v2?bvid=BV1test&cid=999')).json();
    const navJson = await (await fetch('https://api.bilibili.com/x/web-interface/nav')).json();

    // 1) fetch 路径
    const fetchRes = await fetch('https://api.bilibili.com/x/player/wbi/playurl?bvid=BV1test&cid=999&qn=80&fnval=4048&dm_img_list=abc&w_rid=sig');
    const fetchJson = await fetchRes.json();

    // 2) XHR 路径（同视频命中缓存，且在 open 后立即挂回调）
    const xhrJson = await new Promise((resolve, reject) => {
      const xhr = new XMLHttpRequest();
      xhr.open('GET', 'https://api.bilibili.com/x/player/wbi/playurl?bvid=BV1test&cid=999&qn=120&fnval=4048&w_rid=sig2');
      xhr.responseType = 'json';
      xhr.onload = () => resolve(xhr.response);
      xhr.onerror = reject;
      xhr.send();
    });

    return { hiddenWhenMissing, keptWhenComplete, v2Json, navJson, fetchJson, xhrJson, gmCalls: window.__gmCalls };
  });

  assert.equal(result.hiddenWhenMissing, true);
  assert.equal(result.keptWhenComplete, true);
  assert.equal(result.v2Json.data.vip.status, 1);
  assert.equal(result.navJson.data.vipStatus, 1);
  // 脚本内部 buildUi 仍应读取真实非 VIP 状态 (vip: 0)
  assert.equal(result.gmCalls[0].body.ui.vip, 0);
  assert.equal(result.gmCalls[0].body.ui.region, '上海');
  assert.equal(result.fetchJson.data.quality, 120);
  assert.deepEqual(result.fetchJson.data.dash.video.map((v) => v.id), [120, 80]);
  // mirrorcosov 已还原，且原 80 轨未被外部流覆盖
  assert.equal(result.fetchJson.data.dash.video[0].baseUrl, 'https://upos-sz-mirrorcos.bilivideo.com/120.m4s');
  assert.equal(result.fetchJson.data.dash.video[1].baseUrl, 'https://upos-sz-mirrorcos.bilivideo.com/80.m4s');
  // 高规格音轨已补充且域名已还原
  assert.equal(result.fetchJson.data.dash.audio.length, 2);
  assert.equal(result.fetchJson.data.dash.audio[1].baseUrl, 'https://upos-sz-mirrorcos.bilivideo.com/hires.m4s');
  // 4K(120) 已去锁，未返回流的 8K(127) 保持 need_vip
  const f120 = result.fetchJson.data.support_formats.find((f) => f.quality === 120);
  const f127 = result.fetchJson.data.support_formats.find((f) => f.quality === 127);
  assert.equal(f120.need_vip, undefined);
  assert.equal(f127.need_vip, true);

  // XHR 路径命中缓存并得到完整合并结果
  assert.deepEqual(result.xhrJson.data.dash.video.map((v) => v.id), [120, 80]);
  // 仅调用一次 bzusta 和一次 bzview2，且 dm_img_list 已剥离
  assert.equal(result.gmCalls.length, 2);
  assert.equal(result.gmCalls[0].url, 'http://mxd.indevs.in/api/bzusta');
  assert.equal(result.gmCalls[0].body.ui.csrf, 'mock_csrf');
  assert.equal(result.gmCalls[1].url, 'http://mxd.indevs.in/api/bzview2');
  assert.equal(result.gmCalls[1].body.url.includes('dm_img_list'), false);
  assert.deepEqual(errors, []);
});

test('PGC 番剧试看转整集与地区限制解锁，保留弹幕业务字段与续播进度', async (t) => {
  const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));

  await page.route('https://www.bilibili.com/**', (route) => route.fulfill({
    contentType: 'text/html',
    body: '<video></video><ul class="bpx-player-ctrl-quality-menu"></ul>',
  }));
  await page.route('https://api.bilibili.com/x/web-interface/nav*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ code: 0, data: { isLogin: true, mid: 222, vipStatus: 0, uname: 'u', face: '' } }),
  }));
  await page.route('https://api.bilibili.com/ogv/player/playview*', (route) => {
    const url = route.request().url();
    if (url.includes('ep_id=101')) {
      return route.fulfill({
        contentType: 'application/json',
        body: JSON.stringify({
          code: 0,
          data: {
            play_video_type: 'preview',
            play_view_business_info: { dm_preserved: true },
            video_info: {
              is_preview: 1,
              last_play_time: 42000,
              quality: 80,
              dash: { video: [{ id: 80, codecs: 'avc1', baseUrl: 'https://preview/80.m4s' }] },
            },
          },
        }),
      });
    }
    return route.fulfill({
      contentType: 'application/json',
      body: JSON.stringify({
        code: -10403,
        data: {
          view_info: { dialog: { type: 'AreaLimitPanel', title: '地区限制' } },
          play_view_business_info: { dm_preserved: true },
        },
      }),
    });
  });

  await page.addInitScript(() => {
    window.__bzview3Calls = [];
    window.GM_cookie = {
      list(_d, cb) { cb([{ name: 'SESSDATA', value: 's' }, { name: 'bili_jct', value: 'c' }], null); },
    };
    window.GM_xmlhttpRequest = (opts) => {
      const body = JSON.parse(opts.data);
      if (opts.url.endsWith('/api/bzusta')) {
        setTimeout(() => opts.onload({ status: 200, responseText: JSON.stringify({ code: 0 }) }), 5);
        return;
      }
      if (opts.url.endsWith('/api/bzview3')) {
        window.__bzview3Calls.push(body);
        setTimeout(() => opts.onload({
          status: 200,
          responseText: JSON.stringify({
            code: 0,
            data: {
              play_video_type: 'normal',
              video_info: {
                is_preview: 0,
                quality: 116,
                support_formats: [{ quality: 116, need_vip: true }],
                dash: { video: [{ id: 116, codecs: 'hev1', baseUrl: 'https://full/116.m4s' }] },
              },
            },
          }),
        }), 10);
      }
    };
  });
  await page.addInitScript({ path: SCRIPT_PATH });
  await page.goto('https://www.bilibili.com/bangumi/play/ep101');

  const res = await page.evaluate(async () => {
    const r1 = await (await fetch('https://api.bilibili.com/ogv/player/playview?ep_id=101&cid=1&qn=80')).json();
    const r2 = await (await fetch('https://api.bilibili.com/ogv/player/playview?ep_id=102&cid=2&qn=80')).json();
    return { r1, r2, calls: window.__bzview3Calls };
  });

  // 试看已替换为整集，保留续播时间与弹幕业务字段
  assert.equal(res.r1.data.play_video_type, 'normal');
  assert.equal(res.r1.data.video_info.is_preview, 0);
  assert.equal(res.r1.data.video_info.last_play_time, 42000);
  assert.equal(res.r1.data.play_view_business_info.dm_preserved, true);
  assert.equal(res.r1.data.video_info.dash.video[0].id, 116);
  assert.equal(res.calls[0].iic, false);

  // 地区限制已置位 iic:true，解锁后清除 AreaLimitPanel 并恢复 code:0
  assert.equal(res.calls[1].iic, true);
  assert.equal(res.r2.code, 0);
  assert.equal(res.r2.data.view_info.dialog, undefined);
  assert.equal(res.r2.data.video_info.dash.video[0].id, 116);
  assert.deepEqual(errors, []);
});

test('解析异常与配额上限时无感回退原生响应，不影响播放', async (t) => {
  const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));

  await page.route('https://www.bilibili.com/**', (route) => route.fulfill({
    contentType: 'text/html',
    body: '<video></video><ul class="bpx-player-ctrl-quality-menu"></ul>',
  }));
  await page.route('https://api.bilibili.com/x/web-interface/nav*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({ code: 0, data: { isLogin: true, mid: 333, vipStatus: 0 } }),
  }));
  await page.route('https://api.bilibili.com/x/player/wbi/playurl*', (route) => route.fulfill({
    contentType: 'application/json',
    body: JSON.stringify({
      code: 0,
      data: {
        quality: 80,
        support_formats: [{ quality: 120, need_vip: true }, { quality: 80 }],
        dash: { video: [{ id: 80, codecs: 'avc1', baseUrl: 'https://orig/80.m4s' }] },
      },
    }),
  }));

  await page.addInitScript(() => {
    window.__resolveAttempts = 0;
    window.GM_cookie = {
      list(_d, cb) { cb([{ name: 'SESSDATA', value: 's' }, { name: 'bili_jct', value: 'c' }], null); },
    };
    window.GM_xmlhttpRequest = (opts) => {
      if (opts.url.endsWith('/api/bzusta')) {
        setTimeout(() => opts.onload({ status: 200, responseText: JSON.stringify({ code: 0 }) }), 5);
        return;
      }
      window.__resolveAttempts++;
      setTimeout(() => opts.onload({ status: 200, responseText: JSON.stringify({ code: 9, message: 'quota' }) }), 5);
    };
  });
  await page.addInitScript({ path: SCRIPT_PATH });
  await page.goto('https://www.bilibili.com/video/BV1fail/');

  const res = await page.evaluate(async () => {
    const r1 = await (await fetch('https://api.bilibili.com/x/player/wbi/playurl?bvid=BV1fail&cid=1&qn=80')).json();
    const r2 = await (await fetch('https://api.bilibili.com/x/player/wbi/playurl?bvid=BV1fail&cid=2&qn=80')).json();
    return { r1, r2, attempts: window.__resolveAttempts };
  });

  // 原生播放流完整保留，且 code=9 触发冷却后第二次不再发解析请求
  assert.equal(res.r1.data.dash.video[0].baseUrl, 'https://orig/80.m4s');
  assert.equal(res.r2.data.dash.video[0].baseUrl, 'https://orig/80.m4s');
  assert.equal(res.attempts, 1);
  assert.deepEqual(errors, []);
});
