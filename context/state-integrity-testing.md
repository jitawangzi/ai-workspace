<!-- context-meta owner:jitawangzi reviewedAt:2026-12-25 expiresAt:2027-06 -->
# 状态一致性与恢复验证

按变更范围复用现有用例，不把下表作为每次修改的全量必跑清单。相关入口：Profile `state-integrity`，通过已有 Java 运行器执行 game 模块中四组测试，并逐方法核对 `test-suites/state-integrity.json`，缺失、跳过、失败均不能由其他成功补足。

| 风险 | 现有载体（`game/src/test/java/cn/game/games/net/game/helper/`） | 证明范围 |
|---|---|---|
| 保存快照被后续修改污染 | PlayerSaveSnapshotTest | 真实序列化及映射参数、内存替身 DAO |
| 同玩家保存时序/失败 | PlayerSaveOrderingTest | 保存协调器的进程内顺序与完成信号 |
| 超时未知、迟到提交、重试和写保护 | PlayerSaveRiskTest | 可控时钟、邮箱、保存结果；不模拟真实断电 |
| 支付重复通知和不一致凭据 | PaymentIdempotencyTest | 幂等状态与证明字段、旧数据兼容 |

目标清单逐项列出方法名；调整测试方法时同步实际载体及预期，不通过删除缺失目标消除失败。该 Profile 不访问真实数据库，不代表玩家协议/真实集群或断电恢复验收。

## 数据库与崩溃窗口

真实数据库覆盖已有 `PlayerSaveDatabaseIT`；必须先核对该类实际环境条件、隔离库、唯一测试数据与精确清理，它会写测试记录。不得默认连接现有业务库，也不得把环境导致的跳过记为通过。

| 场景 | 验收与证据 |
|---|---|
| 保存完成后重载 | 等待本代真实提交完成，丢弃内存对象，由新连接/新对象冷读资源、领取位和操作标识 |
| 已提交但回包丢失 | 重复同一业务操作，不重复扣费/发奖，返回契约一致 |
| 已回成功但尚未保存时崩溃 | 在隔离进程中固定该窗口后终止，再从实际存储恢复；先记录该操作的持久化承诺，不假定定时保存等于零丢失 |
| 扣费/发奖/标记部分成功 | 枚举每一副作用后的失败点，验证回滚或持久化补偿；未知结果先核实，不能盲目重发 |
| 业务日切换、重登、跨节点 | 未先查询直接写；周期口径一致；恢复后不能重新领取 |
| 新旧版本混跑 | 新读旧、旧读新、旧写新、降级后继续写均保留必要状态 |

准备/操作/断言/清理分开：夹具只准备前置状态，操作调用正式入口；预期来自业务规则，不能把实现输出复制为预期。保存完成冷读不能代替保存前崩溃测试。恢复演练须记录终止点、持久化前后值、重试次数和清理结果，不能用进程内异常替代断电结论。

尚未确认的资产操作成功承诺、可接受丢失窗口和补偿规则标为 UNKNOWN。这是相关场景的未验证范围，不自动升级任务档位；发布若依赖该保证，应先补齐依据。

## 普通充值跨进程验收

`scripts/run-payment-process-tests.ps1` 执行 `PaymentProcessRecoveryIT` 六个精确方法：正式充值发奖、双 JVM 事件总线通信、真实请求超时、重复请求，以及占位后/保存前/commit 前/commit 后的强制退出和新进程恢复。新目标进程自身的玩家字段与独立数据库冷读同时核对；详细契约见宿主 [普通充值恢复验收](../../doc/payment-process-recovery.md)。

占位后未完成的订单恢复为待核对并阻止自动重发，不能把这一保护行为标记为“自动补偿成功”。本组采用专用业务启动器，前任死亡后才启动继任，不证明 Redis 路由权或并存节点写入安全；也不替代完整 Game/Login 或支付平台验收。新增业务按其实际链路补对应资产和副作用断言，不能照抄本组钻石预期。

## 轻量业务预期与反证试用

相关T2修改先在现有任务说明中引用业务依据，列出入口/前置条件、应变化的状态和副作用、不应变化的旧行为、失败/重复/旧数据结果。此为已有验收点的写法，不要求新表单或批准。未知承诺不能从当前实现反推。

