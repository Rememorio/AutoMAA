# 数据与配置

在“设置 → 通用 → 数据与隐私”中点击文件夹图标“打开配置目录”。默认目录为 `~/Library/Application Support/AutoMAA`。

## 修改与保存

| 修改内容 | 何时生效 |
| --- | --- |
| 任务参数、启用状态、执行顺序和全局设置 | 自动保存。切换参数模式或停用任务时保留自定义值 |
| 客户端、账号和执行安排 | 在编辑窗口点击“添加”“保存”或“应用”。取消时保留原配置 |

保存失败时按提示修正并重试。运行期间相关配置只读，等运行和清理结束后再修改。

## 备份与恢复

**备份**时，先暂停相关方案的定时，结束运行并退出 AutoMAA。备份数据目录时排除 `Remote/`，妥善保存其余文件，再打开应用恢复定时。

### 恢复备份或换 Mac

1. 暂停定时并关闭远程访问，结束运行并退出 AutoMAA。另存现有数据，再把备份放回原位置。不要恢复 `Remote/`，以免旧授权重新生效。需要访问时请重新配对。
2. 用兼容版本打开 AutoMAA，核对游戏应用、`maa-cli` 和自定义排班文件的路径，检查连接、账号范围和任务参数。
3. 换 Mac 后，使用飞书群推送的用户还需[重新配置机器人](../guide/scheduling#飞书群推送)。手动跑通方案后再开启定时。

### 配置版本不兼容时

从 AutoMAA v0.13.0 起，配置格式为 schema v7。遇到其他版本（包括 v6 及更早版本）、缺少必要字段或文件损坏时，应用会先创建 `config-schema-v*.backup.json`，再恢复空配置。后台 Runner 会报错退出，保留原文件。

看到恢复提示后，先保留备份。可以用兼容版本读取旧配置，或在当前版本重新添加客户端和账号，再检查方案与定时。

## 文件用途

| 文件或目录 | 内容 |
| --- | --- |
| `config.json` | 客户端、账号、方案和设置 |
| `execution-state.json` | 方案当前轮的标识、开始时间、当日轮数、成功断点及分阶段作战进度 |
| `fight-stage-memory.json` | 各账号的常规关卡与恢复状态 |
| `account-sanity.json` | 最近识别的理智、上限、时间和能否继续估算 |
| `weekly-annihilation.json` | 每个客户端、账号和服务器的游戏周剿灭进度，跨方案共享 |
| `history.json` | 运行结果、按账号汇总的战报、所属轮次和 MAA 更新详情，包括之前各轮未确认的作战 |
| `Logs/` | 最近 30 次运行的 maa-cli 诊断输出，以及 Runner 与定时运行日志 |
| `push-feishu.json` | 最近一次飞书运行推送的凭据标识、时间和投递结果，不含消息正文 |
| `Remote/` | [远程访问](../guide/remote-access)的地址、端口、钥匙串条目标识、配对码摘要、设备名称、权限、到期时间、令牌摘要与服务锁。独立于配置协议 |
| `release-notes.json` | 更新说明缓存和阅读状态 |
| `maa-maintenance.json` | 最近一次尝试完整更新 MAA 的时间 |
| `Updates/` | 已下载、待安装的 AutoMAA 更新 |
| `update-result.json` | 应用读取后即删除的更新结果 |
| `MAA/profiles/`、`MAA/tasks/` | AutoMAA 生成的 MAA 配置与任务文件 |

请在界面中改参数，手动修改的生成文件会在下次生成时被覆盖。删除方案或账号时，AutoMAA 只清理能确认归属的生成文件。

## 检查配置字段

下表列出排查时常用的字段。完整结构见 [Models.swift](https://github.com/Rememorio/AutoMAA/blob/main/Sources/AutoMAAKit/Models.swift)。

| 字段 | 含义 |
| --- | --- |
| `notifications.importantEventsEnabled` | 重要通知开关，另需 macOS 授权 |
| `notifications.channels.feishu` | v0.20.0-beta.4 起记录推送开关、订阅事件和本机钥匙串条目标识。缺省时关闭 |
| `systemScreenCapture` | v0.20.0-beta.1 起按客户端保存。开启时为 `true`，账号准备、关卡检查与任务使用 `MacSCK` 截图。关闭时省略。两种方式都由 MaaTools 操作游戏 |
| `applicationUpdates.automaticallyDownloadsUpdates` | 空闲时下载 AutoMAA 更新，安装前需确认重启 |
| `maaUpdates.automaticallyUpdatesCoreAndResources` | 空闲时[自动更新 MAA](../guide/updates#自动更新-maa) |
| `schedule.rules` | 星期、小时和分钟。同一天可设多个不同时段 |
| `stageStrategy` | `gameCurrentOrLast` 跟随游戏、`rememberedRegular` 跟随常规关卡、`fixed` 固定关卡 |
| `fallbackStage` | 方案的[备用关卡](../tasks/fight#备用关卡)，留空关闭 |
| `weeklyAnnihilation.enabled` | 每周优先剿灭，默认关闭，两种参数模式均可用 |
| `weeklyAnnihilation.startDay` | 本游戏周开始尝试剿灭的星期，取 `monday` 至 `sunday`，默认 `monday` |

## 分享配置前

配置和备份含账号匹配片段、显示名称和本机路径。报告问题时只截取相关部分，按[分享日志与截图](./safety#分享日志与截图)检查隐私信息。
