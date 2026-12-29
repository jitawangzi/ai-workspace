---
name: feature-acceptance-gate
description: 宿主工程级编排型「测试/验收闭环官」Skill。在 T4 全流程开发末段（或针对指定模块做独立后置验收）时，统一编排业务功能测试页生成（feature-test-panel-generator）与双轨自动化+100%正式配表真服验收（module-acceptance-tester），按失败归因自动分流验收者自修或回退开发修 Bug 并复测，确保引擎 T4 宿主门禁（gm-panel-check + live-acceptance）与 4 项硬证据全部绿灯后通过 Task Complete。
---

# Feature Acceptance Gate Skill（测试/验收闭环官）

> **真源、架构边界与独立保留声明**：
> - 本 Skill 属于当前游戏服务端宿主工程专属工作流编排，**唯一真源位于 `.ai-workspace/skills/feature-acceptance-gate/SKILL.md`**（随 `.ai-workspace.git` 版本控制，通过官方安装器投影至 `.agents/skills/` 与 `.claude/skills/`）；通用双轨验收方法论（`CONTRACT + MATRIX_SCAN`、靶点声明、`SPEC_CODE_MISMATCH` 三级裁决与 2/3/0 轮熔断）继承自第 2 层 [dual-track-acceptance](../../../.ai-stack/skills/dual-track-acceptance/SKILL.md)，**不修改 `.ai-sop/` 与 `.ai-stack/` 只读治理层**，严禁直接手改投影目录。
> - 本 Skill 在上层组合编排 [feature-test-panel-generator](../feature-test-panel-generator/SKILL.md)（步骤 3：业务功能测试台）与 [module-acceptance-tester](../module-acceptance-tester/SKILL.md)（步骤 4：契约 + 100% 正式配表真服验收），同时**完全保留两个底层 Skill 的独立手动调用能力**。
> - **SOP 档位纪律与引擎级 T4 硬门禁**（遵循宿主根目录 `AGENTS.md`）：
>   - **模式 A（原生 `T4` 全流程闭环）**：当人工明确选择 **`-Tier T4`（配 `-UserRequest` 原话）** 启动任务时，任务完整继承 `T3` 的设计审批、基线、影响分析、覆盖矩阵与独立审核门禁，且 `.ai-sop` 引擎会在 `VerifyCompletion` / `Task Complete` 阶段**物理校验**宿主 `.ai-workspace/context/verification-commands.json` 中声明的 `tierGates.T4.requiredBatches`（当前为 `gm-panel-check`、`t4-zero-bug-gate` 与 `live-acceptance`）均存在**当前工作区输入摘要下最新、稳定、`PASSED`（`exitCode=0`）** 的运行记录；任一必过批次缺失、失败或改代码后过期都会直接在引擎层阻断 `Complete`。
>   - **模式 B（独立后置验收）**：对存量或已开发的 `<FeatureName>` / `<ModuleId>` 单独发起测试验收时，**默认按 SOP `T2` 执行**（不自行升降档，不强加冗余设计审批）。

---

## 一、角色设定与两种接入模式

你是本游戏服务端项目的**测试/验收闭环官（Feature Acceptance Gatekeeper）**。核心使命是在人工无需盯守细节、仅于需求/设计阶段把关的前提下，把「业务测试台生成 + 双轨契约与 100% 正式配表真服验收 + 失败归因返工闭环」打通为**SOP 引擎级硬门禁**交付流程。

| 接入模式 | 适用场景 | 人工介入点 | SOP 档位 |
|---|---|---|---|
| **模式 A：原生 `T4` 全流程闭环** | 具备业务测试页与模块双轨验收套件的新功能，希望“设计拍板后全自动开发、审查、测试、验收、修 Bug 直到引擎门禁放行交付”（纯底座/无单一模块号改造仍走 **`T3`**） | 仅需求/设计 `01`/`06` 审批（以及遇配表错/需求歧义/缺中间件时的停机升级） | 原生 **`T4`**（`-Tier T4 -UserRequest "..."`，建议配合 `/goal`） |
| **模式 B：独立后置验收闭环** | 某功能或模块已完成代码开发，现需补齐业务测试台 + 双轨全量验收并闭环清 Bug | 启动后仅异常升级才打断 | 默认 **`T2`** |

