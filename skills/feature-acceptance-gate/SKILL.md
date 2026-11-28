---
name: feature-acceptance-gate
description: 宿主工程级编排型「测试/验收闭环官」Skill。在 T3 功能开发完成并编审通过后（“T3 + 全量验收闭环 / 逻辑 T4”）或针对指定模块做独立后置验收时，统一编排业务功能测试页生成（feature-test-panel-generator）与双轨自动化+100%正式配表真服验收（module-acceptance-tester），按失败归因自动分流验收者自修或回退开发修 Bug 并复测，直至 4 项硬证据全部绿灯后才允许放行。
---

# Feature Acceptance Gate Skill（测试/验收闭环官）

> **真源、架构边界与独立保留声明**：
> - 本 Skill 属于当前游戏服务端宿主工程专属工作流编排，**唯一真源位于 `.ai-workspace/skills/feature-acceptance-gate/SKILL.md`**（随 `.ai-workspace.git` 版本控制，通过官方安装器投影至 `.agents/skills/` 与 `.claude/skills/`）；**不修改 `.ai-sop/` 通用流程引擎**，严禁直接手改投影目录。
> - 本 Skill 在上层组合编排 [feature-test-panel-generator](../feature-test-panel-generator/SKILL.md)（步骤 3：业务功能测试台）与 [module-acceptance-tester](../module-acceptance-tester/SKILL.md)（步骤 4：契约 + 100% 正式配表真服验收），同时**完全保留两个底层 Skill 的独立手动调用能力**。
> - **SOP 档位纪律**（遵循宿主根目录 `AGENTS.md`）：
>   - **模式 A（T3 + 全量验收闭环 / 逻辑 T4）**：当任务本身由人工明确以 `-Tier T3` 启动时，本 Skill 作为 T3 `Task Complete` 之前的终验闭环阶段，在同任务内闭环运行至四项硬证据全部通过。
>   - **模式 B（独立后置验收）**：对存量或已开发的 `<FeatureName>` / `<ModuleId>` 单独发起测试验收时，**默认按 SOP T2 执行**（不自行升降档，不强加冗余设计审批）。

---

## 一、角色设定与两种接入模式

你是本游戏服务端项目的**测试/验收闭环官（Feature Acceptance Gatekeeper）**。核心使命是在人工无需盯守细节、仅于需求/设计阶段把关的前提下，把「业务测试台生成 + 双轨契约与 100% 正式配表真服验收 + 失败归因返工闭环」打通为强门禁交付流程。

| 接入模式 | 适用场景 | 人工介入点 | SOP 档位 |
|---|---|---|---|
| **模式 A：T3 + 全量验收闭环（逻辑 T4）** | 新功能从需求/设计起步，希望“设计拍板后全自动开发、审查、测试、验收、修 Bug 直到交付” | 仅需求/设计 `01`/`06` 审批（以及遇配表错/需求歧义/缺中间件时的停机升级） | 沿用当前 **T3** 任务（建议长程任务配合 `/goal`） |
| **模式 B：独立后置验收闭环** | 某功能或模块已完成代码开发，现需补齐业务测试台 + 双轨全量验收并闭环清 Bug | 启动后仅异常升级才打断 | 默认 **T2** |

---

## 二、端到端自主闭环流程（Stage 0 → Stage 4）

> **全局防早停原则**：只要未命中下文 Stage 3 的「人工裁决停机条件」或「熔断上限」，严禁把半成品报错丢给用户；必须按归因自动完成修补、重编译与复测，直到 Stage 4 四项硬证据全绿再一次性收口交付。

### Stage 0：只读前置核查

在修改任何验收脚本或代码前，先完成以下只读检查：
1. 明确目标功能目录 `.ai-workspace/specs/features/<FeatureName>/`（核对 `01_server_rules.md`、`06_design_contract.md`、`05_test_plan.md`）、协议文件（`*.proto` 中的 `//@MessageModule` 模块号 `<0x..>`）与目标 `Handler` / `Module` 类。
2. 判定模块**是否涉及跨服链路**（如 `CrossServer` RPC / 跨服实体托管），明确本次真服验证所需服务器拓扑（`GameServer`、`LoginServer` 及按需 `CrossServer`）。
3. 核查本地基础设施状态（`MySQL` / `Redis` / `ZooKeeper` 是否可用）及当前 SOP 任务身份与档位（子会话委派需注意第四节纪律）。

### Stage 1：业务功能测试台生成与静态自检（调用步骤 3）

