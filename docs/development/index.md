# 参与开发

构建 AutoMAA 需要 Apple Silicon Mac 和 Xcode 26（Swift 6.2）或兼容工具链，最低部署目标为 macOS 14。单元测试可以在未安装游戏、PlayCover 和 MAA 的环境中运行。只改文档请看[文档站维护](./docs)。

## 从源码运行

```bash
git clone https://github.com/Rememorio/AutoMAA.git
cd AutoMAA
swift test --parallel
./scripts/build-app.sh
open -n .build/AutoMAA.app --args --data-directory "$(mktemp -d)"
```

构建脚本使用当前 Xcode 选定的 macOS SDK，检查四个可执行文件的链接 SDK 版本。

**界面验收用最后一条命令启动。** `--data-directory` 将配置、日志和 LaunchAgent 文件放在临时目录，关闭系统定时任务同步和自动更新检查。直接双击开发版可能让日常定时任务改用开发版 Runner。

不同实例共用系统钥匙串。推送自动化测试用假凭据和模拟网络响应。

## 代码从哪里看

| 想改什么 | 从这里开始 |
| --- | --- |
| 客户端、账号和方案 | `Sources/AutoMAAKit/Models.swift` 定义结构，`ConfigurationValidation.swift` 做校验 |
| MAA 参数和生成文件 | `MAAConfigurationWriter.swift` 生成独立 Profile 与 Task |
| [远程状态](./remote-status)与控制 | `RemoteStatus.swift` 生成摘要，`RemoteServer.swift` 校验请求，`RemoteWeb/` 提供随 App 分发的网页 |
| 调度、重试和续跑 | `WorkflowRunner.swift` 管理执行顺序，`ExecutionRound.swift` 管理轮次 |
| SwiftUI 界面 | `Sources/AutoMAA/` 中的 `AppModel` 和共享样式 `Theme.swift` |
| 定时、资源验证、应用更新 | `AutoMAARunner`、`AutoMAAResourceProbe`、`AutoMAAUpdater` 三个独立入口 |
| 测试、构建和打包 | `Tests/AutoMAAKitTests/` 和 `scripts/` |

### 界面与交互

