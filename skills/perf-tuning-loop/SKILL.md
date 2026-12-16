---
name: perf-tuning-loop
description: 面向本 Java 游戏服务端的自主「压测 → 热点剖析（JDK 25 JFR / 虚拟线程 / GC）→ 纯Bug/设计取舍分流确认 → 单问题精准优化 → 正确性回归 → Linux test 重部署 → 双端数据实证 → 保留(滚动基线)/回滚」闭环调优 Skill。严禁指向生产环境，内置设计取舍开发者确认门禁、严格一次只改一个问题与测试数据实证红线。
---

# Perf Tuning Loop Skill（自主压测与性能热点调优闭环）

> **真源与架构边界声明**：
> - 本 Skill 唯一真源位于 `.ai-workspace/skills/perf-tuning-loop/SKILL.md`（随 `.ai-workspace.git` 版本控制，经安装器投影至 `.agents/skills/` 与 `.claude/skills/`）；不修改 `.ai-sop/` 与 `.ai-stack/` 只读治理层。
> - 运行时运维脚本与压测编排器位于独立仓库 `ops/`（`game-ops.git`），详见 [linux-ops-and-perf.md](../../context/linux-ops-and-perf.md)。
> - **SOP 档位纪律**：常规热点局部优化默认遵循宿主根 [AGENTS.md](../../../AGENTS.md) **T2**（必须先 `Task Start` 后再修改任何业务源码，遵守五大高危触发器，涉及持久化/跨服/核心公共分发路由重构时主动建议升级 T3）；收尾必须真实执行编译、相关单测与 `RecordSync` / `Task Complete`。

---

## 一、铁律与安全护栏（Hard Guardrails）

在启动或执行任意迭代前，必须无条件遵守以下 7 条红线：

1. **严禁触碰生产环境**：只允许针对 `-Env test`（或独立非生产压测环境）执行压测、采样与自动重部署；任何指向 `prod` / `PRODUCTION` 的压测或采样请求必须立即拒绝。
2. **绝不以牺牲正确性换取跑分**：禁止为了提升 RPS/降低延迟而删除参数校验、跳过事务/持久化保存、去掉必要的幂等与锁保护、吞掉异常或改为有数据竞态的不安全写法；必须遵守 [coding-style.md](../../context/coding-style.md) 与 [defect-checkpoints.md](../../context/defect-checkpoints.md)。
3. **改动前强制区分「纯 Bug」与「设计取舍」（Bug vs. Design Trade-off Gate）**：
   - **A 类（纯实现缺陷 / 零取舍无损优化）**：明确属于代码疏漏或纯内部等价提效，不改变任何外部协议语义、数据一致性窗口、并发串行契约、弱网容错能力或研发排障习惯（如漏传分页参数、无状态 Spring Mapper Bean 引用缓存、同语义无锁 `java.time` 替换 `Calendar`、误配 `additivity="true"` 导致同一日志重复落盘多份）。此类说明根因后可直接进入单问题修改闭环。
   - **B 类（设计取舍 / 架构与运维契约变更）**：涉及**可观测性 vs 性能**（如调高 `Net` 收发包日志级别影响测试服联调抓包）、**一致性 vs 性能**（如为排行榜/公会列表增加本地短 TTL 缓存）、**弱网重放容错 vs 内存**（如调整 `GameClient.recentMessages` 缓存策略）、**并发串行边界变更**（如调整 `playerId == 0` 登录邮箱路由或拆锁）、**持久化窗口/连接池并发模型变更**（如改存档频率、脏标记策略或 `DAO` 并发模型）。**此类严禁 AI 擅自动刀，必须在修改前向开发者清晰列出「原设计意图 → 拟改方案与备选 → 预期收益 vs 潜在代价」，获得开发者明确确认后才允许实施。**