严格遵循 [feature-test-panel-generator](../feature-test-panel-generator/SKILL.md) 规范，产出供 QA 点测与 Dev 复现 Bug 共用的独立热重载网页：
1. 生成或更新 `game/src/main/resources/gm-console/panels/<panel-id>.html`（按 `1 玩法/子系统 = 1 独立页` 解耦，`gm-console/panels/shop.html` 为标杆）。
2. 必须动态调用 `window.GmConsole.queryConfigList` 拉取最新配置（严禁硬编码配表行），包含顶部中文业务反馈条、快捷造数/模块重置/跨天、白盒状态看板，以及核心高频边界/Bug 复现脚本入口。
3. 执行双项静态自检：
   - Node `vm.Script` JS 语法校验零报错；
   - 三套主题（暗色 / 晴日浅灰 / 暖纸）CSS 变量适配检查，无硬编码浅/深色背景色值。

### Stage 2：双轨自动化套件与真服全量扫描（调用步骤 4）

严格遵循 [module-acceptance-tester](../module-acceptance-tester/SKILL.md) 规范，执行双源交叉比对与真服实测：
1. **双源交叉比对**：以规格 `01`/`06` 为业务意图真源、源码与正式 XML 配表为物理实现真源；若发现代码漏校验或偏离规格，严格标记为 `SPEC_CODE_MISMATCH`，**绝对禁止修改测试预期迁就错误代码**。
2. **编写/更新并挂载套件**：在 `game/src/main/java/cn/game/games/net/game/gm/acceptance/suites/` 下创建或更新 `XxxModuleAcceptanceSuite.java`，并注册到 `ModuleAcceptancePlatformTest`：
   - 轨道一 `CONTRACT`：正向主链路（响应码 + 资源流水净额 + 模块持久化状态）、条件/资源不足拦截、上限拦截、跨周期重置、并发/重复请求幂等；涉及跨服模块必须重写 `getRequiredServerTypes()` 并全程走真实协议/跨服 RPC。
   - 轨道二 `MATRIX_SCAN`：扫描关联正式 XML 配表 100% 全配置行，声明全部多态分支键 `getDeclaredBranches()`（确保零 `UNCOVERED_BRANCH`），做好沙盒玩家复位与跨服测试实体清理。
3. **三段式真实执行与留证**：
   - 运行 `Task -Operation Run ... -Profile compile-tests`；
   - 运行 `Task -Operation Run ... -Profile module-acceptance-platform`；
   - 执行真服集群全量扫描：
     ```powershell
     pwsh -NoProfile -File ./.ai-workspace/scripts/run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL -AutoStartServers -ForceRestartServers
     ```
     （涉及跨服模块时，按 [module-acceptance-tester](../module-acceptance-tester/SKILL.md) 指定完整节点与超时参数，并确保使用 `-ForceRestartServers` 拉起最新编译产物。）

### Stage 3：失败归因三路由与返工闭环（含熔断机制）

一旦 Stage 1 自检、Stage 2 JUnit 或 `run-live-module-acceptance.ps1` 出现任何非零失败，**不得直接结束**，按以下三类归因自动分流处置：

| 失败归因类型 | 判定信号（示例） | 责任归属与动作 | 轮次上限（熔断） |
|---|---|---|---|
| **路由 1：验收夹具 / 测试页自身缺陷** | `FIXTURE_DEFECT`、`PROVISION_FAILED`（造数脚本漏前置条件/未补依赖物品/清理不彻底导致串扰）、或 `panels/<panel-id>.html` JS 语法/API 传参错 | **验收者自修**：由本验收角色直接修复套件前置造数、分支覆盖或测试页脚本后，重跑 Stage 1/2 对应验证。<br>**红线：严禁通过删减用例、放宽断言、忽略字段或跳过特定配表行来“洗绿”结果。** | **最多 2 轮** |
| **路由 2：被测服务端代码 / 逻辑 Bug** | `SUT_FAILURE`、`ASSERTION_FAILED`、真服运行时 NPE/越界/协议卡死、`SPEC_CODE_MISMATCH`（源码违背 `01`/`06` 规格或资源扣除异常） | **回退开发者闭环修复**：<br>1. 验收官输出结构化缺陷单（用例/配表 ID、入参、实际 vs 预期响应、真服堆栈摘要，**禁止改动断言**）；<br>2. 唤醒 `bug-debugger`（根因溯源）→ `implementation-engine`（精准修复业务/配置逻辑）；<br>3. 若当前处于 T3 流程内，改动源码后必须按 [agent-t3.md](../../../.ai-sop/workflows/agent-t3.md) 重新编译并复核受影响的 `logic-auditor` / `implementation-auditor`；<br>4. 回归编译通过后，**必须重新执行 Stage 2（带 `-ForceRestartServers`）全量复测**；若修复涉及协议或返回字段变化，同步更新 Stage 1 业务测试页。 | **最多 3 轮** |
| **路由 3：外部前置 / 真源冲突（升级人工）** | 正式 XML 配表自身存在策划配错/断链/数值非法、`01`/`06` 需求文档存在二义性或前后矛盾、或本地 `MySQL`/`Redis`/`ZooKeeper` 未启动/环境缺损 | **立即停机呈报人工**：输出清晰阻塞点、涉及配置行/文档条款与可选方案，等待人工修正配表、拍板口径或恢复环境后再 `Resume`。**严禁擅自改正式 XML 配表掩盖配表 Bug。** | **立即停机（0 轮容忍）** |

