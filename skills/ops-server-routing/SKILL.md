---
name: ops-server-routing
description: >-
  当需要连接、部署、启停、重启、回滚、体检、压测或排查任何远程 Linux 游戏服务器（测试服/预发布/线上正式服；登录服/游戏服/跨服/日志服/压测服）日志时必须先读取本 Skill。强制先通过 ops/deploy/deploy.ps1 -Action list-envs 确认环境，不猜环境，按 ops/AGENTS.md 路由并严守生产只读/-DryRun 红线。
---

# 远程服务器运维路由与安全护栏

凡涉及任何远程服务器操作（无论部署、启停、体检、压测还是查日志），动手前**必须**按以下顺序执行：

## 1. 先读运维入口与查环境清单

1. 读取 `ops/AGENTS.md`（完整路由表与安全红线）。
2. 不确定环境名或节点 ID 时，先运行：
   ```powershell
   pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Action list-envs
   ```

## 2. 核心红线速览

- **不猜环境**：`deploy.ps1` 已取消默认 `-Env`，除 `list-envs` 外必须显式传 `-Env`。未明确环境且涉及变更时先反问；涉及“线上/正式/生产/外网”且存在多个生产环境或未指明具体区服时，**必须先反问确认具体 `-Env`**。
- **多节点写操作显式 `-Node`**：同角色存在多台节点时，写操作必须显式指定 `-Node <id>` 或 `-Node all`。
- **场景路由**：部署/启停/重启服务走 `ops/deploy/deploy.ps1 -Env <env> -Action <act> -Service <svc>`；排查 Bug 查日志优先走 `-Action log-query`（自动路由至只读日志服 `logserver`，无独立日志服时回退至对应服务节点）。
- **生产环境红线**：AI 仅允许只读动作（`doctor`/`status`/`health`/`logs`/`log-query`/`list-backups`/`profile-list`）或 `-DryRun` 预览；严禁非交互式生产写操作、严禁索要密码或触碰 `*-rw` 私钥、严禁对生产执行压测或性能采样。

## 3. 参考文档

- 运维路由表与规则：`ops/AGENTS.md`
- 多环境多节点 RO/RW 物理隔离与跳板机预留：`ops/docs/multi-env-and-security-guide.md`
- Linux 测试服性能采样与压测指南：`.ai-workspace/context/linux-ops-and-perf.md`