首次试用为生产ServerHandler.ship的在线FirstCharge热凭证分支，复用PaymentIdempotencyTest的5个方法。断言包含提交前凭证不可用、同单不重复执行奖励/Charge/保存、身份或购买参数不匹配不能复用凭证。奖励和存储为替身，durableStore=null；不等于普通Recharge的真实钻石、持久claim/receipt或支付平台验收。

按需反证在独立源码副本中分别去掉proofAwaitingCommit保护和凭证全字段匹配，原版/恢复版全部通过、两种变异成功编译后在预期assertFalse失败才计为检测成功。直接凭证断言与正式ship副作用断言分开说明；不推断所有错单入口都经过本次变异。试用材料见specs的ServerArchitectureAndAgentReadiness/tasks/behavior-contract-test-sensitivity；不会将变异提交到业务源码。

后续优先复用state-integrity或run-java-tests及精确方法清单；合成测试组合入口复用已有受控子进程和报告检查，不能为消除身份冲突放宽生产权限。已有独立审核先读规则与测试，再读实现总结；没有要求审核的T2不因此新增审核环节。

## 正式反证与同分支校准入口

可复用入口已迁到 [run-payment-sensitivity.ps1](../scripts/run-payment-sensitivity.ps1)，判定在 [payment-trial-result.ps1](../scripts/payment-trial-result.ps1)，回归在 [payment-sensitivity.tests.ps1](../scripts/payment-sensitivity.tests.ps1)。两份历史任务 evidence 保留原脚本和原观察，不再作为执行入口。新入口不依赖历史任务、旧绝对路径或已有报告；每次创建独立源码副本，材料目录必须不存在。

```powershell
# 从宿主根执行；替换为当前实际任务 ID，材料放在任务 evidence 下。
& ./.ai-workspace/scripts/run-payment-sensitivity.ps1 -Workspace . -OutputPath './.ai-specs/features/ServerArchitectureAndAgentReadiness/tasks/<TaskId>/evidence/payment-trial'
```

任务内通过现有 Task Run 记录上面命令，外层总预算覆盖四个阶段；每阶段仍为1800秒。原版/恢复版退出0、变异版恰好1，且必须完成进程收尾、退出已知、无输出/清理诊断，再检查五个精确方法和两处目标断言。124/125、其他非零码或清理未知，即使报告匹配也不得计为命中。原始日志、JUnit、终态和源码摘要保留；最终恢复副本并核对源树与副本摘要，失败也写恢复结果。临时源码副本不是干净 Git 检出，不证明交付完整性。

`first-charge-calibration` 运行 `FirstChargeCalibrationTest` 三个精确方法：同一在线 FirstCharge/热 PayItem/PaymentCompletion/ServerHandler.ship 分支，分别使用计数替身与未重写 buy 的正式 FirstChargeActivity。共同核对提交前无响应/凭证、提交后成功、重复不再执行业务/Charge、配置缺失异常和保存未写入拒绝。正式 buy 只解锁付费项及同组免费项，钻石不变；另核对真实保存装配的活动快照，不能把旧 awards 计数解释为真实发奖。

配置、前置活动装配和事务 writer 仍为隔离夹具；快照解码不是数据库冷读。本组不覆盖 ActivityHandler 下单前资格验证、领取接口 reward、完整 Game/Login、真实支付平台或崩溃恢复。已有 Recharge IT 与本组 FirstCharge 不互相替代。状态序列测试留到下次相关修改，本轮不新增框架或门禁。

Git 不能仅靠 -C 隔离：正式入口在独立子进程清除全部继承的 Git 变量及外部配置，初始化和每阶段 Maven 前核对副本仓库身份。调用者环境保持不变。复用工具时保留 [内部子进程入口](../scripts/payment-trial-child.ps1)；它必须由独立 pwsh 运行，不在调用者进程中 dot-source 或直接调用。Git 故障回归已接入 payment-trial-tools，不增加门禁。

## 通用双盲净室隔离与 JDK 25 内存热变异门禁（第二阶段平台化）

