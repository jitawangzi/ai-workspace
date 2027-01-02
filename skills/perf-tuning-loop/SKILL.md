---
name: perf-tuning-loop
description: 面向本 Java 游戏服务端的自主「场景与测量工具选型 → 噪声标定基线 → 热点剖析（JDK 25 JFR / 虚拟线程 / GC / I/O 放大）→ 纯Bug/设计取舍分流确认 → 可证伪假设 → 单问题精准优化 → 正确性回归 → Linux test 重部署 → 两阶段同口径复测 → 规则化裁决保留(滚动基线)/补丁回退」闭环调优 Skill。允许 AI 按需编写定向压测/组件基准用例，内置测量有效性契约、设计取舍开发者确认门禁、严格一次只改一个问题与禁止触碰生产红线。
---

# Perf Tuning Loop Skill（自主压测与性能热点调优闭环）

> **真源与架构边界声明**：
> - 本 Skill 唯一真源位于 `.ai-workspace/skills/perf-tuning-loop/SKILL.md`（随 `.ai-workspace.git` 版本控制，经安装器投影至 `.agents/skills/` 与 `.claude/skills/`）；**调优纪律只在本文件维护**，[linux-ops-and-perf.md](../../context/linux-ops-and-perf.md)（命令与环境）和 [doc/server-loadtest-and-perf-methodology.md](../../../doc/server-loadtest-and-perf-methodology.md)（方法论与 L1~L4 场景定义）只做引用，不复写规则。
> - 运行时运维脚本与压测编排器位于独立仓库 `ops/`（`game-ops.git`）；压测客户端位于 `simulationclient/`。
> - **运行时基准（统一锁定 JDK 25）**：本项目已确定全面采用 **OpenJDK 25 LTS**（Linux `test` 服 `128`、压测机 `129` 及未来生产环境均统一运行 JDK 25；本地开发机与 Maven `pom.xml` 编译目标后续将独立任务升级对齐至 25）。本 Skill 的全部采样与分诊方向均严格按 **JDK 25 运行时语义**（JEP 491 虚拟线程 `synchronized` 无常规 Pinning、JEP 509 CPU-Time 采样、JEP 520 方法计时）定稿，严禁在低于 JDK 25 的 JVM 上做性能归因。
> - **SOP 档位纪律**：只读的压测体检、采样与诊断**不提前开 SOP 任务**；**确定要修改源码 / 配置 / 测试或压测用例前**按宿主根 [AGENTS.md](../../../AGENTS.md) `Task Start`（默认 **T2**，整个调优循环共用同一个 `taskId`）。若 Guard 拦截了采样命令本身（如编译写入），按拦截提示先 `Start` 再继续。触及五大高危触发器且明显超纲时主动建议升档，不擅自升档。
> - **版本控制**：`vcsDeliveryPolicy.hostCode = auto-push`，但**循环中途禁止 commit/push**；仅在 Phase 7 `Task Complete` 时随策略提交最终保留（`KEEP`）的改动。

---

## 一、铁律与安全护栏（Hard Guardrails）

1. **严禁触碰生产环境**：只允许 `-Env test`（或独立非生产压测环境）执行压测、采样与自动重部署；指向 `prod` / `PRODUCTION` 的请求立即拒绝。
2. **绝不以牺牲正确性换取跑分**：禁止删除参数校验、跳过事务/持久化、去掉必要的幂等与锁保护、吞异常或引入数据竞态；遵守 [coding-style.md](../../context/coding-style.md) 与 [defect-checkpoints.md](../../context/defect-checkpoints.md)。
3. **改动前强制区分「纯 Bug」与「设计取舍」**（判定标准与交互方式见 Phase 2.5）：B 类严禁 AI 擅自动刀；边界模糊一律按 B 类处理。
4. **严格一次只改一个问题 + 滚动基线**：每轮编译、部署、复测只允许包含 1 个问题的改动；`KEEP` 后该轮复测报告即成为下一轮基线。**测量工具（压测程序 / 基准用例）的改动与被测服务端改动不得出现在同一轮**。
5. **先本地正确性门禁，再远程部署**：未通过编译与相关单测的代码禁止部署压测。
6. **测量有效性先于结论**：任何一次测量只要违反第二章「测量契约」，结论一律为 `INVALID`，不得据此 `KEEP`，也不得据此认定“负优化”。
7. **裁决规则化，禁止肉眼拍板**：`KEEP / NEUTRAL / REVERT / INVALID` 必须按 Phase 6 的量化规则输出并落盘 `verdict.json`；无实证或负优化立即回退，绝不保留“理论上更快但数据未证实”的代码。
8. **熔断上限**：默认最多 **5 个有效迭代**（`INVALID` 重跑不计数）；连续 **2 个**有效迭代未 `KEEP` 即收敛停机；总时长预算默认 **3 小时**；达成 Phase 0 成功目标立即停机。

