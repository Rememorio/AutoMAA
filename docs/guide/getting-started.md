# 首次配置

博士，第一次先带一个账号出发。准备好 [MAA 和游戏客户端](./installation)，选一套日常方案，手动跑通后再加账号、开定时。

## 检测 MAA 环境

点击左下角“设置”或按 `⌘,`，进入“MAA 环境”。确认 `maa-cli` 路径，点击“检测环境”。能看到 maa-cli 与 MaaCore 的版本就可以继续。

通过 Homebrew 安装的路径通常是 `/opt/homebrew/bin/maa`。找不到时请[检查安装路径](../troubleshooting/common#找不到-maa-cli)。

## 添加客户端

1. 在“今日总览”点“添加客户端…”。已有客户端时，在“客户端与账号”中点击中列上方的加号。
2. 点“自动发现…”，从 PlayCover 列表中选择游戏。核对服务器与游戏应用。找不到时，用“选择应用…”手动选择游戏的 `.app`。
3. 点“检查配置”。如有提示，展开“连接详情”，核对 MaaTools 开关和地址，再点“重新检查”。
4. 点“添加”保存。以后选中客户端，点击铅笔图标就能修改。

<figure class="guide-screenshot">
  <img class="theme-shot theme-shot-light" src="../assets/screenshots/client-editor-light.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="添加客户端窗口中的自动发现、选择应用和检查配置入口" />
  <img class="theme-shot theme-shot-dark" src="../assets/screenshots/client-editor-dark.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="添加客户端窗口中的自动发现、选择应用和检查配置入口" />
  <figcaption>v0.19.0 添加客户端。可自动发现游戏、手动选择应用和检查配置。</figcaption>
</figure>

::: details 手动填写连接详情
- **服务器与 Bundle ID** 应与游戏应用一致。自动发现支持标准安装位置中的简中官服、繁中服、国际服、日服和韩服，其他情况可手动选择。
- **MaaTools 地址** 填游戏窗口显示的本机地址，常见值为 `127.0.0.1:1717`。
- **MAA Profile** 是客户端的独立配置名。每个客户端各用一个，例如 `client-cn`、`client-jp`。仅大小写不同的名称视为重名。如果提示与已有的 JSON 或 YAML 文件重名，请更换 Profile 名称，保留原文件。
- **截图方式** 默认使用 maa-cli 的 PlayCover 配置。macOS 27.3 上如遇截图问题，查看[系统屏幕捕捉](../troubleshooting/common#游戏有画面但无法识别)和[录屏权限](../troubleshooting/common#录屏权限与更新后重新授权)。这两项分别从 v0.20.0-beta.1 和 beta.3 开始提供。
:::

## 添加账号

在“客户端与账号”中选中刚添加的客户端，点右上角的人物加号“添加账号”。填一个好认的名称，确认参与的方案，点击“添加”。

**只启用一个账号时，匹配片段可以留空。** 先在游戏里登录目标账号，完成验证码或协议确认，再退出游戏。AutoMAA 不保存游戏密码。

| 服务器 | 同一客户端可启用的账号 |
| --- | --- |
| 官服、Bilibili、繁中服 | 多个，支持自动切换 |
| 韩服 | MaaCore v6.16.8 起支持多个 |
| 国际服、日服 | 一个，使用游戏当前登录的账号，匹配片段留空 |

要在同一客户端切换多个账号，先看[多账号设置](#添加第二个账号)。

## 选择日常方案

| 模板 | 适合什么时候用 | 包含的任务 |
| --- | --- | --- |
| 轻量日常 | 游戏里已经排好班，想按队列轮换 | 理智作战、公开招募、基建队列轮换、领取奖励 |
| 完整日常 | 想让 MAA 搭配干员，顺便逛信用商店 | 理智作战、公开招募、基建常规换班、信用与购物、领取奖励 |

选中方案后，先做三件事。

1. 点中列顶栏的**日历按钮**，在“执行安排”里选择“指定账号”，只勾选这次要跑的账号，保持定时关闭，点“应用”。选“所有已启用账号”会自动包含以后新增的启用账号。
2. **勾选要执行的任务**，拖动调整顺序。想先试试连接和领奖，可以只勾选“领取奖励”。
3. 点击任务名，在右栏查看[任务参数](../tasks/)，**核对资源消耗**。首次作战建议关闭“吃理智药”“吃源石”和“更多作战设置”里的“吃临期理智药”。启用购物时也请核对购买顺序和黑名单。

<figure class="guide-screenshot">
  <img class="theme-shot theme-shot-light" src="../assets/screenshots/task-settings-light.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="完整日常的账号数量、定时、五项任务及理智作战的关卡和每周剿灭设置" />
  <img class="theme-shot theme-shot-dark" src="../assets/screenshots/task-settings-dark.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="完整日常的账号数量、定时、五项任务及理智作战的关卡和每周剿灭设置" />
  <figcaption>v0.18.0 方案任务设置。中列显示三个账号在各任务上的进度，右栏可编辑选中任务的参数。</figcaption>
</figure>

## 运行并确认结果

1. 结束其他 MAA 任务，**完全退出相关游戏客户端**。目标游戏已打开或连接端口被占用时，整轮都无法开始。
2. 回到“今日总览”，核对方案和执行账号。**点击账号头像只切换查看内容，▶ 会运行方案选定的全部账号。** 想改范围，回到“执行安排”。
3. 点方案名旁的 **▶ 开始新一轮**。如果按钮不可用，点“检查配置”按提示处理。
4. 第一次请留在 Mac 旁，确认账号正确、任务按顺序执行、游戏最后正常关闭。打开“运行记录”，选中本次运行查看[每个账号的结果和掉落](./workflow#查看运行记录)。

需要中途停下时，点“安全停止”或按 `⌘.`，等待游戏关闭、连接释放。有剩余任务时可点 **↻ [继续上次](./workflow#继续未完成的任务)**。

跑通了！接下来可以[安排每周定时](./scheduling)，也可以给其他账号配一套不同的日常。

## 添加第二个账号

同一客户端启用多个账号时，为每个账号填写登录页上可见、能唯一识别它的短片段。添加新账号时，可以在同一个窗口补填已有账号的片段。

- 选择能区分账号的部分，例如手机号末四位。韩服使用邮箱中可见且不含星号的片段。请勿填写完整手机号、密码或验证码。
- 缺少片段的账号会被跳过。片段重复时需要修改。若一个片段包含另一个，选用较短片段的方案会在运行前提示更换。
- 第一次切号请观察游戏登录页，确认选中了目标账号。遇到问题可按[多账号匹配失败](../troubleshooting/common#多账号匹配失败)排查。

<figure class="guide-screenshot">
  <img class="theme-shot theme-shot-light" src="../assets/screenshots/account-editor-light.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="添加第二个账号时，表单同时显示新账号与已启用账号的匹配片段输入框" />
  <img class="theme-shot theme-shot-dark" src="../assets/screenshots/account-editor-dark.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="添加第二个账号时，表单同时显示新账号与已启用账号的匹配片段输入框" />
  <figcaption>v0.18.0 添加账号。在同一窗口为新账号和已有账号填写各自的匹配片段。</figcaption>
</figure>

在“客户端与账号”中拖动客户端或同一客户端内的账号即可排序，右键菜单也能调整顺序。顺序对使用这些账号的所有方案生效。选中账号可查看参与的方案、常规关卡、本周剿灭和最近三次运行。

<figure class="guide-screenshot">
  <img class="theme-shot theme-shot-light" src="../assets/screenshots/client-settings-light.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="主账号详情中的常规恢复目标、本周剿灭、参与的方案和最近运行" />
  <img class="theme-shot theme-shot-dark" src="../assets/screenshots/client-settings-dark.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="主账号详情中的常规恢复目标、本周剿灭、参与的方案和最近运行" />
  <figcaption>v0.18.0 客户端与账号。选中主账号后可查看常规恢复关卡、周奖励状态和最近两次运行。</figcaption>
</figure>

## 认识主窗口

点击侧栏顶部的 AutoMAA 返回“今日总览”。点击方案名切换方案，点击定时卡调整时间。运行期间可点“查看运行”追踪进度。配置保存失败时，修正问题后点“重试保存”。

“需要处理”列出中断的作战、配置问题和定时异常。“最近运行”显示最近三次结果，点一条即可查看详情。看到 5★ 或 6★ 提醒时，记得去[公开招募](../tasks/recruit)看看是哪组标签。

<figure class="guide-screenshot">
  <img class="theme-shot theme-shot-light" src="../assets/screenshots/overview-light.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="完整日常的三个账号、最早预计回满时间、本周剿灭、下次定时和最近运行" />
  <img class="theme-shot theme-shot-dark" src="../assets/screenshots/overview-dark.webp" width="2360" height="1560" loading="lazy" decoding="async" alt="完整日常的三个账号、最早预计回满时间、本周剿灭、下次定时和最近运行" />
  <figcaption>v0.19.0 今日总览。选择“全部”可比较方案内的账号，点击账号名可查看个人进度。</figcaption>
</figure>

## 查看账号的理智与剿灭

多个账号时，选择“全部”找出哪个账号最早回满，点击头像查看单个账号。

- **理智**按最近一次识别的读数和上限估算，每 6 分钟恢复 1 点。超过上限时保留原值。读数满 24 小时，或任务可能改变理智且尚未重新识别时，只显示上次读数。手动打过关或吃过药后，以游戏内数值为准。
- **本周剿灭**按账号所在服务器的游戏周统计，同一账号在不同方案中共享[每周进度](../tasks/fight#优先完成本周剿灭)。
- **下次定时**属于整个方案。如果预计会提前回满，卡片会显示相差多久，方便调整出发时间。
