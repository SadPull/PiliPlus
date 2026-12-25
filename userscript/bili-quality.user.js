// ==UserScript==
// @name         Bilibili 画质增强
// @namespace    PiliPlus
// @version      0.2.1
// @description  在电脑端 B 站原生播放器中自动补充第三方最高可用画质，并记忆手动画质偏好（缺失档位临时降档、可用时恢复）。
// @match        https://www.bilibili.com/video/*
// @match        https://www.bilibili.com/bangumi/play/*
// @match        https://www.bilibili.com/list/*
// @match        https://www.bilibili.com/medialist/play/*
// @run-at       document-start
// @noframes
// @connect      mxd.indevs.in
// @connect      *
// @grant        unsafeWindow
// @grant        GM_xmlhttpRequest
// @grant        GM_cookie
// @grant        GM_getValue
// @grant        GM_setValue
// @grant        GM_registerMenuCommand
// ==/UserScript==

(() => {
  'use strict';

  const pageWin = typeof unsafeWindow !== 'undefined' ? unsafeWindow : window;

  // ---- 配置与常量 ----
  const PREF_QUALITY_KEY = 'piliplus.preferredQuality';
  const STORE_ENABLED_KEY = 'piliplus.resolver.enabled';
  const STORE_HOME_KEY = 'piliplus.resolver.home';
  const DEFAULT_HOME = 'http://mxd.indevs.in';
  const MIRROR_COS_OBF = 'mirrorcosov';
  const MIRROR_COS = 'mirrorcos';
  const CIRCUIT_MS = 10 * 60 * 1000;
  const QUOTA_COOLDOWN_MS = 15 * 60 * 1000;
  const RESOLVE_TIMEOUT_MS = 25 * 1000;

  const VALID_QN = new Set([127, 126, 125, 120, 116, 112, 80, 74, 64, 32, 16, 6]);

  function log(...args) {
    try { console.info('[BiliQuality]', ...args); } catch (_) {}
  }

  function getStore(key, fallback) {
    try {
      if (typeof GM_getValue === 'function') return GM_getValue(key, fallback);
    } catch (_) {}
    return fallback;
  }

  function setStore(key, value) {
    try {
      if (typeof GM_setValue === 'function') GM_setValue(key, value);
    } catch (_) {}
  }

  function normalizeHome(url) {
    const trimmed = String(url || '').trim();
    if (!/^https?:\/\/[^/\s]+/i.test(trimmed)) return DEFAULT_HOME;
    return trimmed.replace(/\/+$/, '');
  }

  function isResolverEnabled() {
    return getStore(STORE_ENABLED_KEY, true) !== false;
  }

  function getResolverHome() {
    return normalizeHome(getStore(STORE_HOME_KEY, DEFAULT_HOME));
  }

  function hasGmCapabilities() {
    return typeof GM_xmlhttpRequest === 'function' &&
      typeof GM_cookie !== 'undefined' &&
      typeof GM_cookie.list === 'function';
  }

  // 在 Tampermonkey 扩展菜单中提供轻量化开关，不在页面添加悬浮按钮或面板。
  if (typeof GM_registerMenuCommand === 'function') {
    try {
      GM_registerMenuCommand(
        `第三方画质增强：${isResolverEnabled() ? '已开启' : '已关闭'}（点击切换）`,
        () => {
          setStore(STORE_ENABLED_KEY, !isResolverEnabled());
          location.reload();
        }
      );
      GM_registerMenuCommand('设置解析服务器地址', () => {
        const current = getResolverHome();
        const input = prompt('请输入解析服务器地址（留空恢复默认）', current);
        if (input === null) return;
        setStore(STORE_HOME_KEY, input.trim() ? normalizeHome(input) : DEFAULT_HOME);
        location.reload();
      });
    } catch (_) {}
  }

  // ---- 原生 API 保存（供内部调用，避免递归触发自身拦截器） ----
  const origFetch = pageWin.fetch.bind(pageWin);
  const OrigXHR = pageWin.XMLHttpRequest;
  const origXHROpen = OrigXHR.prototype.open;
  const origXHRSend = OrigXHR.prototype.send;

  // ---- 会话状态、缓存与熔断 ----
  const session = {
    home: '',
    mid: '',
    ui: null,
    uiPromise: null,
    registered: false,
    registerPromise: null,
    quotaUntil: 0,
    circuitUntil: Object.create(null),
    cache: new Map(), // videoId -> { envelope, payload, unlockedQns: Set<number> }
  };

  function resetSessionIfNeeded(home, mid) {
    if (session.home !== home || (mid && session.mid && session.mid !== mid)) {
      session.home = home;
      session.mid = mid || '';
      session.ui = null;
      session.uiPromise = null;
      session.registered = false;
      session.registerPromise = null;
      session.quotaUntil = 0;
      session.circuitUntil = Object.create(null);
      session.cache.clear();
    } else if (mid && !session.mid) {
      session.mid = mid;
    }
  }

  function isCircuitOpen(api) {
    const until = session.circuitUntil[api] || 0;
    return Date.now() < until;
  }

  function openCircuit(api) {
    session.circuitUntil[api] = Date.now() + CIRCUIT_MS;
  }

  function isQuotaBlocked() {
    return Date.now() < session.quotaUntil;
  }

  function canUnlockHighQuality() {
    return isResolverEnabled() && hasGmCapabilities() && !isQuotaBlocked();
  }

  // ---- JSON 容错解码 & 数据清洗（对齐 PiliPlus QualityResolver） ----
  function decodeEnvelope(body) {
    if (body && typeof body === 'object') return body;
    if (typeof body !== 'string' || !body) return null;
    try {
      const parsed = JSON.parse(body);
      return parsed && typeof parsed === 'object' ? parsed : null;
    } catch (_) {
      if (!body.includes('\n') && !body.includes('\r')) return null;
      try {
        const parsed = JSON.parse(body.replace(/\r/g, '\\r').replace(/\n/g, '\\n'));
        if (parsed && typeof parsed === 'object' && typeof parsed.code === 'number' &&
            parsed.code !== 0 && typeof parsed.message === 'string') {
          return { code: parsed.code, message: parsed.message };
        }
      } catch (_) {}
      return null;
    }
  }

  function restoreMirrorCos(node) {
    if (!node || typeof node !== 'object') return node;
    if (Array.isArray(node)) {
      for (let i = 0; i < node.length; i++) {
        if (typeof node[i] === 'string') {
          if (node[i].includes(MIRROR_COS_OBF)) {
            node[i] = node[i].replaceAll(MIRROR_COS_OBF, MIRROR_COS);
          }
        } else if (node[i] && typeof node[i] === 'object') {
          restoreMirrorCos(node[i]);
        }
      }
      return node;
    }
    for (const k of Object.keys(node)) {
      const v = node[k];
      if (typeof v === 'string') {
        if (v.includes(MIRROR_COS_OBF)) {
          node[k] = v.replaceAll(MIRROR_COS_OBF, MIRROR_COS);
        }
      } else if (v && typeof v === 'object') {
        restoreMirrorCos(v);
      }
    }
    return node;
  }

  function stripFlags(node, allowedQns) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const item of node) stripFlags(item, allowedQns);
      return;
    }
    if (allowedQns && typeof node.quality === 'number') {
      if (allowedQns.has(node.quality)) {
        if (node.need_vip === true) delete node.need_vip;
        if (node.need_login === true) delete node.need_login;
      }
      return;
    }
    if (node.need_vip === true) delete node.need_vip;
    if (node.need_login === true) delete node.need_login;
    for (const k of Object.keys(node)) {
      if (node[k] && typeof node[k] === 'object') stripFlags(node[k], allowedQns);
    }
  }

  // ---- GM 网络请求与账号信息构建 ----
  function gmPostJson(url, data, timeoutMs = RESOLVE_TIMEOUT_MS) {
    return new Promise((resolve) => {
      let settled = false;
      const done = (result) => {
        if (settled) return;
        settled = true;
        resolve(result);
      };
      const timer = setTimeout(() => done({ ok: false, networkError: true }), timeoutMs);
      try {
        GM_xmlhttpRequest({
          method: 'POST',
          url,
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': navigator.userAgent,
          },
          data: JSON.stringify(data),
          timeout: timeoutMs,
          anonymous: true,
          onload(res) {
            clearTimeout(timer);
            done({ ok: res.status >= 200 && res.status < 300, status: res.status, text: res.responseText });
          },
          onerror() {
            clearTimeout(timer);
            done({ ok: false, networkError: true });
          },
          ontimeout() {
            clearTimeout(timer);
            done({ ok: false, networkError: true });
          },
          onabort() {
            clearTimeout(timer);
            done({ ok: false, networkError: true });
          },
        });
      } catch (_) {
        clearTimeout(timer);
        done({ ok: false, networkError: true });
      }
    });
  }

  function listCookies(query) {
    return new Promise((resolve) => {
      try {
        GM_cookie.list(query, (cookies, error) => {
          if (error || !Array.isArray(cookies)) {
            resolve([]);
            return;
          }
          resolve(cookies);
        });
      } catch (_) {
        resolve([]);
      }
    });
  }

  async function readBiliCookies() {
    // 优先查当前域（与原脚本一致），兜底显式传 url。
    let cookies = await listCookies({});
    if (!cookies.some((c) => c?.name === 'SESSDATA')) {
      cookies = await listCookies({ url: 'https://www.bilibili.com' });
    }
    if (!cookies.length) return null;

    const map = Object.create(null);
    for (const c of cookies) {
      if (!c || !c.name) continue;
      if (c.name.startsWith('bmg_') || /^[a-z]mc/.test(c.name)) continue;
      map[c.name] = c.value ?? '';
    }
    if (!map.SESSDATA || !map.bili_jct) {
      log('未读取到 SESSDATA 或 bili_jct，请确认 Tampermonkey 已授予 GM_cookie 权限且已登录。');
      return null;
    }
    const header = Object.entries(map).map(([k, v]) => `${k}=${v}`).join('; ');
    return { map, header };
  }

  async function buildUi() {
    const home = getResolverHome();
    if (session.ui && session.home === home) return session.ui;
    if (session.uiPromise && session.home === home) return session.uiPromise;
    resetSessionIfNeeded(home, session.mid);

    session.uiPromise = (async () => {
      const cookieData = await readBiliCookies();
      if (!cookieData) return null;

      let navData = null;
      try {
        const res = await origFetch('https://api.bilibili.com/x/web-interface/nav', {
          credentials: 'include',
        });
        if (res.ok) {
          const json = await res.json();
          if (json && json.code === 0 && json.data && json.data.isLogin) {
            navData = json.data;
          }
        }
      } catch (_) {}
      if (!navData || !navData.mid) return null;

      const mid = String(navData.mid);
      resetSessionIfNeeded(home, mid);
      const money = Number(navData.money);
      const ui = {
        ua: navigator.userAgent,
        mid,
        vip: (navData.vipStatus || 0) === 0 ? 0 : 1,
        level: navData.level_info?.current_level ?? 0,
        money: Number.isFinite(money) && money >= 1 ? Math.floor(money) : 0,
        cookie: cookieData.header,
        csrf: cookieData.map.bili_jct,
        name: navData.uname || '',
        face: navData.face || '',
      };
      if (typeof navData.ip_region === 'string' && navData.ip_region) {
        ui.region = navData.ip_region;
      }
      session.ui = ui;
      return ui;
    })();

    try {
      return await session.uiPromise;
    } finally {
      session.uiPromise = null;
    }
  }

  async function ensureRegistered(ui) {
    if (session.registered) return true;
    if (isCircuitOpen('bzusta')) return false;
    if (session.registerPromise) return session.registerPromise;

    const home = getResolverHome();
    session.registerPromise = (async () => {
      const res = await gmPostJson(`${home}/api/bzusta`, { ui });
      if (res.networkError) {
        openCircuit('bzusta');
        log('连接解析服务器失败，已进入熔断冷却。');
        return false;
      }
      if (!res.ok) {
        log('bzusta HTTP 异常:', res.status);
        return false;
      }
      const env = decodeEnvelope(res.text);
      if (!env || env.code !== 0) {
        log('bzusta 注册失败:', env?.code, env?.message);
        return false;
      }
      session.registered = true;
      return true;
    })();

    try {
      return await session.registerPromise;
    } finally {
      session.registerPromise = null;
    }
  }

  async function postResolver(api, body) {
    if (isCircuitOpen(api) || isQuotaBlocked()) return null;
    const home = getResolverHome();
    const res = await gmPostJson(`${home}/api/${api}`, body);
    if (res.networkError) {
      openCircuit(api);
      log(`${api} 网络失败，已进入熔断冷却。`);
      return null;
    }
    if (!res.ok) {
      log(`${api} HTTP 异常:`, res.status);
      return null;
    }
    const env = decodeEnvelope(res.text);
    if (!env) return null;
    if (env.code === 9) {
      session.quotaUntil = Date.now() + QUOTA_COOLDOWN_MS;
      log('今日解析次数已达上限，15 分钟内回退原生播放。');
      return null;
    }
    if (env.code !== 0) {
      log(`${api} 返回错误:`, env.code, env.message);
      return null;
    }
    restoreMirrorCos(env);
    return env;
  }

  // ---- URL 识别：播放接口 & 播放器 VIP 状态接口 ----
  function resolveAbsUrl(rawUrl) {
    try {
      return new URL(rawUrl, location.href).href;
    } catch (_) {
      return String(rawUrl || '');
    }
  }

  function classifyApiUrl(rawUrl) {
    const abs = resolveAbsUrl(rawUrl);
    if (!abs.startsWith('https://api.bilibili.com/')) return null;
    try {
      const u = new URL(abs);
      const p = u.pathname;
      if (p === '/x/player/wbi/playurl' || p === '/x/player/playurl') {
        return { kind: 'ugc', api: 'bzview2', url: abs, parsed: u };
      }
      if (p === '/ogv/player/playview') {
        return { kind: 'pgc_view', api: 'bzview3', url: abs, parsed: u };
      }
      if (p === '/pgc/player/web/v2/playurl' || p === '/pgc/player/web/playurl') {
        return { kind: 'pgc_url', api: 'bzview2', url: abs, parsed: u };
      }
      if (p === '/x/player/wbi/v2' || p === '/x/player/v2') {
        return { kind: 'player_v2', url: abs, parsed: u };
      }
      if (p === '/x/web-interface/nav') {
        return { kind: 'nav', url: abs, parsed: u };
      }
    } catch (_) {}
    return null;
  }

  // 让原生播放器前端放行高画质切换而不弹出开通大会员窗口（仅在已登录且启用解析时生效）。
  function patchVipGate(kind, origJson) {
    if (!canUnlockHighQuality() || !origJson || origJson.code !== 0 || !origJson.data) return null;
    if (kind === 'player_v2') {
      const vip = origJson.data.vip;
      if (vip && typeof vip === 'object' && vip.status === 0) {
        Object.assign(vip, {
          status: 1,
          type: 2,
          ott_info: { vip_type: 1, status: 1 },
          super_vip: { is_super_vip: true },
        });
        return origJson;
      }
      return null;
    }
    if (kind === 'nav') {
      if (origJson.data.isLogin === true && origJson.data.vipStatus === 0) {
        origJson.data.vipStatus = 1;
        origJson.data.vipType = 2;
        if (!origJson.data.vip || typeof origJson.data.vip !== 'object') {
          origJson.data.vip = {};
        }
        Object.assign(origJson.data.vip, {
          type: 2,
          status: 1,
          ott_info: { vip_type: 1, status: 1 },
          super_vip: { is_super_vip: true },
        });
        return origJson;
      }
      return null;
    }
    return null;
  }

  function stripDmParams(urlStr) {
    return urlStr.replace(/dm_[^&]*&/g, '').replace(/[?&]dm_[^&]*$/, '');
  }

  function extractPayload(kind, json) {
    if (!json || typeof json !== 'object') return null;
    if (kind === 'ugc') {
      return json.data && typeof json.data === 'object' ? json.data : null;
    }
    if (kind === 'pgc_view') {
      if (json.data?.video_info && typeof json.data.video_info === 'object') {
        return json.data.video_info;
      }
      if (json.result?.video_info && typeof json.result.video_info === 'object') {
        return json.result.video_info;
      }
      if (json.data && (json.data.dash || json.data.durl)) return json.data;
      return null;
    }
    if (json.result?.video_info && typeof json.result.video_info === 'object') {
      return json.result.video_info;
    }
    if (json.result && (json.result.dash || json.result.durl)) return json.result;
    if (json.data?.video_info && typeof json.data.video_info === 'object') {
      return json.data.video_info;
    }
    if (json.data && (json.data.dash || json.data.durl)) return json.data;
    return null;
  }

  function getMissingHighQualities(payload) {
    if (!payload || !payload.dash || !Array.isArray(payload.dash.video)) return [];
    const known = new Set(payload.dash.video.map((v) => Number(v.id)).filter(Boolean));
    const candidates = new Set();
    if (Array.isArray(payload.support_formats)) {
      for (const f of payload.support_formats) {
        const q = Number(f?.quality);
        if (VALID_QN.has(q) && !known.has(q)) candidates.add(q);
      }
    }
    if (Array.isArray(payload.accept_quality)) {
      for (const qn of payload.accept_quality) {
        const q = Number(qn);
        if (VALID_QN.has(q) && !known.has(q)) candidates.add(q);
      }
    }
    return [...candidates].sort((a, b) => b - a);
  }

  function getPreferredQuality() {
    try {
      const val = localStorage.getItem(PREF_QUALITY_KEY);
      if (val !== null && /^\d+$/.test(val)) return Number(val);
    } catch (_) {}
    return null;
  }

  function alignInitialQuality(payload) {
    const preferred = getPreferredQuality();
    if (preferred === null || preferred === 0) return;
    const videos = payload?.dash?.video;
    if (!Array.isArray(videos) || videos.length === 0) return;
    const qns = [...new Set(videos.map((v) => Number(v.id)).filter((q) => q > 0))].sort((a, b) => b - a);
    if (qns.length === 0) return;
    const targetQn = qns.find((q) => q <= preferred) ?? qns[qns.length - 1];
    if (targetQn && Number(payload.quality) !== targetQn) {
      payload.quality = targetQn;
    }
  }

  function mergePayloads(base, unlocked) {
    if (!base?.dash || !Array.isArray(base.dash.video) || !unlocked?.dash || !Array.isArray(unlocked.dash.video)) {
      return false;
    }
    const seen = new Set();
    const mergedVideo = [];
    for (const v of [...base.dash.video, ...unlocked.dash.video]) {
      if (!v || !v.id) continue;
      const key = `${v.id}|${v.codecs || ''}`;
      if (seen.has(key)) continue;
      seen.add(key);
      mergedVideo.push({ ...v });
    }
    if (mergedVideo.length <= base.dash.video.length) return false;
    mergedVideo.sort((a, b) => Number(b.id) - Number(a.id));
    base.dash.video = mergedVideo;

    if (Array.isArray(unlocked.dash.audio)) {
      if (!Array.isArray(base.dash.audio)) base.dash.audio = [];
      const audioIds = new Set(base.dash.audio.map((a) => a?.id).filter(Boolean));
      for (const a of unlocked.dash.audio) {
        if (a && a.id && !audioIds.has(a.id)) {
          audioIds.add(a.id);
          base.dash.audio.push(a);
        }
      }
    }
    if (!base.dash.flac && unlocked.dash.flac) base.dash.flac = unlocked.dash.flac;
    if (!base.dash.dolby && unlocked.dash.dolby) base.dash.dolby = unlocked.dash.dolby;

    const availableQns = new Set(mergedVideo.map((v) => Number(v.id)));

    if (Array.isArray(unlocked.support_formats) &&
        unlocked.support_formats.length > (base.support_formats?.length || 0)) {
      base.support_formats = unlocked.support_formats.map((f) => ({ ...f }));
    }
    if (Array.isArray(base.support_formats)) {
      stripFlags(base.support_formats, availableQns);
    }

    if (Array.isArray(unlocked.accept_quality) &&
        unlocked.accept_quality.length > (base.accept_quality?.length || 0)) {
      const pairs = new Map();
      const desc = Array.isArray(unlocked.accept_description) ? unlocked.accept_description : [];
      for (let i = 0; i < unlocked.accept_quality.length; i++) {
        const qn = Number(unlocked.accept_quality[i]);
        if (VALID_QN.has(qn) && !pairs.has(qn)) {
          pairs.set(qn, desc[i] ?? '');
        }
      }
      if (pairs.size > (base.accept_quality?.length || 0)) {
        const sortedQns = [...pairs.keys()].sort((a, b) => b - a);
        base.accept_quality = sortedQns;
        base.accept_description = sortedQns.map((q) => pairs.get(q));
      }
    }

    alignInitialQuality(base);
    return true;
  }

  function isPreviewResponse(origJson, payload) {
    if (!payload) return false;
    return payload.is_preview === 1 ||
      payload.is_preview === true ||
      origJson?.data?.play_video_type === 'preview';
  }

  function hasAreaLimit(origJson) {
    try {
      return JSON.stringify(origJson).includes('AreaLimitPanel');
    } catch (_) {
      return false;
    }
  }

  function replacePgcPayload(kind, origJson, basePayload, unlockedEnvelope) {
    const unlocked = extractPayload(kind, unlockedEnvelope);
    if (!unlocked || !unlocked.dash || !Array.isArray(unlocked.dash.video) || unlocked.dash.video.length === 0) {
      return false;
    }
    if (isPreviewResponse(unlockedEnvelope, unlocked)) return false;

    const availableQns = new Set(unlocked.dash.video.map((v) => Number(v.id)));
    const cloned = JSON.parse(JSON.stringify(unlocked));
    stripFlags(cloned, availableQns);
    cloned.is_preview = 0;
    if (basePayload?.last_play_time != null && cloned.last_play_time == null) {
      cloned.last_play_time = basePayload.last_play_time;
    }
    alignInitialQuality(cloned);

    origJson.code = 0;
    if (kind === 'pgc_view') {
      if (!origJson.data || typeof origJson.data !== 'object') origJson.data = {};
      origJson.data.video_info = cloned;
      if (origJson.data.play_video_type === 'preview') {
        origJson.data.play_video_type = 'normal';
      }
      if (origJson.data.view_info?.dialog && hasAreaLimit(origJson.data.view_info.dialog)) {
        delete origJson.data.view_info.dialog;
      }
    } else if (origJson.result?.video_info) {
      origJson.result.video_info = cloned;
    } else {
      origJson.result = cloned;
    }
    return true;
  }

  function getVideoCacheKey(info) {
    const p = info.parsed.searchParams;
    const id = p.get('bvid') || p.get('avid') || p.get('ep_id') || '';
    const cid = p.get('cid') || '';
    return `${info.kind}:${id}:${cid}`;
  }

  async function enhancePlayJson(info, origJson) {
    if (!canUnlockHighQuality()) return null;
    if (!origJson || typeof origJson !== 'object') return null;

    if (info.kind === 'player_v2' || info.kind === 'nav') {
      return patchVipGate(info.kind, origJson);
    }

    const basePayload = extractPayload(info.kind, origJson);
    const isPgc = info.kind !== 'ugc';
    const areaLimited = isPgc && hasAreaLimit(origJson);
    const lockedOrPreview = isPgc && (
      origJson.code !== 0 ||
      areaLimited ||
      !basePayload?.dash?.video?.length ||
      isPreviewResponse(origJson, basePayload)
    );
    const missingHigh = basePayload ? getMissingHighQualities(basePayload) : [];

    if (!lockedOrPreview && missingHigh.length === 0) return null;

    const cacheKey = getVideoCacheKey(info);
    const reqQn = Number(info.parsed.searchParams.get('qn')) || 0;
    const cached = session.cache.get(cacheKey);
    if (cached && (!reqQn || cached.unlockedQns.has(reqQn) || lockedOrPreview)) {
      if (lockedOrPreview) {
        if (replacePgcPayload(info.kind, origJson, basePayload, cached.envelope)) {
          return origJson;
        }
      } else if (mergePayloads(basePayload, cached.payload)) {
        return origJson;
      }
    }

    const ui = await buildUi();
    if (!ui) return null;
    if (ui.vip === 1 && !areaLimited && !lockedOrPreview) return null;

    const registered = await ensureRegistered(ui);
    if (!registered) return null;

    let envelope = null;
    if (info.api === 'bzview3') {
      envelope = await postResolver('bzview3', {
        iic: Boolean(areaLimited || origJson.code !== 0 || !basePayload?.dash?.video?.length),
        url: info.url,
        ui,
      });
    } else {
      envelope = await postResolver('bzview2', {
        ui,
        url: stripDmParams(info.url),
      });
    }
    if (!envelope) return null;

    const unlockedPayload = extractPayload(info.kind, envelope);
    if (!unlockedPayload?.dash?.video?.length) return null;

    const unlockedQns = new Set(unlockedPayload.dash.video.map((v) => Number(v.id)).filter(Boolean));
    session.cache.set(cacheKey, { envelope, payload: unlockedPayload, unlockedQns });
    log('已补充画质档位:', [...unlockedQns].sort((a, b) => b - a));

    if (lockedOrPreview) {
      return replacePgcPayload(info.kind, origJson, basePayload, envelope) ? origJson : null;
    }
    return mergePayloads(basePayload, unlockedPayload) ? origJson : null;
  }

  async function enhanceApiText(info, text) {
    if (!text || typeof text !== 'string') return null;
    let origJson;
    try {
      origJson = JSON.parse(text);
    } catch (_) {
      return null;
    }
    try {
      const updated = await enhancePlayJson(info, origJson);
      return updated ? JSON.stringify(updated) : null;
    } catch (_) {
      return null;
    }
  }

  // ---- 拦截首屏 window.__playinfo__（仅在确实缺失高画质时让播放器改走异步 playurl） ----
  try {
    let storedPlayInfo = pageWin.__playinfo__;
    Object.defineProperty(pageWin, '__playinfo__', {
      configurable: true,
      enumerable: true,
      get() {
        if (storedPlayInfo && canUnlockHighQuality()) {
          const payload = storedPlayInfo?.data;
          if (payload && getMissingHighQualities(payload).length > 0 && !isCircuitOpen('bzview2')) {
            return undefined;
          }
        }
        return storedPlayInfo;
      },
      set(val) {
        storedPlayInfo = val;
      },
    });
  } catch (_) {}

  // ---- 拦截 window.fetch ----
  pageWin.fetch = async function patchedFetch(input, init) {
    const method = (init?.method || (input instanceof Request ? input.method : 'GET')).toUpperCase();
    const rawUrl = typeof input === 'string' ? input : input?.url;
    const info = method === 'GET' && rawUrl ? classifyApiUrl(rawUrl) : null;
    const res = await origFetch(input, init);
    if (!info || !res.ok) return res;

    try {
      const clone = res.clone();
      const text = await clone.text();
      const enhancedText = await enhanceApiText(info, text);
      if (!enhancedText) return res;

      const headers = new Headers(res.headers);
      headers.delete('content-length');
      headers.delete('content-encoding');
      return new Response(enhancedText, {
        status: res.status,
        statusText: res.statusText,
        headers,
      });
    } catch (_) {
      return res;
    }
  };

  // ---- 拦截 XMLHttpRequest（仅接管匹配接口的 GET 请求） ----
  const XHR_META = Symbol('piliplus.xhrMeta');
  const XHR_HOOKED = Symbol('piliplus.xhrHooked');

  function installXhrProxy(xhr) {
    if (xhr[XHR_HOOKED]) return;
    xhr[XHR_HOOKED] = true;

    const origAdd = xhr.addEventListener.bind(xhr);
    const origRemove = xhr.removeEventListener.bind(xhr);
    const origAbort = xhr.abort.bind(xhr);
    const interceptedEvents = new Set(['readystatechange', 'load', 'loadend']);
    const listeners = { readystatechange: [], load: [], loadend: [] };

    let onRSC = xhr.onreadystatechange || null;
    let onLoad = xhr.onload || null;
    let onLoadEnd = xhr.onloadend || null;
    xhr.onreadystatechange = null;
    xhr.onload = null;
    xhr.onloadend = null;

    let aborted = false;
    let holding = false;
    let deferredLoad = null;
    let deferredLoadEnd = null;
    let deferredRSC = null;

    xhr.abort = function patchedAbort() {
      aborted = true;
      return origAbort.apply(this, arguments);
    };

    const defineProp = (prop, getFn, setFn) => {
      try {
        Object.defineProperty(xhr, prop, { configurable: true, get: getFn, set: setFn });
      } catch (_) {}
    };
    defineProp('onreadystatechange', () => onRSC, (fn) => { onRSC = typeof fn === 'function' ? fn : null; });
    defineProp('onload', () => onLoad, (fn) => { onLoad = typeof fn === 'function' ? fn : null; });
    defineProp('onloadend', () => onLoadEnd, (fn) => { onLoadEnd = typeof fn === 'function' ? fn : null; });

    xhr.addEventListener = function patchedAdd(type, listener, options) {
      if (interceptedEvents.has(type) && listener) {
        listeners[type].push({ listener, options });
        return;
      }
      return origAdd(type, listener, options);
    };
    xhr.removeEventListener = function patchedRemove(type, listener, options) {
      if (interceptedEvents.has(type) && listener) {
        const list = listeners[type];
        const idx = list.findIndex((item) => item.listener === listener);
        if (idx >= 0) list.splice(idx, 1);
        return;
      }
      return origRemove(type, listener, options);
    };

    const fireEvent = (type, evt) => {
      if (aborted) return;
      const handler = type === 'readystatechange' ? onRSC : type === 'load' ? onLoad : onLoadEnd;
      if (handler) {
        try { handler.call(xhr, evt); } catch (_) {}
      }
      for (const entry of [...listeners[type]]) {
        try {
          if (typeof entry.listener === 'function') entry.listener.call(xhr, evt);
          else if (typeof entry.listener?.handleEvent === 'function') entry.listener.handleEvent(evt);
        } catch (_) {}
        if (entry.options && typeof entry.options === 'object' && entry.options.once) {
          const idx = listeners[type].indexOf(entry);
          if (idx >= 0) listeners[type].splice(idx, 1);
        }
      }
    };

    origAdd('readystatechange', (evt) => {
      const info = xhr[XHR_META];
      if (!info || xhr.readyState !== 4) {
        fireEvent('readystatechange', evt);
        return;
      }
      if (xhr.status < 200 || xhr.status >= 300 ||
          (xhr.responseType && xhr.responseType !== 'text' && xhr.responseType !== 'json')) {
        fireEvent('readystatechange', evt);
        return;
      }
      holding = true;
      deferredRSC = evt;
      const rawText = xhr.responseType === 'json'
        ? (xhr.response ? JSON.stringify(xhr.response) : '')
        : xhr.responseText;

      enhanceApiText(info, rawText).then((enhancedText) => {
        if (aborted) return;
        if (enhancedText) {
          try {
            if (xhr.responseType === 'json') {
              const parsed = JSON.parse(enhancedText);
              Object.defineProperty(xhr, 'response', { configurable: true, get: () => parsed });
            } else {
              Object.defineProperty(xhr, 'responseText', { configurable: true, get: () => enhancedText });
              Object.defineProperty(xhr, 'response', { configurable: true, get: () => enhancedText });
            }
          } catch (_) {}
        }
        holding = false;
        if (deferredRSC) fireEvent('readystatechange', deferredRSC);
        if (deferredLoad) fireEvent('load', deferredLoad);
        if (deferredLoadEnd) fireEvent('loadend', deferredLoadEnd);
      }, () => {
        if (aborted) return;
        holding = false;
        if (deferredRSC) fireEvent('readystatechange', deferredRSC);
        if (deferredLoad) fireEvent('load', deferredLoad);
        if (deferredLoadEnd) fireEvent('loadend', deferredLoadEnd);
      });
    });

    origAdd('load', (evt) => {
      if (holding) deferredLoad = evt;
      else fireEvent('load', evt);
    });
    origAdd('loadend', (evt) => {
      if (holding) deferredLoadEnd = evt;
      else fireEvent('loadend', evt);
    });
  }

  OrigXHR.prototype.open = function patchedOpen(method, url) {
    const info = String(method || 'GET').toUpperCase() === 'GET' ? classifyApiUrl(url) : null;
    this[XHR_META] = info;
    if (info) installXhrProxy(this);
    return origXHROpen.apply(this, arguments);
  };

  OrigXHR.prototype.send = function patchedSend() {
    return origXHRSend.apply(this, arguments);
  };

  // ---- 原生画质菜单偏好记忆、临时降档与恢复 ----
  const menuSelector = '.bpx-player-ctrl-quality-menu';
  const itemSelector = 'li[data-value]:not(.bpx-player-ctrl-quality-vip-vision-group-item-title)';
  const activeClass = 'bpx-state-active';

  function available(item) {
    if (item.matches('[disabled], [aria-disabled="true"], .bpx-state-disabled')) return false;
    if (item.querySelector('.bpx-player-ctrl-quality-badge-needlogin')) return false;
    // 开启第三方画质增强且具备 GM 权限时，带大会员角标的档位同样可用（允许手动选择与自动恢复）。
    if (canUnlockHighQuality()) return true;
    const group = item.closest('.bpx-player-ctrl-quality-vip-vision-group');
    const title = group?.previousElementSibling;
    return !item.querySelector('.bpx-player-ctrl-quality-badge-bigvip') &&
      !title?.querySelector('.bpx-player-ctrl-quality-vip-vision-badge');
  }

  function targetItem(menu, preferred) {
    const items = [...menu.querySelectorAll(itemSelector)]
      .filter((item) => Number(item.dataset.value) > 0 && available(item))
      .sort((a, b) => Number(b.dataset.value) - Number(a.dataset.value));
    return items.find((item) => Number(item.dataset.value) <= preferred) ?? items.at(-1);
  }

  // 仅记住用户点击且播放器确认选中的档位。自动恢复和临时降档不写入偏好。
  let menu;
  let pending;
  let restoredId;
  let checkedId;

  function videoKey() {
    const params = new URLSearchParams(location.search);
    return [location.pathname, params.get('p'), params.get('bvid'), params.get('oid')].join(':');
  }

  document.addEventListener('click', (event) => {
    if (!event.isTrusted) return;
    const item = event.target.closest?.(itemSelector);
    if (!menu || !menu.contains(item) || !available(item)) return;
    restoredId = checkedId = videoKey();
    pending = { value: item.dataset.value, until: Date.now() + 5000 };
    queueMicrotask(syncMenu);
  }, true);

  function syncMenu() {
    if (!menu?.isConnected) return;
    const id = videoKey();
    const selected = menu.querySelector(`${itemSelector}.${activeClass}`);
    if (!selected) return;
    if (pending) {
      if (restoredId !== id || Date.now() > pending.until) {
        pending = null;
      } else if (selected.dataset.value === pending.value) {
        try { localStorage.setItem(PREF_QUALITY_KEY, pending.value); } catch (_) {}
        pending = null;
      }
    }
    if (restoredId === id) return;
    let preferred = null;
    try { preferred = localStorage.getItem(PREF_QUALITY_KEY); } catch (_) {}
    if (preferred === null || !/^\d+$/.test(preferred)) return;
    const next = preferred === '0'
      ? menu.querySelector('[data-value="0"]')
      : targetItem(menu, Number(preferred));
    if (!next) return;
    restoredId = id;
    if (next !== selected) next.click();
  }

  // 只监听菜单内的选中状态，避免弹幕和进度条的样式变化触发选档。
  const selectionObserver = new MutationObserver(syncMenu);
  function bindMenu() {
    if (menu?.isConnected) return;
    selectionObserver.disconnect();
    menu = document.querySelector(menuSelector);
    if (!menu) return;
    restoredId = checkedId = pending = null;
    selectionObserver.observe(menu, {
      subtree: true,
      childList: true,
      attributeFilter: ['class', 'data-value'],
    });
    syncMenu();
  }

  new MutationObserver(bindMenu).observe(document, { subtree: true, childList: true });
  bindMenu();

  // 初始化可能覆盖先前的选择。每个视频只复核一次，手动选档后不再干预。
  document.addEventListener('loadedmetadata', (event) => {
    if (event.target.tagName !== 'VIDEO' || !menu?.isConnected) return;
    const id = videoKey();
    if (checkedId === id) return;
    checkedId = id;
    restoredId = null;
    syncMenu();
  }, true);
  window.addEventListener('pageshow', syncMenu);
})();