---

## 二、测量契约与测量工具选型

### 2.1 测量契约（任何测量工具产出的数据都必须满足）

| 契约项 | 要求 | 不满足时 |
|---|---|---|
| **同口径指纹** | 基线与复测的全部负载/采样参数一致（见 2.4 清单），并记录代码指纹 `gitHead + sha256(git diff HEAD)` | `INVALID` |
| **稳态窗口对齐** | 客户端与服务端指标覆盖同一稳态窗口（预热期样本必须排除或已知并按 2.3 规避） | 客户端指标降级为辅助证据 |
| **发压能力核验** | 记录理论发包上限 `expectedSendRps` 与实际发包率 `actualSendRps`；当服务端平均 RT 远小于 `BotSendIntervalMs` 时若 `actual < 85% × expected`，或压测机 CPU > 80% / 主循环明显滞后 → `LOADGEN_SATURATED` | `INVALID` |
| **样本量下限** | 用 P99 下结论的目标协议在窗口内样本数 ≥ 1000；不足时改用 P90（≥ 200 样本），再不足则延长时长 | 该分位不得作为裁决依据 |
| **观测开销一致** | `ProfileSettings`、`MethodTiming`（JEP 520 插桩有开销）、日志级别等两边一致；重型诊断采样与裁决测量可拆成两次跑 | `INVALID` |
| **JVM 状态对等** | 每次测量均为「目标服务刚重启 + 相同预热（≥ 45~60s）」后的稳态 | `INVALID` |
| **噪声已标定** | 当前环境与工具组合已完成 Phase 1 A/A 标定，得到各主指标变异系数 σ | 不得进入 Phase 6 裁决 |
| **机器可读产物** | 输出 JSON（M1 为 `perf-report.json`；M2/M3 自建用例须输出等价字段的 `metrics.json`） | 不得作为裁决依据 |

**主裁决指标（效率优先）**：在发包速率受控的模型下，RPS 由发压端决定而非服务端容量，**不得把 RPS 当作主指标**（容量探顶场景除外）。主指标按优先级取：
1. **单请求成本**：`cpuMsPerRequest`（服务端进程 CPU 时间 ÷ 窗口请求数）、`allocBytesPerRequest`、`sqlPerRequest` / `redisPerRequest` / `rpcPerRequest`；
2. **目标协议延迟**：P50 / P90（样本足够时 P99）；
3. **资源水位**：GC 停顿占比与最大停顿、锁竞争、`MAILBOX_QUEUE` 积压、RSS。

### 2.2 测量工具选型（Phase 0 必选，按问题选工具而非反过来）

现有压测程序（`run-loadtest.ps1` / `ServerTestContext`）早期主要面向**协议级通用随机压测**开发，逻辑较轻量粗糙，适合做宏观混压体检或无复杂前置状态的单模块发包，但**并不能覆盖所有需要精细状态前置或高强度单点争用的性能瓶颈**。因此，AI 在调优前必须先评估现有压测程序是否能真实复现目标瓶颈，按需选择、改进压测工具或**自行编写针对性的压测/基准测试用例**：

| 工具 | 形态 | 适用 | 产物与位置 |
|---|---|---|---|
| **M1 协议级远端压测** | 现有 `run-loadtest.ps1` / `run-stepload.ps1`，`129` 远端发压 | 全协议混压体检、`-ProtocolFilter` 单模块基准（L1）、长时浸泡（L4） | `perf-report.json` / `PERF_REPORT.md` |
| **M2 定向场景压测** | AI 编写的模拟客户端场景（复用 [client-test.md](../../context/client-test.md) 白盒 SDK / `ServerTest` 体系），在 `129` 运行 | 登录风暴（L2）、同公会/同排行榜等共享实体争用（L3）、特定业务链路时序 | 场景类放 `simulationclient` 对应测试包；输出 `metrics.json` |
| **M3 进程内组件基准** | AI 编写的 JUnit 基准（预热迭代 + 多轮测量 + `System.nanoTime` + `com.sun.management.ThreadMXBean#getCurrentThreadAllocatedBytes`），不引入 JMH | 纯 CPU / 分配热点（配表遍历、序列化、日期计算、集合拷贝）的预筛与病灶证据 | 放受影响模块 `src/test`，类名用 `*PerfBenchmark`（不匹配默认 surefire 规则，按需定向运行）；输出 `metrics.json` |