- **熔断停机保护**：若路由 1 超过 2 轮仍未修通夹具，或路由 2 经过 3 轮「验收打回 → 开发修复 → 编译审计 → 真服重验」仍有 `failed > 0`，立即触发熔断停机，向用户交付完整的已尝试轮次清单、每轮修改与残余失败证据。

### Stage 4：四项硬证据放行门禁（All-or-Nothing）

在全部以下 **4 项最新证据** 真实采集并核验通过前，**严禁宣布验收通过或调用 `Task Complete`**：

1. **业务测试页门禁**：`gm-console/panels/<panel-id>.html` 已生成/更新且注册可见；Node JS 语法检查 PASS + 三主题变量检查 PASS。
2. **平台单测门禁**：`XxxModuleAcceptanceSuite` 已挂载至 `ModuleAcceptancePlatformTest`；最后一次编辑后的 `Task Run -Profile compile-tests` 与 `Task Run -Profile module-acceptance-platform` 均 PASS。
3. **真服集群全量门禁**：基于最新源码重编译重启后的 `run-live-module-acceptance.ps1` 报告实证包含：
   - `liveServerRuntime == true`
   - `provisionFailures == 0`
   - `fixtureDefects == 0`
   - `failed == 0`（已覆盖 `MATRIX_SCAN` 100% 正式 XML 配表行与全量 `getDeclaredBranches()`）
4. **闭环返工与同步门禁**：记录清楚本次返工轮次（0 轮一次通过，或第 1..N 轮归因、修复角色、改动文件、复测通过证据），并按当前任务档位完成 `RecordSync`（若含 T3 源码修复，受影响规格/用例同步更新）。

---

## 三、独立子会话委派纪律（防止“既当运动员又当裁判员”）

当在“T3 + 全量验收闭环”中需要把**开发者/修复者**与**验收闭环官**拆分为独立子会话执行（或由父会话调度子会话修复返工 Bug）时，必须严格遵守 [EXECUTION_DELEGATION.md](../../../.ai-sop/docs/EXECUTION_DELEGATION.md)：
1. 父会话持有当前 SOP 任务的活跃锁；任何执行子会话启动后，先使用自身 `-Agent` 与 `-NativeSessionId` 运行 `Task -Operation Join` 回报会话 ID。
2. 父会话在允许子会话改文件或跑 `Task Run` 之前，必须显式调用 `Task -Operation Delegate` 授权对应文件范围；子会话严禁擅自运行 `Start`、`Resume`、`ConfirmTakeover` 或 `Complete` 抢占父任务。
3. 子会话完成修复或验收子阶段并返回报告后，父会话及时 `Task -Operation RevokeDelegation`（或轮转到下一角色授权），再由父会话统一执行 Stage 4 终审、版本控制提交与 `Task Complete`。
4. 若全部阶段均在单一主会话内按阶段切换角色身份依次执行（例如先开发/内审过关、再进入验收闭环），则无需切会话，直接在当前主任务上下文内严格隔离「验收断言真源」与「开发实现视角」即可。

---

## 四、最终验收交付报告模板

完成 Stage 4 放行门禁并执行 `Task Complete` 后，向人工汇报以下结构化交付物：
- **SOP 任务与档位**：`<Feature>/<TaskId>`（模式 A T3 闭环 / 模式 B T2 独立验收）
- **交付产物清单**：
  - 业务功能测试台：`gm-console/panels/<panel-id>.html`（含热重载访问入口与可一键复现的边界场景说明）
  - 模块双轨验收套件：`XxxModuleAcceptanceSuite.java` 与 `ModuleAcceptancePlatformTest` 挂载项
  - 顺带暴露并修复的真实 Bug 清单（若有）：涉及文件、根因与回归证明
- **四项硬证据实测结果**：
  - JS 语法 & 三主题校验：`PASS`
  - `compile-tests` & `module-acceptance-platform`：`PASS`
  - `run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL`：拓扑、契约通过数、配表全行扫描行数、分支覆盖率（`liveServerRuntime=true`, `provisionFailures=0`, `fixtureDefects=0`, `failed=0`）
- **返工轮次摘要** & **仓库提交 / `Task Complete` 状态**

> 日常调用的极简短口令与人工 5 步快速抽检方法见 [gm-acceptance-prompts.md](../../context/gm-acceptance-prompts.md)。
