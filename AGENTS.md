# AutoMAA Agent Guide

本指南适用于整个仓库的编码代理与自动化维护工具。

## 项目定位

AutoMAA 是原生 macOS MAA 工作流编排器，管理客户端及其生命周期、账号、可复用方案、任务顺序、重试、断点和定时。画面识别与游戏操作交给 `maa-cli` 和 MaaCore。

实现和介绍功能时面向不同用户与连接环境，确保新用户能从空配置开始设置。不得绑定个人习惯、限定为 PlayCover 专用助手或替代 MAA 或 MaaCore。禁止保存游戏密码、验证码或登录凭据。

## 开始工作

修改前检查工作区、改动范围和测试基线。

```bash
git status --short --branch
git diff
swift test --parallel
```

保留当前任务以外的本地改动。**提交、推送、创建 Release 和操作真实游戏客户端都须用户明确要求。** 真机验证另见[测试隔离](#测试隔离)。

## 代码结构

| 路径 | 职责 |
| --- | --- |
| `Sources/AutoMAA/` | SwiftUI 应用、界面状态和用户交互 |
| `DESIGN.md`、`UX-CONTRACT.md` | 原生界面的视觉语言、共享组件与交互约定 |
| `Sources/AutoMAAKit/Models.swift` | 配置协议、任务枚举和工作流数据模型 |
| `Sources/AutoMAAKit/ConfigurationValidation.swift` | 结构校验、运行前检查和 Profile 名称规范化 |
| `Sources/AutoMAAKit/MAAConfigurationWriter.swift` | 将 AutoMAA 配置转换为独立的 MAA Profile 与 Task 文件 |
| `Sources/AutoMAAKit/WorkflowRunner.swift` | 串行调度、重试、断点、清理和事件输出 |
| `Sources/AutoMAAKit/RuntimeSupport.swift` | 进程锁、端口、游戏生命周期和人工处理分类 |
| `Sources/AutoMAAKit/Stores.swift` | 配置、历史与当前轮执行状态的持久化 |
| `Sources/AutoMAAKit/LaunchAgentManager.swift` | macOS LaunchAgent 定时任务 |
| `Sources/AutoMAARunner/` | 无界面定时运行入口 |
| `Sources/AutoMAAResourceProbe/` | 在独立进程中调用 MaaCore 验证基础与增量资源组合 |
| `Sources/AutoMAAUpdater/` | 等待主 App 退出、原子替换、失败回滚和重新启动 |
| `Tests/AutoMAAKitTests/` | 核心配置与工作流测试 |
| `scripts/` | App、图标和 DMG 构建脚本 |
| `docs/` | VitePress 用户与开发文档 |
| `.github/workflows/ci.yml` | Swift 测试、App 构建、签名和更新器隔离验证 |
| `.github/workflows/docs.yml` | 构建文档与应用更新清单，一并部署到 GitHub Pages |

配置、生成和调度逻辑放在 `AutoMAAKit` 中测试。界面层复用工作流和 MAA 参数语义。

## 核心安全约束

任何削弱以下约束的改动都需要明确设计说明、相应测试和维护者审查。

### 运行与恢复

| 环节 | 必须保证 |
| --- | --- |
| 运行前检查 | 图形界面、定时 Runner 和直接调用 `WorkflowRunner` 共用同一套校验，危险配置在执行入口即被拦截 |
| 客户端切换 | 严格串行。当前客户端关闭且 MaaTools 端口确认释放后，才能启动下一个客户端 |
| 账号切换 | 同一客户端启用多个账号要求当前 MAA 支持该服务器自动切换，且匹配片段非空、互不重复。其他服务器只能启用一个账号，沿用游戏当前登录状态 |
| 异常处理 | 账号匹配失败只跳过该账号。客户端更新、维护或无法进入游戏时跳过该客户端。连错进程、端口无法释放等安全问题必须停止整个流程 |
| 安全停止 | 终止当前 MAA 命令、关闭当前客户端并清理连接 |
| 人工处理 | 禁止绕过登录、验证码、用户协议、维护、强制更新或未知弹窗。禁止自动下载或安装游戏包体 |
| 诊断 | 日志和错误信息须足够定位问题。统一脱敏层必须隐藏配置中的账号片段、完整手机号、邮箱和其他凭据 |
| 配置文件 | 每个客户端使用独立的 MAA Profile。只清理由 AutoMAA 清单或命名规则确认归属的生成文件 |

断点按方案与当前轮隔离，续跑必须核对轮次身份。只有成功完成的任务才能写入成功断点，失败、超时和取消都排除在外。

- 上一轮未确认的作战保留为历史证据。新轮独立计算常规作战次数。
- 显式游戏日决定和按账号共享的每周剿灭状态按各自期限生效。未确认的剿灭只限制剿灭阶段。

### 更新与资源

- 构建时由 `scripts/Info.plist` 的 `AutoMAAUpdateRepository` 指定仓库，决定版本检查、发布说明和安装包来源。下游发行版应配置自己的仓库，在对应 GitHub Pages 项目路径部署从该仓库 Release 生成的更新清单。
- 本体只接受指定仓库中固定命名的正式 Release。用户开启“接收预发布更新”后，可接收同仓库的预发布 Release。检查、下载、缓存恢复和安装共用通道与完整版本顺序。关闭预发布后禁止安装预发布候选或降级当前版本。
- 替换前必须核对所有候选的大小、SHA-256、Bundle ID、完整版本与数字核心、架构和代码签名。失败时保留或恢复旧 App。
- 必须先将 MaaCore、基础资源和热更新资源写入隔离候选目录，由候选 Core 在独立进程中按实际顺序加载。只有验证通过后才能启用。失败时保留当前安装，禁止启动游戏。

## MAA 配置规则

参数名称、默认值和服务端映射以当前 MAA 集成文档与 MaaCore 接口为准。MaaMacGui 只提供交互和推荐值参考。即使上游 GUI 仍在使用，生成器也必须排除所有弃用字段。

- 任务参数只保存在自动化方案中，各账号共用。未启用的可选参数从任务文件省略。
- “MAA 推荐参数”集中生成，尽量省略有稳定 Core 默认值的可选字段。切回推荐模式时保留“AutoMAA 自定义参数”的输入。
- 基建 `Infrast` 常规换班用 `mode = 0`，自定义排班用 `mode = 10000`，队列轮换用 `mode = 20000`。队列轮换先尝试点击游戏里的轮换按钮，再处理设施、无人机和会客室。
- 临期理智药用 `medicine_expire_days`，公招保留标签用 `preserve_tags`。
- 对 Profile 名称和生成文件名做安全规范化，禁止目录穿越或覆盖用户手写配置。

修改配置字段时同步检查默认值、Codable 往返、UI、任务生成和测试。`0.x` 阶段的配置协议若有不兼容变化，递增 `AppConfiguration.currentSchemaVersion`，更新测试、README 和配置参考。不兼容配置先备份再重置，后台 Runner 禁止静默改写。仅在任务明确要求时为旧实验配置增加迁移层。

每个 MINOR Release 至少核对一次 MAA 集成文档、MaaCore 参数解析、maa-cli 配置 schema 和最新稳定版更新日志。发现差异时同步模型、生成器、UI、测试和文档，不用兼容层掩盖差异。

## Swift 与 SwiftUI 规范

- 使用 Swift 6.2，最低支持 macOS 14。沿用现有命名和文件组织，类型名清晰完整，局部变量简洁明确。
- 严格遵守并发安全要求。UI 状态和工作流入口用 `@MainActor`，跨并发边界的数据模型应满足 `Sendable`。
- 优先使用 Foundation、AppKit 和 SwiftUI。新增第三方依赖前须说明收益、维护成本和分发影响。
- 原子写入文件。外部进程必须处理超时、取消和退出码。影响用户决策的错误须明确呈现，允许降级的错误也要写入日志或提示人工处理。
- 修改界面前阅读 [DESIGN.md](DESIGN.md) 和 [UX-CONTRACT.md](UX-CONTRACT.md)，复用指定组件与状态归属。交互约定变化时同步更新对应文档。窗口、侧栏、弹窗及后台状态按[隔离界面验收](RELEASE.md#4-隔离界面验收)检查。
- SwiftUI 视图保持单一职责。共享样式放入 `Theme.swift` 或小型组件。优先用简短、具体的简体中文说明下一步。
- 使用系统控件、动态颜色和 SF Symbols，支持深浅色、VoiceOver 和“减少动态效果”。避免无意义的持续动画和状态变化引起的布局跳动。

## 测试隔离

自动化测试不得接触真实游戏或用户数据，也不得依赖已安装的账号、密码、PlayCover 状态、MAA Profile 或网络。

| 测试 | 隔离方式 |
| --- | --- |
| 存储 | 所有存储测试用 `AppDirectories(root:)` 指向独立临时目录 |
| LaunchAgent | 同时注入临时 `launchAgentsDirectory` 并关闭系统集成。仅替换 `AppDirectories` 仍可能触碰用户的 `~/Library/LaunchAgents` 或调用真实 `launchctl` |
| 流程 | 使用假 Bundle Identifier、测试专用高位端口和无副作用的命令，如 `/usr/bin/true` |
| SwiftUI 冒烟 | Debug 和 Release 均须传入 `--data-directory <临时目录>`，或仅在独立 QA Bundle 中注入 `AUTOMAA_DEVELOPMENT_DATA_DIRECTORY`，同时隔离配置、日志和 LaunchAgent |

禁止在测试中使用生产服务器的 Bundle Identifier、真实 `.app` 路径、默认 MaaTools 地址或用户的 `~/Library/Application Support/AutoMAA`。隔离入口禁止指向默认用户目录。

修改账号切换、端口释放、断点、取消、任务参数或人工处理分类时必须补充回归测试。

真机或真实账号验证须用户明确授权。开始前说明范围，结束后确认客户端关闭且端口释放，结果中隐去敏感信息。

## 文档与视觉资产

- 用户行为或配置语义变化时同步更新 `docs/` 对应指南。新增页面时更新 VitePress 导航，运行 `npm run docs:build` 检查站内链接。
- `README.md` 聚焦项目用途、核心能力、使用条件和上手入口。仅在这些内容变化时调整，参数、更新机制和维护流程链接到专项文档。贡献流程写入 `CONTRIBUTING.md`，发版流程写入 `RELEASE.md`。
- 重要的用户可见变化记入 `CHANGELOG.md`。README、文档、更新日志与 Release Notes 只写产品事实、用户影响和已知限制，去除请求来源、批准过程、代理或工具名称、协作背景及本机验收经过。
- 产品截图保留原生 Retina 背板像素、透明窗口圆角和无损 WebP，禁止放大 1× 截图冒充 2×。提交前运行 `npm run docs:check-screenshots`，在 100% 缩放下确认正文与控件清晰。更新和未发布界面标注见[产品截图规范](docs/development/docs.md#产品截图)。
- 准确保留 MAA、MaaCore、`maa-cli`、MaaMacGui 与当前连接环境的署名。禁止提交来源或授权不明的角色图片、Logo、字体及其他资产。AutoMAA 图标不属于 MIT License，相关声明不得删除或弱化。

## Git 与 GitHub

- 外部贡献者必须从分支提交 Pull Request，禁止直推 `main`。维护者可直接推送 `main`，编码代理须用户明确要求才能这样做。详见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 每个 commit 只解决一个问题，采用 Conventional Commits，如 `feat: ...`、`fix: ...`、`docs: ...`、`test: ...`、`refactor: ...`、`build: ...`、`chore: ...` 和 `release: vX.Y.Z`。
- 仓库内不得出现维护者的账号、手机号、账号片段、密码、本机应用路径或用户数据。禁止提交用户配置、日志、凭据、构建目录（`.build/`、`dist/`）或 DMG。
- 禁止重写公开的 tag 或 Release。发版步骤见 [RELEASE.md](RELEASE.md)。

## 维护项目规则

- 上游行为以公开协议、当前源码或可重复测试为证。推测、单次本机现象和个人偏好不能成为全局约束。
- 修复缺陷时先找稳定复现的最小输入，写行为回归测试，将安全不变量落实到 `AutoMAAKit`，最后更新文案。测试名描述行为。
- 个人使用场景抽象为通用配置、空白模板与假数据。库中不保留私人习惯、账号、路径或日志。用户选择写入指南，本文件只保留跨任务长期有效的约束。
- 新增规则先说明要保护的不变量。代码或自动检查已完整覆盖后，精简重复文字。定期检查弃用字段、过期版本、旧截图和重复说明，用新结论替换旧规则。

## 完成标准

提交 Swift 改动前至少运行 `swift test --parallel`。涉及应用入口、SwiftUI 或打包时还须运行 `./scripts/build-app.sh`。

交付前检查以下各项。

- 改动可通用配置，核心安全约束仍成立。上游协议审计没有遗留弃用字段或未说明的能力差异。
- 新行为有充分自动化测试。`swift test` 和 CI 等价验证通过。按需验证 App、更新器（`./scripts/test-updater.sh`）、文档（`npm run docs:build`）和 DMG（`./scripts/package-dmg.sh`）。
- README、贡献指南、发版文档和更新日志与实现一致，公开文案符合[文档与视觉资产](#文档与视觉资产)要求。
- `git diff --check` 通过，工作区中没有敏感信息或意外产物。
- 最终说明列出验证范围、未验证项和已知限制。
