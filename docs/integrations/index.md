# 社区集成

用 Home Assistant 在仪表盘查看多个方案的进度，或用 AstrBot 在 QQ 里查询下次定时、接收异常提醒。

两项集成都由社区项目 [AutoMAA Integrations](https://github.com/ZH1ZHI/automaa-integrations) 独立维护，按需安装。它们只能读取 AutoMAA 的状态，无法启动、继续或停止任务。

可以先用内置演示数据体验。读取实际运行状态需要 AutoMAA v0.20.0-beta.7 或更高版本的 [v1 状态接口](../development/remote-status)。如果选择本地 JSON 文件，请用其他程序定期更新快照，查询结果以快照时间为准。

## Home Assistant

在仪表盘查看各方案的进度、最近运行结果、预计理智和下次定时。也可以用这些实体配置 Home Assistant 自动化提醒。

1. 按[安装指南](https://github.com/ZH1ZHI/automaa-integrations#在-home-assistant-中查看)复制自定义集成，重启 Home Assistant。
2. 打开“设置 → 设备与服务 → 添加集成”，搜索 AutoMAA，选择“使用内置演示”。
3. 刷新浏览器，在仪表盘中选择“编辑 → 添加卡片”，搜索 AutoMAA 并保存。

要跨设备查看，可选用实验性的“配对远程 Mac”。先在 Mac 上开启[远程访问](../guide/remote-access)，再用 Home Assistant 信任的 HTTPS 地址和**只读配对码**连接。生成配对码时请勿勾选“允许控制”。

## AstrBot

按[插件安装指南](https://github.com/ZH1ZHI/automaa-integrations/blob/main/astrbot_plugin_automaa/README.md#安装和查询)构建并上传插件，通过 OneBot v11 接入 QQ，设置机器人和允许查询的好友。默认没有授权用户。查询使用演示数据或本地快照。

- **私聊查询**　`MAA 计划` 显示各方案的下次定时。授权好友也可以查询进度、理智和上次运行结果。
- **群聊查询**　仅支持 `MAA 状态`，显示整体状态和进度。群和发信人都需授权。
- **私聊提醒**　默认关闭。管理员按[提醒配置指南](https://github.com/ZH1ZHI/automaa-integrations/blob/main/astrbot_plugin_automaa/README.md#可选的实际投递)接入 AutoMAA Watch 的签名 Webhook 后，授权好友可用 `MAA 订阅` 接收异常和恢复提醒，用 `MAA 退订` 取消。提醒不会自动更新查询用的快照。

## 反馈问题

安装、配置或使用集成时遇到问题，请到[社区项目反馈](https://github.com/ZH1ZHI/automaa-integrations/issues)。提交前请移除账号信息、配对码和访问凭据。
