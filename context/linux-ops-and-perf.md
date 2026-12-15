<!-- context-meta owner:jitawangzi reviewedAt:2026-12-15 expiresAt:2027-06 anchors:simulationclient/src/main/java/cn/game/simulation/client/ServerTestContext.java,core/src/main/java/cn/game/core/net/pressure/GlobalMessageStatistics.java,run_client.ps1 -->
# Linux 测试服运维、JDK 25 性能采样与压测指南

本指南面向 AI 与研发人员，定义独立运维仓库 `ops/`（`game-ops.git`）在 Linux `test` 环境上的日常部署、JDK 25 运行时性能画像（JFR / 虚拟线程 / GC）与标准化压测入口。

> **安全红线（不可逾越）**：
> 1. **严禁 AI 对生产环境（`prod` / `PRODUCTION`）执行压测、清档、高开销采样或未经人工审批的部署**；AI 自主运维与性能调优闭环**仅限 `test`（或独立压测）环境**。
> 2. **严禁在 `game-ops.git` 中提交明文密码**（Linux 本地密钥仅存于 `/server/ops/config/envs/<env>/secrets.conf`，Windows 本机覆盖仅存于 `ops/deploy/envs/*.local.psd1`，均已 `.gitignore`）。
> 3. **严禁将 `hotupdate-1.0.jar` 放进游戏服 `lib/` 目录**（须独立置于 `/server/game/agent/hotupdate-1.0.jar` 并通过 `-javaagent` 显式启用）。

---

## 1. Linux `test` 环境拓扑与目录规范

- **宿主机**：`server@test`（`192.168.109.128`，OpenSSH 免密登录，Ubuntu 24.04，4 vCPU / 8 GiB RAM）
- **运行时 JDK**：`/server/jdk25`（OpenJDK 25 LTS，原生内置 `jcmd`、`jfr`、JEP 509 CPU-Time 采样、JEP 520 方法计时与虚拟线程 JSON Dump）
- **统一目录规范（`/server`）**：
  - `/server/ops/`：由 Windows `ops/` 同步而来（自动 CRLF → LF + `chmod +x`），软链 `/server/bin -> /server/ops/bin`、`/server/config -> /server/ops/config`
  - `/server/game/{gameserver,crossserver,loginserver,agent}`：三类游戏服与热更新 Agent
  - `/server/log/profiles/<service>/<ts>_<tag>/`：`profile.sh` 采样产物目录（含 `recording.jfr`、`vthreads-end.json`、`views/*.txt`、`summary.json`、`SUMMARY.md`）
  - `/server/backup/<service>/` 与 `/server/packages/<service>/`：回滚备份与上传包
- **服务端点（`test`）**：
  - `LoginServer` (`login_test`)：HTTP `192.168.109.128:9390`（库 `passport`）
  - `CrossServer` (`cross_test`)：Vert.x 集群节点，无对外玩家端口（库 `game`）
  - `GameServer` (`game_test`)：WebSocket `192.168.109.128:7011`、GM Web 控制台 `http://192.168.109.128:18080/gm-console`（库 `game`）
  - 中间件：`mysql:3306`、`redis:6379`、`zookeeper:2181`、`apollo(9888/9889/8070)`、`zkui:9990`

---

## 2. 常用 Windows → Linux 运维命令（`ops/deploy/deploy.ps1`）

从项目根 `server/` 执行：

```powershell
# 1. 环境体检（本地工具链 + Linux 磁盘/中间件/游戏服状态）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action doctor

# 2. 同步运维脚本（修改 ops/bin 或 ops/config 后必跑，不会覆盖服务器本地 secrets.conf）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action sync-ops

# 3. 游戏服部署（full 全量自动清 lib / inc 增量 / fast 直接压 target/classes）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action deploy -Service gameserver -Mode inc
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action deploy -Service gameserver -Mode fast
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action deploy -Service all -Mode full -CleanLib

# 4. 启停、健康检查、日志与回滚
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action health -Service all
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action status -Service all
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action restart -Service gameserver
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action logs -Service gameserver -Lines 150
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action rollback -Service gameserver

# 5. 中间件管理
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action mw-status -Component all
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action mw-start -Component all
```

---

## 3. JDK 25 运行时性能采样（`ops/bin/profile.sh`）

无需安装 async-profiler 或外部 Agent，直接利用目标机 JDK 25 原生能力采集结构化热点数据并自动拉取 `summary.json` 与 `SUMMARY.md` 至本机：

