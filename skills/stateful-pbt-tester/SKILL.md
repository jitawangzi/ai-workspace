---
name: stateful-pbt-tester
description: 有状态属性测试（Stateful PBT）与极简影子参考模型专家。基于本服零依赖 JDK 25 PlayerStatefulTestBase 基座，严格遵循“先读需求设计与协议注释，再建影子模型”原则，直接从经人工把关的三表设计契约（STM-* / INV-* / PFS-*）编写 50~80 行极简影子参考模型，串联内置跨 00:00/05:00、精准边界毫秒、CBOR 刷盘冷重载、断线重登与连续重发协议六类环境恶魔动作，对活动、商城、任务、通行证、抽卡、养成等状态型玩法发动长序列随机轰炸并自动 Shrink 坍缩为最短必现反例。
---

# Stateful PBT Tester Skill（有状态属性测试与影子参考模型专家）

> **真源与工程边界约定**：
> - 本 Skill 为本项目第 3 层专属自建 Skill，**唯一真源位于 `.ai-workspace/skills/stateful-pbt-tester/SKILL.md`**（随 `ai-workspace.git` 独立版本控制，经 `ai-sop.ps1 Update` 投影至客户端目录；严禁手改 `.ai-sop/`、`.ai-stack/` 或投影目录）。
> - **核心定位**：补齐单步配表扫描（`MATRIX_SCAN`）与固定剧本（`CONTRACT`）之间的**长序列状态组合爆炸盲区**（例如：`买满限购 → 跨 00:00 自然日但未跨 05:00 业务日 → 不调查询直接调写接口 → 刷盘冷重载 → 断线重登 → 协议连续重发`），并在第一阶段 `ScopedValue` / 七段请求对账守卫激活下同步运行，同时可被第二阶段 `InJvmMutationEngine` 内存热变异门禁直接驱动。

---

## 一、 适用场景与接入四步法

凡新增或重构**状态机密集型玩法**（活动、商城、限购礼包、任务、通行证、抽卡保底、养成、月卡/基金），均按以下 4 步接入 `PlayerStatefulTestBase`：

### Step 1：先读契约与 `.proto` 注释，再提炼极简影子参考模型（50~80 行）
- **三层真源读取顺序**：建模前必须先按顺位核对 `.ai-specs/features/<Feature>/`（`01_server_rules.md` / `06_design_contract.md`）与目标模块 `*Msg.proto` 原文及字段注释（无规格存量模块以 `.proto` 注释为准契约），最后再看 `src/main` 实现——确保影子模型对合法哨兵参数（如 `""`/`0`/`-1`）、重置口径与同步分工忠于契约，严禁仅凭源码倒推假设；
- 实现 `cn.game.games.core.guard.stateful.ShadowModel`：
  - **严禁碰缓存、红点、持久化或异步框架**，只用最直白的 Java `Map` / `int` / `long` / `boolean` 表达三张契约表中的状态机转换（`STM-*`）、守恒方程（`INV-*`）与重置口径（`PFS-*`）；
  - 覆写 `onClockAdvanced(...)`、`onNaturalDayRefreshed(...)`（`00:00` 口径）或 `onBusinessDay5Refreshed(...)`（`05:00` 口径）响应时间推进与刷新事件；
  - 覆写 `snapshotState()` 导出确定性 `Map<String, Object>` 状态快照。