4. **严格一次只改一个问题 + 滚动基线（Strictly One Problem Per Loop & Rolling Baseline）**：每轮编译、部署与压测**只允许修改唯一 1 个问题**——即便同时定位到多个明确的 P0/P1 瓶颈，也严禁打包在同一轮修改（混改会破坏控制变量，无法证明究竟哪项改动真正生效，甚至掩盖其中某项负优化）。当前问题经复测证实有效并保留（`KEEP`）后，**必须将该轮产出的 `perf-report.json` 设为下一轮的新基线（Rolling Baseline）**，再处理下一个问题。
5. **先本地正确性门禁，再远程部署**：每次修改 Java 代码后，必须先通过 `mvn compile` 与受影响模块定向 JUnit 回归（必要时附 `gm-panel-check` / `module-acceptance-platform`），**严禁把未通过单测的代码直接部署到 Linux 压测**。
6. **必须用双端测试数据证明优化实际有效，无实证或负优化立即回滚（Data-Proven Efficacy Only）**：基线与复测必须保持完全一致的负载参数（`BotCount`、`LoginConcurrency`、`BotSendIntervalMs`、`DurationMinutes`、`WarmupSeconds`、`ProfileDurationSeconds`、`ProtocolFilter`）。判断有效必须同时具备**客户端体感指标（目标协议 RT / 整体 RPS / 响应率）**与**服务端对应病灶指标（目标 JFR 热点帧、`MAILBOX_QUEUE`、`sqlPerRequest`/`redisPerRequest`、锁等待或 GC 停顿）**的双端实测改善证据；若测试数据处于噪声区间无法证实有效，或出现退化，立即回滚本轮修改（`REVERT`），绝不保留“理论上更快但数据未证实”的代码。
7. **最大迭代熔断上限**：单次调优任务默认最多执行 **5 轮单问题迭代**（或连续 **2 轮**核心指标提升 `< 3%` 即提前收敛停机），避免陷入收益递减死循环。

---

## 二、端到端自主调优闭环（Phase 0 → Phase 7）

### Phase 0：前置核查与任务初始化

1. 核对目标压测范围（全协议混压 / 指定模块或协议正则 / 指定目标服务 `gameserver` / `crossserver` / `loginserver`）与成功目标（例如：目标协议 P99 < 20ms、RPS 提升 ≥ 20%、GC 停顿占比 < 1%、零 Virtual Thread Pinning）。
2. 检查 Linux `test` 环境就绪状态与本地工作区状态：
   ```powershell
   pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action doctor
   pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action health -Service all
   git status --short
   ```
   - 若远端 `ops/` 脚本有更新，先执行 `deploy.ps1 -Env test -Action sync-ops`。
   - 若确认将修改源码，按 [AGENTS.md](../../../AGENTS.md) 启动主会话 SOP 任务（`Task -Operation Start`，默认 `T2`）。

---

### Phase 1：阶梯探顶与采集干净基线（Step-Load & Baseline）

1. **未知容量上限时先做阶梯探顶**（默认由独立 Linux 压测机 `192.168.109.129` 远端发压，避免低负载采样全是空闲轮询）：
   ```powershell
   pwsh -NoProfile -File ./ops/deploy/run-stepload.ps1 `
       -Env test `
       -Tag knee_probe `
       -BotSteps @(20, 50, 100) `
       -DurationMinutes 1 `
       -WarmupSeconds 12 `
       -ProfileDurationSeconds 20
   ```
   读取 `STEPLOAD_REPORT.md` 中的 `Recommended Baseline BotCount`，选择拐点附近的稳态负载作为调优基线。
2. **锁定基线压测 + 并发 JDK 25 采样 + 服务端 I/O 遥测窗口**，保存基线报告路径 `$baselineJson`：

```powershell
# 示例：由 129 远端混压 30 机器人 2 分钟，预热 20s 后自动重置 /gm-console/api/ops/perf 窗口并对 128 gameserver 并发采样 45s
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 `
    -Env test `
    -Tag baseline `
    -ProfileService gameserver `
    -BotCount 30 `
    -LoginConcurrency 8 `
    -BotSendIntervalMs 500 `
    -DurationMinutes 2 `
    -WarmupSeconds 20 `
    -ProfileDurationSeconds 45