**编写或修改测量用例的规则**：
- 测量用例属于**测试资产**：修改前须已 `Task Start`；可复用的用例保留在仓库并在报告中登记路径，一次性用例放 `.ai-workspace/.runtime/perf/loops/<loopId>/` 不入库。
- **新工具首次使用前必须 A/A 标定**（Phase 1），证明其自身可重复；工具有任何改动 → 重新标定并重建基线。
- 允许 AI 按需改进现有压测程序（M1），但须作为**独立迭代**完成（不与服务端改动混在同一轮），改动后重新标定基线。
- **M3 的证据边界**：M3 可用于预筛与服务端病灶证据。若成功目标是端到端指标，`KEEP` 原则上仍需 M1/M2 证实；仅当预期收益低于 M1/M2 噪声分辨率时，允许以「M3 显著改善（≥ 3σ_M3）+ M1/M2 非劣（无超出 3σ 的退化）」作为 `KEEP` 依据，并在报告中注明。

### 2.3 M1 已内建测量能力与使用要点

`run-loadtest.ps1`、`ServerTestContext`、`GlobalMessageStatistics`、`profile.sh` 与 `compare-perf.ps1` 已内建以下测量契约保障，调用时须遵循对应约定：
- **解除全局单包串行节流（`-SendIntervalMs 0` 默认生效）**：`ServerTestContext` 默认整轮批量轮询就绪客户端（无包可发时休眠 `1ms`），不再受 `1000 / SendIntervalMs` 全局天花板限制，自动输出 `expectedSendRps`、`actualSendRps` 与 `loadGenSaturated`。
- **存量账号池复用（固定 `-BotIdStart`）**：同一调优循环（含 A/A 标定与历次复测）**必须显式传入同一个固定 `-BotIdStart`**（如 `90000000`）；首次使用新号段的那一跑会触发注册与创角写库，仅作建号预热跑，不得纳入 A/A 标定或对比基线。
- **双端稳态窗口对齐（`-WarmupSeconds`）**：客户端 `GlobalMessageStatistics` 通过 `-Dpressure.warmupSeconds` 自动剔除预热期内发出的登录与冷启动请求（记录于 `client.warmupExcluded`），与服务端 `/gm-console/api/ops/perf/reset` 及 `profile.sh` 稳态窗口对齐。
- **每机器人独立确定性随机源（`-Seed` 默认 `20261217`）**：每个 `botId` 派生独立 `Random` 实例，不受其他机器人网络回包快慢干扰；`compare-perf.ps1` 自动校验高占比协议（>5%）的请求占比相对漂移 ≤ 10%。
- **单请求效率与异常增量自动采集**：`profile.sh` 基于 `/proc/<pid>/stat` 内核时钟滴答差值精确计算采样窗口内的 `windowCpuMs` 与 `serverErrorLogDelta` / `serverTimeoutLogDelta`，`run-loadtest.ps1` 自动汇总 `efficiency.cpuMsPerRequest`、`sqlPerRequest`、`redisPerRequest`、`rpcPerRequest`。
- **确定性对比与噪声标定引擎**：统一由 `ops/deploy/compare-perf.ps1`（`-Mode calibrate` / `-Mode verdict`）校验 19 项参数一致性并生成 `noise.json` 与 `verdict.json`。

### 2.4 同口径参数清单（M1，由 `compare-perf.ps1` 自动强校验）

`env`、`runnerMode`、`profileService`、`profileSettings`、`methodTiming`、`restartBeforeRun`、`botCount`、`botIdStart`、`seed`、`loginConcurrency`、`loginIntervalMs`、`sendIntervalMs`、`botSendIntervalMs`、`durationMinutes`、`warmupSeconds`、`profileDurationSeconds`、`singleMessage`、`msgGroup`、`protocolFilter`。M2/M3 用例须在 `metrics.json` 中声明等价的参数清单。

---

## 三、端到端自主调优闭环（Phase 0 → Phase 7）

### Phase 0：目标、场景与工具选型，初始化循环状态

