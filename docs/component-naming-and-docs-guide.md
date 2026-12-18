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

### 2.3 独立应用与系统工程
| 中文官方名 | 英文官方名 | 所属仓库 | 安装包 / 组件 ID | 一句话职责 | 禁用旧名 / 易混淆叫法 |
|---|---|---|---|---|---|
| 系统设置 | MeoSettings | MeoSettings | `meo-settings`（协议 `meosettings://`） | MeoArch 系统设置中心，接管外观、桌面壳层与系统级配置，支持深度链接。 | System Settings（上游 KDE 词）、控制面板 |
| OmniStore | OmniStore | OmniStore | `omnistore-bin` | 统一软件商店与多源包管理（原生 Qt/MeoUI 前端 + Python 后端）。 | 应用商店、Discover、MeoStore |
| Meo AI | Meo AI | meo-ai | `meo-ai`（桌面 / Web / 移动端） | 跨端系统 AI 助手。 | AI 助手、小助手 |
| 登录管理器 | Meo Login Manager | meo-login-manager | `meo-plasma-login-manager` | 开机登录与会话认证界面。 | SDDM 主题；与锁屏职责不同 |
| 系统构建与安装工程 | MeoArch OS Workspace | MeoArch-os-workspace | Live ISO / 图形安装器 / 修复工具 / `scripts/lib/meo-cli-ui.sh` | Live 镜像构建、系统安装、修复，及统一命令行 CLI UI 模板。 | ISO 仓库、刷机工具 |
| 软件源与发布工程 | MeoArch Repo | meo-repo | PKGBUILD / manifest / 签名发布 | 官方 Pacman 软件源的构建、版本清单与 GPG 签名发布。 | AUR 仓库、源服务器 |

### 2.4 命名债务（后续收敛，禁止继续扩散）
1. **时间与通知中心 ID 分裂**：同时存在 `org.meo.timecenter`、`org.meo.time-notifications`、`org.meo.notifications`。对外文档统一称“时间与通知中心”；代码层应收敛到单一主入口。
2. **Launcher 与 Shelf 耦合**：`LauncherPopup.qml` 在 `org.meo.shelf` 内。文档仍把 Launcher 作为独立表面描述，但必须注明代码归属，避免代理去找不存在的 `org.meo.launcher`。
3. **App Icon Studio 命名偏重**：本质是图标遮罩引擎；界面保留功能页标题，代码与架构文档限定为“图标遮罩引擎”。

## 3. 文档防膨胀架构
文档膨胀的根源是同一事实被复制到多处、导航页混入实现细节。

### 3.1 三层文档金字塔
```text
L0 全局导航层
├── docs/MEOARCH_MASTER.md   ← 唯一全局地图（拓扑、链接、总表指针）
└── AGENTS.md                ← AI 代理路由与硬性约束（只做路由）

L1 仓库与组件概览层（各仓库内）
├── README.md                ← 职责、构建命令、公开契约
└── docs/architecture.md     ← 内部结构、数据流、关键入口

L2 专题规范与决策层（按需读取，不默认全量加载）
├── docs/specs/*.md          ← 具体技术规范
└── docs/adr/YYYYMMDD-*.md   ← 架构决策记录（只记“为什么”）
```

### 3.2 职责边界与红线
**主文档（MEOARCH_MASTER.md）**
- 只放：分层架构图、组件官方名与仓库跳转、规范文档索引。
- 不放：编译参数、排障步骤、更新日志、具体像素值或 QML 属性说明。现有较长章节应逐步下沉到各仓库 L1/L2。

**单一事实来源（SSOT）**
- 软件包版本与依赖 → `meo-repo` 的 PKGBUILD，文档不手抄版本表。
- 颜色/圆角/动效 Token → MeoUI 源码，文档只写命名规则与入口路径。
- 组件官方名与 ID → 本文第 2 节。

**AI 代理友好**
- `AGENTS.md` 只写 `条件 → 读取某份 L2 文档` 的路由表。
- 每份 L2 文档前 5 行写明 `适用范围` 与 `何时读取`。
- 除数据字典/总表外，单篇 Markdown 超过 300 行必须拆分或删减。

### 3.3 文档生命周期与清理
| 状态 | 含义 | 规则 |
|---|---|---|
| Active | 当前权威 | 随代码同步更新。 |
| Draft | 讨论中 | 超过 30 天未转 Active 则归档。 |
| Deprecated | 已被取代 | 顶部注明替代文档，保留一个发布周期后删除。 |
| Archived | 历史 | 移入 `docs/archive/`，移出主文档与 `AGENTS.md` 路由。 |

强制机制：
1. **PR 同步门禁**：改动组件 ID、包名、`meosettings://` 路由、CLI 参数或跨仓库接口，必须同 PR 更新文档。
2. **临时笔记不入主干**：排障过程留在 Issue/PR；只有沉淀为稳定规则的部分，才以 20 行内写入 L2。
3. **发布前剪枝**：每次版本发布前扫描 `docs/`，删除已移除组件残留，过时设计稿移入 `docs/archive/`。

### 3.4 新组件极简文档模板
新增组件/仓库时复制下列模板，不要擅自扩充章节：

````markdown
# <中文官方名>（`<英文官方名>`）

> **状态**：Active | **级别**：Tier 1 / Tier 2 / Tier 3
> **所属仓库**：`<repo-name>` | **组件/包 ID**：`<org.meo.xxx / pkg-name>`
> **何时读取（AI 路由）**：修改 `<功能域>`、`<接口/协议>` 时必读。

## 1. 一句话职责
<不超过 40 字。>

## 2. 职责边界（不做什么）
- 不负责 `<易混淆职责 A>`（归属：`<组件名>`）。

## 3. 公开契约与依赖
- **对外接口**：`<URI Scheme / DBus / CLI / QML 模块，无则填“无”>`
- **核心依赖**：`<例如 MeoUI, KDE Plasma 6>`

## 4. 关键入口文件
- `<path/to/entry>`：主入口
- `<path/to/core>`：核心实现

## 5. 本地构建与验证
```bash
# 最短可复现命令（不超过 5 行）
```

## 6. 关联文档
- `docs/specs/<related-spec>.md`（无则删去）
````
