<div align="center">

![ERideDash Hero Banner](docs/assets/hero-banner.png)

# ERideDash（ERideKitDashBoard）

**把你的 iPhone 变成跨品牌电摩硬件遥测、低延迟无线投屏与骑行复盘中枢**

[![Platform](https://img.shields.io/badge/iOS-16.0%2B-0EA5E9?style=flat-square&logo=apple)](https://github.com/lj73939511-blip/ERideKitDashBoard/releases)
[![Swift](https://img.shields.io/badge/Swift-5.9-F97316?style=flat-square&logo=swift)](Packages/ERideKit/Package.swift)
[![Release](https://img.shields.io/badge/IPA-Latest%20Release-10B981?style=flat-square&logo=github)](https://github.com/lj73939511-blip/ERideKitDashBoard/releases/latest)
[![License](https://img.shields.io/badge/License-GPL--3.0--or--later-A855F7?style=flat-square)](LICENSE)

[核心特性](#核心特性) · [硬件支持与实测边界](#硬件支持与实测边界) · [AI 定制适配](#用-ai-定制适配你的硬件) · [下载与安装](#下载与安装) · [安全与隐私](#安全与隐私原则) · [开发架构](#开发架构与校验) · [路线图](#路线图) · [致谢与协议](#致谢与开源协议)

</div>

> [!IMPORTANT]
> **可用性边界说明**：作者目前**仅对「九号车机 + 凌博控制器（+ 九号原车大屏投屏）」组合的实际可用性负责**。其余车机、电控与智能 BMS 插件均基于低耦合微内核架构解耦实现，属于实验性适配，欢迎社区实车验证、Fork 改造与提交 PR。

---

## 为什么做 ERideDash？

骑行或折腾电摩外设时，经常会遇到这些实际痛点：

- **表显虚标与数据割裂**：装了第三方电机控制器（如凌博、远驱）或智能保护板（如极空、蚂蚁、达锂）后，真实车速、母线功率、电芯电压往往分散在好几个不同的 App 里，原厂仪表表显也常常偏高或延迟；
- **骑行记录繁琐、复盘粗糙**：通勤或跑山总忘记手动点「开始」和「结束」，也缺少能把 GPS 轨迹与车速、功率、电压、电量、电耗五维曲线同屏联动复盘的工具；
- **品牌生态封闭、二次开发难**：车机、电控、BMS、投屏各自为政，缺乏一套低耦合、默认只读安全、同时对人类开发者和 AI Coding Agent 都友好的开源工程框架。

**ERideDash** 是一款面向 iOS 16+ 的纯原生 Swift 开源项目，致力于把**车机通信、低延迟大屏投屏、电机控制器遥测、智能 BMS 与无感骑行复盘**融合在一个结构清晰、克制易用的应用里。

---

## 核心特性

### 1. 四维自由搭配与多源仲裁

![四维积木式自由装车与多源仲裁](docs/assets/modular-4d-hub.png)

在「车库」中，每一台车都可以像搭积木一样独立选配 4 个完全解耦的硬件槽位：

- **四维自由组合**：车机遥测、外接投屏、电机控制器、智能 BMS 各自独立运行、互不冲突，支持多车配置与一键切换。
- **逐字段多源仲裁（`FieldArbiter`）**：车速、功率、电量百分比、母线电压按独立优先级自动择优；当主数据源（如电控）临时断开时，毫秒级自动顺延至备用源（原厂车机 / BMS / 手机传感器）兜底，支持在车库中自定义数据路由。
- **零外设也能直接用**：内置「纯手机模式」，不连任何蓝牙外设即可依靠 iPhone GPS 与惯导传感器实时测速、记录轨迹与倾角。

---

### 2. 控制器直出 + GPS 转速一次校准，车速准确

![控制器直出与 GPS 转速等效周长校准](docs/assets/speed-calibration.png)

- **控制器直出遥测**：直连电机控制器读取原始转速、母线电压/电流、实时功率与控温/电机温度，数据及时且不依赖原厂表显。
- **唯一等效滚动周长 $C_{\text{eff}}$**：将胎压变化、轮径差异与控制器极对数统一收敛为一个线性系数：
  $$v = \text{rpm} \times C_{\text{eff}} \times \frac{60}{1000}$$
- **双校准模式，一次就好**：
  - **GPS 多普勒稳态拟合（推荐）**：在开阔路面骑行 300m+（支持锁屏后台采集），自动剔除急加减速与 GPS 漂移噪点，稳态拟合收敛真速；
  - **100m 直线滚动标定**：无 GPS 信号环境下，用已知直线距离积分电机总转数物理反推等效周长。
- **可追溯、可复核**：每台车独立保存校准系数，支持一键恢复上次值，并可导出含原始采样与剔除原因的对账 CSV。

---

### 3. 无感连接自动唤起 + 约 25ms 低延迟无线投屏

- **无感连接与自动唤起**：识别车机上电与蓝牙握手状态，结合 iOS 快捷指令（App Intents）实现上电自动拉起，减少每次上车的手动操作。
- **约 25ms 级低延迟无线投屏**：面向九号原车大屏（5 寸 / 4.3 寸 / 7 寸）优化流媒体封包与编码链路，手机放兜里也能在原车屏幕实时查看电控车速、功率与胎压。
- **OpenCast 局域网通用副屏**：开启后，家里闲置的旧手机、平板或安卓车机只需打开浏览器即可秒变高清副屏。

---

### 4. 五态无感自动骑行记录与五维精准复盘

![五态无感自动骑行与五维曲线复盘](docs/assets/ride-replay.png)

- **全自动零遗漏**：内置「待命防误触 → 上电预备 → 自动开跑 → 红灯防断 → 熄火宽限归档」五态状态机，原地推车挪车不误触、等红灯短暂停车不断链，下电后自动校验并归档，过短碎片静默丢弃。
- **轨迹与五维曲线全联动**：支持速度着色 GPS 轨迹（国内道路纠偏 / 卫星图切换），拖动底部时间轴滑块即可同步联动地图定位与 **车速 / 功率与动能回收 / 母线电压 / 电量 / 电耗（Wh/km）** 五条 1Hz 逐秒曲线。
- **动态电耗自学习与开放导出**：仅采信权威电控/BMS 样本参与综合电耗（Wh/km）学习以动态修正续航；支持按车型筛选历史记录，并可一键导出逐秒明细 **CSV** 与标准轨迹 **GPX**。

---

### 5. 原生极简交互与轻量扩展能力

- **清晰扁平的 5-Tab 原生架构**：纯 SwiftUI 构建（仪表 / 车库 / 行程 / 导航 / 设置），首页顶栏状态胶囊、双主操作按钮与实时数据面板层级清晰，零学习成本。
- **内置多款矢量仪表画面与可选骑行导航**：采用 CoreGraphics 原生实时绘制（含烈日白底可读的极简高亮等样式），并可选配置高德 Web 服务 Key 启用骑行路线规划。

---

## 硬件支持与实测边界

ERideDash 内置 **11 个完全隔离的硬件插件模块**（`Plugin*`），覆盖 4 大硬件维度。下表如实标明各模块的当前验证状态：

| 硬件维度 | 品牌 / 模块 | 验证状态 | 可获取数据与核心能力 |
| :--- | :--- | :--- | :--- |
| **车机遥测** | **九号（Ninebot / Segway）** | ✅ 作者实车验证 | 车身解锁状态、原厂电池与胎压监测（TPMS）、上电自动唤醒与投屏联动 |
| | 小米滑板车 / M365 及兼容车机 | 🧪 实验性适配 | 免配对直连只读车速、电量、温度与里程 |
| | OpenCAN 通用总线桥接 | 🧪 实验性适配 | 兼容常见蓝牙/串口 CAN 适配器（SLCAN / GVRET），适合 DIY 车型扩展 |
| **外接投屏** | **九号原车仪表大屏** | ✅ 作者实车验证 | 主流 5 寸 / 4.3 寸 / 7 寸九号大屏约 25ms 低延迟无线实时投屏 |
| | 极核（ZEEHO）PXC 大屏 | 🧪 实验性适配 | 自动发现并向极核 PXC 原车仪表无线投屏 |
| | OpenCast 通用网页副屏 | ✅ 通用可用 | 局域网网页实时推流，旧手机 / 平板 / 电脑 / 安卓车机浏览器即开即用 |
| **电机控制器** | **凌博（Lingbo）FOC 控制器** | ✅ 作者实车验证 | 实时转速与真速、母线电压/电流、相线电流、实时功率、控温/电机温度、挡位 |
| | 远驱（FarDriver）控制器 | 🧪 实验性适配 | 实时电控遥测与转速采集，支持轮径与极对数校准 |
| **智能 BMS** | 极空（JK）智能 BMS | 🧪 实验性适配 | 真实剩余电量（SOC）、总电压、实时电流、温度与单体电芯状态 |
| | 蚂蚁（ANT）智能 BMS | 🧪 实验性适配 | 真实剩余电量（SOC）、总压电流与单体电芯状态 |
| | 达锂（Daly）智能 BMS | 🧪 实验性适配 | 真实剩余电量（SOC）、总压电流与单体电芯状态 |
| **零外设** | **纯手机模式（iPhone / iPad）** | ✅ 通用可用 | 无需蓝牙外设，使用 GPS 测速、海拔、航向与惯导倾角 / G 值 |

> 欢迎持有非「九号 + 凌博」搭配的车友实车测试并反馈日志或直接提交 PR！

---

## 用 AI 定制适配你的硬件

本仓库的车机、控制器、BMS、投屏四层采用**严格低耦合插件隔离**，并专门编写了面向 AI Coding Agent（Cursor、Claude Code、Codex 等）的工程规范与插件开发指南——**即使不熟悉 Swift，也可以让 AI 按规范为你适配新的控制器、BMS 或车机协议**。

### 推荐 3 步 AI 定制流程

1. **先让 AI 阅读仓库规范文档**：
   - [AGENTS.md](AGENTS.md) — 架构边界、洁净室规范、7 条静态红线与提交前必检清单
   - [docs/PLUGIN_DEVELOPMENT_GUIDE.md](docs/PLUGIN_DEVELOPMENT_GUIDE.md) — 从零开发并注册一个新 `Plugin*` 硬件模块的完整手册
   - [CONTRIBUTING.md](CONTRIBUTING.md) 与 [docs/MR_STANDARDS.md](docs/MR_STANDARDS.md) — 协作范围、PR 评审标准与模板（[docs/MR_TEMPLATE.md](docs/MR_TEMPLATE.md)）
2. **向 AI 提供你的硬件资料**：把你的控制器/BMS 协议文档、BLE 服务 UUID 或抓包示例发给 AI，指示它在 `Packages/ERideKit/Sources/Plugin<YourDevice>/` 下新建独立插件并编写离线单测。
3. **跑一遍本地自动守门脚本**：执行 `python3 Tools/arch_guard.py` 与 `swift test --package-path Packages/ERideKit`，全部通过后即可真机测试或提交 PR / Fork 自用！

---

## 下载与安装

### 方式一：直接下载 IPA 安装（推荐）

前往 **[GitHub Releases](https://github.com/lj73939511-blip/ERideKitDashBoard/releases/latest)** 下载最新版本的未签名 `.ipa` 安装包（要求 **iOS 16.0 及以上**）：

- **巨魔商店（TrollStore）用户**：直接导入 `.ipa` 即可永久安装使用。
- **普通未越狱 iPhone 用户**：可使用 **AltStore**、**SideStore**、**Sideloadly** 或 **爱思助手** 等工具，使用自己的普通 Apple ID 免费自签名安装到手机。

> **为什么提供未签名 IPA？**
> 本项目为开源个人/社区工程，不在安装包中内置个人证书。未签名 IPA 可由任何用户使用自己的签名工具安全安装，也便于核验发布产物与源码一致。

### 方式二：使用 Xcode 从源码编译到 iPhone

如果你有 Mac 和 Xcode（支持免费个人 Apple ID，无需付费开发者账号）：

```bash
# 1. 克隆仓库
git clone https://github.com/lj73939511-blip/ERideKitDashBoard.git
cd ERideKitDashBoard

# 2. 创建本地签名配置文件（已加入 .gitignore，不会提交个人 Team ID）
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

编辑 `Config/Local.xcconfig`，取消注释并填入你的 Apple Team ID 与自定义 Bundle ID：

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.eridedash
```

用 Xcode 打开工程并连接 iPhone 运行：

```bash
open ERideKitDashBoard.xcodeproj
```

---

## 安全与隐私原则

电动车涉及骑行安全，ERideDash 坚持克制、透明的设计底线：

- **默认严格只读，不篡改车辆参数**：控制器、保护板与车机日常遥测均严格工作在只读模式，不在后台发送修改限速、调参或锁车指令。
- **不盲连陌生车辆**：未在 App 内手动绑定设备时，绝不会自动连接路边其他车友的蓝牙控制器或保护板。
- **凭证仅存本地钥匙串**：配对密钥、导航 Key 等敏感信息仅保存在 iOS 系统 Keychain，不上传任何第三方服务器；导出调试日志时自动脱敏。
- **局域网服务默认关闭**：OpenCast / 预览服务默认关闭，开启后每次启动均生成一次性随机访问 Token 保护控制接口。

---

## 开发架构与校验

ERideDash 采用**纯原生微内核 + 隔离插件**架构。宿主 App 壳极薄，核心状态机与 11 个硬件协议插件全部沉淀在本地 Swift Package（`Packages/ERideKit`）中，支持在 macOS 上脱离真机运行全量自动化测试。

```mermaid
flowchart TB
    App["App 宿主壳 (SwiftUI 5-Tab UI / ViewModels / 平台服务)"]
    subgraph Kernel["微内核层 (零厂商标识)"]
        Core["ERideCore (遥测汇聚 / FieldArbiter 仲裁 / 校速 / 自动骑行 / 存储)"]
        Render["ERideRendering (CoreGraphics 矢量渲染 / 帧率门控)"]
        Nav["ERideNavigation (可选高德骑行导航)"]
        Preview["ERidePreviewServer (Token 鉴权本地预览服务)"]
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
│   └── UI/                              # 5-Tab 页面、车库选配、车速校准、行程复盘
├── Packages/ERideKit/                   # 本地 SwiftPM 微内核与插件层（iOS 16+ / macOS 13+）
│   ├── Package.swift                    # 18 个 library product + 17 个独立测试 target
│   ├── Sources/
│   │   ├── CKCP/                        # kcp (MIT，独立 C 模块封装)
│   │   ├── ERideDomain/                 # 纯 Foundation 领域契约、端口与只读守卫
│   │   ├── ERideRadio/                  # 唯一 CBCentralManager 调度与租约管理
│   │   ├── ERideCore/                   # TelemetryHub、FieldArbiter、校速拟合、AutoRide
│   │   ├── ERideRendering/              # CoreGraphics 原生矢量渲染引擎
│   │   ├── ERideNavigation/             # 可选高德骑行导航服务
│   │   ├── ERidePreviewServer/          # Token 鉴权本地 MJPEG 预览服务
│   │   └── Plugin*/                     # 11 个独立硬件适配器模块
│   └── Tests/                           # 17 个离线测试套件（含模糊测试）
├── Config/                              # Base.xcconfig 与 Local.xcconfig.example 签名模板
├── Tools/                               # arch_guard.py（7 条静态红线）与 generate_project.py
├── Tests/ERideKitE2ETests/              # 端到端集成测试框架
├── AGENTS.md                            # AI Coding Agent 与人类贡献者必读架构红线
└── docs/                                # 插件开发指南、PR/MR 规范与产品配图
```

### 本地校验与构建命令

```bash
# 1. 静态架构红线与 Xcode 工程同步检查
python3 Tools/arch_guard.py
python3 Tools/generate_project.py --check

# 2. 运行 SwiftPM 全量 17 个单元测试套件（macOS 原生执行）
swift test --package-path Packages/ERideKit

# 3. iOS Simulator Debug / Release 双配置编译校验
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

---

## 路线图

- **Android 版本开发中**：跨平台与安卓客户端正在规划与推进中；
- **社区硬件实车适配**：持续完善远驱、极核 PXC、极空 / 蚂蚁 / 达锂等插件的实车兼容性，欢迎提交实车测试反馈、Issue 或 PR（新硬件插件建议先提 **Draft PR** 预审方案）。

---

## 致谢与开源协议

### 上游致谢（Credits）

本项目站在开源社区的肩膀上构建，向以下上游项目与社区贡献者致以诚挚感谢：

- **[zyfzsi/NinebotDash](https://github.com/zyfzsi/NinebotDash)** — 本项目的主要初始来源与核心仪表盘视觉设计来源。
- **[xmz28/CarWithin](https://github.com/xmz28/CarWithin)** & **[xmz28/ninebot_pro](https://github.com/xmz28/ninebot_pro)** — `PluginDisplayNinebot` 中部分流媒体封包与编码协议实现基于其 `GPL-3.0-or-later` 上游工程改写。
- **Ninebot Debug** — 九号协议分析与调试参考。
- **[skywind3000/kcp](https://github.com/skywind3000/kcp)** — 高可靠、低延迟 ARQ 传输协议 C 核心库（MIT License，独立封装于 `Packages/ERideKit/Sources/CKCP/`）。
- **OpenNinebot / NinebotKey 社区** — 九号蓝牙通信协议公开技术文档与社区整理。

### 开源协议（License）

本项目整体采用 **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** 协议开源，完整条款请查看 [LICENSE](LICENSE)。