1. 明确**成功目标**（如：目标协议 P90 < 20ms、`cpuMsPerRequest` 降 ≥ 20%、GC 停顿占比 < 1%）与**场景层级**（L1 单模块基准 / L2 登录风暴 / L3 共享状态争用 / L4 浸泡与存盘周期，定义见方法论文档第三节）。存盘周期毛刺、内存泄漏类问题必须选 L4（时长 ≥ 2 个存盘周期）。
2. 按 2.2 选择测量工具（M1/M2/M3），如需编写新用例，在状态文件中登记计划。
3. 环境与工作区体检：
   ```powershell
   pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action doctor
   pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action health -Service all
   git status --short
   ```
   - 远端 `ops/` 脚本有更新时先 `deploy.ps1 -Env test -Action sync-ops`。
   - 本次调优范围内的宿主代码路径须无未提交的无关改动（否则先与用户确认），以保证补丁式回退可用。
4. 创建或恢复循环状态文件 `.ai-workspace/.runtime/perf/loops/<loopId>/state.json`（结构见第四章）；**每个 Phase 结束都写回**，会话中断或上下文压缩后从该文件恢复。

---

### Phase 1：探顶、A/A 噪声标定与干净基线

1. **未知容量时先阶梯探顶**（M1）：
   ```powershell
   & ./ops/deploy/run-stepload.ps1 `
       -Env test -Tag knee_probe -BotSteps @(20, 50, 100) `
       -DurationMinutes 1 -WarmupSeconds 12 -ProfileDurationSeconds 20
   ```
   读取 `STEPLOAD_REPORT.md` 时，除 `Recommended Baseline BotCount` 外**必须核验每档 `expectedSendRps` 与实际 RPS**：若 RPS 不再随档位增长而服务端 CPU 仍低，说明撞上的是压测端上限（`LOADGEN_SATURATED`），应调小 `SendIntervalMs` 后重探，而不是把它当服务端拐点。理想基线负载位于服务端 CPU 约 60%~80%、P90 开始上扬的区间。
2. **重启目标服务 + 预热后采集基线，并用 `compare-perf.ps1 -Mode calibrate` 做 A/A 标定**：同一代码、同一参数（建议带 `-RestartBeforeRun` 与固定已建号的 `-BotIdStart`）**连续 2~3 次**测量，自动计算各主指标的变异系数 σ；若输出 `CALIBRATION_STATUS=UNSTABLE_ENVIRONMENT`（任一主指标 σ > 10%）→ 报告“环境不稳定”并停机，不进入调优。
   ```powershell
   # 连续运行 aa1 / aa2（必要时 aa3），注意首次启用新 BotIdStart 段需先跑一次建号预热并丢弃
   pwsh -NoProfile -File ./ops/deploy/run-loadtest.ps1 `
       -Env test -Tag baseline_aa1 -ProfileService gameserver -RestartBeforeRun `
       -BotCount 30 -BotIdStart 90000000 -Seed 20261217 -LoginConcurrency 8 `
       -SendIntervalMs 0 -BotSendIntervalMs 500 `
       -DurationMinutes 2 -WarmupSeconds 45 -ProfileDurationSeconds 45

   # A/A 标定：输出 noise.json 并自动选出中位数报告作为 activeBaseline（在 pwsh 会话中用 & 传数组，或用逗号拼接路径）
   & ./ops/deploy/compare-perf.ps1 `
       -Mode calibrate `
       -Reports @("<aa1>/perf-report.json", "<aa2>/perf-report.json", "<aa3>/perf-report.json") `
       -PrimaryMetric cpuMsPerRequest `
       -OutJson ".ai-workspace/.runtime/perf/loops/<loopId>/noise.json"
   ```
   - 聚焦模块时加 `-ProtocolFilter "<正则>"`；怀疑具体类/方法时用 `-MethodTiming`，但**基线与复测必须同开同关**。
3. **基线有效性核验**：确认 `noise.json` 中 `status == "CALIBRATED"`，`execution.profileCaptured == true` 且 JFR 有有效样本。基线本身大量超时或报错 → 先按 [debugging-playbook.md](../../context/debugging-playbook.md) 排查功能/配置/中间件问题，不盲目调优。
4. 将 `noise.json.recommendedActiveBaseline` 设为 `activeBaseline`，`noise.json` 路径与 σ 写入 `state.json.noise`。

---

### Phase 2：多维热点分诊与可证伪假设

