# AGENTS.md

修改代码时按下方架构判断影响范围。操作具体实例时，先确认是哪台机器、哪一条连接，再按任务选择手册。

## 操作实例

先从本机 `AGENTS.local.md`（如有）定位运行目录、服务管理器和实例边界。实际监听、设备授权和正在运行的版本以对应组件的当前状态为准。按下表读相应手册，遇到具体问题再查它引用的资料。仓库内的手册可以直接使用。

按[本机示例](AGENTS.local.example.md)维护接手信息。原位更新当前约束和证据位置，部署日志、构建记录、设备验收材料各留在本机原件中。不要把本机记录提交到仓库。

## 架构

```
一个 Node = 一台机器 = 一个全局唯一的 node_id（换地址、修端口都不变）
一个 Gateway 可以有零台或多台 Node，空网关也能运行（每台：node_id + 操作者给的名字 + 网关拨它的地址）
每个 Gateway 绑定 = 一个 installationId = 手机一条路（一个 Profile，手动切换）
设备 = 每个 Gateway 一张证书 + 它能进的节点名单（设备 × 网关 × 节点）
```

设备信任在入口判断，节点只接收网关绑定。节点登记、撤销、控制令牌、请求选路和应用寻址见 [server-cli.md](skills/remote-everything-install/references/server-cli.md)；拓扑选择见 [networking.md](skills/remote-everything-install/references/networking.md)，共享节点和多网关入口见 [multi-computer.md](skills/remote-everything-install/references/multi-computer.md)。

## Skill

| 任务 | 目录 |
|------|------|
| 安装 / 重建 | `skills/remote-everything-install/` |
| 升级 | `skills/remote-everything-update/` |
| 清理 | `skills/remote-everything-remove/` |
| 设备信任 | `skills/remote-everything-device/` |
| 应用 | `skills/remote-everything-app/` |
| 巡检 | `skills/remote-everything-inspect/` |

详见 [`skills/README.md`](skills/README.md)。

默认运行目录为 `.runtime/`，外部二进制在 `.runtime/bin/`。
