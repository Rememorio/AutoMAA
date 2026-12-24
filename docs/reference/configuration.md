# 数据与配置

在“设置 → 通用 → 数据与隐私”中点击文件夹图标“打开配置目录”，即可找到 AutoMAA 的本机数据。默认位置：

```text
~/Library/Application Support/AutoMAA
```

## 修改与保存

任务参数、启用状态、执行顺序和全局设置会自动保存。切换 MAA 推荐参数与自定义参数、停用任务，都会保留已有自定义值。保存失败时提示会保留，并提供重试入口。

客户端、账号和执行安排使用独立编辑窗口，需要点击“添加”“保存”或“应用”后才生效；取消保留原配置。校验失败时可在原窗口修正并重试。运行期间相关配置只读，等待停止和清理完成后再修改。

从 v0.20.0-beta.1 起，“连接详情”中的“使用系统屏幕捕捉”按客户端保存。启用后，`systemScreenCapture` 为 `true`，常规任务与关卡预检共用 `connection.config = "MacSCK"`。关闭时省略该参数，已有配置保持原行为。两种方式都使用 PlayCover 连接和 MaaTools 操作游戏。

复制配置目录路径或诊断信息后，原按钮会短暂显示“已复制”及具体对象名称。反馈不会增加新行或改变窗口大小。

## 备份与恢复

1. 暂停相关方案的定时，结束正在运行的流程并退出 AutoMAA。
2. 复制整个数据目录，妥善保存；备份完成后可重新打开 App 并按需恢复定时。
3. 恢复时也先暂停定时、结束运行并退出 App，另行保留现有数据，再将备份放回原位置。
4. 使用兼容版本打开 AutoMAA，检查客户端路径、连接和方案配置。手动验证后再启用定时。

换到另一台 Mac 时，游戏应用、自定义排班文件和 maa-cli 的路径可能不同，不能只复制配置就直接运行。

### 配置版本不兼容时

当前使用 schema v7（自 AutoMAA v0.13.0 起），每周剿灭默认关闭，开始日默认周一。schema v6 及更早版本、缺少必要字段或损坏的配置不自动迁移：图形界面会先创建 `config-schema-v*.backup.json`，再恢复空配置；后台 Runner 只报告错误并退出。升级前请备份配置，并在重新配置后确认账号范围、任务参数和定时。

遇到恢复提示时先保留备份，根据提示重新配置，不要删除唯一副本。备份仍包含账号片段和本机路径，分享前需要脱敏。

## 文件用途

| 文件或目录 | 内容 |
| --- | --- |
| `config.json` | 客户端、账号、方案和设置 |
| `push-feishu.json` | 最近一次飞书运行推送的凭据标识、时间和投递结果，不含消息正文 |
| `execution-state.json` | 各方案当前轮身份、开始时间、当日轮数、成功断点及本轮作战的分阶段进度 |
| `fight-stage-memory.json` | 每个账号记录的常规关卡与恢复状态 |
| `account-sanity.json` | 按客户端与账号保存最近识别的理智、上限、识别时间和能否继续估算 |
| `weekly-annihilation.json` | 按客户端、账号、服务器与游戏周保存的剿灭状态；参与方案共享，独立于轮次断点 |
| `history.json` | 历次运行的结果、所属轮次及 MAA 更新详情。开始新轮后，上次未确认的常规作战可在历史中查看 |
| `release-notes.json` | 更新说明缓存和阅读状态 |
| `maa-maintenance.json` | 最近一次完整 MAA 更新尝试时间 |
| `Logs/` | 最近 30 次 maa-cli 诊断输出，以及 Runner 与定时运行输出 |
| `Updates/` | 已下载、待安装的 AutoMAA 更新 |
| `update-result.json` | App 读取后即删除的一次性更新结果 |
| `MAA/profiles/`、`MAA/tasks/` | AutoMAA 生成的 MAA 配置与任务文件 |

日常修改优先使用界面。`MAA/` 下的文件会重新生成，不应手工编辑；删除方案或账号时，只清理能够确认由 AutoMAA 生成的文件。

## 检查配置字段

以下用于排查配置或参与开发，完整结构以 [Models.swift](https://github.com/Rememorio/AutoMAA/blob/main/Sources/AutoMAAKit/Models.swift)为准。

| 字段 | 含义 |
| --- | --- |
| `notifications.importantEventsEnabled` | 希望接收重要通知；macOS 是否授权仍由系统单独控制 |
| `notifications.channels.feishu` | 可选。记录开关、订阅事件和本机钥匙串条目标识。旧配置缺少此项时关闭推送。迁移到其他 Mac 后请[重新配置机器人](../guide/scheduling#飞书群推送) |
| `applicationUpdates.automaticallyDownloadsUpdates` | 空闲时自动准备 AutoMAA 更新，不代表允许静默重启 |
| `maaUpdates.automaticallyUpdatesCoreAndResources` | 空闲时自动维护 MAA；具体时机见[更新指南](../guide/updates#自动更新-maa) |
| `schedule.rules` | 方案的星期集合、小时和分钟；同一星期可配置多个时间，星期与时间完全相同的规则会被拒绝 |
| `stageStrategy` | `gameCurrentOrLast` 跟随游戏、`rememberedRegular` 跟随常规关卡（开战前识别，记录用于恢复）、`fixed` 固定关卡 |
| `fallbackStage` | 备用关卡，留空关闭。缺少常规目标、活动关卡已过期或确认选关失败且尚未开战时，可尝试一次。已过期的备用关卡也会跳过。账号原有的关卡记录会保留。 |
| `weeklyAnnihilation.enabled` | 开启本方案的每周优先剿灭；独立于 MAA 参数模式，默认关闭 |
| `weeklyAnnihilation.startDay` | 本游戏周开始尝试剿灭的星期，取 `monday` 至 `sunday`，默认 `monday`；未满时后续运行继续补打 |

关卡恢复状态独立于方案保存，行为见[理智作战](../tasks/fight)。方案使用自己的任务参数，账号不保存另一份任务配置。

## 分享配置前

AutoMAA 不保存游戏密码或验证码，但账号匹配片段、显示名称和路径仍可能识别个人。不要直接上传整个目录；问题报告通常只需要相关日志和已脱敏的配置片段，见[安全与隐私](./safety)。