读取 `perf-report.json`、`profile/SUMMARY.md`（及 M2/M3 的 `metrics.json`），按以下维度定位瓶颈：

| 维度 | 核心证据来源 | 典型症状 | 常见优化方向（JDK 25 + 本服架构） |
|---|---|---|---|
| **1. 锁竞争 / 串行排队** | `jfrViews.contention-by-site`、`serverTelemetry.mailboxes`、`MAILBOX_QUEUE` 分位、`jfrViews.pinned-threads` | CPU 不高但吞吐上不去、热点实体邮箱积压、P99 尖刺 | 缩小共享结构锁粒度、避免锁内做 RPC/DB/Redis I/O、拆分公共热点邮箱的非必要串行段。**JDK 25（JEP 491）下 `synchronized` 内阻塞已基本不再钉住载体线程，不要为“防 Pinning”机械地把 `synchronized` 换成 `ReentrantLock`**；仅当 JFR `VirtualThreadPinned` 实际计数 > 0 时，排查剩余的 Native/JNI 帧或类初始化（`<clinit>`）钉住 |
| **2. CPU 计算热点** | `jfrViews.cpu-time-hot-methods`（JEP 509 首选）、`jfrViews.hot-methods` | 业务方法/序列化/配表遍历/反射占高比例 CPU | 消除循环内重复配表扫描与反射、预建索引、缓存不可变衍生数据、避免高频 `String.format` / 正则重编译 / 全量 Protobuf 拷贝 |
| **3. 内存分配与 GC** | `jfrViews.allocation-by-class` / `allocation-by-site`、`gc.gcPauseRatioPercent`、`gc.gcMaxPauseMs` | GC 停顿占比 > 1% 或大停顿引起 P99 抖动 | 热路径用 `java.time` / 毫秒时间戳替代 `Calendar`、预估集合容量、减少装箱与无谓全量快照克隆 |
| **4. DB / Redis / 跨服 RPC 放大** | `serverTelemetry.amplification`、`serverTelemetry.ioStats`、`serverTelemetry.hikariPool`、`client.topSlowProtocols` | 单请求数十次 Redis/SQL（N+1）、`threadsAwaitingConnection > 0` | 合并 N+1（`RBatch` / 批量 SQL / 内存缓存）、补索引、避免热路径同步阻塞非关键跨服调用 |
| **5. 异常风暴与日志过载** | `jfrViews.exception-by-type` / `exception-by-site`、`RandomAccessFile.writeBytes0` | 异常做流程控制、同步大报文日志占高 CPU | 消除常规分支抛异常、检查 `INFO` 级大报文序列化（遵循 `coding-style.md` 日志级别） |

**分诊输出（写入 `state.json.candidates`）**：
1. 每个候选估算其**占比**（如热点帧 CPU 占比、该协议 I/O 放大次数），按阿姆达尔定律估算收益上限；**预期收益低于当前工具噪声分辨率（< 3σ）的候选，要么换更灵敏的工具（如 M3），要么不进入本轮**，不在边角问题上空耗轮次。
2. 每个候选必须先写**可证伪假设**：`目标文件/方法 → 成因 → 预期变化的服务端病灶指标（名称、方向、量级）→ 预期变化的客户端指标`。未写假设的候选不得进入 Phase 3。
3. 结合 [module-map.md](../../context/module-map.md) 与 [ai-coding.md](../../context/ai-coding.md) 阅读源码确认成因，按收益排序，**本轮只锁定排第 1 的单一问题**。

---

### Phase 2.5：问题定性分流与开发者确认门禁

| 定性类别 | 判定标准 | 本项目典型场景 | AI 动作 |
|---|---|---|---|
| **A 类：纯 Bug / 无损等价优化** | 不改变外部业务语义、一致性时效、并发串行保护范围、容错重放机制及研发日常排障体验 | 分页参数漏传、循环内重复查不变配表/Spring Bean、同语义 `java.time` 替换 `Calendar`、日志 `additivity="true"` 误配导致重复落盘 | 记录假设后直接进入 Phase 3 |
| **B 类：设计取舍 / 契约变更** | 涉及一致性、实时性、弱网重放、并发顺序边界、存档崩溃窗口、连接池配额或测试服日志可观测性的权衡 | 调整测试服 `Net` 协议日志、给公会列表/排行榜加本地 TTL 缓存、裁剪 `GameClient.recentMessages`、改动 `playerId == 0` 登录邮箱路由、调整 `DAO` 并发模型/连接池上限、整行存档改脏标记 | **暂停动刀**，按下方方式向开发者确认 |