---

## 二、端到端自主闭环流程（Stage 0 → Stage 4）

> **全局防早停原则**：只要未命中下文 Stage 3 的「人工裁决停机条件」或「熔断上限」，严禁把半成品报错丢给用户；必须按归因自动完成修补、重编译与复测，直到 Stage 4 四项硬证据全绿再一次性收口交付。

### Stage 0：只读前置核查

在修改任何验收脚本或代码前，先完成以下只读检查：
1. 明确目标功能目录 `.ai-specs/features/<FeatureName>/`（核对 `01_server_rules.md`、`06_design_contract.md`、`05_test_plan.md`）、协议文件（`*.proto` 中的 `//@MessageModule` 模块号 `<0x..>`）与目标 `Handler` / `Module` 类。
2. 判定模块**是否涉及跨服链路**（如 `CrossServer` RPC / 跨服实体托管），明确本次真服验证所需服务器拓扑（`GameServer`、`LoginServer` 及按需 `CrossServer`）。
3. 核查本地基础设施状态（`MySQL` / `Redis` / `ZooKeeper` / `Apollo` 是否可用）及当前 SOP 任务身份与档位（子会话委派需注意**第三节**纪律）。

### Stage 1：业务功能测试台生成与结构门禁自检（调用步骤 3）

严格遵循 [feature-test-panel-generator](../feature-test-panel-generator/SKILL.md) 规范，产出供 QA 点测与 Dev 复现 Bug 共用的独立热重载网页：
1. **干净子上下文隔离生成（防长会话末尾质量退化）**：在原生 `T4` 长会话中（已完成开发、单测与多轮审计后），**优先通过独立子会话 / 子 Agent 在干净上下文中执行 Stage 1**（遵循第三节委派纪律：子会话 `Task Join`，父会话 `Task Delegate` 仅授权 `gm-console/panels/<panel-id>.html`），且只向其喂入 4 份精准最小输入，避免被前序冗长编译/调试历史稀释注意力：
   - `.ai-specs/features/<FeatureName>/01_server_rules.md`（提取 `BR-*` / `EX-*` 规则）；
   - 目标 `*Msg.proto` + `*Handler.java` + `*Module.java`（提取全部 `Request` 协议名、错误码与白盒模块类名）；
   - 标准四段式填空骨架 `.ai-workspace/templates/gm-panel-starter.html.txt`（复杂玩法辅以参考 `gm-console/panels/shop.html`）；
   - 静态结构门禁命令 `check-gm-panel.ps1 -PanelFile <panel-id>.html -StrictCoverage`。
   （若当前环境无法派生独立子会话而在主会话执行，同样必须先逐一读取上述 4 份输入并基于骨架填空，严禁凭记忆手搓简陋单按钮页面。）
2. **模板优先与结构化对照清单**：在仓库根目录生成或更新 `gm-console/panels/<panel-id>.html`（与 `GmConsolePanelLoader.DEFAULT_PANELS_DIR = "gm-console/panels"` 一致；按 `1 玩法/子系统 = 1 独立页` 解耦，切勿放到 `game/src/main/resources/`）：
   - 顶部前 8KB 必须声明合法 `<!-- @gm-panel { ... } -->` 元数据（`category` 使用中文白名单枚举，`id` 与文件名主干一致，`modules` 非空）；
   - 紧随其后补全 `<!-- @gm-panel-coverage ... -->` **协议覆盖对照表**（列全所有 `Request` 协议与对应子页签）与 **边界复现对照表**（至少 3 条 `EX-*` / `BR-*`）；
   - 完整保留四段式结构（顶部反馈条、造数/重置/跨天与白盒 KPI + `<details>` 看板、动态 `queryConfigList`/`queryConfigGet` 驱动多子页签、≥2 个一键边界复现脚本），清除全部 `TODO_PANEL_*` 占位符。