先读 [DESIGN.md](https://github.com/Rememorio/AutoMAA/blob/main/DESIGN.md) 和 [UX-CONTRACT.md](https://github.com/Rememorio/AutoMAA/blob/main/UX-CONTRACT.md)。方案页、总览和 macOS 菜单共用 `AppModel` 的运行状态，配置和调度逻辑放在 `AutoMAAKit`。

| 位置 | 职责 |
| --- | --- |
| `RootView.swift`、`InterfaceComponents.swift` | 主窗口工具栏、侧栏与方案/记录分栏 |
| `ActionControls.swift`、`ClipboardCopyButton.swift` | 图标与文字操作、尺寸稳定的复制反馈 |
| `SettingsPresentation.swift`、`SettingsView.swift` | 独立设置窗口、固定标题和内容高度适配 |
| `EntityEditorSheet.swift`、`PlanExecutionArrangement.swift` | 草稿表单、校验、取消与明确提交 |
| `ApplicationFeedback.swift` | 按所属窗口呈现普通操作反馈与保存错误 |

## 修改与验证

1. 外部贡献者从 fork 的分支发起 PR。按[贡献指南](https://github.com/Rememorio/AutoMAA/blob/main/CONTRIBUTING.md#验证改动)选择验证命令与隔离方式。
2. 修改账号切换、端口释放、断点、取消、任务参数或人工处理分类时，补充回归测试。LaunchAgent 测试同时使用临时目录和关闭系统集成的管理器。
3. 界面变更同步更新交互约定，完成[隔离界面验收](https://github.com/Rememorio/AutoMAA/blob/main/RELEASE.md#4-隔离界面验收)。发版步骤见 [RELEASE.md](https://github.com/Rememorio/AutoMAA/blob/main/RELEASE.md)。

### 检查定时进程的录屏权限

v0.20.0-beta.3 起，`AutoMAARunner --check-screen-capture` 只检查当前进程的录屏权限。已授权返回 0，未授权返回 1。检查跳过方案读取、游戏启动和权限申请。

验证定时环境时，在同一图形会话中用独立临时 LaunchAgent 启动已安装的 Runner，保留应用关联，只传 `--check-screen-capture`。验证后卸载并清理临时项。直接从终端执行可能反映终端的授权。

## 上游协议范围

任务生成参数与配置结构对照 [MaaCore v6.23.5](https://github.com/MaaAssistantArknights/MaaAssistantArknights/releases/tag/v6.23.5)、[MAA 集成文档](https://docs.maa.plus/zh-cn/protocol/integration.html) 和 [maa-cli v0.7.9](https://github.com/MaaAssistantArknights/maa-cli/releases/tag/v0.7.9) 的[任务 schema](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.9/crates/maa-cli/schemas/task.schema.json)与[连接 schema](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.9/crates/maa-cli/schemas/asst.schema.json)。临期理智药使用 `medicine_expire_days`，公招保留标签使用 `preserve_tags`。生成器省略已弃用的 `expiring_medicine`、`skip_robot` 和 `expedite_times`。

- 暂未接入 `SwitchTheme`、`OperProgress` 和 `StrongholdProtocol`。三星招聘许可保留量、基建副手换班、限时活动签到和回收站（`Recycle`）换班尚无配置入口，生成器也不会主动开启。
- 基建按方案列出的设施派发。自定义训练位参数由 MaaCore 解析外部排班 JSON。
- Profile 连接、额外资源加载顺序、回调与游戏日偏移需分别核对。下文链接保留相关行为的源码版本，便于复查。

## 工作流与上游接口

### 账号准备和恢复

`maa run` 通过 `-p` 选择客户端 Profile，从 `connection.address` 读取 MaaTools 地址。账号准备、日常任务和退出游戏都在任务文件中指定服务器。每个客户端生成一份 `CloseDown` 任务，退出后仍须确认进程已结束且端口已释放。

按客户端和账号生成 `StartUp` 任务，按需传入账号片段。设置 `start_game_enabled=false`，通过 `maa run --no-auto-reconnect` 执行，把重启交给 `WorkflowRunner`。带服务器参数的 `maa startup` 预设会启用 Core 内部重启，而 PlayTools 只能停止游戏。

| 场景 | 判定依据 |
| --- | --- |
| 切号时从设置页返回失败 | `StartupNavigationObservation` 要求本次完整回调依次确认 StartUp 和 AccountSwitchTask 开始、Settings 完成、返回账号选择页的 ProcessTask 失败、切号和任务链失败 |
| 自动重启 | 导航失败、连接异常和非作战超时共用每账号一次的机会。取消、匹配失败、人工处理提示和不完整或矛盾的导航证据均排除在导航恢复条件外 |
| 游戏内资源更新 | 普通时限届满时，`StartupUpdateObservation` 从完整日志确认仍在 `StartUp / GameStartUpdateOCR`，原命令从启动起总计最多等 10 分钟。取消和截图失败监测持续有效，耗尽时限后转人工确认 |

[maa-cli 启动预设](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/preset/mod.rs) · [MaaCore 启动任务](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Interface/StartUpTask.cpp) · [PlayTools 控制器](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Controller/PlayToolsController.cpp) · [AccountSwitchTask](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.19.0/src/MaaCore/Task/Miscellaneous/AccountSwitchTask.cpp)

### 命令日志与诊断

每次命令使用独立的临时 `MAA_STATE_DIR`，保留配置、引擎和资源路径。`MAACoreLog` 提供本次回调快照。账号准备及非作战任务失败或取消时，`MAACommandDiagnostics.swift` 从当前日志与轮转备份各读取末尾最多 256 KiB，脱敏后保留最多 64 KiB 的近期回调和错误，随后清理临时文件。

诊断摘要保留可读片段的首次异常、最后步骤和最终错误，标注截断、缺行和读取失败。成功、账号匹配、重试和断点各自依据执行结果与结构化回调判定。

[maa-cli 目录定义](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-dirs/src/lib.rs) · [Core 初始化](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/mod.rs)

### 常规关卡的开战前检查

1. `FightStageInspection` 使用隔离 Profile 的 `user_resource` 和 `Custom` 任务复用关卡页 OCR。生成节点使用专属名称，重置继承的动作、分支与子任务，模板匹配节点显式指定图片名。
2. 仅允许点击“前往上次作战”和返回终端导航。开始作战、全权委托节点只观察。只接受本次完整成功的 Custom 回调，禁止用 `Fight` 或 `times = 0` 探测。
3. 跟随常规关卡时，依次考虑游戏当前或上次常规关卡、账号恢复目标、方案备用关卡。剿灭前保存常规目标。按编号选关前检查本服 `StageActivityV2.json`，跳过已过期关卡并保留次数。
4. 已派发目标只在开战前明确选关失败时切换，包括 `StageNavigationTask` 失败或点击上次作战入口后导航失败。进入 `FightBegin`、出现战斗画面、超时或掉线都应停止换关。

`FightStageMemory.swift` 分别保存最近成功关卡、恢复目标和临时换关记录。待确认续跑保留已派发目标，即使关卡已过期。手动选中上次临时换到的关卡时，可手动设置账号常规目标解除恢复状态。

[MaaCore v6.18.0 的任务资源](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/resource/tasks/tasks.json) · [Custom 接口](https://docs.maa.plus/zh-cn/protocol/integration.html) · [maa-cli Profile 资源配置](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/config/asst.rs)

### 作战结算与理智

| 要判断什么 | 回调与处理 |
| --- | --- |
| 作战类型 | `ProcessTask` 开始处理 `EndOfAction` 或 `EndOfActionAnnihilation` 时记录类型，再关联掉落。有效周奖励进度也能识别剿灭。Core 的掉落插件早于 `SubTaskCompleted` |
| 完成次数 | `FightExecution.swift` 累加 `StageDrops.cur_times`，缺失时回查对应批次的 `FightTimes.series`，均未知则显示下限。maa-cli 摘要在开打时就会计数 |
| 关卡记忆 | 仅成功结算且类型和编号有效的常规作战更新记录。临时换关保留原目标 |
| 理智 | `SanityBeforeStage` 的 `current_sanity`、`max_sanity` 和 `report_time` 供总览估算。后续理智有变动时只显示上次读数。判断能否开战时，结合消耗和倍率核对单局所需理智 |

[MaaCore 作战理智回调](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.23.5/src/MaaCore/Task/Fight/FightTimesTaskPlugin.cpp) · [StageDropsTaskPlugin](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Fight/StageDropsTaskPlugin.cpp) · [AbstractTask 回调顺序](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/AbstractTask.cpp#L123-L151) · [StageNavigationTask](https://github.com/MaaAssistantArknights/MaaAssistantArknights/blob/v6.18.0/src/MaaCore/Task/Fight/StageNavigationTask.cpp) · [maa-cli 作战摘要](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/run/callback/summary.rs)

### 轮次与每周剿灭

- `WorkflowRunRequest.newRound` 开启新轮。`resume(roundID:)` 在操作客户端前校验方案与当前轮，历史用 `roundID` 关联多次尝试。`PlanContinuation.fightRecoveryItems` 供总览和方案页展示当前处理项。
- `FightRetryBudget` 在派发前保存次数上限，补打时扣除已确认次数和可能已执行的批次。旧记录缺少批次上界时保留全部未知余量。每次运行只统计当次确认的结算。
- `WeeklyAnnihilation.swift` 按客户端、账号、服务器和游戏周记录进度。派发时固定周标识，分别原子保存目标和周状态，写入失败即停止派发。只有完整回调确认入口失败且尚未开战才可安全跳过。结果不明时本周暂缓自动补打剿灭。
- `ExecutionState.prepareWeeklyAnnihilation` 保留本轮常规阶段和其他步骤。明确周奖励已满或手动确认才能记为完成。`WeeklyAnnihilationStore.confirmComplete` 在进程锁内重读并校验当周记录，只更新周状态。

每周从游戏日周一开始。[maa-cli v0.7.5 的服务器时间偏移](https://github.com/MaaAssistantArknights/maa-cli/blob/v0.7.5/crates/maa-cli/src/config/task/client_type.rs)已计入 04:00 刷新边界，官服、Bilibili、繁中服为 UTC+4，日服、韩服为 UTC+5，国际服为 UTC−11。
