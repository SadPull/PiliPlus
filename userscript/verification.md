# 画质脚本测试记录

## 0.2.0 接入 PiliPlus 第三方画质解析

接入与 PiliPlus `QualityResolver` 对齐的第三方画质解析（`/api/bzusta`、`/api/bzview2`、`/api/bzview3`），通过 `GM_cookie.list` 读取含 `SESSDATA`/`bili_jct` 的完整 Cookie，通过 `GM_xmlhttpRequest` 发送解析请求，并在 `document-start` 阶段拦截 `window.__playinfo__`、`fetch` 和 `XMLHttpRequest` 以无缝融合原生播放器。

### 自动化回归验证（Chrome / Edge）

在隔离的 Chromium 环境中运行 `verify.cjs`（全部 4 组用例在 Chrome 与 Edge 均通过，零 `pageerror`）：

- **原生画质菜单记忆**：首次不干预、刷新恢复、4K → 1080P → 4K 临时降档与恢复、`loadedmetadata` 重置复核、切换失败不覆盖偏好、跳过受限项、菜单整体替换及恢复“自动”。
- **UGC 第三方画质补充**：`__playinfo__` 缺失高画质时触发异步拉取（完整时原样返回）、`fetch` 与 `XHR`（含 `responseType='json'`）拦截、`dm_*` 剥离、`mirrorcosov` → `mirrorcos` 还原、合并视频轨与高规格音轨、仅解除已有视频流的 `need_vip` 锁、用户偏好对齐初始 `quality`、同视频缓存复用。
- **PGC 番剧试看与地区限制解锁**：试看转整集保留 `last_play_time` 与弹幕等外层业务字段；`AreaLimitPanel` 触发 `iic: true`，成功后清除地区限制弹窗并恢复 `code: 0`。
- **异常回退与配额冷却**：`code=9` 上限时原样回退原生流并进入冷却，不再重复发外部请求。

### 尚待用户真机实测验收项

当前回归测试基于本地模拟响应，未在真实登录账号下直连第三方服务器播放真实视频。安装到 Tampermonkey 后请重点实测：

1. 非大会员已登录账号播放含 4K / 1080P60 的普通视频，核对统计信息中的实际分辨率、帧率、码率及音画同步；
2. 番剧试看集或会员集切集、连续切分 P、全屏、弹幕、字幕、倍速与播放进度；
3. 手选画质刷新恢复及解析服务不可达时的原生回退表现。

## 0.1.1 初始化复核

在模拟菜单中，先恢复手选档位，再让播放器在视频元数据就绪时重置选档。0.1.0 会停在重置后的默认档。0.1.1 在元数据就绪时额外复核一次，重复事件不会反复切换。Chrome 和 Edge 的本地回归均通过。

未登录的独立 Chrome 实测手选 480P → 临时降至 360P → 恢复 480P，切回自动也正常。独立 Edge 预设 4K 偏好后，普通投稿实际播放 360P，番剧播放 480P，偏好值未被降档覆盖。未在用户已登录的 Chrome 中覆盖安装新版，尚不能确定本次修改解决了该环境的问题。

复查仓库客户端与原服务公开首页未找到可替代完整登录 Cookie 的受限授权方式。HTTPS 首页握手超时。此次未发送登录凭据，也未验证会员画质或整集解析。

## 0.1.0 初次测试

2026-12-25 在 Windows 上分别测试现有 Chrome 配置和独立的未登录浏览器。

### 已登录 Chrome 和篡改猴测试版

在现有 Chrome 配置中新建同一个普通投稿的测试副本。篡改猴测试版显示「B 站原生画质记忆」已启用且执行 1 次。原生菜单列出 1080P 高清、720P、480P、360P 和自动，1080P 60 帧有大会员标记。

**画质记忆未通过本次验证。** 开始时视频统计面板显示 1440×1080、30 帧。分别点击 720P 和 480P 并刷新后，两次仍显示 1440×1080、30 帧。界面未提供可读取的选中项标记，无法确定点击是否生效或之后被覆盖。另有 Make BiliBili Great Again 同时运行，未做停用对照，不能认定存在冲突。

结束前点击 1080P 高清，核对最终尺寸后关闭测试副本。未改动其他脚本开关，未向第三方提交登录凭据。此次测试不涉及第三方画质解析。

### 未登录的独立浏览器实测

在独立的 Chrome 160 和 Edge 159 中，Playwright 在页面开始加载时注入脚本源码。两款浏览器均完成以下测试。

| 测试 | 观测结果 |
| --- | --- |
| 打开[番剧页](https://www.bilibili.com/bangumi/play/ss24588)，手选 480P | 原生菜单选中 480P，本地偏好变为 32。Chrome 切换后 3 秒时仍在显示 360P 缓冲画面，Edge 已显示 480P。 |
| 打开[普通投稿](https://www.bilibili.com/video/BV1xx411c7mD/)，此时 480P 标为“登录即享” | 选中 360P，视频实际尺寸为 480×360，偏好仍为 32。 |
| 返回番剧页 | 两款浏览器都恢复到 480P，视频实际尺寸为 852×480，播放进度继续增加。 |
| 手选“自动”再打开普通投稿 | 本地偏好和原生菜单选中值均为 0。 |

以上尺寸取自视频元素的 `videoWidth` 和 `videoHeight`。原生菜单确认选中与画面完成切换可能有时间差。

## 第三方解析受阻

仓库默认配置与原脚本 v0.0.8 声明的服务地址一致。按[仓库协议说明](../docs/quality-resolver.md)对默认服务做了两轮匿名检查，分别使用空账号对象和不含登录凭据的游客字段。请求只使用公开测试内容的标识，未提交个人账号、Cookie、CSRF 值或浏览器会话。

| 检查 | 两轮结果 |
| --- | --- |
| 账号初始化 | HTTP 200，业务码 2，提示更新或重新安装脚本 |
| 普通投稿、番剧的简化播放请求 | HTTP 200，业务码 2，返回 `invalid`，无可播放数据 |

这些请求未使用登录状态或完整的浏览器签名请求，无法据此断定服务端强制要求 Cookie，也不能断定服务已失效。仓库客户端会通过明文 HTTP 提交完整登录 Cookie。本次没有复用这种传输方式。第三方最高档补充、缺失档位按需获取、试看转整集及无播放片段时的整集替换均未接入。

## 可重复运行的本地回归

[verify.cjs](./verify.cjs) 只使用本地模拟菜单，断言首次不干预、刷新恢复、4K → 1080P → 4K、切换失败不覆盖偏好、跳过登录与会员项、菜单整体替换及恢复“自动”。这些场景在 Chrome 和 Edge 均通过。4K 场景验证选档逻辑，未播放真实 4K 视频。

在已安装 Chrome 和 Edge 的 Windows 环境中，从仓库根目录运行下列 PowerShell 命令。依赖装到临时目录，仅测试需要。

```powershell
$dir = Join-Path $env:TEMP 'pili-quality-check'
npm.cmd install --prefix $dir --ignore-scripts --no-audit --no-fund playwright-core@1.66.1
$env:NODE_PATH = Join-Path $dir 'node_modules'
node --check userscript/bili-quality.user.js
$env:CHANNEL = 'chrome'
node --test userscript/verify.cjs
$env:CHANNEL = 'msedge'
node --test userscript/verify.cjs
```

尚未实测真实会员账号、电影、快速连续切分 P 或切集、全屏和字幕等组合场景，也未验证 Tampermonkey 扩展本身的安装流程。
