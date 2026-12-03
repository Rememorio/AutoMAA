# AutoMAA 发版指南

本文档面向仓库维护者，定义从 `main` 发布 AutoMAA 的标准流程。外部贡献者不应创建版本 tag 或 Release。

## 版本策略

AutoMAA 使用[语义化版本](https://semver.org/lang/zh-CN/)：

- `PATCH`：向后兼容的错误修复和小型文档修正；
- `MINOR`：向后兼容的新功能；在 `0.x` 阶段，不兼容的配置或行为调整也递增 `MINOR`，并在更新日志中醒目标注；
- `MAJOR`：稳定协议后的不兼容变化。

正式版使用 `vX.Y.Z` tag；预发布版使用 `vX.Y.Z-beta.N` 或 `vX.Y.Z-rc.N`，例如 `v0.16.0-beta.1`。App 显示、更新比较和附件名称保留完整版本；同一数字核心按 `beta.1 < beta.2 < rc.1 < 正式版` 升级。公开发布后不得移动或覆盖 tag；发现问题时发布新的补丁版或递增预发布编号。

## 1. 确认发布范围

开始前确认：

- 所有计划合入的 PR 已完成 review 并进入 `main`；
- 本地 `main` 与 `origin/main` 一致，工作区干净；
- 没有未公开的账号、手机号、账号片段、本机路径、日志或凭据；
- 已对照当前 MAA 集成文档、MaaCore 参数接口和稳定版更新日志审计参数；
- 任务生成逻辑不存在 `expiring_medicine`、`skip_robot` 等已弃用字段；测试可以保留显式“不生成”断言；
- Release 不包含 MaaCore、`maa-cli`、游戏包体或用户配置。

```bash
git switch main
git fetch origin --tags
git merge --ff-only origin/main
git status --short --branch
```

检查 GitHub 上不存在目标 tag 或 Release：

```bash
git ls-remote origin "refs/tags/vX.Y.Z"
gh release view "vX.Y.Z"
```

## 2. 更新版本与文档

在 `scripts/Info.plist` 中更新：

- `CFBundleShortVersionString` 为 `X.Y.Z`；
- `AutoMAAReleaseVersion` 为完整版本，正式版为 `X.Y.Z`，预发布版为 `X.Y.Z-beta.N` 等；其数字核心必须与 `CFBundleShortVersionString` 一致。旧包缺少该字段时按 `CFBundleShortVersionString` 读取；
- `CFBundleVersion` 由 `build-app.sh` 写入 UTC 时间戳构建号；`scripts/Info.plist` 中的值只是构建前占位符，不需要手动修改。

在 `CHANGELOG.md` 顶部增加本次版本、发布日期和用户可见变化。优先使用以下分类：

- 新功能；
- 修复；
- 可靠性；
- 分发；
- 已知限制或不兼容变化。

同步检查 `README.md` 和 `docs/` 的系统要求、安装方式、支持功能、导航名称与已知限制。界面定稿后按[文档截图规范](docs/development/docs.md#产品截图)替换对应截图并恢复页面引用；预发布时将“尚未发布”改为具体预发布版本，并保留正式版下载入口和对应文档链接；正式发布时移除预发布提示并更新正式版文档链接。版本提交使用完整版本：

```bash
git add scripts/Info.plist CHANGELOG.md README.md <其他发布改动>
git diff --cached --check
git commit -m "release: vX.Y.Z"
```

如果用户行为、安装说明或兼容性发生变化，同步更新 `docs/` 并执行：

```bash
npm ci
npm run docs:build
```

## 3. 完整发布验证

`verify-release.sh` 是正式版与预发布版的完整验收入口。它要求工作区干净，并只使用临时目录和隔离对象：

```bash
./scripts/verify-release.sh
```

脚本会检查公开文案并离线测试更新清单生成规则，验证 Swift 测试、Release App 构建、更新器替换、文档站、DMG、SHA-256、只读挂载结构、完整版本与数字核心、Bundle ID、arm64 架构、代码签名，并从 DMG 启动使用临时用户目录的 App。还需人工确认：

- 测试使用临时目录、假 Bundle Identifier 和测试专用高位端口；
- 不存在连接默认 MaaTools 地址、调用系统 LaunchAgent 或启动真实游戏的测试；
- 配置 Codable 往返、MAA 参数生成、服务端映射、端口安全、断点、取消和人工处理分类均有覆盖；
- App 版本、图标、Bundle Identifier 和最低系统版本正确。

## 4. 隔离界面验收

使用独立 QA Bundle Identifier 和 `--data-directory <临时目录>` 验收界面；Debug 与 Release 构建都必须显式传入隔离目录。不得指向用户默认数据目录，也不得选择或启动真实游戏 App。至少覆盖：

1. 全新空配置、首次引导、配置恢复提示和关于页；
2. 客户端、任意数量账号、方案增删改排、账号范围和开关反复切换；
3. 关闭任务后仍能重新开启，关闭自定义参数后仅使用 MAA 推荐参数；
4. `Infrast` 三种模式、自定义排班文件选择与缺失文件阻断；
5. 运行检查的修复去向、禁用按钮与错误恢复；运行和更新期间的只读状态、安全停止、取消清理，以及退出确认的取消和等待清理行为；
6. 定时开关只在临时 LaunchAgents 目录生成 plist，不调用系统 `launchctl`；
7. 深浅色下的最小、默认与放大窗口；侧栏反复收起展开后宽度、选择与滚动位置保持稳定，多方案总览和长列表可滚动且不透入标题栏，三栏内容及右上角操作无裁切；
8. 客户端、账号和执行安排弹窗的草稿取消、校验失败与重试，长表单底部按钮始终可达；设置三页切换时标题保持“设置”，高度适配屏幕；短提示不挤动正文或改变窗口尺寸，悬停与键盘聚焦暂停计时，持久错误不被成功消息覆盖；消息按所属页面显示、跨窗口不串位；侧栏、应用菜单与通用设置中的更新入口共用状态，软件更新窗口唯一且可反复打开，关闭保留下载，取消等待清理，说明失败可单独重试；
9. 键盘导航、图标帮助、VoiceOver 标签、拖动的菜单替代和“减少动态效果”；
10. 文档截图与待发布界面一致，使用通用假数据，不含维护者路径或账号信息；
11. “接收预发布更新”默认关闭；检查、下载和恢复期间切换通道会等待旧操作清理，旧结果与进度不覆盖当前状态。关闭后清除预发布候选；已安装的预发布版保留当前版本，直到有更高正式版可升级。安装已开始后无法切换通道。

真实游戏验证不属于自动化 Release 门禁，也不能替代隔离测试。若某项能力存在会影响普通用户的已知限制，应以产品行为描述写入更新日志；本机验收过程、账号范围和协作背景不进入面向用户的发布文案。

隔离验收结束后退出 QA App、删除临时数据，并确认没有游戏客户端被测试过程启动。

## 5. 构建 DMG

当前公开包为 Apple Silicon、临时代码签名且未公证。完整验证已生成产物时不应再次打包；仅在定位打包问题时单独运行：

```bash
/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' scripts/Info.plist
./scripts/package-dmg.sh
```

脚本会生成：

```text
dist/AutoMAA-X.Y.Z-macOS-arm64.dmg
dist/AutoMAA-X.Y.Z-macOS-arm64.dmg.sha256
```

打包脚本优先从 `AutoMAAReleaseVersion` 读取完整版本，缺少时回退到 `CFBundleShortVersionString`；如果手动传入版本参数，它必须与完整版本一致。预发布附件例如 `AutoMAA-0.16.0-beta.1-macOS-arm64.dmg`，对应校验文件追加 `.sha256`。脚本会核对完整版本的数字核心与短版本一致。以下命令中的 `X.Y.Z` 均替换为实际完整版本。构建后执行：

```bash
hdiutil verify "dist/AutoMAA-X.Y.Z-macOS-arm64.dmg"
(cd dist && shasum -a 256 -c "AutoMAA-X.Y.Z-macOS-arm64.dmg.sha256")
```

只读挂载镜像并确认：

- 根目录包含 `AutoMAA.app`；
- `Applications` 是指向 `/Applications` 的符号链接；
- `codesign --verify --deep --strict` 通过；
- App 和 `AutoMAARunner` 都是 arm64；
- App 内包含可执行的 `AutoMAAUpdater` 和独立签名的 `AutoMAAResourceProbe`，更新器已通过隔离临时目录中的替换冒烟测试；
- Info.plist 的完整版本和数字核心与附件版本一致；
- `smoke-test-app.sh` 能从 DMG 启动 App，在临时用户目录生成空白配置并完整退出，不读取默认 AutoMAA 数据或安装系统 LaunchAgent；
- 退出 App 后能够正常卸载镜像。

由于当前没有 Developer ID 与公证，`spctl --assess` 预期会拒绝。README 和 Release Notes 必须明确说明 Finder 右键“打开”以及“系统设置 → 隐私与安全性 → 仍要打开”的正常流程，不提供绕过 Gatekeeper 的破坏性命令。

获得 Developer ID 后，应在本节补充 hardened runtime、Developer ID Application 签名、notarytool 提交、staple 和 `spctl` 接受验证，并删除临时签名说明。

## 6. 推送发布提交

`main` 的普通推送触发 CI，以及符合路径条件的文档部署。版本 tag 与 GitHub Release 在下一步单独创建。

再次确认差异和测试结果，然后推送维护者的 `main`：

```bash
git status --short --branch
git log -1 --oneline
git push origin main
```

确认远端 `main` 指向发布提交：

```bash
git ls-remote origin refs/heads/main
```

## 7. 创建 GitHub Release

以 `CHANGELOG.md` 当前版本章节为事实来源，整理一份面向下载者的 Release Notes。它应包含用户可感知的变化、升级影响、兼容性、已知限制、签名状态和安装提示，但不机械复制工程记录或整个历史更新日志。

Release Notes、README、更新日志与文档站必须脱离维护协作语境独立成立。不要写入协作指令、批准过程、代理或工具名称、本机验收经过、测试账号、临时路径，以及“做了或没做某项私人测试”之类对用户没有帮助的信息。确有产品风险时，直接说明触发条件、用户影响和规避方法。

创建 Release 前检查仓库公开文案与临时 Notes：

```bash
./scripts/check-public-content.sh
./scripts/check-public-content.sh /tmp/automaa-release-notes.md
```

正式版创建为 Latest：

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

预发布版显式设置预发布标记，并保留原正式版为 Latest：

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

`--target` 使用远端分支名或完整 commit SHA；不要使用缩写 SHA。

发布后验证：

```bash
gh release view "vX.Y.Z" --repo Rememorio/AutoMAA
git ls-remote origin "refs/tags/vX.Y.Z"
```

重新下载两个附件，在独立临时目录中执行 `.sha256` 校验，并与本地已验证的 DMG 做字节比较。挂载下载的 DMG，把 App 复制到临时 `Applications` 目录，再用 `smoke-test-app.sh` 完成隔离启动；不要覆盖维护者正在使用的 `/Applications/AutoMAA.app`。最后从未登录状态打开 Release 页面，确认 README 徽章、下载链接、说明和附件均可访问。

正式版发布后确认 `releases/latest` 指向本次版本。预发布版确认 `prerelease` 为 `true`，Latest 仍指向原正式版。

### 验证应用内更新清单

公开发布、编辑或删除 GitHub Release 会触发默认分支上的 `Deploy documentation`。生产构建运行 `python3 scripts/generate-update-feed.py Owner/Repo <输出目录>`，从该仓库的已发布 Release 生成两份文件。两个通道共用 `updates/v1.json`，其中包含最新正式版和比它更新的最高预发布版。跨版本发布说明来自 `updates/notes-v1.json`。安装包仍由对应的 GitHub Release 分发。清单生成时核对附件名称、大小，以及 DMG 的 GitHub SHA-256 摘要与随包校验文件。

等本次 Release 触发的 Pages 部署成功后，按实际 tag 运行以下检查。它们直接读取 App 使用的公开地址，核对最新候选的版本、下载地址、大小和 SHA-256，以及对应的发布说明。若此次仅编辑历史版本的说明，只需检查说明清单中的对应条目。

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

若清单仍是旧版，先查看默认分支上该次 Pages 工作流的生成和部署日志。生成失败时上次成功部署仍在线。检查 Release 是否公开、预发布标记与 tag 是否一致，以及两个附件是否上传完整。网络或部署故障恢复后，可用 `gh workflow run docs.yml --ref main` 从当前公开 Release 重新生成并部署，再重复线上检查。已公开附件有误时发布新补丁，不覆盖原附件。

## 8. 发布后处理

- 在支持的 macOS 版本上从 Release 下载，并在临时安装目录完成一次隔离启动；
- 观察 Issue 和崩溃反馈，确认没有普遍的启动、配置或连接回归；
- 将下一版本的计划改动记录到 `CHANGELOG.md` 的未发布部分或 Issue；
- 如发现严重问题，立即在 Release 描述中标注，不移动既有 tag，也不静默替换附件；修复后发布新的补丁版本；
- 只有确认附件不可用且 Release 尚未被公开消费时，才能删除失败的草稿并重新创建。已公开版本按不可变发布物处理。

## 发布检查表

- [ ] `main` 与远端同步，工作区干净
- [ ] 完整版本、数字核心和 `CHANGELOG.md` 已更新
- [ ] README 与实际能力、限制和签名状态一致
- [ ] 公开文案和 Release Notes 不含协作背景、本机验收记录或私人信息
- [ ] 文档站构建通过，安装与常见问题页面已同步
- [ ] 界面定稿后的深浅色截图、导航名称和正式版文档提示已同步
- [ ] 仓库不含用户配置、敏感信息或构建产物
- [ ] `./scripts/verify-release.sh` 完整通过
- [ ] 更新器替换冒烟测试通过
- [ ] Release App 构建和代码签名校验通过
- [ ] DMG 中的 App 已使用临时用户目录完成隔离启动
- [ ] 隔离界面验收范围与未验证项已记录
- [ ] DMG、挂载结构和 SHA-256 校验通过
- [ ] 发布提交已推送到 `main`
- [ ] tag 指向正确提交
- [ ] Release 附件上传完成并重新下载验证
- [ ] Release 的预发布标记及 Latest 指向与通道一致
- [ ] 从公开附件复制的 App 已在临时安装目录完成隔离启动
- [ ] Release 页面、下载链接和安装说明可公开访问
- [ ] Release 触发的 GitHub Pages 部署成功，线上版本与说明清单已核对，关键页面可访问
