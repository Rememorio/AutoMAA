# 参与开发

AutoMAA 是 Swift Package Manager 项目，界面使用 SwiftUI，最低支持 macOS 14。构建需要 Apple Silicon Mac 和 Xcode 26（Swift 6.2）或兼容工具链；单元测试不需要安装游戏、PlayCover 或 MAA。

## 从源码运行

```bash
git clone https://github.com/Rememorio/AutoMAA.git
cd AutoMAA
swift test --parallel
./scripts/build-app.sh
open .build/AutoMAA.app --args --data-directory /tmp/automaa-development
```

构建产物位于 `.build/AutoMAA.app`。构建脚本使用当前 Xcode 选定的 macOS SDK，并在打包前校验四个可执行文件的链接 SDK 版本，保留 macOS 14 部署目标。上面的启动命令使用独立数据目录，同时隔离配置、日志和 LaunchAgent，并关闭系统 LaunchAgent 集成与自动更新检查。界面测试始终使用这一入口，不读取或覆盖日常使用的配置。

### 检查定时进程的录屏权限

从 v0.20.0-beta.3 起，`AutoMAARunner --check-screen-capture` 只检查当前进程的录屏权限。已授权时退出码为 0，未授权时为 1。该命令不读取方案、不启动游戏、不请求授权。要验证定时执行环境，需通过同一图形会话中的独立临时 LaunchAgent 启动已安装的 Runner，保留应用关联，参数仅传 `--check-screen-capture`，验证后卸载并清理临时项。从终端直接执行可能反映终端的授权。

## 上游协议范围

