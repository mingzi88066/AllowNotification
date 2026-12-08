# 自动允许通知 (AllowNotification)

iOS 首次运行时弹出的系统权限弹窗，插件会替你按下“允许”那一侧 —— 不用再逐个点。

| 弹窗 | 插件按的按钮 |
| --- | --- |
| “App”想给你发送通知 | 允许 |
| 允许“App”使用你的位置？ | 使用 App 时允许 |
| “App”想访问你的照片图库 | 允许完全访问 |
| “App”想要查找并连接到本地网络上的设备 | 允许 |
| 允许“App”使用无线数据？ | 无线局域网与蜂窝网络 |
| “App”想访问你的相机 / 麦克风等 | 好 / 允许 |
| 允许“App”跟踪你在其他公司的 App 和网站上的活动吗？ | 要求 App 不跟踪 |

## 支持

- iOS 15 – 17，roothide 与 rootless 均可用（包内按架构自动区分）。
- 注入 `com.apple.springboard`，以及所有带 `UIApplication` 的 App（ATT 弹窗在 App 进程里）。
- 依赖 `mobilesubstrate`（ElleKit 亦可）。

## 原理

这些弹窗都由 SpringBoard 弹出，插件挂三个点：

1. **通知**：`UNSAuthorizationAlertController` 及其三个子类的
   `-presentAuthorizationAlertForBundleIdentifier:displayName:usageDescription:withResult:`
   是通知授权弹窗的入口。记住是哪个 App，随后弹窗出现时按“允许”。
2. **定位**：SpringBoard 的 `_SBAlertController`，三个按钮
   （允许一次 / 使用App时允许 / 不允许），按中间那个。
3. **其它 TCC（相机、麦克风、照片…）**：同样是 `_SBAlertController`，两个按钮，按默认（右侧）那个。
4. **App 跟踪**：SpringBoard 的 `PDCPrivacyAlertPresenter`
   `-_activateAlertHandleForIdentity:settings:repsonseHandler:`，直接把回答块的返回值设为 `2`
   （`ATTrackingManagerAuthorizationStatusDenied`），弹窗根本不会出现。

按钮不是“猜坐标”，而是拿到 `UIAlertController` 的动作后调用系统的
`-_dismissAnimated:triggeringAction:`，等于用户亲手点了一下，系统照常记录授权。

## 构建

本项目是外部构建的工作区，包由 `apelin/build.sh` 生成（Apelin 的 `apelin_project_build`
运行它，`dpkg-deb` 只在脚本里出现）。脚本按 `$APELIN_BOOTSTRAP` 编 arm64e（roothide）
或 arm64 + arm64e（rootless），再用 `ldid -S` 签名。

```sh
# 在 Apelin 里
apelin_project_build            # debug
apelin_project_build release    # 发布用
```

产物落在 Apelin 的构建目录，不在仓库里。

## 已知限制

- 定位只点“使用 App 时允许”，不会开启“精确位置”。
- 通知授权最终是否记录由系统 `usernotificationsd` 决定；自签名测试 App 上系统不会写入授权记录，
  真实 App 正常。
- 弹窗按钮文字做本地化匹配（位置 / 相机 / 想访问 / Would Like to Access），
  目前覆盖中文与英文系统语言。
