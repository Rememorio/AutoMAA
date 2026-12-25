# 参与贡献

欢迎改进 AutoMAA 的代码、测试和文档。小修复可以直接发 Pull Request。新增任务类型、调整客户端生命周期、变更配置协议或大改界面，建议先开 Issue 讨论。

## 报告问题与提出建议

从 [GitHub Issues](https://github.com/Rememorio/AutoMAA/issues/new/choose) 选择表单。

| 想反馈什么 | 最有帮助的信息 |
| --- | --- |
| Bug | 复现步骤、预期与实际结果、“设置 → 关于”复制的诊断信息、出错步骤附近的日志 |
| 使用问题 | 想完成的操作、卡住的步骤、已试过的办法 |
| 功能建议 | 一个实际场景、现在的操作和希望得到的结果 |

能在 MAA 单独复现的游戏识别问题可直接向 [MAA](https://github.com/MaaAssistantArknights/MaaAssistantArknights/issues/new/choose) 反馈。来源不明时，描述现象即可。公开前请[检查日志和截图](https://rememorio.github.io/AutoMAA/reference/safety#分享日志与截图)。有泄露隐私或操作错误账号的风险时，请[私密报告](./SECURITY.md)。

## 准备开发

- [应用开发](https://rememorio.github.io/AutoMAA/development/)需要 Apple Silicon Mac、macOS 14+ 和 Swift 6.2 工具链。
- [文档开发](https://rememorio.github.io/AutoMAA/development/docs)使用 Node.js 22+。

外部贡献者请 fork 仓库，从最新 `main` 创建分支。

```bash
git clone git@github.com:<your-name>/AutoMAA.git
cd AutoMAA
git remote add upstream https://github.com/Rememorio/AutoMAA.git
git fetch upstream
git switch -c fix/short-description upstream/main
```

## 实现要求

- 用 SwiftUI 原生组件、动态颜色和 SF Symbols，支持深浅色、VoiceOver 与“减少动态效果”。改界面前先查 [DESIGN.md](./DESIGN.md) 和 [UX-CONTRACT.md](./UX-CONTRACT.md)，交互有变化时同步更新约定。
- 配置、参数生成和工作流逻辑放在 `AutoMAAKit`。外部进程须处理超时、取消和非零退出码。保持客户端串行、端口释放确认、成功断点和取消清理等[安全约束](./SECURITY.md#安全边界)。
- MAA 参数以上游集成文档和 MaaCore 接口为准，在 PR 里注明依据。MaaMacGui 供交互和推荐值参考。生成器仅使用有效字段。
- 改配置字段时一并检查默认值、Codable、生成器、UI、测试和配置文档。不兼容变更需递增 schema，说明备份方式和用户影响。
- 引入第三方依赖前先讨论收益、维护成本和分发影响。
- 用户可见的重要变化记入 [CHANGELOG.md](./CHANGELOG.md)。使用指南与版本说明的分工见[文档站维护](./docs/development/docs.md#信息架构)。

### 新增推送渠道

在 `AutoMAAKit` 中参考 `FeishuChannel.swift` 实现 `NotificationChannel`，声明 `PushProvider` 的唯一标识、表单字段、配置指南和凭据校验，并在 `PushProvider.all` 注册。标识用于配置、钥匙串和投递记录，发布后应保持稳定。

渠道只接收脱敏的 `PushMessage`。沿用公共设置页、Runner 和钥匙串，限制请求目标与重定向，把平台错误映射为固定提示。同步更新使用指南和联网说明。

- 自动化测试用假凭据和模拟响应，覆盖请求格式、消息长度限制、成功回执、限流、超时和错误脱敏。改动公共发送逻辑时，验证一个渠道失败不会影响其他渠道。
- 在 PR 中分开写明自动化测试结果和实际投递情况。有测试条件时，用自己的测试会话核对测试消息和运行摘要，注明接收端看到的结果。没有可用账号时，列出待验证项，方便其他人协助。请勿提交凭据、完整 Webhook 地址或含私人信息的截图。

## 验证改动

| 改动范围 | 提交前检查 |
| --- | --- |
| 所有改动 | `git diff --check` |
| Swift 代码 | `swift test --parallel` |
| SwiftUI、应用入口或系统集成 | 另运行 `./scripts/build-app.sh` |
| README 或文档 | `npm ci`、`npm run docs:build`、`./scripts/check-public-content.sh` |
| 打包脚本或发行结构 | `./scripts/verify-release.sh` |
| 应用更新清单的格式或生成规则 | `python3 -B scripts/test-update-feed.py`，并运行 `swift test --parallel` 检查客户端读取与通道选择 |

### 测试隔离

- 存储使用临时 `AppDirectories(root:)`。LaunchAgent 测试还需注入临时目录并关闭系统集成。
- 进程使用假 Bundle ID、测试专用端口和无副作用命令。自动化测试须独立于网络、游戏、已登录账号和用户数据，禁止连接默认 MaaTools 地址。
- SwiftUI 冒烟测试无论 Debug 还是 Release，都传入 `--data-directory <临时目录>`，或仅在独立 QA Bundle 中注入 `AUTOMAA_DEVELOPMENT_DATA_DIRECTORY`。
- 缺陷修复附回归测试，尤其注意账号切换、端口、断点、取消、任务参数和人工处理分类。
- UI 改动按[隔离界面验收](./RELEASE.md#4-隔离界面验收)检查。文档检查桌面、窄屏、导航和中文搜索。

确需真实游戏验证时，只使用有权操作的账号，在 PR 中说明范围与限制。公开记录须脱敏。编码代理另需遵循 [AGENTS.md](./AGENTS.md)。

## 提交 Pull Request

1. 每个 commit 解决一个问题。提交信息和 PR 标题都用 Conventional Commits，例如 `fix: release MaaTools port after cancellation`。
2. 检查暂存区，排除构建产物、DMG、用户配置、日志、凭据和未授权资产。版本号、tag 和 Release 由维护者按[发版指南](./RELEASE.md)管理。
3. 向 `main` 提交 PR，关联 Issue，写明行为变化、配置与安全影响、已验证和待验证项。UI 改动附深浅色前后截图，未完成时可发 Draft PR。
4. 评审期间继续推送到同一分支。仅在维护者要求时强推。外部贡献通过 PR 合入，维护者可直接维护 `main`。

## 许可证与署名

提交代码即表示你同意该贡献按仓库的 [MIT License](./LICENSE) 发布。第三方代码与资产必须保留原许可证和署名，并与本项目分发方式兼容。

AutoMAA 图标及角色相关视觉资产不属于 MIT License，详见 [Assets/README.md](./Assets/README.md)。不要加入来源或授权不明的图片、Logo、字体、音频或其他素材。
