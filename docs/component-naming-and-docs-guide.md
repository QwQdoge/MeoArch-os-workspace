> 📚 [MeoArch 主文档 / Master Doc](MEOARCH_MASTER.md)：全部仓库地图、操作手册、文档链接。<!-- meoarch-master -->

# MeoArch 组件命名规范与文档防膨胀架构指南

> **文档路径**：`docs/component-naming-and-docs-guide.md`
> **状态**：Active（权威规范）
> **适用范围**：MeoArch OS 全线仓库、桌面壳层组件、系统应用、技术文档及 AI 代理上下文路由
> **何时读取**：新建组件/仓库、重命名、写用户文档、整理文档结构时必读。
> **来源**：由 Google Gemini 起草，已按仓库真实包名/组件 ID 校对。

## 1. 组件命名策略与分级标准

### 1.1 核心结论：严禁为每个模块强行起专属品牌名
给所有子模块起“品牌名”是桌面系统最常见的架构反模式，后果：
- **用户认知过载**：用户只想“调音量”或“看通知”，不需要记住生造词。
- **排查与搜索割裂**：Issue、日志、代码中的命名无法与直观功能对齐。
- **AI 代理上下文污染**：代理每次读写代码都要做“品牌名 → 真实路径/ID”的映射，容易产生幻觉。

### 1.2 主流桌面操作系统对照
| 操作系统 | 专属品牌名（极少数旗舰/跨层概念） | 直观功能名（绝大多数表面与工具） | 启示 |
|---|---|---|---|
| macOS | Finder, Spotlight, Dock, Launchpad, Mission Control | Menu Bar, Control Center, Notification Center, System Settings | 只有改变交互范式的核心概念才配品牌名。 |
| ChromeOS | Shelf, Launcher | Status Area, Quick Settings, Notification Center, Files | 用 Shelf 区分 Dock/Taskbar，其余直译。 |
| Windows 11 | Copilot, Edge, Store | Start Menu, Taskbar, Quick Settings, System Tray, Settings | 壳层组件功能化命名，品牌名留给独立产品线。 |
| GNOME | GNOME Shell, Libadwaita | Top Bar, Dash, Activities Overview, Quick Settings, Settings | 设计系统有专名，面向用户的模块去品牌化。 |

### 1.3 MeoArch 三级命名决策标准
默认落入 Tier 3，只有满足硬性条件才允许升级：

| 级别 | 策略 | 触发条件（必须满足） | 命名格式 | 典型代表 |
|---|---|---|---|---|
| Tier 1 专属品牌名 | 独立产品或核心生态品牌 | 独立产品心智、跨仓库复用，或作为系统核心卖点 | PascalCase 或专名（中英文不翻译） | MeoArch, MeoUI, OmniStore, Meo AI |
| Tier 2 系统前缀名 | Meo + 功能词 | 替换了上游 KDE/Linux 原生组件，必须在包管理、样式引擎、排障中与上游严格区分 | 代码/包名 `Meo<Name>` 或 `meo-<name>`；界面文案优先用功能名 | MeoSettings, MeoStyle, MeoSymbols |
| Tier 3 直观功能名 | 纯功能描述 | 桌面壳层表面、内部弹窗、底层脚本、无独立运行意义的模块 | 用户文档用中英文功能名；仅技术 ID 使用 `org.meo.*` / `meo-*` | 顶栏 (Top Bar)、系统菜单 (System Menu)、动态取色服务 |

### 1.4 中英文术语与代码标识统一规则
- **禁止翻译的专有名词**：MeoArch、MeoUI、MeoStyle、MeoSymbols、OmniStore、Meo AI、KRunner。中文文档直接保留英文原词。
- **强制 1:1 映射的壳层术语**：桌面核心表面全站统一，禁止混用其他系统叫法（如把 Shelf 叫成“Dock”或“底部任务栏”）。
- **技术标识四分法**：
  - Plasma 挂件 / 壳层组件 ID：`org.meo.<lowercase>`（如 `org.meo.shelf`）
  - Arch 软件包 / 仓库 / CLI 脚本：`meo-<kebab-case>`（如 `meo-settings`、`meo-cli-ui.sh`）
  - QML / C++ 库与核心类：`Meo<PascalCase>`（如 `MeoPageHost`、`MeoContextMenu`）
  - 深度链接协议：`meo<app>://`（如 `meosettings://`）

## 2. MeoArch 全组件官方命名与边界总表

> 本节是组件官方名与 ID 的**唯一权威来源**，其他仓库引用即可，禁止各自重写总表。

