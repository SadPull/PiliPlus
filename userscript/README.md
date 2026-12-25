# Bilibili 画质增强（油猴脚本）

[bili-quality.user.js](./bili-quality.user.js) 是可独立运行的 Tampermonkey 油猴脚本（当前版本 `v0.2.0`），不依赖 PiliPlus，也不在 B 站页面添加悬浮按钮或独立设置面板。

## 核心能力

- **第三方高画质补充**：对接与 PiliPlus 一致的解析服务（默认 `http://mxd.indevs.in`，支持 `/api/bzusta`、`/api/bzview2`、`/api/bzview3`），拦截 B 站原生 `playurl` / `ogv/player/playview` 响应，自动补充缺失的高画质视频流与高规格音轨，并仅解除实际已有视频流的画质锁。
- **番剧/影视整集与地区限制适配**：对试看（`is_preview` / `play_video_type=preview`）和地区限制（`AreaLimitPanel`）响应尝试整集替换，同时完整保留弹幕、字幕、倍速、全屏和续播进度。
- **原生画质偏好记忆**：记忆你在原生画质菜单中手动选择的档位；下个视频缺少目标档位时临时降档且不覆盖偏好，再次遇到支持目标档位的视频时自动恢复。
- **异常无感回退**：网络超时、服务器报错、当日额度上限（`code=9`）或未登录/无 `GM_cookie` 权限时自动回退原生播放，并启用接口熔断与冷却，不影响正常观看。

## 安装与授权要求

1. 在 Chrome 或 Edge 安装支持 `GM_cookie` 的 [Tampermonkey](https://www.tampermonkey.net/)（建议 5.x 正式版或测试版），并在浏览器扩展详情页开启**允许用户脚本**。
2. 打开 Tampermonkey 管理面板，新建脚本并完整粘贴 [bili-quality.user.js](./bili-quality.user.js) 的内容，按 `Ctrl+S` 保存。
3. 刷新 B 站视频页或番剧页即可自动生效。如需临时关闭第三方解析或更换解析服务器地址，可点击浏览器工具栏的 Tampermonkey 图标，在脚本扩展菜单中切换（页面内零 UI 侵入）。

## 隐私与安全说明

- 为读取 B 站 `HttpOnly` 的 `SESSDATA` 以供第三方解析服务器代为请求高画质流，脚本声明了 `@grant GM_cookie` 与 `@grant GM_xmlhttpRequest`。
- 第三方解析服务默认使用明文 HTTP，且请求体会包含当前 B 站登录 Cookie 与 `bili_jct`；请知悉该风险。
- 已是大会员的账号访问非地区限制普通视频时，不会触发第三方解析；若不希望向第三方发送 Cookie，可在 Tampermonkey 扩展菜单中关闭「第三方画质增强」，此时脚本仅保留本地原生画质记忆功能。