```

- 若聚焦特定业务模块/协议（如公会、商店、战斗），加 `-ProtocolFilter "<正则>"`（只改隔离目录 `messages.csv`，不污染仓库）。
- 若已明确怀疑某组 Java 类/方法，可追加 `-MethodTiming "cn.game.games.net.game.module.<pkg>.*"` 开启 JDK 25 JEP 520 精细方法计时。
- **基线有效性核验**：读取 `<runDir>/PERF_REPORT.md` 与 `<runDir>/profile/SUMMARY.md`，确认：
  - `client.loginFail == 0` 且 `client.responseRatePercent >= 99.5%`（若基线本身大量超时或报错，先排查功能 Bug/配置/中间件，不要盲目调优）；
  - `execution.profileCaptured == true` 且 JFR 存在有效样本。

---

### Phase 2：多维热点分诊矩阵（Root-Cause Triage）

读取 `<runDir>/perf-report.json` 与 `<runDir>/profile/SUMMARY.md`，按以下 5 维优先级定位**当前首要瓶颈**：

| 维度 | 核心证据来源 | 典型症状 | 常见优化方向（结合本服架构） |
|---|---|---|---|
| **1. 虚拟线程 Pinning / 锁竞争** | `jfrViews.pinned-threads`、`virtualThreads.end.virtualWithMonitorsOrBlocked`、`jfrViews.contention-by-site` | Carrier 线程被钉住、吞吐上不去但 CPU 偏低、长尾 P99 尖刺 | 将虚拟线程阻塞路径中的 `synchronized` 替换为 `ReentrantLock`；缩小共享缓存锁粒度；避免在锁内做 RPC/DB/Redis I/O |
| **2. CPU 计算热点** | `jfrViews.cpu-time-hot-methods`（JDK 25 JEP 509 首选）、`jfrViews.hot-methods` | 业务方法/序列化/配表遍历/反射占高比例 CPU Samples | 消除循环内重复配表扫描与反射、预建索引/缓存不可变衍生数据、避免高频 `String.format` / 正则重编译 / 全量 Protobuf 拷贝 |
| **3. 内存分配与 GC 压力** | `jfrViews.allocation-by-class`、`jfrViews.allocation-by-site`、`gc.gcPauseRatioPercent`、`gc.gcMaxPauseMs` | `gcPauseRatioPercent > 1%` 或大停顿引起协议 P99 抖动，热点位点高频分配 `byte[]`/`Calendar`/`HashMap$EntryIterator`/Jackson 缓冲 | 避免热路径频繁 `Calendar.getInstance()`（改用 `java.time` / 毫秒时间戳）、复用/预估集合初始容量、减少临时装箱与无谓快照全量克隆 |
| **4. 云 DB / 云 Redis / 跨服 RPC 放大与慢调用** | `serverTelemetry.amplification`（`sqlPerRequest`/`redisPerRequest`/`rpcPerRequest`）、`serverTelemetry.ioStats`（Top SQL Mapper / Top Redis Key 前缀）、`serverTelemetry.hikariPool`、`serverTelemetry.mailboxes`、`client.topSlowProtocols` | 单请求触发数十次 Redis/SQL（N+1）、HikariCP `threadsAwaitingConnection > 0`、热点实体 `ActorMailbox` 队列积压、或特定协议 P99 远高于均值 | 合并循环内 N+1 Redis/MySQL 查询（改用 `RBatch`/批量 SQL/内存缓存）、检查缺失索引、拆分公共热点邮箱锁粒度、避免热路径同步阻塞非关键跨服调用 |
| **5. 异常风暴与日志过载** | `jfrViews.exception-by-type`、`jfrViews.exception-by-site`、`RandomAccessFile.writeBytes0` | 高频抛出/捕获异常做流程控制，或同步日志/Protobuf `TextFormat` 打印占高 CPU | 消除常规分支抛异常（改用明确返回码/预判）、检查压测路径是否存在 `INFO` 级大报文日志序列化（遵循 `coding-style.md` 日志级别） |

定位到当前瓶颈清单后，阅读对应源码（结合 [module-map.md](../../context/module-map.md) 与 [ai-coding.md](../../context/ai-coding.md)），按收益高低排序，但**本轮只锁定排第 1 的单一问题**进入下一步，其余问题放入待验证候选队列（绝不合并修改）。

---

### Phase 2.5：问题定性分流与开发者确认门禁（Bug vs. Design Trade-off Gate）

对本轮锁定的**唯一目标问题**进行定性评估，决定“直接修改”还是“先与开发者确认”：

| 定性类别 | 判定标准 | 本项目典型场景示例 | AI 必须执行的动作 |
|---|---|---|---|
| **A 类：纯 Bug / 无损等价优化** | 完全不改变外部业务语义、一致性时效、并发串行保护范围、容错重放机制及研发日常调试体验 | 分页参数漏传、循环内重复查不变配表/Spring Bean、同语义无锁日期计算替换 `Calendar`、日志 `additivity="true"` 误配导致同一内容重复写 3 个文件 | 记录单问题假设（目标文件、成因、预期改善的服务端指标与客户端指标），**直接进入 Phase 3** |
| **B 类：设计取舍 / 契约变更** | 涉及一致性、实时性、弱网重放、并发顺序边界、存档崩溃窗口、连接池资源配额或测试服日志可观测性的权衡 | 关闭/调高测试服 `Net` 协议日志级别（影响联调排障）、给公会列表/排行榜加本地 TTL 缓存（牺牲强实时）、裁剪 `GameClient.recentMessages` 重放队列、改动 `playerId == 0` 登录邮箱路由模型、切换 `DAO` 虚拟线程/连接池并发上限、整行存档改脏标记 | **暂停动刀，先向开发者提问确认**：说明①当前代码的设计保护意图；②拟采用的优化方案（含折中开关方案，如仅压测模式生效）；③预期性能收益与取舍副作用。**待开发者确认方案后再进入 Phase 3** |

> **边界模糊原则**：只要不确定某处写法是“历史疏漏”还是“刻意取舍”，一律按 **B 类** 先向开发者确认，不擅自假设。

---

### Phase 3：实施单问题精准修改（Strictly Single-Problem Edit）

1. **只修改当前锁定的这 1 个已确认问题**（严禁顺手搭车修改待办队列里的第 2 个问题），遵循 [coding-style.md](../../context/coding-style.md)（中文注释、异常日志至少 `warn`、`OpType`/保存链路契约不变）。
2. 如改动触及 [project-policy.json](../../context/project-policy.json) 定义的高危触发器（`PlayerHelper` 资源变更、`CborSnappyUtil`/`DbEntity`/`PlayerSaveCoordinator` 持久化边界、`PbProtocol`/跨服 RPC），必须额外核对持久化冷重载与幂等语义；若超出 T2 范围，主动建议用户升级 T3。

---

### Phase 4：本地正确性门禁（部署前必过）

在 PowerShell 会话中通过 `& ./ai-sop.ps1` 留证执行编译与定向回归测试：

```powershell
# 1. 编译门禁
pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile compile-tests

