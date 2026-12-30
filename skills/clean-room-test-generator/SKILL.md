---
name: clean-room-test-generator
description: 双盲洁净室测试生成与 JDK 25 内存热变异反证加固专家。在不读取 src/main 业务实现源码的物理隔离净室沙盒中，严格依据经人工把关的三表可执行设计契约（STM-* 状态机矩阵 / INV-* 守恒不变量 / PFS-* 持久化故障语义）生成契约测试，并通过 CleanRoomIsolationVerifier AST 门禁与 mutation-gate 字节码变异杀死率门禁彻底消灭测试“假绿灯”。
---

# Clean-Room Test Generator & Mutation Hardening Skill（双盲净室测试与变异反证专家）

> **真源与工程边界约定**：
> - 本 Skill 为本项目第 3 层专属自建 Skill，**唯一真源位于 `.ai-workspace/skills/clean-room-test-generator/SKILL.md`**（随 `ai-workspace.git` 独立版本控制，经 `ai-sop.ps1 Update` 投影至客户端目录；严禁手改 `.ai-sop/`、`.ai-stack/` 或投影目录）。
> - **核心设计哲学**：切断业务代码实现者与测试编写者之间的**同源脑补污染（Tautological Testing）**。测试必须严格依据人工拍板的“应该是什么（Should-Be）”契约独立生成，随后用 100% 确定性的 **JDK 25 字节码变异反证引擎（`InJvmMutationEngine`）** 对刚写的业务代码施加载荷破坏——只要任何一个高危副作用变异体（删扣费、删发奖、删错误码守卫、删落库/重置）存活，说明测试有盲区，立即基于**脱敏盲区报告**补强断言，直至变异杀死率达标。

---

## 一、 适用时机与输入前置契约

1. **适用场景**：
   - 新业务功能或核心状态链路开发（T2/T3/T4），希望在**免人工翻阅业务代码与测试代码**的前提下，从物理机制上消除漏断言和顺着错误实现写测试的“假绿灯”；
   - 在 [feature-acceptance-gate](../feature-acceptance-gate/SKILL.md) 或 [module-acceptance-tester](../module-acceptance-tester/SKILL.md) 验收闭环中，对新增/变更的核心业务类（`*Handler`、`*Module`、`*Helper`）叠加变异杀死率硬门禁；
   - **与第三阶段有状态属性测试协同**：对于状态机密集型模块，可直接将按 [stateful-pbt-tester](../stateful-pbt-tester/SKILL.md) 编写的 `PlayerStatefulTestBase` 子类测试作为 `06_design_contract.md` `mutation-target.testClasses` 的 JUnit 5 探针，让长序列随机轰炸与内存热变异门禁相互反证。
2. **输入契约前置核查**：
   - 目标功能的 `.ai-specs/features/<FeatureName>/06_design_contract.md` 必须参考 [design-contract-starter.md](../../templates/design-contract-starter.md) 补齐三张核心契约表与 `<!-- mutation-target: {...} -->` 元数据，并通过静态校验：
     ```powershell
     pwsh -NoProfile -File ./.ai-workspace/scripts/check-design-contract.ps1 -ContractPath ./.ai-specs/features/<FeatureName>/06_design_contract.md -StrictStructuredTables
     ```

---

## 二、 五步双盲净室生成与变异反证标准流程（5-Step Clean-Room Loop）

### Step 1：构建外部物理脱敏净室沙盒（`Prepare`）

在宿主根目录调用净室投影脚本，于工作区外临时目录导出仅含 `01`/`06` 契约、`.proto`、`PbProtocol`/`ErrorMsgEnum`、关联配表与公共测试 SDK 的纯净视图（**物理剔除全部目标业务 `src/main/java` 实现类**）：

```powershell
pwsh -NoProfile -File ./.ai-workspace/scripts/invoke-clean-room-sandbox.ps1 -Action Prepare -Feature <FeatureName> -StrictContract
```

脚本输出 `CLEAN_ROOM_PREPARED: <SandboxPath>`，并在 `<SandboxPath>/clean-room-manifest.json` 固化 `exportedForbiddenMainFilesCount == 0` 证明。

### Step 2：物理盲态契约测试生成（仅读取 `<SandboxPath>`）

