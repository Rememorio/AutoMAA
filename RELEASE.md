# AutoMAA 发版指南

维护者从 `main` 发布正式版和预发布版。外部贡献者不应创建版本 tag 或 Release。按[发布检查表](#发布检查表)逐步验收，下面的 `X.Y.Z` 按场景替换为实际版本。

## 版本策略

| [语义化版本](https://semver.org/lang/zh-CN/) | 适用范围 |
| --- | --- |
| `PATCH` | 向后兼容的错误修复和小型文档修正 |
| `MINOR` | 向后兼容的新功能。`0.x` 阶段的不兼容配置或行为调整也递增此位，并在更新日志中醒目标注 |
| `MAJOR` | 稳定协议后的不兼容变化 |

正式版 tag 为 `vX.Y.Z`，预发布版为 `vX.Y.Z-beta.N` 或 `vX.Y.Z-rc.N`。App 显示、更新比较和附件名称都保留完整版本。同一数字核心按 `beta.1 < beta.2 < rc.1 < 正式版` 升级。

**已公开的 tag 和附件不可移动或覆盖。** 有问题时发布新补丁或递增预发布编号。

## 1. 确认发布范围

确认计划合入的 PR 均已通过审查并进入 `main`。同步后检查本地 `main` 与 `origin/main` 一致，工作区干净。

```bash
git switch main
git fetch origin --tags
git merge --ff-only origin/main
git status --short --branch
```

检查目标 tag 和 Release 是否已存在。仅使用尚未发布的版本。

```bash
git ls-remote origin "refs/tags/vX.Y.Z"
gh release view "vX.Y.Z"
```

- 仓库排除账号、手机号、账号片段、本机路径、日志、凭据、用户配置和构建产物。Release 排除 MaaCore、`maa-cli`、游戏包体及用户配置。
- 对照当前 MAA 集成文档、MaaCore 参数接口和稳定版更新日志审计参数。每个 MINOR 版本还须核对 maa-cli 配置 schema。生成器排除 `expiring_medicine`、`skip_robot` 等弃用字段，测试可保留“未生成该字段”的断言。

## 2. 更新版本与文档

修改 `scripts/Info.plist` 时按下表处理。

| 字段 | 正式版 | 预发布版 |
| --- | --- | --- |
| `CFBundleShortVersionString` | `X.Y.Z` | `X.Y.Z` |
| `AutoMAAReleaseVersion` | `X.Y.Z` | `X.Y.Z-beta.N` 或 `X.Y.Z-rc.N` |
| `CFBundleVersion` | 保留占位值 | 保留占位值 |

完整版本的数字核心必须与短版本一致。旧包缺少完整版本时按短版本读取。`build-app.sh` 自动写入 UTC 时间戳构建号。

1. 在 `CHANGELOG.md` 顶部填写版本、发布日期和用户可见变化，按需分为新功能、修复、可靠性、分发、已知限制或不兼容变化。
2. 核对 README、安装指南、常见问题及相关文档的系统要求、安装方式、支持功能、导航名称、签名状态和已知限制。界面定稿后按[截图规范](docs/development/docs.md#产品截图)同步深浅色截图并恢复引用。
3. 预发布时将“尚未发布”换成具体版本，保留正式版下载入口及对应文档链接。正式发布时移除预发布提示，更新正式版文档链接。

用户行为、安装说明或兼容性有变化时，更新 `docs/` 后验证文档站。

```bash
npm ci
npm run docs:build
```

版本提交使用完整版本。

```bash
git add scripts/Info.plist CHANGELOG.md README.md <其他发布改动>
git diff --cached --check
git commit -m "release: vX.Y.Z"
```

## 3. 完整发布验证

正式版和预发布版均在干净工作区运行完整验收脚本。脚本仅使用临时目录和隔离对象。

```bash
./scripts/verify-release.sh
```

脚本检查公开文案、离线更新清单生成规则、Swift 测试、Release App 构建、更新器替换、文档站、DMG 和 SHA-256。镜像只读挂载后校验目录结构、完整版本与数字核心、Bundle ID、arm64 架构及代码签名，再从 DMG 启动使用临时用户目录的 App。

还须人工核对以下内容。

- 测试使用临时目录、假 Bundle Identifier 和专用高位端口。禁止连接默认 MaaTools 地址、调用系统 LaunchAgent 或启动真实游戏。
- 测试覆盖配置 Codable 往返、MAA 参数生成、服务端映射、端口安全、断点、取消和人工处理分类。
- App 版本、图标、Bundle Identifier 和最低系统版本正确。

## 4. 隔离界面验收

使用独立 QA Bundle Identifier。Debug 和 Release 均须显式传入 `--data-directory <临时目录>`。禁止指向用户默认数据目录，禁止选择或启动真实游戏 App。真实游戏验证不属于自动化发版检查，也不能代替隔离测试。

### 配置与执行

- [ ] 从全新空配置检查首次引导、配置恢复提示和关于页。
- [ ] 增删、编辑和排序客户端、任意数量账号与方案。反复切换账号范围和开关。
- [ ] 关闭再开启任务。关闭自定义参数后仅使用 MAA 推荐参数。
- [ ] 逐一检查 `Infrast` 三种模式、自定义排班文件选择和文件缺失时的阻断。
- [ ] 核对运行检查的修复去向、禁用按钮和错误恢复。
- [ ] 运行与更新期间保持只读。检查安全停止、取消清理、取消退出和确认退出后等待清理。
- [ ] 切换定时时只在临时 LaunchAgents 目录生成 plist，不调用系统 `launchctl`。

### 远程访问

- [ ] 全新配置下确认远程访问关闭。用隔离目录验证试用、配对码取消、设备权限和撤销。仅在临时目录生成后台任务定义。
- [ ] 对测试目录执行 `AutoMAARunner --status --data-directory <绝对路径>`，核对版本、隐私字段和失败退出码。浏览器联调使用回环监听、临时证书和模拟任务。
- [ ] 检查手机与平板宽度下的三页导航、断网提示、重新连接和控制确认。确认只读设备不能操作，关闭访问不会中断模拟任务。

### 窗口与反馈

- [ ] 在深浅色下检查最小、默认和放大窗口。三栏内容和右上角操作完整可见，多方案总览及长列表可滚动，内容不透入标题栏。
- [ ] 反复收起和展开侧栏，确认宽度、选择及滚动位置稳定。
- [ ] 在客户端、账号、执行安排弹窗中检查取消草稿、校验失败和重试。长表单底部按钮始终可达。
- [ ] 切换设置三个页面时，标题保持“设置”，高度适配屏幕。
- [ ] 短提示保持正文位置和窗口尺寸，悬停或键盘聚焦暂停计时。成功消息保留持久错误，各页面和窗口只显示自己的消息。
- [ ] 检查键盘导航、图标帮助、VoiceOver 标签、拖动的菜单替代和“减少动态效果”。
- [ ] 文档截图与待发布界面一致，仅使用通用假数据，排除维护者路径和账号信息。

### 软件更新

- [ ] 从侧栏、应用菜单和通用设置反复进入，确认更新窗口唯一且状态共享。
- [ ] 关闭窗口后继续下载，取消操作等待清理。说明读取失败可单独重试。
- [ ] “接收预发布更新”默认关闭。在检查、下载、恢复期间分别切换通道，确认等待旧操作清理，旧结果与进度无法覆盖新状态。
- [ ] 关闭后清除预发布候选。已安装的预发布版保留当前版本，等待更高正式版。安装开始后禁用通道切换。

验收结束后退出 QA App，删除临时数据，确认没有游戏客户端被启动。记录验收范围与未验证项。影响普通用户的已知限制按实际产品行为写入更新日志。

## 5. 构建 DMG

**使用完整验证生成的产物，避免再次打包。** 仅在排查打包问题时单独运行构建命令。

```bash
/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' scripts/Info.plist
./scripts/package-dmg.sh
```

核对 `dist/` 下的两个附件。

```text
dist/AutoMAA-X.Y.Z-macOS-arm64.dmg
dist/AutoMAA-X.Y.Z-macOS-arm64.dmg.sha256
```

脚本优先读取 `AutoMAAReleaseVersion`，缺少时回退到 `CFBundleShortVersionString`，并核对完整版本的数字核心和短版本。手动传入的版本必须与完整版本一致。预发布附件示例为 `AutoMAA-0.16.0-beta.1-macOS-arm64.dmg`，校验文件追加 `.sha256`。

以下 `X.Y.Z` 均替换为实际完整版本。构建后验证镜像与校验文件。

```bash
hdiutil verify "dist/AutoMAA-X.Y.Z-macOS-arm64.dmg"
(cd dist && shasum -a 256 -c "AutoMAA-X.Y.Z-macOS-arm64.dmg.sha256")
```

只读挂载镜像，逐项确认后卸载。

- [ ] 根目录包含 `AutoMAA.app`。
- [ ] `Applications` 是指向 `/Applications` 的符号链接。
- [ ] `codesign --verify --deep --strict` 通过。
- [ ] App 和 `AutoMAARunner` 都是 arm64。
- [ ] App 内包含可执行的 `AutoMAAUpdater` 和独立签名的 `AutoMAAResourceProbe`，更新器已通过隔离临时目录中的替换冒烟测试。
- [ ] Info.plist 的完整版本和数字核心与附件版本一致。
- [ ] `smoke-test-app.sh` 能从 DMG 启动 App，在临时用户目录生成空白配置并完整退出，不读取默认 AutoMAA 数据或安装系统 LaunchAgent。
- [ ] 退出 App 后能够正常卸载镜像。

当前公开包面向 Apple Silicon，采用临时代码签名，尚未取得 Developer ID 和公证，预期 `spctl --assess` 会拒绝。README 和 Release Notes 必须说明 Finder 右键“打开”和“系统设置 → 隐私与安全性 → 仍要打开”的正常流程，禁止提供破坏性命令绕过 Gatekeeper。

**个人签名构建仅限本机使用。** `./scripts/build-app.sh --local-sign <40位指纹>` 将产物写到 `.build/local/AutoMAA.app`，禁止打包或上传到 Release。公开 DMG 使用默认构建的 `.build/AutoMAA.app`。

验证[本机签名更新](docs/guide/updates.md#从源码构建并沿用本机签名)时，确认“重启并安装”会在线复核当前仓库的发布清单和 DMG，重新提取应用，再由 `/usr/bin/codesign` 使用原证书依次签署 `AutoMAARunner`、`AutoMAAResourceProbe`、`AutoMAAUpdater` 和主 App。核对更新前后的签名身份及 `codesign --verify --deep --strict` 结果。清单或镜像校验失败、原证书不可用或签名失败时，须保留旧版，禁止回退到临时签名。

获得 Developer ID 后，应在本节补充 hardened runtime、Developer ID Application 签名、notarytool 提交、staple 和 `spctl` 接受验证，并删除临时签名说明。

## 6. 推送发布提交

核对差异和测试结果后，由维护者推送 `main`。普通推送触发 CI 及符合路径条件的文档部署。版本 tag 与 GitHub Release 在下一步单独创建。

```bash
git status --short --branch
git log -1 --oneline
git push origin main
```

对照发布提交核实远端 `main` 的指向。

```bash
git ls-remote origin refs/heads/main
```

## 7. 创建 GitHub Release

根据 `CHANGELOG.md` 当前版本为下载者编写 Release Notes。说明用户可感知的变化、升级影响、兼容性、已知限制、签名状态与安装提示。产品风险写清触发条件、影响和规避方法。

README、文档、更新日志和 Release Notes 应能独立阅读。协作指令、批准过程、代理或工具名称、本机验收经过、测试账号与范围、临时路径及私人信息均排除在公开文案之外。发布前检查仓库及临时 Notes。

```bash
./scripts/check-public-content.sh
./scripts/check-public-content.sh /tmp/automaa-release-notes.md
```

`--target` 使用远端分支名或完整 commit SHA，禁止缩写。按发布通道选择一条命令。

### 正式版设为 Latest

```bash
gh release create "vX.Y.Z" \
  "dist/AutoMAA-X.Y.Z-macOS-arm64.dmg" \
  "dist/AutoMAA-X.Y.Z-macOS-arm64.dmg.sha256" \
  --repo Rememorio/AutoMAA \
  --target main \
  --title "AutoMAA vX.Y.Z" \
  --notes-file /tmp/automaa-release-notes.md \
  --latest
```

### 预发布版保留原正式版为 Latest

```bash
gh release create "vX.Y.Z-beta.N" \
  "dist/AutoMAA-X.Y.Z-beta.N-macOS-arm64.dmg" \
  "dist/AutoMAA-X.Y.Z-beta.N-macOS-arm64.dmg.sha256" \
  --repo Rememorio/AutoMAA \
  --target main \
  --title "AutoMAA vX.Y.Z-beta.N" \
  --notes-file /tmp/automaa-release-notes.md \
  --prerelease \
  --latest=false
```

### 验证公开版本与附件

核对 Release 和 tag 指向的提交。

```bash
gh release view "vX.Y.Z" --repo Rememorio/AutoMAA
git ls-remote origin "refs/tags/vX.Y.Z"
```

1. 正式版确认 `releases/latest` 指向本次版本。预发布版确认 `prerelease` 为 `true` 且 Latest 仍指向原正式版。
2. 在支持的 macOS 版本上重新下载两个附件。在独立临时目录执行 `.sha256` 校验，并与本地已验证的 DMG 逐字节比较。
3. 挂载下载的 DMG，将 App 复制到临时 `Applications` 目录，用 `smoke-test-app.sh` 隔离启动。禁止覆盖日常使用的 `/Applications/AutoMAA.app`。
4. 未登录状态下打开 Release 页面，确认 README 徽章、下载链接、安装说明和附件均可访问。

### 验证应用内更新清单

公开发布、编辑或删除 GitHub Release 会触发默认分支的 `Deploy documentation`。生产构建运行 `python3 scripts/generate-update-feed.py Owner/Repo <输出目录>`，从已发布 Release 生成两份清单。

| 路径 | 内容 |
| --- | --- |
| `updates/v1.json` | 两个通道共用，包含最新正式版和比它更新的最高预发布版 |
| `updates/notes-v1.json` | 跨版本发布说明 |

安装包由对应的 GitHub Release 分发。生成时核对附件名称、大小、DMG 的 GitHub SHA-256 摘要和随包校验文件。

Pages 部署成功后替换下方 tag，从 App 使用的公开地址核对最新候选版本、下载地址、大小、SHA-256 和发布说明。若仅编辑历史版本说明，只检查说明清单中的对应条目。

```bash
set -o pipefail
release_tag=vX.Y.Z
feed_root=https://rememorio.github.io/AutoMAA/updates
repo=Rememorio/AutoMAA
dmg="AutoMAA-${release_tag#v}-macOS-arm64.dmg"
asset_size=$(stat -f '%z' "dist/$dmg")
asset_digest="sha256:$(shasum -a 256 "dist/$dmg" | awk '{print $1}')"

curl -fsSL "$feed_root/v1.json" | jq -e \
  --arg repo "$repo" --arg tag "$release_tag" --arg name "$dmg" \
  --argjson size "$asset_size" --arg digest "$asset_digest" '
  .schemaVersion == 1 and .repository == $repo and
  any(.releases[] | select(.tag_name == $tag) | .assets[];
    .name == $name and .size == $size and .digest == $digest and
    .browser_download_url == ("https://github.com/" + $repo + "/releases/download/" + $tag + "/" + $name))'

curl -fsSL "$feed_root/notes-v1.json" | jq -e --arg tag "$release_tag" '
  any(.releases[]; .tag_name == $tag and (.body | length) > 0)'
```

若线上仍是旧版，按顺序排查。

1. 查看默认分支上这次 Pages 工作流的生成和部署日志。生成失败时，上次成功部署仍在线。
2. 检查 Release 是否公开、预发布标记与 tag 是否一致、附件是否齐全。已公开附件有误时发布新补丁。
3. 网络或部署恢复后，可运行 `gh workflow run docs.yml --ref main` 从当前公开 Release 重新生成并部署，再重复线上检查。

## 8. 发布后处理

- 观察 Issue 和崩溃反馈，确认没有普遍的启动、配置或连接回归。
- 将下一版本计划记入 `CHANGELOG.md` 未发布部分或 Issue。
- 如有严重问题，立即在 Release 描述中标注，修复后发布新补丁。保留公开版本的 tag 和附件。
- 只有确认附件不可用且 Release 尚未被公开消费时，才能删除失败的草稿并重建。

## 发布检查表

- [ ] **发布范围**已核实。分支同步且工作区干净，仓库与附件内容、上游参数、目标版本均已检查。
- [ ] **版本与文档**已同步。完整版本、数字核心、更新日志、导航、深浅色截图、安装与常见问题页面一致，文档站构建通过。
- [ ] **完整验证**通过。`./scripts/verify-release.sh`、Release App 构建、签名、更新器替换和人工检查均已完成。
- [ ] **隔离界面验收**完成，范围与未验证项已记录。
- [ ] **DMG** 通过 SHA-256、只读挂载结构和临时用户目录启动验证。
- [ ] **发布提交**已推送到 `main`，远端指向正确。
- [ ] **公开发布**已检查文案、安装提示、tag、通道与 Latest。重新下载的附件校验通过，复制出的 App 已在临时安装目录隔离启动。
- [ ] **线上检查**完成。Release 页面、下载链接与说明公开可访问，Pages 部署成功，线上版本和说明清单均已核对，关键页面可访问。