**B 类确认方式（一次打断、逐个执行）**：
- Phase 2 分诊完成后，若**高优先级候选（收益排序前列、预期收益可被测出）中含 B 类**，在动刀前**一次性**列出这些 B 类问题，每项说明：①当前设计的保护意图；②拟改方案与备选（含“仅压测开关下生效”等折中）；③预期收益 vs 副作用。开发者拍板后，再严格按“一次只改一个问题 + 滚动基线”逐个执行。
- B 类问题不使用静态预授权清单，也**不得因未获确认就自动跳过高优 B 类、转而改低收益 A 类边角**；等待答复期间，仅可先处理预期收益同量级（≥ 3σ 可测）的 A 类候选。
- 低优先级 B 类候选记入 `state.json.pendingDecisions`，在 Phase 7 报告中列出，永不自动实施。
- **边界模糊原则**：不确定是“历史疏漏”还是“刻意取舍”，一律按 B 类处理。
- **与 `project-goals` / `design-principles` 及 `empirical-research` 协同校准**：
  - 拟定候选方案与推荐选项时，必须先对照 [project-goals.md](../../context/project-goals.md)（SLO 预算与 `1MiB/4MiB` 快照红线）和 [design-principles.md](../../context/design-principles.md)（`DP-01`～`DP-06` 偏序天平）：凡命中已明确授权的无损等价项（如静态不可变配表预建只读 `Map` 索引消除线性扫描 `DP-03`）按 A 类推进；涉及改变对外时效/日志/并发边界的 B 类项（如跨服公共读接口加 `3~10s` 本地短 TTL 缓存 `DP-02`），直接引用对应 `DP-*` 条款作为向开发者确认时的首选推荐依据；
  - 若动刀前对候选数据结构、序列化或缓存的微观收益存疑，优先按 [empirical-research](../../../.ai-sop/skills/empirical-research/SKILL.md) 编写 M3 `*PerfBenchmark` 微探针先在本地证伪，过滤掉收益低于噪声带或撑爆单 CCU 内存预算的方案。

---

### Phase 3：单问题精准修改（含表征测试与补丁检查点）

1. 尚未开任务时，此刻按 AGENTS.md `Task Start`（默认 T2）。
2. **表征测试先行**：改动涉及缓存、批量合并、数据结构替换、序列化等复杂逻辑，且目标方法缺少直接单测时，先补一个锁定当前输入/输出/副作用的表征测试并确认通过；纯配置级调整（如 Log4j2 `additivity`）不强制。
3. **补丁检查点**（不 commit 也能精确回退）：
   - 代码基线 = Git 暂存区：每次 `KEEP` 后执行 `git add -- <本轮文件>`，把已保留成果固化到暂存区；
   - 本轮修改完成后保存 `git diff --binary -- <本轮文件>`（工作区 vs 暂存区）为 `loops/<loopId>/iter<N>.patch`；
   - 回退本轮：`git apply -R loops/<loopId>/iter<N>.patch`（或 `git restore --worktree -- <本轮文件>`，恢复到暂存区中的已保留状态），不会冲掉前几轮 `KEEP` 的成果。
4. **只改当前锁定的 1 个已确认问题**，遵循 [coding-style.md](../../context/coding-style.md)。触及 [project-policy.json](../../context/project-policy.json) 高危触发器（`PlayerHelper` 资源变更、`CborSnappyUtil`/`DbEntity`/`PlayerSaveCoordinator` 持久化边界、`PbProtocol`/跨服 RPC）时额外核对冷重载与幂等语义；超出 T2 范围时主动建议升档。

---

### Phase 4：本地正确性门禁（部署前必过）

在 PowerShell 会话内用 `&` 调用（`-Arguments` 数组参数无法经 `pwsh -File` 传入）：

```powershell
# 1. 编译门禁
& ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile compile-tests

# 2. 目标模块定向 JUnit 回归（含 Phase 3 的表征测试，严禁跳过）
& ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch perf-iter<N>-regression -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-stack/scripts/run-jvm-tests.ps1','-Project','<module>','-Test','<RelevantTestClass>') -TimeoutSeconds 900
```