### 2.1 设计系统与视觉引擎
| 中文官方名 | 英文官方名 | 所属仓库 | 安装包 / 组件 ID | 一句话职责 | 禁用旧名 / 易混淆叫法 |
|---|---|---|---|---|---|
| MeoUI | MeoUI | MeoUI | `meoui-qml` / QML 模块 `MeoUI` | Qt Quick / QML 的 Material 3 Expressive 控件库、设计 Token 与动效规范（含 `MeoPageHost`、`MeoContextMenu`）。 | UI 库、M3 控件、前端组件 |
| MeoStyle | MeoStyle | meo-kde | `native/application-style`（随 `meo-desktop` 安装的 Qt6 QStyle 插件） | 原生 Qt 控件样式与系统右键菜单（顶部图标快捷栏、分组连接卡片、底部独立属性组）。 | Qt 主题、Breeze 魔改、右键样式 |
| MeoSymbols | MeoSymbols | meo-kde | `meo-icons`（`MeoSymbols` / `MeoSymbolsDark`） | 系统语义图标主题（浅/深双变体）。 | 系统图标包、Meo 图标 |
| App Icon Studio | App Icon Studio | meo-kde | `meo-icon-studio` | 应用图标自适应遮罩与重绘引擎：原色/Monet/单色/AI 风格，圆形/花瓣/超椭圆/圆角矩形遮罩。 | 图标主题、图标包、Icon Pack |
| 动态取色与主题引擎 | Meo Dynamic Colors | meo-kde | `meo-dynamic-colors` / `apply-meo-mode.sh` | 壁纸/种子色取色，统一切换明暗主题与 Material 3 调色板。 | 壁纸取色脚本、深浅色脚本 |

### 2.2 桌面壳层与交互表面（meo-kde）
| 中文官方名 | 英文官方名 | 所属仓库 | 组件 ID | 一句话职责 | 禁用旧名 / 易混淆叫法 |
|---|---|---|---|---|---|
| 托架 | Shelf | meo-kde | `org.meo.shelf` | 屏幕底部托架：固定应用、运行中任务、启动器入口。 | Dock、底部任务栏、Taskbar |
| 应用启动器 | Launcher | meo-kde | `LauncherPopup.qml`（内嵌于 `org.meo.shelf`） | 统一唤起面板：Home、全部应用、KRunner 全局搜索。 | 开始菜单、Start Menu |
| 顶栏 | Top Bar | meo-kde | `org.meo.topbar`（配合 `org.meo.toptasks`、`org.kde.plasma.appmenu`） | 顶部状态与全局菜单栏。 | 状态栏、菜单栏、Panel |
| 时间与通知中心 | Time & Notification Center | meo-kde | `org.meo.timecenter` / `org.meo.time-notifications` / `org.meo.notifications` | 时钟、日历与系统通知聚合。 | 通知栏、日历弹窗 |
| 系统菜单 | System Menu | meo-kde | `org.meo.systemmenu` | 电源、锁屏与会话切换快捷菜单。 | 电源菜单、控制中心 |
| 右键菜单 | Context Menu | meo-kde / MeoUI | `MeoStyle` 原生样式 / `MeoContextMenu` | 统一桌面与应用的右键菜单结构（顶部快捷图标栏、分组卡片、底部独立属性）。 | 弹出菜单、Popup Menu |

### 2.3 独立应用与系统工程
| 中文官方名 | 英文官方名 | 所属仓库 | 安装包 / 组件 ID | 一句话职责 | 禁用旧名 / 易混淆叫法 |
|---|---|---|---|---|---|
| 系统设置 | Meo Settings（`MeoSettings`） | MeoSettings | `meo-settings`（协议 `meosettings://`） | MeoArch 系统设置中心，接管外观、桌面壳层与系统级配置，支持深度链接。 | System Settings（上游 KDE 词）、控制面板 |
| OmniStore | OmniStore | OmniStore | `omnistore-bin` | 统一软件商店与多源包管理（原生 Qt/MeoUI 前端 + Python 后端）。 | 应用商店、Discover、MeoStore |
| Meo AI | Meo AI | meo-ai | `meo-ai`（桌面 / Web / 移动端） | 跨端系统 AI 助手。 | AI 助手、小助手 |
| 登录管理器 | Meo Login Manager | meo-login-manager | `meo-plasma-login-manager` | 开机登录与会话认证界面。 | SDDM 主题；与锁屏职责不同 |
| 系统构建与安装工程 | MeoArch OS Workspace | MeoArch-os-workspace | Live ISO / 图形安装器 / 修复工具 / `scripts/lib/meo-cli-ui.sh` | Live 镜像构建、系统安装、修复，及统一命令行 CLI UI 模板。 | ISO 仓库、刷机工具 |
| 软件源与发布工程 | MeoArch Repo | meo-repo | PKGBUILD / manifest / 签名发布 | 官方 Pacman 软件源的构建、版本清单与 GPG 签名发布。 | AUR 仓库、源服务器 |