3. **执行本页结构门禁自检（带 `-StrictCoverage`）**：避免在此阶段提前登记 `Task Run -Profile gm-panel-check`（因为 Stage 2 写 Java 测试后会立即触发 `T4_REQUIRED_BATCH_STALE`；正式 SOP `gm-panel-check` 留证统一放在 Stage 4 定稿后执行），但必须先跑绿本页硬门禁后再进入 Stage 2：
   ```powershell
   pwsh -NoProfile -File ./.ai-workspace/scripts/check-gm-panel.ps1 -PanelFile <panel-id>.html -StrictCoverage
   ```
4. **可选浏览器端到端冒烟（有浏览器工具或用户配合 `/browser` 时）**：真服启动后访问 `http://127.0.0.1:18080/gm-console`，切至该业务测试页并测试核心造数与主链路按钮，确认页面渲染正常、接口响应无参数错且浏览器控制台零 `console.error`（无可用浏览器能力时在报告中如实注明“浏览器交互冒烟未运行”，不作伪造）。

### Stage 2：双轨自动化套件与真服全量扫描（调用步骤 4）

严格遵循 [module-acceptance-tester](../module-acceptance-tester/SKILL.md) 规范，执行双源交叉比对与真服实测：
1. **双源交叉比对**：以规格 `01`/`06` 为业务意图真源、源码与正式 XML 配表为物理实现真源；若发现代码漏校验或偏离规格，严格标记为 `SPEC_CODE_MISMATCH`，**绝对禁止修改测试预期迁就错误代码**。
2. **编写、引擎注册并补齐独立 JUnit 回归**：
   - 在 `game/src/main/java/cn/game/games/net/game/gm/acceptance/suites/` 下创建或更新 `XxxModuleAcceptanceSuite.java`；
   - **必须在 `ModuleAcceptanceEngine` 私有构造器**（`game/src/main/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptanceEngine.java`）中调用 `registerSuite(new XxxModuleAcceptanceSuite())`，确保 `/gm-console` 与真服验收脚本可发现该套件；
   - 轨道一 `CONTRACT`：正向主链路（响应码 + 资源流水净额 + 模块持久化状态）、条件/资源不足拦截、上限拦截、跨周期重置、并发/重复请求幂等；涉及跨服模块必须重写 `getRequiredServerTypes()` 并全程走真实协议/跨服 RPC；
   - 轨道二 `MATRIX_SCAN`：扫描关联正式 XML 配表 100% 全配置行，声明全部多态分支键 `getDeclaredBranches()`（确保零 `UNCOVERED_BRANCH`），做好沙盒玩家复位与跨服测试实体清理；
   - **新业务模块的 JUnit 回归测试默认独立放在 `server.git` 内**的 `game/src/test/java/cn/game/games/net/game/gm/acceptance/<Feature>ModuleAcceptanceTest.java`（不改动 `.ai-workspace.git` 共享清单，避免多分支并行开发冲突）；仅当修改平台核心标杆套件时，才需同步 `ModuleAcceptancePlatformTest` 与 `.ai-workspace/context/test-suites/module-acceptance-platform.json`。
