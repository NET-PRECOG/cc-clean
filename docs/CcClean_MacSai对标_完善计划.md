# CcClean × MacSai 对标完善计划

> 参考对象：[iliyami/MacSai](https://github.com/iliyami/MacSai)（Swift 6 + SwiftUI，22 模块）。
> 本文档先给出差距清单，再按阶段推进；每阶段独立可构建、可回滚，遵守 `cc-clean-dev` 五条硬红线。
> 生成日期：2026-12-03。状态：阶段 0 完成，阶段 1 进行中。

## 1. 目标与边界

- **目标**：在保持 CcClean 五包依赖方向、写盘唯一出口、特权唯一入口的前提下，补齐 MacSai 已具备、本项目缺失或薄弱的能力。
- **明确不做**：不照搬 MacSai 源码；不引入第三方依赖；不新增第二条进程/写盘通道；不改动 Swift 6.1 / macOS 14 基线与 lint 阈值。
- **参考而非复制**：只借鉴功能语义、交互结构与安全模型，实现按本项目分层与命名落地。

## 2. 当前能力盘点

| 能力 | 状态 | 证据 |
|---|---|---|
| 一键清理 / 智能扫描 | 完整 | `SmartScanViewModel.swift:129-172` 四阶段扫描 + journal 执行 |
| 应用卸载（扫描/执行/报告） | 部分（撤销断链、L4 未接入） | `UninstallEngine.swift:141-191`、`UninstallView.swift:64`、`93` |
| 启动项 / 守护项 | 部分（无启用入口、无 bootout） | `StartupItemsView.swift:75-86`、`LaunchdStore.swift:72-116` |
| 磁盘空间 | 部分（静态顶层 treemap，无下钻） | `SpaceView.swift:43-54`、`155-171` |
| 大文件 | 基础闭环 | `LargeFilesView.swift:37-79` |
| 重复文件 | 完整（真实 SHA256 三级） | `SpaceAnalysis.swift:144-244` |
| 包管理器 | 只读枚举（无卸载/更新） | `V14Tail.swift:84-105` |
| 开发环境 | 部分（缓存规则未加载，Android/Git/ADB/端口未接线） | `DevToolsView.swift:12-14`、`DevTools.swift:7-164` |
| 隐私与安全 | 部分（签名/TCC 只读/代理/敏感文件/Safari 5 类） | `SecuritySuite.swift:54-208` |
| 更新中心 | **已接线（阶段 0）** | 新增 `Features/UpdateCenter/UpdateCenterView.swift` + Home 入口 |
| 定时自动清理 | **已接线（阶段 0）** | `SettingsView` 自动清理开关 + `AutomaticCleanHolder` |
| 状态栏监控 | 完整（CPU/内存/磁盘/电池/GPU/网络） | `StatusPanelView.swift`、`GPUUsageSampler.swift` |

## 3. MacSai 功能差距矩阵

| MacSai 模块 | CcClean 现状 | 差距结论 |
|---|---|---|
| Malware Removal | 仅 ad-hoc/未签名判定 | 缺失：XProtect 哈希 + 临时目录驻留 + 可疑 bundleId |
| Privacy（浏览器） | 仅 Safari 5 类硬编码 | 薄弱：缺 Chrome/Edge/Firefox 历史与 Cookie |
| Browser Extensions | 无 | 缺失 |
| Saved Wi-Fi | 无 | 缺失 |
| Permissions Overview | TCC 只读 | 部分：缺逐服务重置（Helper 已有 `resetTCC` 通道） |
| Uninstaller | 残留扫描完整 | 部分：撤销断链、L4 未接入、无进程终止/状态清理/备份 |
| Unused Apps | `lastUsedDate` 已入库 | 缺失：无筛选视图 |
| Extensions（系统扩展） | 启动项覆盖 launchd | 部分 |
| Updater | 后端完备 | **UI 缺失** |
| Space Lens | 静态顶层 treemap | 薄弱：无下钻/交互 |
| Large & Old Files | 大文件已有 | 部分：缺旧文件时间筛选 |
| Duplicates | 完整 | 已对齐 |
| Shredder | 仅 emptyTrash | 缺失：覆写擦除 |
| Mail Attachments | 规则存在但锁定 | 薄弱：不可执行 |
| Project Junk | 无 | 缺失：node_modules/.next/dist/target 等 |
| Disk Hogs | 模拟器仅缓存；Docker 无 | 缺失 |
| Maintenance | 无 | 缺失：DNS/Spotlight/LaunchServices/维护脚本 |
| Menu Bar | 完整 | 已对齐 |

## 4. 分阶段路线（P0 → P3）

### 阶段 0（P0）修缺陷 + 接线后端 —— 让已完成能力真正可用

| 任务 | 位置 | 验收 |
|---|---|---|
| 卸载撤销改走 `journalResult.journalID` | `UninstallView.swift` | 撤销实际恢复文件，而非仅标记 undone |
| 卸载 L4 launchd 接入计划 | `UninstallView.swift`、`UninstallEngine.buildPlan` | L4 分区出现与目标应用关联的 plist |
| 开发缓存规则加载 | `DevEnvService.makeDefault`、`DevToolsView` | 开发缓存不再恒为空（DerivedData 等可盘点） |
| 更新中心 UI | 新增 `Features/UpdateCenter/` | 列出可更新应用、来源、置信度，可批量分派 |
| 定时自动清理开关 | `SettingsView` + Holder | 默认关闭，可启停，展示上次结果 |
| Home 入口 | `HomeView.cards` | 新功能可从首页直达 |

### 阶段 1（P0）安全与维护

| 任务 | 落点 | 约束 |
|---|---|---|
| 恶意软件扫描 | `CcCleanOps/Security` + `SecurityView` | 只报不默认删除；接 XProtect 签名 + 临时目录驻留；误报零高危 |
| 系统维护 | `CcCleanOps/Services`（新 MaintenanceService）+ UI | 命令只走 `ProcessRunner`；root 任务走 Helper 白名单；每步可审计 |
| 文件粉碎 | `CcCleanOps/Clean`（新 ShredderService） | 覆写删除仍收敛到唯一写盘出口，不可撤销项明确标注 |

### 阶段 2（P1）应用与磁盘

| 任务 | 落点 | 约束 |
|---|---|---|
| 未使用应用检测 | 复用 `AppRecord.lastUsedDate` + UI | 运行中应用不列出；无数据不猜测 |
| 项目构建垃圾 | `CcCleanFS/Rules` 新增 project-junk 规则 + UI | 需工程类型文件佐证；gitignore 佐证 dist/Pods；全部 trash |
| Space Lens 下钻 | `SpaceView` + `SpaceAnalysis.aggregate` | >2000 节点合并「其他」；下钻按需加载 |

### 阶段 3（P1）隐私

| 任务 | 落点 | 约束 |
|---|---|---|
| 浏览器历史/Cookie | `SecuritySuite` 扩展 Chrome/Edge/Firefox | Cache 与 Cookie 分离；书签永不动 |
| 浏览器扩展管理 | 新 `BrowserExtensions` 服务 + UI | 用户安装项可 trash；策略/自带项只读 |

## 5. 红线自查

- 依赖方向：新服务按域落 `CcCleanFS`（扫描）或 `CcCleanOps`（执行），App 只组装；Core 不反依赖。
- 进程执行：维护/粉碎相关命令只经 `ProcessRunner`，不出现裸 `Process(`。
- 写盘：所有删除/移入废纸篓只经 `OperationJournal` 或白名单服务，不新增出口。
- 特权：系统级/root 操作走 Helper `HelperPathValidator` 六道关，不加旁路。
- UI：令牌只在 `Shared/Theme`，功能页放 `Features/<Feature>/`，跨功能状态放 `Shared/State/`。

## 6. 验证方式与环境限制

- 核心包：`swift build --package-path Packages/<pkg>` + `swift test --package-path Packages/<pkg>` 可真实验证。
- App/Widget：本机 `xcode-select` 指向 CommandLineTools，SwiftUI 宏插件不可用，`swift build` 会报宏实现缺失——属工具链限制，记 SKIP，不记 PASS。
- 提交前统一跑 `bash .codeartsdoer/skills/cc-clean-dev/scripts/preflight.sh --pkgs-only`。

## 7. 进度追踪

| 阶段 | 状态 | 备注 |
|---|---|---|
| 阶段 0 | 已完成（2026-12-03） | 撤销 ID / L4 launchd / 开发缓存规则 3 处缺陷修复；更新中心 UI、自动清理开关接线。preflight --pkgs-only：PASS 5 / SKIP 2 |
| 阶段 1 | 进行中 | 恶意软件扫描、系统维护已完成；文件粉碎待办（需在 OperationJournal 内新增 shred 操作） |
| 阶段 2 | 未开始 | — |
| 阶段 3 | 未开始 | — |