任务生成参数与配置结构对照 [MaaCore v6.23.5](https://github.com/MaaAssistantArknights/MaaAssistantArknights/releases/tag/v6.23.5)、[MAA 集成文档](https://docs.maa.plus/zh-cn/protocol/integration.html) 和 [maa-cli v0.7.9](https://github.com/MaaAssistantArknights/maa-cli/releases/tag/v0.7.9) 的[任务 schema](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.9/crates/maa-cli/schemas/task.schema.json)与[连接 schema](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.9/crates/maa-cli/schemas/asst.schema.json)。临期理智药使用 `medicine_expire_days`，公招保留标签使用 `preserve_tags`。生成器省略已弃用的 `expiring_medicine`、`skip_robot` 和 `expedite_times`。

账号看板读取单次作战命令中的 `SanityBeforeStage` 回调。理智起点来自 `current_sanity`、`max_sanity` 和 `report_time`。同次命令出现后续理智变动时，该读数只用于展示上次识别结果。[MaaCore 作战理智回调](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.23.5/src/MaaCore/Task/Fight/FightTimesTaskPlugin.cpp)

AutoMAA 提供已建模的日常任务参数；maa-cli 的 `SwitchTheme`、`OperProgress` 和 `StrongholdProtocol` 任务暂未接入。三星招聘许可保留量、基建副手换班、限时活动签到和回收站（`Recycle`）换班暂未提供配置入口；不会自动启用这些选项。基建设施按方案中明确列出的设施派发，自定义训练位参数由外部排班 JSON 交给 MaaCore 解析。maa-cli 的 Profile 连接方式、额外资源加载顺序和服务器游戏日偏移保持独立核对；作战结果与回调解析的依据见下文。

## 代码从哪里看

| 目录 | 职责 |
| --- | --- |
| `Sources/AutoMAA/` | SwiftUI 界面、状态与交互；共享视觉组件位于 `Theme.swift` |
| `Sources/AutoMAAKit/` | 配置模型、校验、MAA 文件生成、工作流、存储与系统集成 |
| `Sources/AutoMAARunner/` | 定时任务使用的无界面入口 |
| `Sources/AutoMAAResourceProbe/` | 在独立进程中验证 MaaCore 与识别资源组合 |
| `Sources/AutoMAAUpdater/` | App 替换、失败回滚与重新启动 |
| `Tests/AutoMAAKitTests/` | 核心逻辑与隔离测试 |
| `scripts/` | 构建、打包与验证脚本 |
| `docs/` | 用户指南和文档站 |

修改配置通常从 `Models.swift` 与 `ConfigurationValidation.swift` 开始，任务参数转换位于 `MAAConfigurationWriter.swift`，运行顺序、重试和断点位于 `WorkflowRunner.swift`，轮次身份与新轮状态重置位于 `ExecutionRound.swift`。`WorkflowRunRequest.newRound` 开启新轮，`resume(roundID:)` 只接受该方案当前轮，过期轮次在操作客户端前被拒绝；运行历史通过 `roundID` 关联同一轮的多次尝试。可测试逻辑应留在 `AutoMAAKit`，避免在界面层重复实现。

同轮补跑的次数计算在 `FightRetryBudget`。派发前保存可执行的最大次数，结算后将已确认次数计入本轮。未知的在途批次从可安全补打的次数中扣除，旧记录缺少批次上界时保留整个未知余量。运行记录只统计本次派发观察到的结算。

### 界面与交互

视觉规则见 [DESIGN.md](https://github.com/Rememorio/AutoMAA/blob/main/DESIGN.md)，导航、保存、反馈与恢复行为见 [UX-CONTRACT.md](https://github.com/Rememorio/AutoMAA/blob/main/UX-CONTRACT.md)。修改前先查对应约定和共享组件：

| 位置 | 职责 |
| --- | --- |
| `RootView.swift`、`InterfaceComponents.swift` | 主窗口工具栏、侧栏与方案/记录分栏 |
| `ActionControls.swift`、`ClipboardCopyButton.swift` | 图标与文字操作、尺寸稳定的复制反馈 |
| `SettingsPresentation.swift`、`SettingsView.swift` | 独立设置窗口、固定标题和内容高度适配 |
| `EntityEditorSheet.swift`、`PlanExecutionArrangement.swift` | 草稿表单、校验、取消与明确提交 |
| `ApplicationFeedback.swift` | 按所属窗口呈现普通操作反馈与保存错误 |

任务执行与运行准备共用 `AppModel` 和 `AutoMAAKit` 的状态；方案页、总览与 macOS 菜单保持相同的运行和停止语义。界面约定发生变化时，同步修改对应文档与组件。隔离验收范围见[发版指南](https://github.com/Rememorio/AutoMAA/blob/main/RELEASE.md#4-隔离界面验收)。

### 工作流与上游接口

账号准备使用按客户端与账号生成的 `StartUp` 任务，显式设置 `start_game_enabled=false`，通过 `maa run --no-auto-reconnect` 执行；服务器映射、账号片段和独立 Profile 保持一致。客户端生命周期和有界恢复由 `WorkflowRunner` 管理。不能用带服务器参数的 `maa startup` 替代：该预设会开启 Core 内部重启，而 PlayTools 支持停止游戏但不能重新启动游戏。依据见 [maa-cli 启动预设](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/preset/mod.rs)、[MaaCore 启动任务](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Interface/StartUpTask.cpp)和 [PlayTools 控制器](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Controller/PlayToolsController.cpp)。

作战结果判定与续跑状态位于 `FightExecution.swift`，关卡记忆位于 `FightStageMemory.swift`。当前实现对照 MaaCore v6.18.0 和 maa-cli v0.7.5：每次作战命令通过 `MAA_STATE_DIR` 使用独立 Core 日志，结算依据 `StageDrops` 回调，`cur_times` 按每次结算累加；缺少该值时使用由 `FightTimes.series` 绑定到对应开战与结算的批次倍率，两者均未知时显示次数下限。`SanityBeforeStage` 与紧随其后的消耗、倍率共同判断单局理智不足，不以整批连战消耗代替单局消耗。maa-cli 摘要的次数在开打时增加，不能单独证明完成；剿灭导航失败也不能证明周奖励已满。

账号准备与非作战任务同样使用命令独立的临时 `MAA_STATE_DIR`，保持配置、Core、资源和热更新缓存的路径不变，目录行为依据 [maa-cli 目录定义](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-dirs/src/lib.rs)与 [Core 初始化](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/mod.rs)。失败或取消后，`MAACommandDiagnostics.swift` 从当前日志及轮转备份各读取最多 256 KiB 的末尾，保留最多 64 KiB 的近期回调和错误，并在清理前写入诊断日志；截断、不完整行和读取失败均有说明。摘要分别保留可读取片段中的首次异常、最后观察到的步骤和最终错误；首次异常即使被近期输出淘汰也保留脱敏、有长度上限的摘要，但不被解释为根因。展示摘要不参与成功、账号匹配、重试或断点判定；原始临时日志及 Core 生成的其他诊断文件随后删除。

`MAACoreLog` 提供有界的本次命令日志快照，`StartupNavigationObservation` 独立解析原始结构化回调。只有日志完整，且顺序确认 StartUp 与 AccountSwitchTask 开始、Settings 操作完成、返回账号选择页的 ProcessTask 失败、账号切换与任务链失败时，才允许一次受控重启；取消、账号匹配错误和明确人工处理提示不进入该恢复路径。日志截断、缺失、回调矛盾或进入其他界面时保持保守处理。恢复与连接异常、非作战超时共用每账号一次的额度，不改变任务成功和断点依据。导航与账号匹配的阶段划分已对照 MaaCore v6.18.0 与 v6.19.0 的 [AccountSwitchTask](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.19.0/src/MaaCore/Task/Miscellaneous/AccountSwitchTask.cpp)；v6.19.0 调整了设置页导航资源，未改变这里使用的切号回调结构。

账号准备到达普通时限时，`CommandRunner` 使用 `StartupUpdateObservation` 检查本次隔离日志。当前完整回调仍为 `StartUp / GameStartUpdateOCR` 时，原命令的时限从启动时刻起一次性延长至 10 分钟，后续回调不重置期限。取消与截图失败监测持续生效。扩展等待耗尽后交由人工确认，最终日志不完整也不能因此重新启动客户端。诊断中的时限来自实际采用的命令预算。

作战类型与显示名称分开保存。`ProcessTask` 开始处理 `EndOfAction` 或 `EndOfActionAnnihilation` 时记录结算类型，再与对应的掉落结果关联；有效周奖励进度也能证明是剿灭，不要求达到上限。Core 先运行掉落插件，再转发 `SubTaskCompleted`，因此不能等待完成事件再判断前面的掉落。未知类型、无效编号和不完整结果不会覆盖常规关卡记忆。上游依据见 [StageDropsTaskPlugin](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Fight/StageDropsTaskPlugin.cpp)、[AbstractTask 回调顺序](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/AbstractTask.cpp#L123-L151)、[StageNavigationTask](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Fight/StageNavigationTask.cpp) 和 [maa-cli 作战摘要](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/callback/summary.rs)。对应行为使用隔离回调样例与工作流测试覆盖。

已有目标时，自动换关只接受作战前的 `StageNavigationTask` 失败，或已点击上次作战入口后的导航失败；进入 `FightBegin`、发现战斗画面、超时或掉线都会阻止自动换关。选关与各次尝试在 `WorkflowRunner` 中串行执行，派发前保存临时改选的关卡。临时换关的结果与原目标分开保存，账号的恢复记录保留原值；所有服务器共享这套判断。

每周剿灭策略与状态位于 `WeeklyAnnihilation.swift`。策略属于方案，周状态按客户端、账号与服务器区分；只以明确周奖励上限或手动确认为本周完成，单次成功与理智不足均不能替代。游戏周使用 [maa-cli v0.7.5 的服务器时间偏移](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/config/task/client_type.rs)：官服、Bilibili、繁中服为 UTC+4，日服、韩服为 UTC+5，国际服为 UTC−11；这些偏移已包含游戏日 04:00 的边界，不是当地民用时区。每周从游戏日周一开始；派发时固定周标识，跨周结果不会误记为新周完成。结果不明的剿灭在所属游戏周防止自动重复派发，新周重新判断。

`ExecutionState.prepareWeeklyAnnihilation` 统一供 Runner 与界面续跑状态使用，恢复剿灭可执行性时保留本轮常规阶段与其他步骤。派发前分别原子保存本轮目标和共享周状态；任何写入失败均停止派发，未完成的保存不能伪装成成功。`PlanContinuation.fightRecoveryItems` 提供独立于历史日志的当前处理项，总览和方案页使用同一轮次判断，运行记录只展示当次结果。`WeeklyAnnihilationStore.confirmComplete` 在进程锁内重新读取并校验当前游戏周记录，仅更新周状态，不启动工作流。入口不可用只有在完整任务回调证明尚未进入作战时才可安全跳过，证据不足仍保留待确认。

### 常规关卡的开战前检查

`FightStageInspection` 通过隔离配置中的 `Custom` 任务复用 MaaCore 的关卡页 OCR。独立 Profile 启用 `user_resource`，生成的节点使用专属名称，重置继承的动作、分支与子任务；仅“前往上次作战”和返回终端导航可点击，开始作战和全权委托识别节点只观察。没有 `Fight` 任务，也不用 `times = 0` 模拟探测。只接受本次隔离日志中完整成功的 Custom 回调；检查失败不派发作战。

选择顺序为当前/上次常规关卡、账号恢复目标、方案中的备用关卡。剿灭前保存常规目标。常规作战前读取本地 `StageActivityV2.json`，按服务器、关卡编号和派发时间判断活动是否已结束。过期关卡不派发，不预扣次数。已派发的关卡只有在明确选关失败且尚未开战后才允许换关。

最近成功关卡、待恢复目标与临时改选的关卡分别保存，只有成功结算更新成功记录。待确认续跑固定使用已派发目标，即使关卡已过期也保留待确认状态。如果玩家手动选的关卡恰好也是上次自动改选的关卡，程序无法区分两者。手动设置账号常规目标可以解除该恢复状态。

识别流程依据 [MaaCore v6.18.0 的任务资源](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/resource/tasks/tasks.json)、[Custom 接口](https://docs.maa.plus/zh-cn/protocol/integration.html)和 [maa-cli Profile 资源配置](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/config/asst.rs)。继承模板匹配的节点需要显式指定图片名，避免 Core 按新任务名查找不存在的图片。

## 修改与验证

提交方式、编码要求和测试隔离规范见 [CONTRIBUTING.md](https://github.com/Rememorio/AutoMAA/blob/main/CONTRIBUTING.md)。外部贡献者通过 fork、分支和 Pull Request 合入 `main`。

按改动范围运行相应检查：

| 改动范围 | 验证命令 |
| --- | --- |
| 所有改动 | `git diff --check` |
| Swift 代码 | `swift test --parallel` |
| SwiftUI、应用入口或系统集成 | 另运行 `./scripts/build-app.sh`，使用独立数据目录检查界面 |
| README 或文档 | `npm ci`、`npm run docs:build`、`./scripts/check-public-content.sh` |
| 打包脚本或发行结构 | `./scripts/verify-release.sh` |

账号切换、端口释放、断点、取消和 MAA 参数的修改需要相应回归测试。测试不得连接真实游戏、默认 MaaTools 地址或用户数据；LaunchAgent 测试还需注入临时目录并关闭系统集成。

文档修改见[文档站维护](./docs)。维护者发版流程集中在 [RELEASE.md](https://github.com/Rememorio/AutoMAA/blob/main/RELEASE.md)；编码代理还应遵循 [AGENTS.md](https://github.com/Rememorio/AutoMAA/blob/main/AGENTS.md)。