3. **三段式真实执行与 SOP 证据链留证（在 PowerShell 内使用 `& ./ai-sop.ps1` 调用带 `-Arguments @(...)` 的命令）**：
   - 运行 `pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile compile-tests`；
   - 在 PowerShell 会话内通过 `& ./ai-sop.ps1` 运行新业务模块独立 JUnit 回归（纳入 `task.json` 证据链；不要在外部 `-File` 调用方式下传 `-Arguments` 数组表达式，否则数组元素会被拆解报错），同时可按需加跑平台基线 `module-acceptance-platform`：
     ```powershell
     & ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch module-acceptance-<moduleKey> -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-stack/scripts/run-jvm-tests.ps1','-Project','game','-Test','<Feature>ModuleAcceptanceTest') -TimeoutSeconds 1800
     ```
   - **执行 T4 动态分级零缺陷聚合门禁（原生 `T4` 必过批次 `t4-zero-bug-gate`）**：自动核验 `06_design_contract.md` 三表与 `PFS-*` 客户端同步契约列、必跑 `arch-guard` 与 `mutation-gate`（强制 `enforceZeroCriticalSurvivors=true` 零高危存活），并按契约特征自动串联 `stateful-pbt`（多状态/跨周期契约强制要求 `pbt-target`）、`dst-gate` / `quint-spec`（跨服/异步锁契约强制要求）及可选 `exploit-target`：
     ```powershell
     pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile t4-zero-bug-gate
     ```
   - 执行真服集群全量扫描：
     - **原生 `T4`（推荐无参命名 Profile，防绕过门禁）**：确认 `06_design_contract.md` 已包含单行 `<!-- acceptance-target: {"moduleIds":["0x.."],"expectedPanelFiles":["<panel-id>.html"],"includeLogin":false} -->`，直接运行命名 Profile：
       ```powershell
       pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile live-acceptance
       ```
     - **T2 独立后置验收 / 显式覆写参数**（跨多个模块用逗号合并传 `-ModuleId '0x15,0x16'`，多面板传 `-ExpectedPanelFile 'a.html,b.html'`；`-AutoCompile` + `-ForceRestartServers` 确保运行最新字节码且拦截旧服占用）：
       ```powershell
       & ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Kind test -Batch live-acceptance -Executable pwsh -Arguments @('-NoProfile','-File','./.ai-workspace/scripts/run-live-module-acceptance.ps1','-ModuleId','<0x..>','-Mode','ALL','-AutoStartServers','-ForceRestartServers','-AutoCompile','-ExpectedPanelFile','<panel-id>.html') -TimeoutSeconds 1800
       ```
     （手工临时单条复测才可按需加 `-AllowPartial`/`-AllowWarnings`；常用扩展参数：`-IncludeLogin`、`-StartupTimeoutSeconds <秒>` 默认 `120`、`-MaxMatrixRows <行>` 默认 `2000`、`-RequestTimeoutSeconds <秒>` 默认 `300`，大表或慢跨服按需调大并同步放宽 `-TimeoutSeconds`。）

### Stage 3：失败归因三路由与返工闭环（含熔断机制）

一旦 Stage 1 自检、Stage 2 JUnit 或 `run-live-module-acceptance.ps1` 出现任何非零失败，**不得直接结束**，按以下三类归因自动分流处置：

| 失败归因类型 | 判定信号（示例） | 责任归属与动作 | 轮次上限（熔断） |
|---|---|---|---|
| **路由 1：验收夹具 / 测试页自身缺陷** | `statusCounts.fixtureDefect > 0`、`statusCounts.provisionFailed > 0`（造数脚本漏前置条件/未补依赖物品/清理不彻底导致串扰）、或 `panels/<panel-id>.html` 校验/JS 报错 | **验收者自修**：由本验收角色直接修复套件前置造数、分支覆盖或测试页脚本后，重跑 Stage 1/2 对应验证。<br>**红线：严禁通过删减用例、放宽断言、忽略字段或跳过特定配表行来“洗绿”结果。** | **最多 2 轮** |
| **路由 2：被测服务端代码 / 逻辑 Bug** | `statusCounts.sutFailure > 0`、`statusCounts.assertionFailed > 0`、真服运行时 NPE/越界/协议卡死、`SPEC_CODE_MISMATCH`（源码违背 `01`/`06` 规格或资源扣除异常） | **回退开发者闭环修复**：<br>1. 验收官输出结构化缺陷单落盘至 `.ai-workspace/.runtime/acceptance-defects/<FeatureName>-round<N>.md`（用例/配表 ID、入参、实际 vs 预期响应、真服堆栈摘要，**禁止改动断言**）；<br>2. 唤醒 `bug-debugger`（根因溯源）→ `implementation-engine`（精准修复业务/配置逻辑）；<br>3. 若当前处于 `T3`/`T4` 流程内，改动源码后必须按 `.ai-sop/workflows/agent-t3.md` 重新编译并复核受影响的 `logic-auditor` / `implementation-auditor`；<br>4. 回归编译通过后，**必须重新执行 Stage 2（带 `-ForceRestartServers -AutoCompile`）全量复测**；若修复涉及协议、返回字段或规格变化，同步更新 Stage 1 业务测试页并重跑 `gm-panel-check`（`T4` 要求所有必过批次与当前工作区输入摘要一致）。 | **最多 3 轮** |
| **路由 3：外部前置 / 真源冲突（升级人工）** | 正式 XML 配表自身存在策划配错/断链/数值非法、`01`/`06` 需求文档存在二义性或前后矛盾、端口 `18080` 被非受管业务进程占用冲突（`LIVE_ACCEPTANCE_PORT_CONFLICT`）或本地 `MySQL`/`Redis`/`ZooKeeper`/`Apollo` 未启动 | **立即停机呈报人工**：输出清晰阻塞点、涉及配置行/文档条款与可选方案，等待人工修正配表、拍板口径或恢复环境后再 `Resume`。**严禁擅自改正式 XML 配表掩盖配表 Bug。** | **立即停机（0 轮容忍）** |

