# 下载与安装

准备一台 **Apple Silicon Mac（macOS 14+）**。已有能连接游戏的 MAA 环境？用 `maa version` 确认版本后，直接[下载 AutoMAA](#下载并安装-automaa)。

本文以 [v0.19.0 正式版](https://github.com/Rememorio/AutoMAA/blob/v0.19.0/docs/guide/installation.md)为准。[v0.20.0-beta.7 预发布版](https://github.com/Rememorio/AutoMAA/releases/tag/v0.20.0-beta.7)还支持[手机远程访问](./remote-access)、[飞书群推送](./scheduling#飞书群推送)、系统屏幕捕捉和录屏权限检查。macOS 27.3 上的旧截图方式可能失效，请先查看[兼容性说明](../troubleshooting/common#游戏有画面但无法识别)。

公开 DMG 使用临时签名。已有 Apple Development 证书的开发者可[从源码构建本机签名版](./updates#从源码构建并沿用本机签名)，后续通过应用内更新沿用该证书。

## 系统与运行环境

### 安装 MAA

AutoMAA 通过 `maa-cli` 调用 MaaCore。首次安装可在终端用 Homebrew 执行以下命令。

```bash
brew install MaaAssistantArknights/tap/maa-cli
maa install
maa version
```

`maa install` 会安装 MaaCore 和识别资源。最后一条命令应显示 maa-cli 与 MaaCore 的版本。

已有安装时，请确认 **maa-cli 至少为 0.7.3**。Homebrew 用户可用 `brew upgrade MaaAssistantArknights/tap/maa-cli` 升级，其他安装方式见 [maa-cli 安装文档](https://docs.maa.plus/zh-cn/manual/cli/install.html)。

### 准备游戏客户端

1. 按 [MAA 的 macOS 连接指南](https://docs.maa.plus/zh-cn/manual/device/macos.html)配置 PlayCover，启用 MaaTools。
2. 启动《明日方舟》，完成数据下载、登录和必要确认，进入游戏主界面。
3. 记下游戏应用（`.app`）的位置和游戏窗口显示的 MaaTools 地址。**退出游戏并结束其他 MAA 任务**，稍后由 AutoMAA 启动客户端。

## 下载并安装 AutoMAA

1. 打开 [GitHub Releases](https://github.com/Rememorio/AutoMAA/releases/latest)，下载 `AutoMAA-<版本>-macOS-arm64.dmg` 和配套的 `.dmg.sha256` 文件。
2. 按[下方步骤](#校验安装包)核对文件，打开 DMG，将 AutoMAA 拖进“应用程序”。
3. 从 Finder 的“应用程序”打开 AutoMAA。若 macOS 拦截，按[首次打开说明](#处理-apple-无法验证-提示)操作。

### 校验安装包

将两个文件放在“下载”目录。把命令里的 `<版本>` 换成文件名中的实际版本号。

```bash
cd ~/Downloads
shasum -a 256 -c 'AutoMAA-<版本>-macOS-arm64.dmg.sha256'
```

结果显示 `OK` 即可安装。校验失败请停止安装，从本仓库 Release 重新下载同一版本的两个文件。

## 处理“Apple 无法验证”提示

当前安装包采用临时代码签名，尚未经过 Apple Developer ID 签名与公证。确认文件来自本仓库并通过校验后，单独允许打开这份应用。

1. 在 Finder 中按住 Control 点按 AutoMAA，选择“打开”，在确认窗口中再次选择“打开”。
2. 若仍被拦截，进入“系统设置 → 隐私与安全性”，找到 AutoMAA 的阻止提示，点击“仍要打开”。
3. 按系统提示用 Touch ID 或登录密码确认。

保持 Gatekeeper 开启。详细步骤见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

## 确认安装完成

打开“设置 → MAA 环境”，点击“检测环境”。看到 maa-cli 和 MaaCore 版本后，就可以[添加第一个客户端](./getting-started#添加客户端)了。检测失败请先[排查环境](../troubleshooting/common#找不到-maa-cli)。