### 2.4 命名债务（后续收敛，禁止继续扩散）
1. **时间与通知中心 ID 分裂**：同时存在 `org.meo.timecenter`、`org.meo.time-notifications`、`org.meo.notifications`。对外文档统一称“时间与通知中心”；代码层应收敛到单一主入口。
2. **Launcher 与 Shelf 耦合**：`LauncherPopup.qml` 在 `org.meo.shelf` 内。文档仍把 Launcher 作为独立表面描述，但必须注明代码归属，避免代理去找不存在的 `org.meo.launcher`。
3. **App Icon Studio 命名偏重**：本质是图标遮罩引擎；界面保留功能页标题，代码与架构文档限定为“图标遮罩引擎”。

## 3. 文档清晰度与分层约定
文档难用的根源通常是同一事实被重复粘贴多份、或导航页被实现细节淹没，而不是单篇文档写得完整。核心原则只有一条：**以读者能否一次性看懂为准，不机械卡死行数和格式**。

### 3.1 三层文档参考结构
```text
L0 全局导航层
├── docs/MEOARCH_MASTER.md   ← 全局地图（拓扑、链接、总表指针）
└── AGENTS.md                ← AI 代理路由与核心约束

L1 仓库与组件概览层（各仓库内）
├── README.md                ← 职责、构建命令、公开契约
└── docs/architecture.md     ← 内部结构、数据流、关键入口

L2 专题规范、步骤与参考层（按需查阅）
├── docs/specs/*.md          ← 技术规范、使用/构建步骤、参考资料
└── docs/adr/YYYYMMDD-*.md   ← 架构决策记录（说明取舍原因）
```

### 3.2 清晰优先的编写原则
- **高频与低频区分对待**：
  - 高频入口文档（如 `MEOARCH_MASTER.md`、`AGENTS.md`、组件首页概览）应尽量精炼，方便一眼找到入口，避免塞入大段编译细节或流水账。
  - **步骤型文档与低频参考文档允许写长、写全**：如果是完整的安装步骤、编译/排障流程、命令行示例，或者平时很少翻阅但查起来需要一步到位的参考说明，直接放进对应章节写清楚即可，不要为了凑字数上限硬拆成一堆碎片文件。
- **单一事实来源（SSOT）**：
  - 软件包版本与依赖以 `meo-repo` 的 PKGBUILD 为准；
  - 颜色/圆角/动效 Token 以 MeoUI 源码为准；
  - 组件官方中英文名与 ID 以本文第 2 节为准，各处统一使用这些中英文名称。
- **AI 与人类共读友好**：
  - 在文档开头简明写出适用范围、组件名称（中英双语）和前置依赖，方便读者快速判断是否需要继续往下看。

### 3.3 文档生命周期建议
| 状态 | 含义 | 处理建议 |
|---|---|---|
| Active | 当前权威 | 改动组件 ID、包名、`meosettings://` 路由、CLI 参数或对外契约时同步更新。 |
| Draft | 讨论/草稿 | 明确标注草稿状态，方案稳定后转为 Active。 |
| Deprecated | 已被取代 | 顶部注明替代文档，确认无引用后再清理。 |
| Archived | 历史归档 | 移入 `docs/archive/`，从主导航移出以免误导。 |

### 3.4 新组件文档参考模板
以下模板仅作起点参考。如果该组件有明确的操作步骤、配图或参考表，按清晰易懂的需要自然展开即可：

````markdown
# <中文官方名> / <英文官方名>

> **状态**：Active | **级别**：Tier 1 / Tier 2 / Tier 3
> **所属仓库**：`<repo-name>` | **组件/包 ID**：`<org.meo.xxx / pkg-name>`
> **适用范围**：修改或使用 `<功能域>`、`<接口/协议>` 时查阅。

## 1. 职责与定位
简明说明这个组件负责什么、适合在什么场景下使用。

## 2. 边界与关联组件
- 不负责 `<易混淆职责 A>`（归属：`<中文名 / 英文名>`）。

## 3. 公开契约与依赖
- **对外接口**：`<URI Scheme / DBus / CLI / QML 模块>`
- **核心依赖**：`<例如 MeoUI, KDE Plasma 6>`

## 4. 关键入口与构建验证
- `<path/to/entry>`：主入口
- `<path/to/core>`：核心实现

```bash
# 本地构建与验证命令
```

## 5. 操作步骤与参考（按需展开）
- 若包含分步操作、配置说明或低频排障，可在此详细展开。
````
