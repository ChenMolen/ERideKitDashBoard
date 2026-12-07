<div align="center">

![ERideDash Hero Banner](docs/assets/hero-banner.png)

# ERideDash（ERideKitDashBoard）

**把你的 iPhone 变成跨品牌电动车数字仪表与无线投屏中枢**

[![Platform](https://img.shields.io/badge/iOS-16.0%2B-0EA5E9?style=flat-square&logo=apple)](https://github.com/lj73939511-blip/ERideKitDashBoard/releases)
[![Swift](https://img.shields.io/badge/Swift-5.9-F97316?style=flat-square&logo=swift)](Packages/ERideKit/Package.swift)
[![Release](https://img.shields.io/badge/IPA-Releases-10B981?style=flat-square&logo=github)](https://github.com/lj73939511-blip/ERideKitDashBoard/releases/latest)
[![License](https://img.shields.io/badge/License-GPL--3.0--or--later-A855F7?style=flat-square)](LICENSE)

[核心亮点](#-核心亮点) · [支持的产品清单](#-支持的产品与硬件清单) · [下载与安装](#-下载与安装) · [安全与隐私](#-安全与隐私承诺) · [开发架构](#-开发架构) · [开源协议](#-致谢与开源协议)

</div>

---

## 什么是 ERideDash？

骑电动车或改装电摩时，你可能遇到过这些困扰：

- 原厂仪表样式单一，装了**凌博 / 远驱控制器**或**极空 / 蚂蚁 / 达锂保护板**后，真速、实时功率、电芯电压往往要来回切好几个不同的 App 才能看全；
- 手机支架看导航和看车况顾此失彼，突然下雨前没有任何提醒；
- 想记录每次通勤或跑山轨迹、能耗和压弯倾角，却总忘记点「开始」和「结束」。

**ERideDash** 是一款面向 iOS 的独立开源电动车数字仪表与投屏应用。它把**车机、外接大屏、电机控制器、智能电池保护板**统一融合进一个干净流畅的原生界面里——既可以直接把 iPhone 当高清主仪表使用，也可以无线投屏到九号、极核原车大屏或任意浏览器副屏。

---

## ✨ 核心亮点

### 1. 4 维积木式自由装车，打破品牌生态限制

![4 维积木式自由装车](docs/assets/modular-4d-hub.png)

不管你是**原厂整车党**、**硬核改装玩家**，还是**零外设骑行用户**，都可以像搭积木一样自由配置「车库」里的每一台车：

- **跨品牌自由混搭**：例如「九号车身 + 凌博控制器 + 极空 BMS + 九号大屏投屏」，或「任意车型 + 远驱控制器 + 旧手机浏览器副屏」，互不冲突、同时工作。
- **多源数据自动择优**：当车机、控制器、保护板和手机 GPS 同时提供速度或电量时，ERideDash 会按你设定的优先级自动选用最可信的数据源，并可在车库里直观查看每一项数据的实时来源。
- **动态续航估算**：结合电池标称参数与历史实测能耗（Wh/km），自动学习并动态修正剩余续航，比纯看电压更准。
- **零外设也能即装即用**：内置「纯手机模式」，不连任何蓝牙硬件，仅靠 iPhone 的 GPS 与陀螺仪即可实时测速、记录海拔、加速度 G 值与压弯倾角。

---

### 2. 11 套原生矢量仪表主题 + 多端无线投屏

![11 套原生矢量仪表主题实机渲染](docs/assets/themes-gallery.png)

所有仪表画面均由原生矢量引擎实时绘制，无贴图发虚，清晰适配 iPhone 横竖屏、iPad 以及不同分辨率的车机大屏：

- **全场景 11 套主题**：包含**超跑座舱**、**战机导航**、**极光机甲**、**运动霓虹**、**极简高亮（烈日白底强光可读）**、**纯净大字**，以及**动能竞速**、**锋线竞速**、**超维引擎**、**竞速机车**、**赛道遥测**，随手一键切换。
- **原车大屏无线投屏**：支持直接无线投屏到**九号（5 寸 / 4.3 寸 / 7 寸）**与**极核 PXC** 仪表屏，手机放兜里也能在车把大屏看实时电控、胎压与转向导航。
- **任意屏幕秒变副屏（OpenCast）**：开启后，家里闲置的旧手机、平板、安卓车机只需打开局域网浏览器，就能立刻变成低延迟的高清仪表副屏。

---

### 3. 无感自动骑行归档、避雨导航与多维复盘

![无感自动骑行归档与导航避雨](docs/assets/riding-analytics.png)

- **上电自动开跑，下电自动归档**：智能识别解锁上电与驻车断电状态，自动防止停车等红灯、推车挪车等误触发；骑完无需手动操作，行程自动保存。
- **五维骑行复盘报告**：每趟行程自动汇总里程、极速、均速、峰值功率、综合能耗与最大压弯倾角，并支持速度、功率、倾角、海拔等多维曲线回看。
- **骑行导航直投仪表**：内置高德电动车 / 自行车路线规划，路口转向箭头、下一道路名与剩余距离直接嵌入仪表画面（可选配置高德 Web 服务 Key）。
- **实时降雨预警**：骑行中自动关注沿途天气变化，即将降雨前在仪表顶部弹出避雨提醒，提前找地方避雨或穿雨衣。
- **快捷指令联动**：支持 iOS 快捷指令（App Intents），可配合蓝牙连接或自动化场景一键拉起仪表。

---

## 🛵 支持的产品与硬件清单

ERideDash 内置 **11 个独立硬件适配器**，覆盖 4 大硬件品类（均支持按需单独启用或自由组合）：

| 硬件维度 | 支持品牌 / 产品 | 可获取数据与核心能力 |
| :--- | :--- | :--- |
| **车机遥测** | **九号（Ninebot / Segway）** | 车身解锁状态、原厂电池与续航、胎压监测（TPMS）、上电自动唤醒仪表与投屏 |
| | **小米滑板车 / M365 及兼容车机** | 免配对直连只读车速、电量、温度与里程 |
| | **OpenCAN 通用总线桥接** | 兼容常见蓝牙/串口 CAN 适配器（SLCAN / GVRET），适合 DIY 车型扩展 |
| **外接投屏** | **九号仪表大屏** | 支持主流 5 寸、4.3 寸、7 寸九号车载大屏无线实时投屏 |
| | **极核（ZEEHO）PXC 大屏** | 自动发现并向极核 PXC 车机仪表无线投屏 |
| | **OpenCast 通用网页副屏** | 局域网网页实时推流，旧手机 / 平板 / 电脑 / 安卓车机浏览器即开即用 |
| **电机控制器** | **凌博（Lingbo）FOC 控制器** | 实时真速、母线电压/电流、相线电流、实时功率、控制器与电机温度、挡位 |
| | **远驱（FarDriver）控制器** | 实时电控遥测，支持轮径与极对数参数同步校准真速 |
| **智能保护板** | **极空（JK）智能 BMS** | 真实剩余电量（SOC）、总电压、实时电流、温度与电芯状态监测 |
| | **蚂蚁（ANT）智能 BMS** | 真实剩余电量（SOC）、总压电流与单体电芯状态监测 |
| | **达锂（Daly）智能 BMS** | 真实剩余电量（SOC）、总压电流与单体电芯状态监测 |
| **零外设模式** | **纯手机模式（iPhone / iPad）** | 无需任何蓝牙外设，使用 GPS 测速、海拔、航向与手机惯导倾角 / G 值 |

> 💡 **想要适配更多品牌或车型？** 本项目欢迎硬件协议兼容 PR，详见下方 [参与贡献与插件开发](#参与贡献与插件开发)。

---

## 📦 下载与安装

### 方式一：直接下载 IPA 安装（推荐）

前往 **[GitHub Releases](https://github.com/lj73939511-blip/ERideKitDashBoard/releases/latest)** 下载最新版本的未签名安装包 `ERideDash-v1.0.0-unsigned.ipa`（要求 **iOS 16.0 及以上**）：

- **巨魔商店（TrollStore）用户**：直接导入 `.ipa` 即可永久安装使用。
- **普通未越狱 iPhone 用户**：可使用 **AltStore**、**SideStore**、**Sideloadly** 或 **爱思助手** 等工具，通过自己的普通 Apple ID 免费自签名安装到手机。

> **为什么提供未签名 IPA？**
> 本项目为完全开源的个人/社区项目，不在仓库或安装包中内置个人证书。未签名 IPA 可由任何用户使用自己的签名工具安全安装，也方便核验构建产物与源码一致。

### 方式二：使用 Xcode 从源码编译到 iPhone

如果你有 Mac 和 Xcode（支持个人免费 Apple ID，无需付费开发者账号）：

```bash
# 1. 克隆仓库
git clone https://github.com/lj73939511-blip/ERideKitDashBoard.git
cd ERideKitDashBoard

# 2. 创建本地签名配置文件（已加入 .gitignore，不会提交个人 Team ID）
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

打开 `Config/Local.xcconfig`，取消注释并填入你的 Apple Team ID 与自定义 Bundle ID：

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.eridedash
```

然后用 Xcode 打开工程并连接 iPhone 点击运行即可：

```bash
open ERideKitDashBoard.xcodeproj
```

---

## 🔒 安全与隐私承诺

电动车涉及骑行安全，ERideDash 从设计之初就坚持克制、透明的安全原则：

- **默认只读，不篡改车辆参数**：控制器（凌博、远驱）、保护板（极空、蚂蚁、达锂）、车机日常遥测均严格工作在只读模式，不会在后台向车辆发送任何修改限速、调参或锁车指令。
- **不盲连陌生车辆**：未在 App 内手动绑定设备时，绝不会自动乱连路边其他车友的蓝牙控制器或保护板。
- **本地加密保存凭证**：配对密钥、导航 Key 等敏感信息仅存储在 iOS 系统钥匙串（Keychain），绝不上传任何第三方服务器；导出调试日志时自动对密钥与敏感字段脱敏。
- **局域网预览默认关闭**：本地网页预览功能默认关闭，开启后每次启动都会生成一次性随机访问令牌（Token）保护控制接口。

---

## 🏗️ 开发架构

ERideDash 采用**纯原生微内核 + 隔离插件**架构，宿主壳极薄，核心逻辑与所有硬件协议均沉淀在本地 Swift Package（`Packages/ERideKit`）中，便于在 macOS 上脱离真机进行全量自动化单元测试。

```mermaid
flowchart TB
    App["App 宿主壳 (SwiftUI 5-Tab UI / ViewModels / 平台服务)"]
    subgraph Kernel["微内核层 (零厂商标识)"]
        Core["ERideCore (遥测汇聚 / 字段仲裁 / 续航 / 自动骑行 / 存储)"]
        Render["ERideRendering (11 套矢量主题 / 帧率门控)"]
        Nav["ERideNavigation (高德骑行导航 / 天气预警)"]
        Preview["ERidePreviewServer (本地 HTTP 预览控制台)"]
        Radio["ERideRadio (唯一 BLE 调度中心 / 租约隔离)"]
        Domain["ERideDomain (纯 Foundation 契约 / 4D 端口 / CommandGuard)"]
    end
    subgraph Plugins["硬件插件层 (11 个独立 Plugin* 模块，禁止互相依赖)"]
        PV["车机: Ninebot / M365 / OpenCAN"]
        PD["投屏: Ninebot / Zeeho / OpenCast"]
        PC["电控: Lingbo / FarDriver"]
        PB["BMS: JK / ANT / Daly"]
    end

    App --> Core & Render & Nav & Preview & Radio
    App -.->|PluginRegistry 统一装配| Plugins
    Core & Render & Nav & Preview & Radio --> Domain
    Plugins --> Domain
```

### 目录结构

```text
ERideKitDashBoard/
├── App/                                 # 极薄 iOS SwiftUI 宿主壳（仪表 / 车库 / 行程 / 导航 / 设置）
│   ├── Composition/                     # AppContainer、PluginRegistry（插件统一装配）
│   ├── Platform/                        # 后台保活、定位惯导、通知服务
│   ├── ViewModels/                      # 状态驱动层
│   └── UI/                              # 5-Tab 页面、积木装车、数据瀑布图、行程复盘
├── Packages/ERideKit/                   # 本地 SwiftPM 微内核与插件层（iOS 16+ / macOS 13+）
│   ├── Package.swift                    # 18 个 library product + 17 个独立测试 target
│   ├── Sources/
│   │   ├── CKCP/                        # skywind3000/kcp (MIT，独立 C 模块封装)
│   │   ├── ERideDomain/                 # 纯 Foundation 领域契约、端口与写指令守卫
│   │   ├── ERideRadio/                  # 唯一 CBCentralManager 调度与租约管理
│   │   ├── ERideCore/                   # TelemetryHub、FieldArbiter、BatteryResolver、AutoRide
│   │   ├── ERideRendering/              # CoreGraphics 矢量渲染引擎与 11 套主题
│   │   ├── ERideNavigation/             # 高德骑行导航与天气预警
│   │   ├── ERidePreviewServer/          # Token 鉴权本地 MJPEG 预览服务
│   │   └── Plugin*/                     # 11 个独立硬件适配器模块
│   └── Tests/                           # 17 个离线测试套件（含万次模糊测试）
├── Config/                              # Base.xcconfig 与 Local.xcconfig.example 签名模板
├── Tools/                               # arch_guard.py（7 条静态红线）与 generate_project.py
├── Tests/ERideKitE2ETests/              # 端到端集成测试框架
└── docs/                                # 插件开发指南、MR 规范与产品素材
```

### 命令行检查、测试与构建

```bash
# 1. 静态架构红线与 Xcode 工程同步检查
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check

# 2. 运行 SwiftPM 全量 17 个单元测试套件（macOS 原生执行）
swift test --package-path Packages/ERideKit

# 3. iOS App Debug / Release 双配置编译校验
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

### 参与贡献与插件开发

本仓库欢迎**新硬件协议适配**与**既有插件的兼容修复 PR**。贡献者及 AI Coding Agent 在动手修改代码前，请先依次阅读以下文档：

1. [AGENTS.md](AGENTS.md) — 架构边界、洁净室规范与提交前必检清单
2. [CONTRIBUTING.md](CONTRIBUTING.md) — 协作流程与受理范围
3. [docs/PLUGIN_DEVELOPMENT_GUIDE.md](docs/PLUGIN_DEVELOPMENT_GUIDE.md) — 如何从零开发一个新的硬件插件
4. [docs/MR_STANDARDS.md](docs/MR_STANDARDS.md) 与 [docs/MR_TEMPLATE.md](docs/MR_TEMPLATE.md) — PR 评审标准与模板

新硬件插件请先提交 **Draft PR** 进行方案预审，已有插件的协议修复可直接提交 PR。

---

## 📄 致谢与开源协议

### 上游致谢（Credits）

- **[xmz28/CarWithin](https://github.com/xmz28/CarWithin)** & **[xmz28/ninebot_pro](https://github.com/xmz28/ninebot_pro)** — `PluginDisplayNinebot` 中部分流媒体封包与编码协议实现基于其 `GPL-3.0-or-later` 上游工程改写。
- **[skywind3000/kcp](https://github.com/skywind3000/kcp)** — 高可靠低延迟 ARQ 协议库（MIT License，独立封装于 `Packages/ERideKit/Sources/CKCP/`）。
- **OpenNinebot / NinebotKey 社区** — 九号蓝牙通信协议公开参考资料。

### 开源协议（License）

本项目整体采用 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 协议开源，完整条款请查看 [LICENSE](LICENSE)。