- 改动涉及已有 GM 测试台或模块双轨验收套件时，按 [project-tooling.md](../../context/project-tooling.md) 第 3.1 节运行 `-Profile gm-panel-check` / `-Profile module-acceptance-platform`。
- M3 基准用例同样经 `Task Run` 留证（`-Batch perf-iter<N>-bench`）。
- **只有本地门禁全部 PASS，才允许进入 Phase 5。**

---

### Phase 5：部署至 Linux `test`、验活并记录构建指纹

- 仅改 `game` 模块：`-Mode inc`（或确认 `target/classes` 已最新时 `-Mode fast`）；改动 `util`/`core`/`protocol`：`-Mode inc` 或 `-Mode full`。

```powershell
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action deploy -Service <gameserver|crossserver|loginserver> -Mode inc
pwsh -NoProfile -File ./ops/deploy/deploy.ps1 -Env test -Action health -Service all
```

- 记录本次构建指纹 `gitHead + sha256(git diff HEAD)` 到 `state.json` 与复测 Tag 说明中，证明测的确实是预期代码。
- 可选单账号冒烟：`run_client.ps1 -TestClass cn.game.simulation.test.ai.ClientRuntimeIdentityTest -LoginUrl http://192.168.109.128:9390 -GameId game_test -TestAccount perf_smoke_iter<N>`。

---

### Phase 6：两阶段同口径复测与规则化裁决

部署本身已重启服务（若 `activeBaseline` 使用了 `-RestartBeforeRun`，复测要么同样传 `-RestartBeforeRun`，要么在部署后保持一致配置；注意 `compare-perf.ps1` 会强校验 `restartBeforeRun` 字段一致），参数与 `activeBaseline` 完全一致（2.4 清单），M1 附带 `-BaselineReport "<activeBaseline>/perf-report.json"`。

**记号**：σ = Phase 1 标定的该指标变异系数；改善幅度 Δ 按“越小越好”指标取 `(基线 − 复测) / 基线`。

**裁决命令（M1 必须通过 `compare-perf.ps1` 执行）**：

```powershell
# 阶段一单次快筛（若返回 VERDICT=NEED_STAGE2_CONFIRM，再补跑 iter<N>_r2、iter<N>_r3 后把 3 份报告一并传入 -CandidateReports）
& ./ops/deploy/compare-perf.ps1 `
    -Mode verdict `
    -BaselineReport "<activeBaseline>/perf-report.json" `
    -CandidateReports @("<iterN>/perf-report.json") `
    -NoiseFile ".ai-workspace/.runtime/perf/loops/<loopId>/noise.json" `
    -PrimaryMetric cpuMsPerRequest `
    -HypothesisMetric <sqlPerRequest|redisPerRequest|cpuMsPerRequest|...> `
    -OutJson ".ai-workspace/.runtime/perf/loops/<loopId>/iter<N>/verdict.json" `
    -OutMarkdown ".ai-workspace/.runtime/perf/loops/<loopId>/iter<N>/VERDICT.md"
```

**阶段一：单次快筛（1 次复测）**

| 结果 | 条件 | 动作 |
|---|---|---|
| `INVALID` | 违反 2.1 任一契约（参数/指纹不一致、发压饱和、样本不足、协议占比漂移、观测开销不一致） | 修正测量条件后重跑，不计入迭代次数 |
| `REVERT` | 护栏被破坏：响应率下降 > 0.5 个百分点、`loginFail > 0`、窗口内新增 ERROR / 慢任务超时；或主指标退化超过 `max(3σ, 5%)`；或任一其他协议 P90 退化超过 `max(3σ, 10%)` | 立即回退（见下） |
| `NEUTRAL` | 假设中声明的**服务端病灶指标**变化 < 1σ（无论客户端指标如何） | 默认回退；仅「A 类纯 Bug 修复」可标记 `KEEP_AS_BUGFIX` 保留，且不计为性能收益 |
| 直接 `KEEP` | 主指标 Δ ≥ `max(3σ, 5%)`，且假设的服务端病灶指标同向显著变化，且无护栏/其他协议退化 | 保留并滚动基线 |
| 进入阶段二 | 主指标 Δ 落在 1σ ~ `max(3σ, 5%)` 的临界带 | 加跑 2 次 |

**阶段二：临界带确认（再跑 2 次，取 3 次中位数）**

- 中位数 Δ ≥ `max(2σ, 3%)`、服务端病灶指标同向、护栏无退化 → `KEEP`；否则 → `NEUTRAL`（默认回退）。