# 2. 目标模块定向 JUnit 回归（严禁跳过）
& ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch perf-regression-iter<N> -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-stack/scripts/run-jvm-tests.ps1','-Project','<module>','-Test','<RelevantTestClass>') -TimeoutSeconds 900
```

- 若改动涉及已有 GM 测试台或模块双轨验收套件，按 [project-tooling.md](../../context/project-tooling.md) 第 3.1 节同步运行 `-Profile gm-panel-check` / `-Profile module-acceptance-platform`。
- **只有本地编译与相关单测全部 PASS，才允许进入 Phase 5。**

---

### Phase 5：部署至 Linux `test` 并验活

根据改动范围选择部署模式：
- 仅改 `game` 模块且未改 `util`/`core`/`protocol`：可用 `-Mode inc`（或确认 `target/classes` 已最新编译时用 `-Mode fast` 快速迭代）；
- 改动了 `util`/`core`/`protocol`：必须使用 `-Mode inc`（完整重打内部依赖 JAR）或 `-Mode full`：

```powershell
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action deploy -Service <gameserver|crossserver|loginserver> -Mode inc
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action health -Service all
```

- 可选：执行一次快速单账号冒烟（`run_client.ps1 -TestClass cn.game.simulation.test.ai.ClientRuntimeIdentityTest -LoginUrl http://192.168.109.128:9390 -GameId game_test -TestAccount perf_smoke_iter<N>`）确保基础登录链路完好。