### Step 2：继承 `PlayerStatefulTestBase<MyShadowModel>` 注册业务动作与不变量
- **运行模式前提**：`PlayerStatefulTestBase.ensureStatefulRuntimeBootstrapped()` 与引擎入口严格执行 `PRODUCTION_MODE_FORBIDDEN`，严禁静默降级 `PRODUCTION`/`PRESSURE`；业务测试类须在 `@BeforeAll`/`@BeforeEach` 中显式切换 `ServerContext` 至 `RunMode.TEST` 并于 `@AfterEach` 恢复，同时建议对被测生产模块调用 `ctx.registerStrictTargetModule(MyModule.class)` 确保冷重载/重登异常不吞没。
- 继承 `cn.game.games.core.guard.stateful.PlayerStatefulTestBase`，在测试类（位于 `game/src/test/java/.../<Feature>StatefulPropertyTest.java`）中只需覆写：
  1. `targetModuleId()`：返回目标十六进制模块号（如 `0x15`）；
  2. `prepareSandboxPlayer(PlayerStatefulContext ctx)`：调用 `InProcessAcceptanceKit.ensureHandlerRegistered(...)`、准备初始资产基线，如有活动/礼包过期时间调用 `ctx.registerTimeBoundary(endEpochMillis)`；
  3. `createInitialModel(ctx)` 与 `extractSutState(ctx)`：构造初始影子模型与提取真实系统同口径状态快照；
  4. `registerBusinessActions(registry)`：注册覆盖正常参数、边界值（`0`/上限/`上限+1`）与非法参数的 `StatefulAction`（推荐通过 `ctx.invokeProto(PbProtocol.XxxRequest, payload)` 走正式协议入口，自动解锁“连续重发上一条协议”恶魔动作）；
  5. `registerInvariants(invariants)`：把 `06_design_contract.md` 表 2 的每条 `INV-*` 写为 `ShadowInvariant.of("INV-01", ...)`。
- **六类内置环境恶魔动作自动生效（无需手写）**：
  - `EvilAdvanceMidnight`（跨 `00:00` 懒重置 / 触发 `NewDay` 双变体）
  - `EvilAdvanceDay5`（跨 `05:00` 懒重置 / 触发 `NewDay5` 双变体）
  - `EvilAdvanceBoundaryMillis`（精准跳至已注册边界 `T-1ms / T / T+1ms`）
  - `EvilFlushAndColdReload`（真 `CborSnappyUtil.compress → decompress` 销毁并替换内存 `Player`）
  - `EvilDisconnectAndRelogin`（模拟断线重登：`PlayerHelper.refresh` + `LoginFinish` + `onLogin`）
  - `EvilReplayLastProtocol`（原样连续重发最近一次业务协议）

### Step 3：执行长序列轰炸并留存 SOP 证据

```powershell
# 运行平台基座全量回归（SOP 命名 Profile）
pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile stateful-pbt

# 针对指定新业务模块状态机测试加压运行（如 200 组 × 40 步，可选 -ExpectedTestsFile 校验方法零跳过）
& ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch stateful-pbt-<moduleKey> -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-workspace/scripts/run-stateful-pbt.ps1','-TestClass','<Feature>StatefulPropertyTest','-Tries','200','-MaxSteps','40') -TimeoutSeconds 1800
```

> **外部参数覆写范围说明**：`-Seed` / `-Tries` / `-MaxSteps` / `-MaxShrinkAttempts` 仅对 `StatefulRunConfig` 中开启 `honorSystemPropertyOverrides(true)`（默认值）的用例生效；平台自检套件 `StatefulPropertyPlatformTest` 中仅 `TC-SPT-04` 响应外部覆写，其余校准用例锁定固定种子以确保门禁稳定。

### Step 4：基于自动坍缩反例与 64 位种子 1 秒复现修复
- 当引擎抛出 `StatefulPropertyAssertionError` 时，`SequenceShrinker` 已自动把 30~50 步随机链坍缩为最短 2~5 步必现序列，并打印精确 `failingTrialSeed`；
- 直接持该种子一键 1 秒复现并验证修复：
  ```powershell
  pwsh -NoProfile -File ./.ai-workspace/scripts/run-stateful-pbt.ps1 -TestClass <Feature>StatefulPropertyTest -Seed <failingTrialSeed>
  ```
- 修复生产代码后，先重放该失败种子确认转绿，再重跑全量 `Tries >= 100` 长序列与第二阶段 `mutation-gate` 闭环收口。
