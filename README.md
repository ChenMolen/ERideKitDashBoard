# ERideKitDashBoard (`ERideDash`)

独立原生 iOS 模块化电动车数字仪表与投屏系统：**多品牌 4 维硬件槽位装配（车机 / 外接仪表投屏 / 电机控制器 / 电池与续航）** + **按字段优先级仲裁与实时数据来源瀑布图** + **五态防误触自动骑行与归档引擎** + **11 套固定骨架 CoreGraphics 仪表主题** + **高德骑行导航与实时下雨提醒**。

- 工程与 SwiftPM 包：`ERideKitDashBoard` / `Packages/ERideKit`
- 默认 Bundle ID：`com.eridekit.dashboard`
- iOS 桌面显示名称：`ERideDash`
- 开源协议：**GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**

---

## 给贡献者和 AI agent 的入口

先读这些文件，再改代码：

1. `AGENTS.md`
2. `CONTRIBUTING.md`
3. `docs/PLUGIN_DEVELOPMENT_GUIDE.md`
4. `docs/MR_STANDARDS.md` 与 `docs/MR_TEMPLATE.md`

当前规模以 `Packages/ERideKit/Package.swift` 为准：**18 个 library product，17 个独立测试 target，11 个 `Plugin*`**。`docs/PHASE2_ROADMAP.md` 是规划记录；已经出现在 `Package.swift` 里的插件不要按路线图重做。

贡献入口就是 Merge Request / Pull Request。新硬件插件请开 **Draft MR**，这份草稿本身就是预审；已有插件的协议修复直接开 MR。维护者：`yutonger@agent.qq.com`。

---

## 安全、隐私与架构边界

1. **编译期模块墙 + `Tools/arch_guard.py` 7 条红线**：
   - 内核层（`ERideDomain` / `ERideCore` / `ERideRadio` / `ERideRendering` / `ERideNavigation` / `ERidePreviewServer`）零具体厂商标识符；`ERideDomain` / `ERideCore` 零 `CoreBluetooth` / `UIKit` / `SwiftUI` / `CoreGraphics` 依赖。
   - 所有非测试代码禁用 `precondition(`、`fatalError(`、`try!` 与 `queue.sync`；`Plugin*` 解析器禁用 `Data` 整数下标（全部转为 `[UInt8]` 安全解析）。
2. **九号 `0x5C` 写密钥物理隔离**：
   - 运行态只读会话 `NinebotTelemetrySession` 编译期**完全不含 `0x5C` 与 `sendRawHex`**，仅在车机上报明确解锁状态 (`unlocked/ready`) 时触发自动骑行上电证据。
   - `0x5C` 配对仅隔离在短生命周期、Release 可用的 `NinebotPairingSession` 中，且强制经过 App 内二次确认与「提示就绪后短按 P 键」流程，配对完成后写入作用域隔离的 `ScopedKeychainStore` 并立即释放独占租约；支持剪贴板/备份 JSON 凭证导入导出。
   - 原始帧调试接口 `NinebotDebugProbe.sendRawHex` 严格隔离在 `#if DEBUG ... #endif` 内，Release 构建零编入。
3. **凌博只读边界与防误连**：
   - `LingboControllerDriver` 仅发送 `0x01` / `0x20` / `0x22` 只读指令；未手动绑定 UUID 时绝不盲连无名或第三方 `FFF0` 设备。
4. **本地 HTTP 预览安全**：
   - 默认关闭；启用后每次启动生成 128-bit 随机 `sessionToken` 并自动注入同源控制台 HTML，所有变更 API 仅接受带 `X-Ride-Token` 头的 `POST` 请求（`GET` 变更及无/错 Token 返回 `403 Forbidden`）。
5. **脱敏日志与容错持久化**：
   - `AppLogger` 自动对注册密码、SN、authParam、key1、token、高德 URL `key=` 及 32/64 位十六进制串脱敏。
   - `RideHistoryStore` 与 `ProfileStore` 遇到损坏文件时原子隔离为 `.corrupt.<unix_ts>`，绝不静默覆盖用户历史记录。

---

## 模块与目录结构