**裁决落盘**：优先调用 `ops/deploy/compare-perf.ps1` 自动校验参数一致性并生成 `loops/<loopId>/iter<N>/verdict.json`（若 `compare-perf.ps1` 尚未覆盖当前 M2/M3 自定义指标格式，则按本节规则严格计算并标注 `"mode": "manual"`）。`verdict.json` 至少包含：`verdict`、`mode`（`compare-perf.ps1` 或 `manual`）、参数指纹比对结果、构建指纹、各主指标与假设指标的基线值/复测值/Δ/σ、护栏指标、样本量、判定理由。

**后续动作**：
- **KEEP**：`git add -- <本轮文件>` 固化代码基线；本轮复测报告（阶段二时取中位数那次）直接升级为新的 `activeBaseline`——它本身就是“刚部署重启 + 相同预热”测得，无需再额外重启重测；σ 沿用 Phase 1（环境变更或累计 3 次 `KEEP` 后建议重新做一次 A/A 标定）。
- **NEUTRAL / REVERT**：`git apply -R iter<N>.patch` → 本地编译 → `deploy -Mode inc` → `health` → 核对构建指纹等于上次 `KEEP` 的指纹；`deploy.ps1 -Action rollback` 只回退一个版本，仅作紧急恢复手段，不作为常规回退路径。失败假设写入 `state.json.rejectedHypotheses`，避免重复尝试。
- 未触及熔断上限时回到 Phase 2 / 2.5 处理下一个候选。

---

### Phase 7：收尾交付与性能报告

1. 核对工作区只剩历次 `KEEP` 的改动（`git diff --cached` 与各 `KEEP` 轮补丁一致，工作区无已回退残留），且已通过最新编译与相关单测；按 AGENTS.md 完成 `RecordSync`（新增或修改的测量用例、表征测试归入 `-Tests`）与 `Task Complete`（按 `auto-push` 策略提交推送）。
2. 交付结构化调优报告，至少包含：
   - **实验口径**：环境、JDK 版本、场景层级、测量工具（M1/M2/M3 及用例路径）、负载参数、噪声 σ；
   - **基线 vs 最终对比表**：单请求成本（CPU ms / 分配字节 / SQL / Redis / RPC）、目标协议 P50/P90/P99、响应率、CPU%、RSS、GC 停顿次数/占比、锁竞争与 `VirtualThreadPinned` 计数；
   - **每轮迭代台账**：假设 → 改动文件 → 量化变化（含 σ 与样本量）→ 裁决 → `verdict.json` 路径；
   - **待开发者决策的 B 类清单**（`pendingDecisions`）与**被否决的假设**；
   - **测量工具改进建议**（如 2.3 中仍未消除的局限）与残余瓶颈。

---

## 四、循环状态文件 `state.json`

路径：`.ai-workspace/.runtime/perf/loops/<loopId>/state.json`（运行时产物，不入库）。最小结构：

```json
{
  "loopId": "20261217_guild_cpu",
  "feature": "<Feature>", "taskId": "<TaskId 或 null（尚未开任务）>",
  "goal": "目标协议 GuildList P90 < 20ms 且 cpuMsPerRequest 降 ≥ 20%",
  "scenario": { "level": "L1", "instrument": "M1", "params": { "BotCount": 30, "BotIdStart": 90000000, "SendIntervalMs": 1 } },
  "noise": { "cpuMsPerRequest": 0.03, "targetP90Ms": 0.06 },
  "activeBaseline": { "report": "<runDir>/perf-report.json", "buildFingerprint": "<gitHead>+<diffSha256>" },
  "iteration": 2, "budget": { "maxIterations": 5, "maxHours": 3, "consecutiveNonKeep": 0 },
  "candidates": [ { "id": "C3", "class": "A", "share": "12% CPU", "hypothesis": "...", "expectedMetric": "sqlPerRequest", "expectedDelta": "-40%" } ],
  "pendingDecisions": [ { "id": "C2", "class": "B", "proposal": "...", "tradeoff": "..." } ],
  "history": [ { "iter": 1, "candidate": "C1", "patch": "iter1.patch", "verdict": "KEEP", "verdictFile": "iter1/verdict.json" } ],
  "rejectedHypotheses": [ "..." ]
}
```

恢复规则：会话中断或上下文压缩后，先读 `state.json` 与最近一次 `verdict.json`，核对当前工作区/暂存区与 `history` 一致后再继续；不一致时停止并向用户报告，不猜测。
