# 读取运行状态

从 v0.20.0-beta.7 起，在 Mac 上保存配置后，即使主窗口已关闭，也可以用随 App 分发的 Runner 读取状态。按[从源码运行](./index#从源码运行)构建后，在仓库根目录执行以下命令。

```bash
./.build/AutoMAA.app/Contents/MacOS/AutoMAARunner --status
```

默认读取当前用户的 AutoMAA 数据。开发测试时用 `--status --data-directory <目录>` 指向已保存测试配置的隔离目录，目录须为绝对路径。

命令按需读取已保存的配置、运行记录、断点和进程锁。它不会启动游戏、开启网络监听或重建配置文件。成功时标准输出包含一个 JSON 对象。若配置缺失、版本不兼容或运行数据损坏，命令以非零状态退出。调用方应提示状态不可用，避免把失败视为空闲。

## 版本与时间

以下是没有方案和运行记录时的示例。

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-09-01T02:30:00Z",
  "busy": false,
  "plans": [],
  "history": []
}
```

`schemaVersion` 独立于本地配置的版本。版本 1 的客户端应忽略新增字段，遇到未知版本或无法识别的状态时暂停控制。所有时间均为 ISO 8601 UTC 字符串。下文以 `?` 标出的字段在无值时省略。

- `generatedAt` 是本次读取时间。当前任务最近一次更新的时间见 `active.updatedAt`。
- `busy` 表示运行锁被占用或无法确认可用。即使缺少 `active`，也应等待 `busy` 恢复为 `false` 再发起运行。
- `active?` 仅在当前运行身份与进程锁匹配时出现。安全停止须指定其 `id`。
- `history` 按开始时间从近到远列出最多 20 次有运行和方案标识的历史运行。独立维护和手动处理记录不单列。
- `plans` 按已保存的方案顺序排列。操作前请重新获取状态并核对标识，实际执行仍须通过 Runner 的校验。

## 方案

| 字段 | 含义 |
| --- | --- |
| `id`、`number` | 方案 UUID 和从 1 开始的显示序号。排序变化会改变序号 |
| `accountCount`、`tasks` | 方案包含的已启用账号数和按执行顺序排列的任务类型名称 |
| `nextRunAt?` | 根据 Mac 上的定时设置推算的下次运行时间。未启用或计划无效时省略，实际唤起取决于系统和后台任务状态 |
| `ready` | 当前配置通过该方案的运行前检查。开始或继续还需核对占用状态和轮次 |
| `canStart` | 配置允许开新一轮。若同时存在 `restartRoundID`，须先确认重新开始 |
| `resumeRoundID?` | 可以继续的本轮 UUID。继续时须原样传入，并跳过已完成项 |
| `restartRoundID?` | 仍有未完任务、可另开一轮时需要确认的原轮次 UUID |
| `needsReview` | 剩余作战都需要人工判断才能继续。请在 Mac 上核对结果 |
| `sanity` | 最近 24 小时内仍可靠的理智读数。每项含方案内账号序号 `accountNumber`、实测值 `current`、上限 `maximum` 和采集时间 `observedAt`。`estimatedCurrent` 是截至 `generatedAt` 的自然恢复估算，`fullAt` 是预计回满时间 |

`sanity[].accountNumber` 按方案内当前启用的账号顺序从 1 编号。缺少可靠读数的账号仍占用序号，因此返回的序号可能不连续。启停或重排账号后，序号可能变化，请勿用它关联旧战报或跨轮次追踪同一账号。

## 当前与历史运行

| 字段 | 含义 |
| --- | --- |
| `id`、`planID`、`planNumber?` | 运行 UUID、方案 UUID 和该方案在当前配置中的序号。删除方案后序号会缺失 |
| `startedAt`、`updatedAt` | 首条记录和最近一次进度或结束事件的时间。尚无记录时使用运行锁的写入时间 |
| `outcome` | `running` 进行中、`completed` 完成、`partial` 部分完成、`failed` 失败、`stopped` 已停止、`interrupted` 缺少结束记录 |
| `phase`、`progress` | Runner 阶段和 0 到 1 的进度。判断运行结果请使用 `outcome` |
| `accountNumber?`、`accountCount?`、`task?` | 当前方案内从 1 开始的账号序号、账号总数和当前任务类型名称 |
| `completedSteps`、`totalSteps?`、`unexecutedSteps?` | 已完成步数、总步数和未执行步数。运行中总数按当前配置估算，历史以运行汇总为准 |
| `failedSteps?`、`unconfirmedSteps?` | 运行结束时失败的步骤数和作战结果未确认的步骤数。仅在 `history[]` 有运行汇总时提供，计数为 0 时也会返回 |
| `stepSummary?`、`hasReport` | 结束时的步骤汇总文案，以及是否可以用本次运行的 `id` 读取战报。当前运行和缺少账号详情的旧记录没有战报 |
| `needsAttention`、`reason?` | 是否需要查看，以及可用的简要原因。原因来自预定义文案 |
| `stale` | 当前运行尚无进度记录、时间异常或超过 5 分钟未更新。历史中表示缺少结束记录 |
| `stopping` | 当前运行已收到停止请求。清理期间请等待刷新，历史中恒为 `false` |

当 `unconfirmedSteps > 0` 时，可以提醒用户核对作战结果。续跑结束时，这个数可能包含本轮此前仍未确认的步骤。字段缺失表示计数未知。无需执行或已人工处理的步骤也不计入 `completedSteps`，因此不能用总步数减去已完成步数推算失败数。

`phase` 的取值为 `idle`、`preparing`、`updating`、`launching`、`switchingAccount`、`runningTask`、`closing`、`attention`、`cancelled`、`completed`、`failed`。尚无记录时阶段显示为 `preparing`，进度和已完成步数暂记为 0，`stale` 为 `true`。长时间作战可能没有新进度。单凭 `stale` 不能推断运行已结束。

## 配对网页接口

开启[远程访问](../guide/remote-access)后，页面与接口使用同一个来源。接口要求 `X-AutoMAA: 1`，POST 还要求匹配的 `Origin` 与 `Content-Type: application/json`。无跨站授权。所有 API 响应都禁止缓存。

| 请求 | 行为 |
| --- | --- |
| `POST /api/v1/pair` | 提交 `code` 和设备名 `name`，权限由 Mac 生成配对码时决定。HTTPS 设置仅限当前主机的 `Secure`、`HttpOnly`、`SameSite=Strict` Cookie。本机试用返回 `token`，当前标签页通过 `Authorization: Bearer` 携带 |
| `GET /api/v1/status` | 返回 `status`（上面的 JSON 对象）、`device`（`name`、`canControl`）和短期有效的 `revision` |
| `GET /api/v1/reports/{id}` | 按运行 UUID 读取一份战报。已配对的只读设备也可访问。运行不在最近 20 条历史中或没有战报时返回 `404` |
| `POST /api/v1/command` | 需要控制权限。传入 `action`、`planID`、最近看到的 `revision` 和本次操作唯一的 `requestID`，标识均为 UUID |
| `POST /api/v1/logout` | 传入空对象，撤销当前设备授权 |

`start` 在有未完成轮次时需要带上 `roundID = restartRoundID`，否则省略。`resume` 需要 `roundID = resumeRoundID`。`stop` 需要 `runID = active.id`。只应提交本次状态允许的操作。进度变化不影响同一次运行的停止确认。

`202` 表示请求已受理，结果以随后获取的状态为准。`401` 需重新配对，`403` 表示来源、配对码或权限不符合要求，`409` 表示状态变化或重复提交，`429` 表示达到配对限制，`503` 表示当前无法读取数据或执行操作。控制请求遇到超时、断网或状态冲突时，先刷新并让用户确认，勿自动重试。

### 战报字段

仅在用户展开战报时请求详情。`carried` 是此前已处理且本次没有新结果的账号数，`commonTasks` 是下列账号在本次共同完成的任务。`accounts` 优先列出需要处理的账号，每项包含以下字段。

| 字段 | 含义 |
| --- | --- |
| `number`、`server` | 运行时的方案内账号序号和服务器名称 |
| `resolved`、`total` | 已处理步数和总步数。已处理包括无需执行和已人工处理的步骤 |
| `alerts`、`tasks`、`battles` | 待处理提示、除共同任务外已完成的任务、作战结算摘要，均为字符串数组 |
| `drops` | 最多三项已识别的主要掉落，每项包含名称 `name` 和数量 `quantity` |
| `sanity?` | 根据本次可靠读数估算的结束时理智 `current`、上限 `maximum` 和预计回满时间 `fullAt`，不会随查询时间变化 |

## 隐私边界

状态与战报使用方案、运行和轮次 UUID，账号仅显示方案内序号。它们不提供方案或账号自定义名称、账号匹配片段、客户端和账号 UUID、路径、凭据、原始日志或截图。`--status` 和 `GET /api/v1/status` 不含掉落明细。战报只返回结构化结果，请只配对可信设备。