---

### Phase 6：同口径复测、双端数据实证与保留(滚动基线)/回滚裁决

使用与当前对比基线 **完全相同** 的压测参数，附带 `-BaselineReport`（第 1 轮指向初始 `baseline`，第 $N$ 轮指向最近一次被 `KEEP` 的复测报告）运行复测：

```powershell
pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 `
    -Env test `
    -Tag iter<N>_<single_issue_slug> `
    -ProfileService <service> `
    -BotCount <同当前基线> `
    -LoginConcurrency <同当前基线> `
    -BotSendIntervalMs <同当前基线> `
    -DurationMinutes <同当前基线> `
    -WarmupSeconds <同当前基线> `
    -ProfileDurationSeconds <同当前基线> `
    -BaselineReport "<current_active_baseline>/perf-report.json"
```

根据 `<iterN>/perf-report.json` 中的 `comparison`、`serverProfile` 与 `serverTelemetry` 做出严格的数据实证裁决：

| 裁决结果 | 判定条件（必须基于实测数据） | 后续动作 |
|---|---|---|
| **KEEP（实证有效·保留并滚动基线）** | 1) **正确性底线**：`responseRatePercent` 不低于基线且 `loginFail == 0`；<br>2) **客户端体感实证**：目标协议 P99/Avg 或整体 RPS 出现明确改善（通常 ≥ 5% 或消除长尾毛刺），且无其他协议明显恶化；<br>3) **服务端病灶实证**：本轮修改针对的内部指标（如对应方法 JFR CPU 占比、`MAILBOX_QUEUE`、`RPC_WAIT`、`sqlPerRequest`/`redisPerRequest`、GC 暂停占比或 Pinning 次数）同步显著下降，形成完整因果闭环 | 保留本轮单一改动；记录该项的前后实测数据对比；**将本轮 `<iterN>/perf-report.json` 更新为新的活动基线（Rolling Baseline）**；若还需优化下一个问题且未触及 5 轮熔断上限，回到 **Phase 2 / Phase 2.5** |
| **NEUTRAL（数据未证实有效）** | 核心指标波动在 ±3% 噪声区间内，或服务端目标病灶指标未见明显下降（无法从测试数据证明该改动实际有效） | **默认 REVERT（回滚）**任何增加代码复杂度或触及设计取舍的改动，保持基线不变（仅极简纯 Bug 修复可在说明后保留）；连续 2 轮无实质收益时触发收敛停机 |
| **REVERT（负优化·立即回退）** | 响应率下降、出现新增服务端异常/超时、或目标延迟/吞吐/GC 明显恶化 | 立即撤销本轮源码/配置改动，并重部署或执行 `deploy.ps1 -Env test -Action rollback -Service <svc>` 恢复到上一有效基线版本；记录失败假设避免重复尝试 |

---

### Phase 7：收尾交付与性能报告

达到目标或触发熔断停机后：
1. 确保最终保留代码已通过本轮最新编译与相关单测验证，且符合 `AGENTS.md` 当前档位同步要求（`RecordSync` + `Task Complete`）。
2. 向用户交付结构化调优报告，至少包含：
   - **实验口径**：目标环境 `test`、服务版本、负载参数与采样时长；
   - **基线 vs 最终核心指标对比表**（RPS、加权 Avg、目标协议 P50/P90/P99、响应率、CPU%、RSS、GC 停顿次数/占比、虚拟线程 Pinning 数）；
   - **每轮迭代台账**（假设 → 改动文件 → 量化变化 → KEEP/REVERT 结论）；
   - **报告产物路径**（基线与终版 `PERF_REPORT.md` / `profile/SUMMARY.md`）；
   - **残余次要瓶颈与后续建议**（下一步可优化方向）。