支付分支的源码副本手工反证已进一步升级为全工程通用的零依赖**同进程内存热变异反证门禁**（Profile `mutation-gate`，脚本 [run-mutation-gate.ps1](../scripts/run-mutation-gate.ps1)）与**物理净室双盲隔离工作流**（技能 [clean-room-test-generator](../skills/clean-room-test-generator/SKILL.md)、沙盒脚本 [invoke-clean-room-sandbox.ps1](../scripts/invoke-clean-room-sandbox.ps1)、三表契约模板 [design-contract-starter.md](../templates/design-contract-starter.md)）：

- **可执行三表契约**：新功能或核心链路改造在 `06_design_contract.md` 声明状态机转换矩阵（`STM-*`）、全局业务守恒不变量（`INV-*`）、持久化与故障恢复语义表（`PFS-*`）及 `<!-- mutation-target: {...} -->`，由 [check-design-contract.ps1](../scripts/check-design-contract.ps1) 静态校验。
- **物理净室与 AST 越界门禁**：测试生成阶段仅开放不含被测 `src/main/java` 业务实现的物理净室目录，回填后经 `CleanRoomIsolationVerifier` 拦截反射后门、越界直调内部实现、静默吞没 `AssertionError` 与无断言空壳测试。
- **双层字节码热变异反证**：基于 JDK 25 `java.lang.classfile` 与 `Instrumentation.retransformClasses` 在同一 JVM 内秒级注入 4 类标准算子（条件边界、极性取反、算术步进、返回值篡改）与 4 类游戏服高危算子（删扣费、删发奖、删 `player.fail` 错误码守卫、删落库/跨周期重置/字段写入），强制高危算子 `100%` 杀死零存活并输出脱敏盲区报告驱动测试补强。

## 有状态属性测试基座与影子参考模型（第三阶段平台化）

为补齐固定剧本 `CONTRACT` 与单步重置 `MATRIX_SCAN` 之间的长序列组合爆炸盲区，项目在 `game/src/test/java/cn/game/games/core/guard/stateful/` 建立了零新增外部依赖的 JDK 25 **有状态属性测试基座**（Profile `stateful-pbt`，脚本 [run-stateful-pbt.ps1](../scripts/run-stateful-pbt.ps1)，技能 [stateful-pbt-tester](../skills/stateful-pbt-tester/SKILL.md)）：

- **`PlayerStatefulTestBase` 低代码接入**：针对活动、商城、任务、通行证、抽卡、养成等状态机玩法，仅需编写 50~80 行纯内存极简影子参考模型（`ShadowModel`）与业务动作注册，即可在第一阶段 `FAIL_FAST` 串行域与请求对账守卫激活下发动多组 20~50 步随机长序列轰炸。
- **六类内置环境恶魔动作**：开箱自动混排跨 `00:00` 自然日（懒重置不发事件 / 触发 `NewDay`）、跨 `05:00` 业务日（懒重置不发事件 / 触发 `NewDay5`）、精准边界毫秒（`T-1ms / T / T+1ms`）、真实 `CborSnappyUtil` 刷盘冷重载替换内存 `Player`、模拟断线重登（`PlayerHelper.refresh` + `LoginFinish` + `onLogin`）以及连续重发上一条业务协议。
- **自动路径坍缩与 64-bit 种子复现**：一旦捕获深层组合 Bug，四阶段 Delta-Debugging `SequenceShrinker` 自动将 30~50 步随机链压缩为最短 1~5 步必现序列（多步深层组合验收基准 `<= 4` 步），并输出 `-Dstateful.pbt.seed=<long>` 供一键 1 秒复现修复；基座原生运行于 JUnit 5，可直接作为第二阶段 `InJvmMutationEngine` 变异反证探针。

## 单 JVM 确定性仿真底座 DST、并发模型检查与跨服形式化协议门禁（第四阶段平台化）

针对并发重入、跨服 RPC 超时/分区、任意切点断电冷重载与底层共享内存并发线性一致性，工程已建成零外部 IO 的单 JVM 确定性仿真平台（Profile `dst-gate`，脚本 [run-dst-gate.ps1](../scripts/run-dst-gate.ps1)）：