```powershell
# 30 秒有界综合采样（JFR + JEP 509 CPU-Time + 虚拟线程 JSON + GC 窗口 + 堆直方图）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action profile -Service gameserver -Duration 30 -Tag baseline

# 定向开启 JDK 25 JEP 520 方法耗时追踪（定位某包/某类精确调用延迟）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action profile -Service gameserver -Duration 30 -MethodTiming "cn.game.games.net.game.module.*" -Tag timing

# 同时拉回原始 recording.jfr 与 vthreads-end.json（供 JMC 图形分析）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action profile -Service gameserver -Duration 30 -PullJfr

# 即时快照（不录制 JFR）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action vthreads -Service gameserver
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action heap-histo -Service gameserver
```

### 采样设计防观测污染约定
- `profile.sh capture` 默认在 **JFR 录制完成后** 再执行 `jcmd Thread.dump_to_file -format=json`，避免 `Thread.dumpThreads` 自身的栈帧对象分配污染 JFR `allocation-by-class/site` 热点视图（仅排查瞬时卡死时才显式传 `--mid-vthreads`）。
- 重点关注视图：
  - `cpu-time-hot-methods`（JDK 25 JEP 509 真实 CPU 消耗，比传统 safepoint-biased 采样更准）
  - `hot-methods`（执行抽样热点）
  - `allocation-by-class` / `allocation-by-site`（高频临时对象分配与 GC 压力根因）
  - `contention-by-site`（锁竞争热点）
  - `pinned-threads` + `virtualThreads.end.virtualWithMonitorsOrBlocked`（虚拟线程 Carrier Pinning 风险，本服基于虚拟线程模型，属于高危信号）
  - `gc` / `gc-pauses` / `gc.gcPauseRatioPercent`（GC 停顿占比与最大停顿）

---

## 4. 标准化压测 + 并发采样编排（`ops/deploy/run-loadtest.ps1`）

`run-loadtest.ps1` 复用宿主 `simulationclient`（`ServerTestContext` + `GlobalMessageStatistics`），通过隔离运行目录动态生成 `env.properties` 与（可选过滤后的）`messages.csv`，**不修改 Git 跟踪的配置文件**，并在预热结束后自动并发触发 Linux 端 `profile.sh capture`，最终合并产出：
- `.ai-workspace/.runtime/perf/<ts>_<tag>/perf-report.json`（完整机器可读数据：吞吐 RPS、各协议 P50/P75/P90/P99、登录成败、服务端 CPU/RSS/GC/JFR/虚拟线程摘要、与基线的数值差值）
- `.ai-workspace/.runtime/perf/<ts>_<tag>/PERF_REPORT.md`（人/AI 直读对比报告）

```powershell
# 1. 基线压测（20 机器人混压 1 分钟，预热 15s 后并发采样 gameserver 25s）
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 -Env test -Tag baseline -BotCount 20 -DurationMinutes 1 -WarmupSeconds 15 -ProfileDurationSeconds 25

# 2. 单协议/模块定向压测（使用 -ProtocolFilter 筛选 messages.csv 正则，如 Guild / Shop / Battle）
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 -Env test -Tag guild_only -BotCount 30 -ProtocolFilter "Guild|PlayerHeartbeat" -DurationMinutes 1

# 3. 优化并重部署后，携带 -BaselineReport 自动计算前后量化增量
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 -Env test -Tag iter1 -BotCount 20 -DurationMinutes 1 -WarmupSeconds 15 -ProfileDurationSeconds 25 -BaselineReport ".ai-workspace/.runtime/perf/<baseline>/perf-report.json"
```

---

## 5. 单账号冒烟验证（部署后快速验收）

若只需验证 Windows 客户端能否正常注册、创角、登录 Linux `test` 服并完成心跳闭环，直接使用根 `run_client.ps1`：

```powershell
pwsh -NoProfile -File ./run_client.ps1 `
    -TestClass cn.game.simulation.test.ai.ClientRuntimeIdentityTest `
    -LoginUrl http://192.168.109.128:9390 `
    -GameId game_test `
    -TestAccount linux_smoke_001
```

需要进入完整的「基线压测 → 热点剖析 → 源码优化 → 正确性回归 → 重部署复测 → 保留/回滚决策」自主闭环时，请遵循 [perf-tuning-loop Skill](../skills/perf-tuning-loop/SKILL.md)。
