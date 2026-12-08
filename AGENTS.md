# 自动允许通知 — 给后来会话的说明

## 这是什么
一个 roothide/rootless 的 SpringBoard 插件，自动按掉首次运行时的系统权限弹窗：
通知（允许）、定位（使用 App 时允许）、其它 TCC（相机/麦克风/照片等，好）、
App 跟踪（要求 App 不跟踪）。

## 怎么构建
- 这是 workspace（外部构建），`apelin-project.json` 里 `external.script` 指向 `apelin/build.sh`。
- 用 `apelin_project_build` 构建（`configuration: release` 出发布包）；包只在 Apelin 的构建目录里，
  不要在项目里放 `.deb`。
- 脚本读 `$APELIN_BOOTSTRAP`、`$APELIN_PREFIX`、`$APELIN_PACKAGE_DIR` 等变量，路径一律这些变量
  或相对路径，不写死 jbroot。

## 代码结构
- `Sources/Tweak.m`：全部逻辑。`ResolveHook()` 用 `dlsym` 拿 `MSHookMessageEx`（不链接 substrate），
  `InstallHook()` 各处挂点。
- `Sources/ApelinBootstrap.h`：roothide/rootless 的引导根解析，别写死路径。
- `Package/AllowNotification.plist`：注入过滤，只含 `com.apple.springboard`（不要改成全进程，
  也不要把 `Filter` 删掉，那样 ElleKit 不注入）。
- `TestApp/`：临时测试 App（自签名，`TestApp/ENABLE` 存在时 `build.sh` 只打它），
  它一次请求通知/定位/跟踪/相机，把状态打日志。验证完可以删掉 `TestApp/ENABLE`，
  正式包不受影响。

## 在设备上验证的方法
1. `apelin_package_install` 装插件，`apelin_package_confirm_loaded`（`respring: true`）确认加载。
2. `icli app launch <测试 App 包 id>` 启动测试 App。
3. `apelin_log_read` 过滤子系统 `com.mingzi88066.allownotification`：能看到
   `notification prompt …` / `pressing 允许` / `location prompt …` / `tracking prompt …`。
4. 注意：`apelin_log_read` 只听得见调用期间产生的日志；弹窗是启动瞬间触发的，通常要多听几次，
   或让测试 App 每 5 秒重试一次（它已经这么做）。

## 已知坑
- SpringBoard 的授权状态由 `usernotificationsd` 写；自签名 App 上 `getNotificationSettings`
  一直是 0（未决定），这不是插件没生效 —— 日志里能看到按下“允许”的动作、
  且 `_queue_sendResponse:` 收到 1。
- 测试 App 在 `/Applications` 下需要 `platform-application` 权限才能被 SpringBoard 正常切到前台
  （`TestApp/entitlements.plist`）。
- TCC 授权记录按可执行文件路径复用：换 `<App>.app` 目录名才能得到全新弹窗。
