# PI WEB 接入

[应用定义](definition.json)使用固定 ID `pi-web`。把 `{{NODE}}`、`{{LAUNCHER}}`、`{{WORKDIR}}` 分别替换为 Node.js、启动脚本和 PI WEB 工作目录的绝对路径。`{{PORT}}` 要与网页服务的 `PI_WEB_PORT` 一致。

## 启动两个进程

节点只管理一个根进程。启动脚本先启动 `@jmfederico/pi-web` 的会话守护进程 `dist/server/sessiond.js`，等它可用再启动网页服务 `dist/server/index.js`。任一进程退出时结束另一个。定义中的 `stop_command` 留空，节点停止应用时回收进程树。

- 两个服务都监听回环地址，分别分配端口。Windows 上使用 TCP 时，给守护进程设置 `PI_WEB_SESSIOND_HOST` 和 `PI_WEB_SESSIOND_PORT`，给网页服务设置对应的 `PI_WEB_SESSIOND_URL`。只设置前两项会导致网页能打开，访问 `/api/machines/local/*` 却返回 502。
- `PI_WEB_PI_PACKAGE_DIR` 指向与所用 PI WEB 版本匹配的 Pi SDK 包目录。用 `PI_WEB_DATA_DIR` 和 `PI_WEB_CONFIG` 指定数据目录和配置文件。首次启动前确认运行账号的 Pi 配置，PI WEB 可能向该账号注册扩展包。
- 节点会保留入口传来的 Host。将 `hostAccess.mode` 设为 `restricted`，在 `hosts` 里登记应用自己的对外主机名。保留来源校验。更改访问策略后按[应用更新步骤](../../skills/remote-everything-app/SKILL.md#更新)重启。

## 确认接入

从[节点控制接口](../../skills/remote-everything-install/references/node-cli.md#应用定义与控制)核对应用为 `ready`，再从已授权入口打开应用。在临时目录创建项目和会话，打开终端。首页能打开只说明网页服务可达。会话创建失败时检查守护进程地址和 Pi SDK 版本，终端单独失败时检查 `node-pty` 能否加载当前平台的原生模块。