> **双盲铁律（Clean-Room Blindness Red Line）**：
> - 若通过独立只读/生成子 Agent 编写测试，Prompt 中**仅允许向其传入 `<SandboxPath>` 路径**，严禁读取宿主工作区 `game/src/main/java`、`core/src/main/java`、`login/src/main/java` 下的被测业务实现类！
> - 若在同一主会话内分阶段执行，在编写 `<SandboxPath>/output/` 下的测试源码期间，**严禁翻看被测 `*Handler.java`/`*Module.java`/`*Helper.java` 源码实现**，所有业务预期 100% 源自三张契约表与 `.proto` 完整消息/字段注释（必读全部 `.proto` 字段注释，含特殊哨兵值语义与客户端同步分工）：
>   1. 逐行映射 **表 1 `STM-*`（状态机转换矩阵）**：每一条正向迁移与每一条 `ErrorMsgEnum` 反例拦截均必须拥有独立测试方法或 `executeContractCase`；
>   2. 逐条锚定 **表 2 `INV-*`（全局守恒不变量）**：每次成功写操作后必须显式断言**资源消耗负向净额**、**奖励产出正向净额**与**计数边界上限**（严禁只测 `errorCode == 0`）；
>   3. 逐项兑现 **表 3 `PFS-*`（持久化与故障恢复语义）**：覆盖“不调查询直接调写接口跨周期自愈”以及 `CborSnappyUtil.decompress` / `flushAndColdReload` 冷读等价断言。
> - **协议黑盒调用纪律**：Act 阶段统一经 `InProcessAcceptanceKit.invokeProto(playerId, PbProtocol.XxxRequest, reqMap)` 走正式协议入口；除 `InProcessAcceptanceKit.ensureHandlerRegistered(MODULE_ID, XxxHandler::new)` 外，禁止 `new XxxModule()`、禁止 `player.getModule(XxxModule.class)` 直调内部方法、禁止使用 `getDeclaredField`/`setAccessible` 反射后门。

将生成的测试文件写入 `<SandboxPath>/output/game/src/test/java/.../<Feature>CleanRoomTest.java`。

### Step 3：净室污染审计与受控回填（`Verify` & `Harvest`）

```powershell
pwsh -NoProfile -File ./.ai-workspace/scripts/invoke-clean-room-sandbox.ps1 -Action Verify -SandboxPath '<SandboxPath>'
pwsh -NoProfile -File ./.ai-workspace/scripts/invoke-clean-room-sandbox.ps1 -Action Harvest -SandboxPath '<SandboxPath>'
```

回填阶段自动拒绝任何符号链接逃逸、偷塞源码、反射后门或无断言空壳测试。

### Step 4：执行 AST 越界检查 + JDK 25 同进程内存热变异反证门禁（`mutation-gate`）

在 PowerShell 会话内通过 `& ./ai-sop.ps1` 运行靶向变异反证门禁并留存 SOP 验证证据：

```powershell
& ./ai-sop.ps1 Task -Operation Run -Feature <FeatureName> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch mutation-gate-<featureKey> -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-workspace/scripts/run-mutation-gate.ps1','-Feature','<FeatureName>','-CleanRoomTestFiles','game/src/test/java/<pkg>/<Feature>CleanRoomTest.java') -TimeoutSeconds 1800
```

门禁自动串联三道硬校验：
1. **`CleanRoomIsolationVerifier`（JavaParser AST 门禁）**：零反射后门、零越界直调被测实现、零吞没 `AssertionError`、每个测试单元至少 1 处真实断言；
2. **原版字节码基线核验**：未变异前全部测试必须 100% 全绿且执行用例数 `>= 1`；
3. **8 类算子内存热变异反证**：
   - **高危游戏领域算子（`CRITICAL`，强制 0 存活）**：`GAME_COST_DEDUCTION_REMOVAL`（删扣费）、`GAME_REWARD_GRANT_REMOVAL`（删发奖）、`GAME_GUARD_FAIL_REMOVAL`（删 `player.fail` 错误码守卫）、`GAME_PERSISTENCE_AND_RESET_REMOVAL`（删 `DAO` 落库/周期重置/模块字段写入）；
   - **标准逻辑算子（`STANDARD`，总杀死率 `>= minMutationScore`，默认 `80%`）**：`CONDITIONALS_BOUNDARY`（`<` ↔ `<=`）、`NEGATE_CONDITIONALS`、`MATH_AND_INCREMENTS`、`RETURN_VALUES`。

### Step 5：基于脱敏盲区报告的闭环处置与净室回收（`Clean`）

1. **情况 A：基线测试在原版字节码上失败（发现疑似业务代码漏实现 Bug）**：
   - 对照 `06_design_contract.md` 三张契约表执行三级冲突裁决（见 [dual-track-acceptance](../../../.ai-stack/skills/dual-track-acceptance/SKILL.md)）：确属业务代码违背契约时，标记 `[SPEC_CODE_MISMATCH]` 交由开发角色修复生产代码，**严禁篡改净室断言迁就错误代码**！
2. **情况 B：基线全绿，但 `mutation-gate` 检出存活变异体（`[MUTATION_GATE_FAIL]`）**：
   - 仅依据报告输出的**脱敏契约盲区提示**（如 `[GAME_COST_DEDUCTION_REMOVAL @ ShopModule#buy@L84] 请按契约 INV-* 补充扣费前后资产余额或 assertResourceDelta 负向扣减净额断言`，或 `[CONDITIONALS_BOUNDARY] 请补充精确等于上限的临界值断言`）回补测试断言并重跑 Step 4，仍保持不翻阅业务实现源码；
3. **收尾清理**：门禁全绿通过后，清理外部临时净室目录：
   ```powershell
   pwsh -NoProfile -File ./.ai-workspace/scripts/invoke-clean-room-sandbox.ps1 -Action Clean -SandboxPath '<SandboxPath>'
   ```