```text
ERideKitDashBoard/
├── Packages/ERideKit/                   # 本地 SwiftPM 微内核与插件层（iOS 16+ / macOS 13+）
│   ├── Package.swift                    # 18 个 library product + 17 个无 TEST_HOST 测试 target
│   ├── Sources/
│   │   ├── CKCP/                        # skywind3000/kcp (MIT) + module.modulemap（零 Bridging Header）
│   │   ├── ERideDomain/                 # 纯 Foundation 契约、VehicleProfile、Waterfall、4D 端口与 CommandGuard
│   │   ├── ERideRadio/                  # 平面一：唯一 CBCentralManager (BLERadioBroker)、租约表、BLELinkSession、LocalNetworkMonitor
│   │   ├── ERideCore/                   # 平面二/三：TelemetryHub、FieldArbiter、BatteryResolver、五态 AutoRide、安全存储、标定引擎
│   │   ├── ERideRendering/              # DashScreenProfile、ReactiveLayout、ThemeRegistry、DashboardFrameGate、11 套固定骨架主题
│   │   ├── ERideNavigation/             # 高德 Web 服务、天气预警、骑行导航引擎
│   │   ├── ERidePreviewServer/          # NSLock 无死锁 MJPEG + Token 鉴权 HTTP 控制台
│   │   └── Plugin*/                     # 11 个适配器；完整名单以 Package.swift 为准
│   └── Tests/                           # 17 个独立单元测试套件（含万次随机/截断模糊测试）
├── App/                                 # 极薄 5-Tab iOS SwiftUI 宿主壳（仪表 / 车库 / 行程 / 导航 / 设置）
│   ├── ERideKitDashBoardApp.swift       # AppIntent 快捷指令（ERideDash）+ SIGPIPE 防护
│   ├── Info.plist                       # CFBundleDisplayName = ERideDash，品牌中立隐私声明
│   ├── ERideKitDashBoard.entitlements
│   ├── Composition/                     # AppContainer、PluginRegistry
│   ├── Platform/                        # BackgroundKeepAlive、LocationMotionProvider、RideNotificationService
│   ├── ViewModels/                      # Session、Telemetry、Garage、Calibration、Navigation、History ViewModel
│   └── UI/                              # 5-Tab UI + 车库积木建车 + 瀑布图 + 插件配置页 + 五曲线轨迹复盘
├── Config/
│   ├── Base.xcconfig                    # 默认 PRODUCT_BUNDLE_IDENTIFIER = com.eridekit.dashboard
│   └── Local.xcconfig.example           # 本地签名覆盖模板（复制为 Local.xcconfig，已 gitignore）
├── Tools/
│   ├── generate_project.py              # 可复现 ERideKitDashBoard.xcodeproj 生成器（支持 --check）
│   └── arch_guard.py                    # 7 条静态架构与合规守卫
├── ERideKitDashBoard.xcodeproj/
└── LICENSE                              # GNU General Public License v3.0 or later
```

---

## 本地签名与 Xcode 真机编译

本仓库**绝不**在 `project.pbxproj` 中写入个人 `DEVELOPMENT_TEAM`。真机签名请使用已加入 `.gitignore` 的本地配置文件：

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
# 编辑 Config/Local.xcconfig，取消注释并填入你的 Apple Team ID（Personal Team 即可）：
# DEVELOPMENT_TEAM = YOUR_TEAM_ID
# PRODUCT_BUNDLE_IDENTIFIER = com.yourname.eridedash
```

随后打开工程运行即可：

```bash
open ERideKitDashBoard.xcodeproj
```

---

## 命令行检查、测试与构建

```bash
# 1. 静态架构红线与工程同步守卫（7 条全检）
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check

# 2. SwiftPM 全量 17 个测试套件（macOS 原生运行）
swift test --package-path Packages/ERideKit

# 3. iOS App Debug & Release 双配置零警告编译
xcodebuild build \
  -project ERideKitDashBoard.xcodeproj \
  -scheme ERideKitDashBoard \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project ERideKitDashBoard.xcodeproj \
  -scheme ERideKitDashBoard \
  -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO
```

如需增删 `App/` 下源文件，重新生成工程并检查漂移：

```bash
python3 Tools/generate_project.py && python3 Tools/generate_project.py --check
```

---

## 致谢与上游开源声明（Credits & License）

- **[xmz28/CarWithin](https://github.com/xmz28/CarWithin)** & **[xmz28/ninebot_pro](https://github.com/xmz28/ninebot_pro)** — `PluginDisplayNinebot` 中 `NinebotProtocol`、`NinebotH264Encoder`、`NinebotUDPSocket`、`NinebotKCPVideo` 的部分流媒体封包与编码协议实现基于其 `GPL-3.0-or-later` 上游工程改写。
- **[skywind3000/kcp](https://github.com/skywind3000/kcp)** — 高可靠低延迟 ARQ 协议库（MIT License，独立封装于 `Packages/ERideKit/Sources/CKCP/`）。
- **OpenNinebot / NinebotKey 社区** — 九号 BLE Enc2 加密通信协议参考。

本项目整体采用 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 开源，详见 [LICENSE](LICENSE)。