- **生产零开销非生产 SPI 与 Fail-Closed 防线**：`AsyncUtils`、`LockUtil`、`ServerHelper`/`RpcFactory`、`PlayerSaveCoordinator`/`DAO` 仅在非生产态暴露单 `volatile` 判空 SPI；统一由 `DstNonProdGuard` 在 `PRODUCTION`/`PRESSURE` 或未显式配置运行模式时抛出 `DST_FORBIDDEN_IN_PROD` 硬拒绝；全链路原样透传 `ArchitectureInvariantError`，绝不降级吞没。
- **单 64 位 `seed` 确定性仿真与一键重放**：`DeterministicClusterSim` 在单 JVM 内以零漂移固定虚拟时钟（`DateUtil#setFixedClock`）与受控随机源（`Rnd`）协同驱动 `Login`/`GameServer`/`CrossServer`/`SimulatedDB`/`SimulatedLockManager`，覆盖 `AsyncUtils.await`/`LockUtil` 挂起窗口混沌（并发重入、`00:00` `NewDay` 与 `05:00` `NewDay5` 跨日、后台保存、重登）、跨服 RPC `COMMITTED_BUT_TIMEOUT`/乱序/单双向分区，以及五处副作用切点 + 异步在途写断电后经真实 `CborSnappyUtil.decompress` 与独立表冷重载恢复。任意失败输出可复制的 `-Seed <long>` 重放命令（`pwsh -NoProfile -File ./.ai-workspace/scripts/run-dst-gate.ps1 -Seed <seed>`）。
- **底层共享内存并发检验与 JDK 25 Lincheck 实证归档**：
  - 实测结论：`org.jetbrains.kotlinx:lincheck-jvm:2.38` 内嵌 `org.ow2.asm:asm:9.6`（仅支持至 classfile major 66），在当前宿主 JDK `25.0.5.0.2`（classfile major 69）下 `LincheckClassFileTransformer` 抛出 `IllegalArgumentException: Unsupported class file major version 69`，导致目标类未被插桩而在故意引入竞态的 `RacyBrokenMailbox`（`ActorMailboxConcurrencySpec`）临时 Lincheck 探针上产生**假绿**。
  - 因此生产与测试 POM 均**不引入**该不兼容依赖，改由零反射同包 `JDK25_DETERMINISTIC_INTERLEAVING` 三轨检验器（`ConcurrencyModelCheckHarness` + `ActorMailboxConcurrencySpec` + `PlayerSaveCoordinatorConcurrencySpec`）执行：① 有界种子微步交错抽样；② 真实平台线程与 JDK 25 虚拟线程（`Thread.ofVirtual()`）同步屏障 + Wing-Gong 线性一致性历史校验；③ 复用第二阶段 `InJvmMutationEngine` 直接对生产真实类 `ActorMailbox.class` / `PlayerSaveCoordinator.class` 实施字节码热变异负例校准（消除玩具类“测试剧场”），并在每次运行中诚实披露引擎能力边界与 JDK 25 兼容诊断。
- **Quint 跨服形式化协议双模式门禁**：高危跨服/交易/竞拍契约可在 `06_design_contract.md` 声明 `<!-- dst-target: {...} -->` 与 `<!-- quint-spec: {...} -->`（由 [check-design-contract.ps1](../scripts/check-design-contract.ps1) 校验），配套起手模板 [quint-protocol-starter.qnt](../templates/quint-protocol-starter.qnt) 与跨服幂等转移正式规约均显式建模在途消息袋（`pendingMsgs`）、远端撤销墓碑（`cancelledTxs`）、扣款发前崩溃与退款后延迟旧 RPC 到达拦截（`InvNoLateCommitAfterRefund` + `InvNoDeadlock` 进度前提）；校验脚本 [check-quint-spec.ps1](../scripts/check-quint-spec.ps1) 自动探测 `quint` CLI，缺失时执行静态语法/括号平衡/`init`/`step`/非空壳不变量校验并诚实输出 `mode=STATIC_OFFLINE cliStatus=CLI_NOT_INSTALLED`，传 `-RequireCli` 时严格 Fail-Closed。
