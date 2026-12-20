<!-- context-meta owner:jitawangzi reviewedAt:2026-12-17 expiresAt:2027-06 anchors:simulationclient/src/main/java/cn/game/simulation/client/ServerTestContext.java,core/src/main/java/cn/game/core/net/pressure/GlobalMessageStatistics.java,run_client.ps1 -->
# Linux 测试服运维、JDK 25 性能采样与压测指南

本指南面向 AI 与研发人员，定义独立运维仓库 `ops/`（`game-ops.git`）在 Linux `test` 环境上的日常部署、JDK 25 运行时性能画像（JFR / 虚拟线程 / GC）与标准化压测入口。多环境多节点路由、RO/RW 物理隔离与 AI 安全护栏详见 [ops/AGENTS.md](../../ops/AGENTS.md) 与 [ops/docs/multi-env-and-security-guide.md](../../ops/docs/multi-env-and-security-guide.md)。

> **安全红线（不可逾越）**：
> 1. **严禁 AI 对生产环境（`prod` / `PRODUCTION`）执行压测、清档、高开销采样或未经人工审批的部署**；AI 自主运维与性能调优闭环**仅限 `test`（或独立压测）环境**。
> 2. **严禁在 `game-ops.git` 中提交明文密码**（Linux 本地密钥仅存于 `/server/ops/config/envs/<env>/secrets.conf`，Windows 本机覆盖仅存于 `ops/deploy/envs/*.local.psd1`，均已 `.gitignore`）。
> 3. **严禁将 `hotupdate-1.0.jar` 放进游戏服 `lib/` 目录**（须独立置于 `/server/game/agent/hotupdate-1.0.jar` 并通过 `-javaagent` 显式启用）。

---

## 1. Linux 双机拓扑与目录规范

- **被测游戏服宿主机（`test`）**：`server@test`（`192.168.109.128`，OpenSSH 免密登录，Ubuntu 24.04，4 vCPU / 8 GiB RAM，`/server/jdk25` OpenJDK 25 LTS）
- **独立压测发压机（`loadgen`）**：`server@loadgen`（`192.168.109.129`，OpenSSH 免密别名 `loadgen` / `stress`，Ubuntu 24.04，2 vCPU / 2.5 GiB RAM，`/server/jdk25` OpenJDK 25 LTS，`ulimit -n 65535`，工作目录 `/server/stress`）
- **统一目录规范（`128` `/server`）**：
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
# 0. 查看可用环境与节点（deploy.ps1 已取消 -Env 默认值，所有动作均须显式传 -Env）
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Action list-envs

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
  - `contention-by-site`（锁竞争与串行等待主视图）
  - `pinned-threads`（JDK 25 JEP 491 下常规 `synchronized` 阻塞已不再钉死载体线程；仅当该视图实际计数 `> 0` 时排查 Native/JNI 或 `<clinit>` 钉住）
  - `gc` / `gc-pauses` / `gc.gcPauseRatioPercent`（GC 停顿占比与最大停顿）

---

## 4. 标准化远端压测、阶梯探顶与云 DB/Redis 客户端遥测（`run-loadtest.ps1` / `run-stepload.ps1`）

`run-loadtest.ps1` 在 `test` 环境下**默认自动选用 `-RunnerMode remote`**，通过 SHA256 指纹把第三方依赖 JAR（去重后仅上传一次）与最新模块 `classes` 增量同步到 `192.168.109.129:/server/stress/runtime`，在独立压测机上运行 `ServerTestContext`（彻底消除本机资源争抢与日志 I/O 干扰），并在预热结束后自动执行两路服务端观测：
1. 调用 `POST http://192.168.109.128:18080/gm-console/api/ops/perf/reset` 重置并开启进程内无锁遥测窗口（`PerfTelemetry` + `TimingMetrics` + `PerfSqlInterceptor`），压测结束自动拉取 `GET /gm-console/api/ops/perf`（含 **单协议 `sqlPerRequest` / `redisPerRequest` / `rpcPerRequest` I/O 放大系数、Top SQL Mapper、Top Redis Key 前缀、HikariCP 连接池排队、ActorMailbox 队列积压**，专为云 RDS / 云 Redis 无宿主机权限场景设计）；
2. 并发触发 `128` 端 `profile.sh capture`（同时捕获内置自定义 JFR 事件 `cn.game.perf.SqlOp` / `RedisOp` / `RpcOp`），最终合并产出：
- `.ai-workspace/.runtime/perf/<ts>_<tag>/perf-report.json`
- `.ai-workspace/.runtime/perf/<ts>_<tag>/PERF_REPORT.md`

```powershell
# 1. 阶梯探顶找容量拐点（129 远端发压，首轮编译并同步一次，后续阶梯 0 字节重复上传）
& ./ops/deploy/run-stepload.ps1 -Env test -Tag mix_knee -BotSteps @(20, 50, 100) -DurationMinutes 1 -WarmupSeconds 12 -ProfileDurationSeconds 20

# 2. 固定基线压测（默认 -SendIntervalMs 0 无全局串行限速、固定 -BotIdStart 存量账号池与 -Seed 每Bot独立随机源、自动剔除预热期客户端统计）
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 -Env test -Tag baseline_aa1 -BotCount 30 -BotIdStart 90000000 -Seed 20261217 -DurationMinutes 2 -WarmupSeconds 45 -ProfileDurationSeconds 45 -RestartBeforeRun

# 3. 单协议/模块定向压测（使用 -ProtocolFilter 筛选 messages.csv 正则，不改源码仓库）
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 -Env test -Tag guild_only -BotCount 30 -BotIdStart 90000000 -ProtocolFilter "Guild|PlayerHeartbeat" -DurationMinutes 1

# 4. A/A 噪声标定与优化后规则化对比裁决（compare-perf.ps1 输出 noise.json 与 verdict.json）
& ./ops/deploy/compare-perf.ps1 -Mode calibrate -Reports @("<aa1>/perf-report.json","<aa2>/perf-report.json") -PrimaryMetric cpuMsPerRequest -OutJson "<loopDir>/noise.json"
& ./ops/deploy/compare-perf.ps1 -Mode verdict -BaselineReport "<baseline>/perf-report.json" -CandidateReports @("<iter1>/perf-report.json") -NoiseFile "<loopDir>/noise.json" -PrimaryMetric cpuMsPerRequest -OutJson "<loopDir>/iter1/verdict.json"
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

需要开展性能热点定位与代码调优闭环时，全部测量有效性契约、工具选型（M1/M2/M3）、A/B 类设计取舍确认门禁、单问题滚动基线与裁决规则均以唯一真源 [perf-tuning-loop Skill](../skills/perf-tuning-loop/SKILL.md) 为准（本文档不重复维护调优纪律）。
