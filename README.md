<div align="center">

<img src="./Assets/AutoMAA-logo.png" width="96" height="96" alt="AutoMAA Logo">

# AutoMAA

**直到日常变成一次运行。**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![GitHub Release](https://img.shields.io/github/v/release/Rememorio/AutoMAA)](https://github.com/Rememorio/AutoMAA/releases/latest)
[![Continuous integration](https://github.com/Rememorio/AutoMAA/actions/workflows/ci.yml/badge.svg)](https://github.com/Rememorio/AutoMAA/actions/workflows/ci.yml)

**[下载 AutoMAA](https://github.com/Rememorio/AutoMAA/releases/latest) · [首次配置](https://rememorio.github.io/AutoMAA/guide/getting-started) · [使用文档](https://rememorio.github.io/AutoMAA/)**

</div>

博士，今天刷什么？早上收菜换班，晚上刷 `1-7`、逛信用商店，周一再把剿灭排到前面。把早晚两班各存成一套方案，手动点 ▶，或设好时间让它到点出发。

AutoMAA 是 macOS 上的原生 [MAA](https://github.com/MaaAssistantArknights/MaaAssistantArknights) 工作流编排器。它依次启动《明日方舟》客户端、切换账号、调用 `maa-cli` 执行任务，等游戏关闭、连接释放后再启动下一个客户端。MaaCore 负责画面识别和游戏操作。

## 安排罗德岛的日常

- **同一批账号可以用多套方案**，自由搭配[理智作战、公开招募、基建、信用与购物、领取奖励](https://rememorio.github.io/AutoMAA/tasks/)，每套方案单独选账号、排顺序、设参数。
- **今日总览**显示预计理智、回满时间、本周剿灭进度和下次定时。每个方案可设多个时段，主 App 退出后也能[定时运行](https://rememorio.github.io/AutoMAA/guide/scheduling)。到点时请保持 Mac 唤醒、用户已登录。
- 中途停了，点 **[继续上次](https://rememorio.github.io/AutoMAA/guide/workflow#继续未完成的任务)** 就会跳过已完成的任务，用现有理智补打。每周剿灭进度按账号在方案间共享，运行记录可查每个账号的关卡、掉落和提醒。
- [v0.20.0-beta.8 预发布版](https://github.com/Rememorio/AutoMAA/releases/tag/v0.20.0-beta.8)支持[手机远程访问](https://rememorio.github.io/AutoMAA/guide/remote-access)。配对后可以查看进度、战报和下次定时，也可为单台设备授权运行、继续和安全停止。

## 使用条件

- Apple Silicon Mac，macOS 14 或更高版本。
- 单独安装 `maa-cli` 0.7.3+、MaaCore 和识别资源。
- 通过 PlayCover + MaaTools 连接游戏。使用 macOS 27.3 时先查看[截图兼容性说明](https://rememorio.github.io/AutoMAA/troubleshooting/common#游戏有画面但无法识别)。

官服、Bilibili、繁中服和韩服支持自动切换账号，韩服需要 MaaCore v6.16.8+。国际服和日服使用游戏当前登录的单个账号。

## 第一次运行

1. 按[安装指南](https://rememorio.github.io/AutoMAA/guide/installation)准备环境，下载并校验 DMG，将 AutoMAA 拖入“应用程序”。当前安装包采用临时签名，尚未经过 Apple 公证。若被拦截，在 Finder 中右键选“打开”，仍被拦截时按[首次打开说明](https://rememorio.github.io/AutoMAA/guide/installation#处理-apple-无法验证-提示)前往“系统设置 → 隐私与安全性 → 仍要打开”。
2. 手动完成游戏更新、登录和必要确认，记下 MaaTools 地址，退出游戏并结束其他 MAA 任务。
3. 按[首次配置](https://rememorio.github.io/AutoMAA/guide/getting-started)添加一个客户端和账号。选好方案，核对执行账号与资源消耗，点 ▶ 开始。第一次请在场观察，结束后到“运行记录”查看结果。

[常见问题](https://rememorio.github.io/AutoMAA/troubleshooting/common) · [更新应用与 MAA](https://rememorio.github.io/AutoMAA/guide/updates) · [备份配置](https://rememorio.github.io/AutoMAA/reference/configuration#备份与恢复) · [安全与隐私](https://rememorio.github.io/AutoMAA/reference/safety)

## 社区集成

在 Home Assistant 仪表盘查看方案进度和预计理智，或通过 AstrBot 在 QQ 里查询状态、订阅异常提醒。两项集成都需另行安装，详见[社区集成](https://rememorio.github.io/AutoMAA/integrations/)。

## 参与贡献

欢迎[提问、报错或提建议](https://github.com/Rememorio/AutoMAA/issues/new/choose)。报错时请附复现步骤、“设置 → 关于”里复制的诊断信息和已脱敏的相关日志。安全问题请[私密报告](./SECURITY.md)。

[从源码构建](https://rememorio.github.io/AutoMAA/development/) · [贡献指南](./CONTRIBUTING.md) · [更新日志](./CHANGELOG.md)

## 致谢与许可证

- [MAA / MaaCore](https://github.com/MaaAssistantArknights/MaaAssistantArknights) 提供任务协议、识别资源与游戏自动化能力。
- [maa-cli](https://github.com/MaaAssistantArknights/maa-cli) 提供命令行入口，管理 Core 与资源。
- [MaaMacGui](https://github.com/MaaAssistantArknights/MaaMacGui) 为 macOS 交互设计与部分推荐值提供参考。
- [PlayCover](https://github.com/PlayCover/PlayCover) 与 MaaTools 贡献者提供当前的游戏连接环境。

AutoMAA 是独立社区项目，与 MAA 官方及《明日方舟》各运营方无隶属、合作或背书关系。各上游项目适用各自的许可证和用户协议。

源代码与文档采用 [MIT License](./LICENSE)。**Logo、应用图标、总览插画与宣传视觉资产不属于 MIT 授权范围**，仅用于识别和介绍本项目。Logo、图标与总览插画为艾雅法拉的非官方二次创作，角色相关权利归原权利人所有。详见[视觉资产说明](./Assets/README.md)。