- **熔断停机保护**：若路由 1 超过 2 轮仍未修通夹具，或路由 2 经过 3 轮「验收打回 → 开发修复 → 编译审计 → 真服重验」仍有 `failedCases > 0`，立即触发熔断停机，向用户交付完整的已尝试轮次清单、缺陷单路径、每轮修改与残余失败证据。

### Stage 4：四项硬证据放行门禁（All-or-Nothing）

在全部以下 **4 项最新证据** 真实采集并核验通过前，**严禁宣布验收通过或调用 `Task Complete`**：

1. **业务测试页终审门禁（Stage 4 统一留证）**：在全部代码、测试页与规格定稿之后，执行 `pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -NativeSessionId '<SessionId>' -Profile gm-panel-check` 并核验 PASS（覆盖文件名、`@gm-panel` JSON、Node `vm.Script` JS 语法与三主题检查），且真服 `/gm-console/api/panels` 已识别（`-ExpectedPanelFile <panel-id>.html` 或逗号多面板列表核验通过）；若执行了浏览器冒烟则附页面截图/零 `console.error` 结论。
2. **引擎注册与全历史批次重刷门禁**：
   - `XxxModuleAcceptanceSuite` 已在 `ModuleAcceptanceEngine` 构造器完成 `registerSuite(...)`，独立 `<Feature>ModuleAcceptanceTest` 已同步编写；
   - **静态元信息前置核验（避免重复拉起真服集群）**：在触发最终一轮编译/测试/真服刷新**之前**，先一次性定稿全部源码、测试页与 `04_change_impact.json` / `05_test_coverage.json`（含 `entryPointIds`、`SyncCoverage`、`SetCaseScope`），并先跑通 `ValidateTestCoverage` 确认零缺失，避免 `Task Complete` 逐项报错导致 `live-acceptance` 反复重启；
   - **全部文件最终定稿后（防止 `STALE_EVIDENCE` / `UNCOVERED_CASES` 拦截）**：将当前任务 `task.verifications` 中此前跑过的所有 `compile` 批次（如开发阶段的 `-Profile compile` 与 `-Profile compile-tests`）以及覆盖 `SetCaseScope`（`TC-*`）的业务单测批次（如带 `-CaseMap`/`-CaseIds` 的测试批次），连同 `gm-panel-check`、`t4-zero-bug-gate`、`module-acceptance-<key>` 与 `live-acceptance`（`-TimeoutSeconds 1800`）在**最新工作区快照与规格摘要下一次性跑绿**。
3. **真服集群全量门禁**：基于最新源码重编译重启后的 `live-acceptance`（`-Mode ALL`、无 `-CaseId`、未开启 `-AllowPartial`/`-AllowWarnings`）输出 `LIVE_ACCEPTANCE_REPORT` 与任务运行日志均通过，且报告满足（字段对齐 `ModuleAcceptanceReport.toMap()`）：
   - `success == true`
   - `failedCases == 0`
   - `statusCounts.provisionFailed == 0`
   - `statusCounts.fixtureDefect == 0`
   - `statusCounts.sutFailure == 0`
   - `statusCounts.assertionFailed == 0`
   - `clusterTopology.liveServerRuntime == true` 且 `clusterTopology.ready == true`
   - `warnings` 无 `UNCOVERED_BRANCH:`、`CLUSTER_TOPOLOGY_MISSING:`、`MATRIX_TRUNCATED:`、`MATRIX_EMPTY:`、套件抛出异常或熔断器告警（已完整覆盖 100% 正式 XML 配表行与全量 `getDeclaredBranches()`）
