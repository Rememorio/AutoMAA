# 文档站维护

`docs/` 使用 VitePress，通过 GitHub Actions 部署到 GitHub Pages。直接编辑对应 Markdown 文件即可。

## 本地预览

在仓库根目录使用 Node.js 22 或更高版本。

```bash
npm ci
npm run docs:dev
```

发布前构建并预览生产版本。

```bash
npm run docs:build
./scripts/check-public-content.sh
npm run docs:preview
```

构建会检查页面链接和截图格式。改标题时保留旧锚点或更新所有入站链接。新增页面时同步更新 `.vitepress/config.mts` 的导航。预览时检查桌面与窄屏、深浅色、键盘焦点和中文搜索。

## 信息架构

| 位置 | 回答的问题 |
| --- | --- |
| 根目录 `README.md` | 这是什么、适不适合我、怎样开始、去哪里求助或贡献？ |
| `guide/installation`、`guide/getting-started` | 需要准备什么，怎样跑通第一套方案？ |
| `guide/workflow`、`guide/scheduling`、`guide/updates` | 日常怎样运行、续跑、定时和维护？ |
| `tasks/` | 每项任务怎样选择，参数有什么影响？ |
| `troubleshooting/` | 这个现象是什么原因，下一步该做什么？ |
| `reference/` | 数据存在哪里，怎样备份，有哪些安全与隐私边界？ |
| `development/`、`CONTRIBUTING.md` | 如何构建、修改、验证并提交贡献？ |
| `about/`、`Assets/README.md` | 上游分工、致谢和资产授权是什么？ |
| `CHANGELOG.md`、`RELEASE.md` | 版本有哪些变化，维护者怎样发布？ |

同一项用法只在一处展开，其他页面直接链接。首次配置带读者跑通一个账号，参数选择留给任务页，故障处理按界面提示或日志关键词组织。

## 公开内容

- **先写操作和结果**，用界面上的原词指出入口。选项多时，用例子或表格比较。涉及消耗、账号范围和对外发送数据时，把后果写在确认操作之前。
- **保留能影响选择的限制**，写清触发条件和解决办法。版本沿革放进更新日志，工程依据放在开发指南，界面验收放在发版指南。
- **对照实现核对术语、默认值和限制**。公开内容去除协作背景、私人信息和临时验收记录。测试结果放在 PR 或 CI 中，Release Notes 另用 `./scripts/check-public-content.sh <文件>` 检查。

### 版本与发布

README 保留系统和依赖的最低版本。截图、具体 AutoMAA 版本说明和配置协议历史放在专项文档。

文档站跟随 `main`。主分支包含未正式发布的功能时，在首页和受影响的入门指南标明版本范围，链接最近正式版 tag 下的说明。正式发布时核对下载入口、文档、版本提示和截图。

## 品牌资源

README、文档站、应用侧栏与关于页统一使用 `Assets/AutoMAA-logo.png`，相框外保持透明，直接适配深浅色页面。`Assets/AutoMAA-icon.png` 是带渐变底色的圆框版本，仅用于 macOS 应用图标。替换后运行 `./scripts/build-icon.sh` 生成 `Assets/AutoMAA.icns`。

文档站首页与导航使用 `docs/public/automaa-logo.webp`，网站图标使用 `favicon.png`，分享预览使用 `og.png`，均从透明 Logo 派生。更换 Logo 时同时更新这些文件，保留透明通道，避免引用应用图标或遗留旧品牌图。网页 Logo 使用无损 WebP。图片尺寸转换不应改变原图比例或角色细节。

这些视觉资产不属于 MIT License，完整声明见 [视觉资产说明](https://github.com/Rememorio/AutoMAA/blob/main/Assets/README.md)。

## 产品截图

产品截图保存在 `docs/assets/screenshots/`。

- 使用隔离的演示配置和通用账号名称，不得出现真实账号片段、日志或用户目录。
- 界面定稿后截取待发布或已发布构建的真实界面，记录对应版本或提交。未发布界面的展示须有版本说明。
- 深色与浅色模式分别截图，并在页面中跟随文档主题切换。
- macOS 保持 `1180 × 780 pt` 的窗口尺寸，直接取得 `2360 × 1560 px` 的 Retina 背板像素。手机网页使用 `390 × 844` 的视口，在 2× 像素密度下直接截取 `780 × 1688 px` 页面，不含浏览器边框。不得将 1× 截图放大到目标尺寸。
- macOS 使用 `screencapture -x -o -l <window-id>` 或等效的原生窗口捕获保留透明圆角，再转换为无损 WebP。避免留下与文档深浅色冲突的白角或黑角。
- 每张图片都提供准确的替代文本和一句说明。
- 界面结构或关键文案发生明显变化时，重新检查首页和首次配置指南的全部图片引用。调整期间可暂时撤下失效图片，界面定稿后统一替换对应的深浅色资源并恢复引用。
- 提交前运行 `npm run docs:check-screenshots`，并在图片 100% 缩放和文档实际展示宽度下分别检查文字边缘。自动检查覆盖尺寸、编码和透明通道。

## 发布

对 `main` 的文档相关推送会触发 `Deploy documentation` 工作流，Pull Request 只执行构建。公开发布、编辑或删除 GitHub Release 后，工作流从默认分支重新部署。每次生产构建都从已发布的 Release 生成 `updates/v1.json` 和 `updates/notes-v1.json`，与文档站一起部署。下载包保存在 GitHub Releases。

构建依赖和产物（`node_modules/`、`.vitepress/cache/`、`.vitepress/dist/`）留在本地。文档构建失败时检查依赖锁文件和站内链接。更新清单生成失败会保留整个站点的上次部署，线上检查与恢复步骤见[发版指南](https://github.com/Rememorio/AutoMAA/blob/main/RELEASE.md#验证应用内更新清单)。
