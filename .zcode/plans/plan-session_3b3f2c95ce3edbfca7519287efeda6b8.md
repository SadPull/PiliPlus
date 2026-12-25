# 多账号管理系统实施计划

## 现状基础（探索结论）
项目已有多账号存储（Hive box 'account'，按 mid 存 LoginAccount）+ 按"用途槽位"绑定（AccountType 4 类：main/heartbeat/recommend/video）+ `Accounts.set/deleteAll` 等 API + 4 种登录方式。缺的是：独立管理页（现切换弹窗只显示 mid 数字）、逐账号信息/有效性展示、删除入口散落、解锁功能固定用主账号。

## 实施内容

### 1. 新建账号管理页 `lib/pages/account_manager/`（controller.dart + view.dart）
- 路由 `/accountManagerPage`，注册到 `lib/router/app_pages.dart`。
- **账号卡片列表**（RxList + Obx）：每个已登录账号一张卡——头像（`NetworkImgLayer`）+ 昵称 + VIP 标（`Assets.vipIcon`）+ 等级图标（`BiliUtils.levelPicture`）+ 当前角色徽章（主账号/记录观看/推荐/视频取流，未分配显示"未分配"）+ Cookie 状态标记（绿=有效/红=失效/灰=未检测）。
- **逐账号信息获取**：新文件 `lib/utils/accounts/account_info.dart`——`userInfoFor(account)` 用 `Request().get(Api.userInfo, extra: {'account': account})` 按账号绑定请求，结果按 mid 缓存到 `GStorage.userInfo` box（key `u_$mid`，UserInfoData 已有 Hive 适配器）；`checkValid(account)` 调 nav 判 `isLogin`。
- **卡片操作**：
  - 设为主账号 → `Accounts.set(AccountType.main, account)`；
  - 编辑角色 → 弹窗 4 个槽位复选（含"匿名"选项），逐槽位调 `Accounts.set(type, account 或 AnonymousAccount())`；
  - 删除 → 确认框后先 `LoginHttp.logout(account)`（保留现有服务端注销行为）再 `Accounts.deleteAll`；
  - 卡片点击 → 展开显示 mid/等级/硬币等详情 + 操作按钮。
- **页面功能**：底部"添加账号"按钮跳 `/loginPage`（返回后刷新列表）、下拉刷新、手动"检测全部有效性"按钮。
- 主账号切换/删除的副作用（`AccountService.isLogin/face` 刷新、`MineController.anonymity`）由 `Accounts.set/deleteAll` 内部已有逻辑承担，页面只需在操作后 reload 自身列表。

### 2. 解锁账号可选
- `storage_key.dart` 加 `qualityUnlockMid`（String，'' = 跟随主账号）+ `storage_pref.dart` 加 Pref getter/setter。
- `quality_resolver.dart`：`_loginAccount` 改为按 `Pref.qualityUnlockMid` 从 `Accounts.account` 取指定账号（取不到回落主账号）；`canUse` 同步判定；`buildUi` 的用户信息（vip/level/money）改用 `account_info.dart` 的按账号缓存（不再读主账号的 `userInfoCache`）。
- `video_settings.dart`：新增「解锁使用账号」NormalModel，弹窗列出已登录账号（显示昵称）+ "跟随主账号"选项。

### 3. 替换旧入口
- `mine/view.dart` 顶栏切换按钮 → `Get.toNamed('/accountManagerPage')`。
- `setting/view.dart`：「切换账号」改为「账号管理」跳页；「退出登录」ListTile 删除（管理页已覆盖）；`_logoutDialog`/`_removeAccounts` 等相关代码移除。
- `login/controller.dart`：删除 `switchAccountDialog`（约150行）；`setAccount` 中"main 已登录时弹分配弹窗"改为 Toast 提示 + 跳转账号管理页分配角色。

### 4. 验证与发布
- `flutter analyze` 零 error；推 main 触发 CI 编译 + 发布新 APK（版本号自增）。
- 真机验证点：双账号登录 → 管理页两张卡片信息正确 → 切主账号全局刷新 → 角色分配生效（无痕模式联动）→ 删除账号走服务端注销 → 解锁选非主账号后解析请求携带该账号 Cookie → 旧入口全部跳新页。

## 风险与注意
- `switchAccountDialog` 删除后 `login/controller.dart` 引用需清理干净（analyze 把关）。
- 角色编辑弹窗操作顺序：先取消旧账号槽位再设新账号，复用 `Accounts.set` 的原子性，避免槽位悬空。
- 按账号发请求必须带 `extra: {'account': account}`，否则拦截器会默认注入主账号 Cookie，导致所有人检测结果显示主账号状态。
- 逐账号 nav 请求做串行/限速，避免多账号同时请求触发风控。