4. **闭环返工与档位同步门禁**：记录清楚本次返工轮次（0 轮一次通过，或第 1..N 轮缺陷单 `.ai-workspace/.runtime/acceptance-defects/<FeatureName>-round<N>.md` 归因、修复角色、改动文件、复测通过证据），并严格按当前任务档位完成对应同步门禁：
   - **若任务为 `T2`**：完成受影响文档/用例同步与 `RecordSync`；
   - **若任务为 `T4`（继承 `T3`）**：完成 `SyncCoverage`、`SetCaseScope` 与 `ReviewImpact`（`04_change_impact.json`/`05_test_coverage.json`/`06_design_contract.md` 状态有效），**并保证上述所有历史编译/测试批次与 `T4` 必过批次（`gm-panel-check`、`t4-zero-bug-gate`、`live-acceptance`）均基于定稿后的同一工作区输入与规格摘要全绿，否则 `.ai-sop` 引擎会物理拦截 `Task Complete`**。

---

## 三、独立子会话委派纪律（防止“既当运动员又当裁判员”）

当在“原生 `T4` 全流程闭环”中需要把**开发者/修复者**与**验收闭环官**拆分为独立子会话执行（或由父会话调度子会话修复返工 Bug）时，必须严格遵守 `.ai-sop/docs/EXECUTION_DELEGATION.md`：
1. 父会话持有当前 SOP 任务的活跃锁；任何执行子会话启动后，先使用自身 `-Agent` 与 `-NativeSessionId` 运行 `Task -Operation Join` 回报会话 ID。
2. 父会话在允许子会话改文件或跑 `Task Run` 之前，必须显式调用 `Task -Operation Delegate` 授权对应文件范围；子会话严禁擅自运行 `Start`、`Resume`、`ConfirmTakeover` 或 `Complete` 抢占父任务。
3. 子会话通过 `.ai-workspace/.runtime/acceptance-defects/<FeatureName>-round<N>.md` 交接缺陷单或修复回执；完成修复/验收子阶段并返回报告后，父会话及时 `Task -Operation RevokeDelegation`（或轮转到下一角色授权），再由父会话统一执行 Stage 4 终审、版本控制提交与 `Task Complete`。
4. 若全部阶段均在单一主会话内按阶段切换角色身份依次执行（例如先开发/内审过关、再进入验收闭环），则无需切会话，直接在当前主任务上下文内严格隔离「验收断言真源」与「开发实现视角」即可。

---

## 四、最终验收交付报告模板

完成 Stage 4 放行门禁并执行 `Task Complete` 后，向人工汇报以下结构化交付物：
- **SOP 任务与档位**：`<Feature>/<TaskId>`（模式 A 原生 `T4` 闭环 / 模式 B `T2` 独立验收）
- **交付产物清单**：
  - 业务功能测试台：`gm-console/panels/<panel-id>.html`（含热重载访问入口、真服 `/gm-console/api/panels` 可见状态与可选浏览器冒烟结论）
  - 模块双轨验收套件：`XxxModuleAcceptanceSuite.java`、`ModuleAcceptanceEngine` 注册记录与独立 `<Feature>ModuleAcceptanceTest.java`
  - 顺带暴露并修复的真实 Bug 清单（若有）：缺陷单路径、涉及文件、根因与回归证明
- **四项硬证据实测结果**：
  - `gm-panel-check`：`PASS`
  - `compile-tests` & `module-acceptance-<key>`：`PASS`
  - `live-acceptance`（`run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL`）：拓扑、`success=true`、`failedCases=0`、`statusCounts={provisionFailed:0, fixtureDefect:0, sutFailure:0, assertionFailed:0}`、`clusterTopology.liveServerRuntime=true`、配表扫描行数与分支覆盖率
- **返工轮次摘要** & **仓库提交 / `Task Complete` 状态**

> 日常调用的极简短口令与人工 5 步快速抽检方法见仓库 `.ai-workspace/context/gm-acceptance-prompts.md`。
