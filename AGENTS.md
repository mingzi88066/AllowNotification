# 自动允许通知 — 给后来会话的说明

## 这是什么
一个 roothide/rootless 插件，自动按掉首次运行时的系统权限弹窗：
通知（允许）、定位（使用 App 时允许）、照片（允许完全访问）、相机/麦克风等（好/允许）、
App 跟踪（要求 App 不跟踪）。

## 注入范围（重要）
`Package/AllowNotification.plist`：
```xml
<key>Filter</key><dict>
  <key>Bundles</key><array><string>com.apple.springboard</string></array>
  <key>Classes</key><array><string>UIApplication</string></array>
</dict>
```
- SpringBoard：通知、定位、照片、相机等 TCC 弹窗都在这里弹，缺它三项都不工作。
- `Classes: UIApplication`：App 跟踪弹窗由 App 自己的进程请求，必须注入 App 才能拦截
  `ATTrackingManager`。这个键 ElleKit 支持；**不要删掉 Filter**（删了 ElleKit 就不注入任何进程），
  也不要改成只有 `Bundles`。

## 怎么构建
- 这是 workspace（外部构建），`apelin-project.json` 里 `external.script` 指向 `apelin/build.sh`。
- 用 `apelin_project_build` 构建（`configuration: release` 出发布包）；包只在 Apelin 的构建目录里，
  不要在项目里放 `.deb`。
- 脚本读 `$APELIN_BOOTSTRAP`、`$APELIN_PREFIX`、`$APELIN_PACKAGE_DIR` 等变量，路径一律这些变量
  或相对路径，不写死 jbroot。
- 编 arm64e（roothide）或 arm64 + arm64e（rootless），`ldid -S` 签名，`dpkg-deb` 只在脚本里出现。

## 代码结构
- `Sources/Tweak.m`：全部逻辑。
  - `ResolveHook()` 用 `dlsym` 拿 `MSHookMessageEx`（不链接 substrate），`InstallHook()` / `InstallClassMethodHook()` 挂点。
  - 通知：`UNSAuthorizationAlertController` 系列记录待处理的 App，弹窗出现时按“允许”。
  - 权限弹窗：`UIAlertController -viewDidAppear:`，按标题区分：
    - `使用无线数据` / `Wireless Data` → 第一个按钮（无线局域网与蜂窝网络）
    - 其它（位置、照片、相机、本地网络…，`TitleNamesPermission()`）→ 三按钮取中间
      （使用App时允许 / 允许完全访问），两按钮取默认（好 / 允许）
  - 跟踪：App 内钩 `+[ATTrackingManager requestTrackingAuthorizationWithCompletionHandler:]`，
    直接回调 2（denied），弹窗不出现。
- `Sources/ApelinBootstrap.h`：roothide/rootless 的引导根解析，别写死路径。
- `TestApp/`：临时测试 App（自签名，`TestApp/ENABLE` 存在时 `build.sh` 只打它）。

## 在设备上验证的方法
1. `apelin_package_install` 装插件，`apelin_package_confirm_loaded`（`respring: true`）确认加载。
2. 用真实 App 触发弹窗；`apelin_log_read` 过滤子系统 `com.mingzi88066.allownotification`，
   能看到 `permission prompt “…”: pressing 允许完全访问`、`notification alert for …: pressing 允许`、
   `tracking request in <App>: answering 要求 App 不跟踪`。
3. `apelin_log_read` 只听得见调用期间产生的日志：先启动 App，然后马上监听，或者多听几次。

## 已知坑
- 自签名 App 上 `getNotificationSettings` 一直是 0（未决定）：系统不给自签名 App 写通知授权记录，
  不是插件没生效（日志里能看到按下“允许”、`_queue_sendResponse:` 收到 1）。
- 测试 App 在 `/Applications` 下需要 `platform-application` 权限才能被 SpringBoard 正常切到前台。
- TCC 授权记录按可执行文件路径复用：换 `<App>.app` 目录名才能得到全新弹窗。
- 弹窗标题/按钮按中英文关键词匹配；系统语言换成别的语言时，`TitleNamesPermission()` 需要补关键词。
