# 直播飘屏表情

在「设置 → 本项目特色」中关闭「直播飘屏表情」后，后续直播弹幕会显示原文。这个开关默认开启，使用移动网络时也会加载图片。它独立于直播弹幕总开关和第三方高画质解析。聊天区、历史记录、发送面板和普通视频弹幕维持原有行为。

## 直播消息与文字回退

1. `controller_mixin/dm_stream.dart` 收到 `DANMU_MSG` 后先按原文和发送者执行屏蔽规则。单个表情取自 `info[0][13]`，图文混排取自 `info[0][15].extra.emots`。其中 `extra` 可以是 JSON 字符串或对象。
2. `live_emote_loader.dart` 优先使用消息里的图片地址。单个表情可以是官方、房间或粉丝表情。混排时按字面匹配每个标记，包括重复项。遇到缺少地址的单个表情或未知方括号标记时，按需调用一次该房间的 `LiveHttp.getLiveEmoticons`，用 `emoticon_unique` 或 `emoji` 补齐。未登录时目录可能不可用。
3. 普通文字直接送到播放器。表情弹幕从查询目录到解码共等待最多 800 毫秒。超时后整条按原文发送一次。个别图片失败时保留对应文字。晚到的结果不会再次插入弹幕。
4. 原文始终保存在 `DanmakuContentItem.text`，图片只标记要替换的 UTF-16 区间。点击、复制和举报仍使用原文及原有消息信息。

## 渲染与资源释放

图片复用聊天区的缩略图地址和磁盘缓存。每个直播流按 URL 合并请求，最多同时处理 4 张图片。只解码第一帧，最长边限制为 256 像素。按最近使用顺序保留最多 128 张、估算 16 MiB 的解码缓存，任一限制达到后淘汰旧图。

弹幕排版和描边使用相同的占位符。图片高度跟随字号，宽度按首帧比例计算。入轨后弹幕持有独立的图片句柄，缓存淘汰后仍可因字号或屏幕变化重绘。滚动、顶部和底部轨道使用原有的位置、透明度和命中测试。弹幕过期、清屏或轨道被移除时释放句柄。关闭开关或停止直播消息流时，清理排队任务和缓存，丢弃已在下载的迟到结果。

## 跟进上游

根目录保留原 Git 依赖，通过 `dependency_overrides` 指向 [本地 canvas_danmaku](../packages/canvas_danmaku)。基线为 [0f15274e](https://github.com/bggRGjQaUbCoE/canvas_danmaku/tree/0f15274e090cc980083de53321dea1dd821b67cd)，版本 0.2.6，保留 [MIT 许可](../packages/canvas_danmaku/LICENSE)。

每周同步 PiliPlus 时检查上游弹幕库是否变更。升级本地副本时对比基线，保留 `danmaku_content_item.dart` 的图片区间、`utils.dart` 的排版与绘制、`danmaku_screen.dart` 和 `danmaku_item.dart` 的图片生命周期，更新基线并重新生成锁文件。运行以下命令验证。

```sh
flutter pub get
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub --concurrency=1
flutter build apk --debug --target-platform android-arm64 --no-pub
```

真机检查时，在同一直播间对照聊天区和视频弹幕，覆盖单个动图、连续表情和图文混排。切换全屏、字号和开关，确认静态首帧随字号缩放、文字可复制、退出后旧消息不会出现在新房间。
