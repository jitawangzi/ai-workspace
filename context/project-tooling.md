<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 anchors:pom.xml -->
# 项目工具与仓库边界

> 底层测试夹具、打包/增量复审导出参数、失败现场清理及历史性能测量细节已拆分至按需文档 [tooling-reference.md](tooling-reference.md)。

## 1. 工具链与编译

项目根 `pom.xml` 声明七个 Maven 模块（`hotupdate-agent`/`util`/`protocol`/`core`/`game`/`login`/`simulationclient`，其中 `CrossServer` 位于 `game` 模块内），Java release 为 21，流程脚本使用 PowerShell 7 (`pwsh`)。

```powershell
mvn -B '-DskipTests' compile
mvn -B '-DskipTests' test-compile
```

根 POM 默认 `skipTests=true`。编译成功、`test-compile` 成功或 Maven 报 `BUILD SUCCESS` 均**不保证测试实际执行**。执行真实 JUnit 用例须显式 `-DskipTests=false` 并核对报告；`simulationclient` 场景位于 `src/main/java`，`mvn test` 不会自动运行它们。

## 2. 服务端优化批次的多 Agent 独立审核约定（按范围适用）

> **适用范围澄清**：本节仅适用于**服务端架构/核心链路优化批次**（如存储/保存/支付/跨服优化专项）或**用户显式要求独立审核的任务**；常规日常业务功能开发、小 Bug 修复与文档任务仍严格按 [AGENTS.md](../../AGENTS.md) 默认 **T2** 执行（不强制独立审核、不自动升级为 T3，也不依赖独立 subagent）。

触发本节约定的批次默认仍按 T2 执行，并追加下列交付要求（不因此升级为 T3 或重复索取已有授权）：

- 每批由至少两位独立审核者先分别审查同一源码版本；一位侧重业务预期、调用方与兼容，另一位侧重异常、资源生命周期与证据，首轮不共享结论。
- 审核者只读，controller 保持修改任务归属并统一修复；审核遵循宿主 context，区分本次引入/放大缺陷、耦合风险与既有问题。
- 确认问题后按独立修复任务登记、验证和提交（一个修改任务一个功能 commit）；修复后复审须附当前编译与相关测试证据。
- 交付汇总记录审核者、源码版本、发现及处理、复审结论、实际测试结果与未验证范围。宿主、`.ai-workspace` 与 `specs` 按真实 Git 归属分别提交，保留用户原有改动，不自动推送未授权分支。

## 3. SOP 验证入口与 Profile

[verification-commands.json](verification-commands.json) 提供以下 Profile（均从项目根通过 `ai-sop.ps1 Task -Operation Run ... -Profile <名>` 执行）。各入口的环境前提、资源写入与清理边界见 [verification-effects.md](verification-effects.md)。

| Profile | 类型 | 实际范围 |
|---|---|---|
| `compile` | compile | Maven 生产编译（30 分钟） |
| `compile-tests` | compile | Maven 生产与测试源码编译，不执行测试（30 分钟） |
| `java-unit-smoke` | test | `core` 的 `TagManagerTest`（附 [目标清单](test-suites/java-unit-smoke.json)） |
| `java-tests` | test | reactor 全量 Maven 测试（运行前审查环境依赖，不默认用于每次任务） |
| `workspace-syntax` | compile | 本工作区脚本 PowerShell 解析、JSON 与 Profile Schema 校验 |
| `workspace-script-tests` | test | 临时 Git 仓库同步行为、真实 Java classpath 加载及 `gm-panel-check` 结构门禁正反例回归 |
| `workspace-contract` | test | 目录、文档链接、知识完备性、`context-meta` 源码 `anchors` 存在性硬门禁与过期软提醒、项目适配与安装投影一致性 |
| `sop-tests` | test | 自动发现引擎全部测试套件（混合 VCS 回归需 `svn`/`svnadmin`） |
| `module-acceptance-platform` | test | 进程内模块双轨验收引擎（`CONTRACT` + `MATRIX_SCAN`）与已注册模块套件回归 |
| `gm-panel-check` | test | 静态校验 `gm-console/panels/*.html` 文件名、元数据与分类白名单、业务页四段式结构、`@gm-panel-coverage` 声明与实现交叉核验（`-StrictCoverage`）、JS 语法与三主题色值 |
| `state-integrity` | test | `game` 模块保存快照、保存顺序、风险恢复与支付幂等四组测试 |
| `payment-trial-tools` | test | 正式反证工具的退出、超时、清理与报告判定回归（不连业务服务） |
| `first-charge-calibration` | test | 在线首充分支的替身与正式买入契约校准 |
| `runtime-evidence-tests` | test | 本机 HTTP 夹具、失败证据与参数编码回归（不连游戏服） |
| `runtime-identity-java` | test | 制品与配置摘要、挑战/实例/玩家/逻辑区服绑定定向 Java 用例 |
| `runtime-concurrency-tests` | test | 独立 pwsh 控制器与持久状态夹具覆盖快照排他锁、清理归属与失败恢复 |

- **JUnit 5 报告门禁**：Java Profile 通过 `scripts/run-java-tests.ps1` 调用 Surefire 3.5.2（避免默认 2.12.4 跳过 JUnit 5），核对本轮新生成 XML，零执行/全跳过/失败均不通过；定向验证可传 `-Project` / `-Test` / `-ExpectedTestsFile <JSON>`。
- **适用边界**：`workspace-*` 仅适用于只改工作流资料/脚本的任务，不能替代 Java 编译或行为测试。
- **T4 宿主门禁与适用边界**：[verification-commands.json](verification-commands.json) 的 `tierGates.T4.requiredBatches` 声明 `gm-panel-check` 与 `live-acceptance`。**适用范围**：`T4` 为具备业务测试页与模块双轨验收套件的**常规业务功能 0→1 完整交付主力**；无单一模块号/业务测试台的纯底层或跨模块基础改造按 `T3` 执行。因 `live-acceptance` 按模块传参，在 PowerShell 内以 `& ./ai-sop.ps1 Task -Operation Run ... -Batch live-acceptance` 执行（跨多模块时可传 `-ModuleId '0x15,0x16'`）；`ai-sop.ps1 Doctor` 输出 `WARN: ... unmapped requiredBatches=live-acceptance` 属预期行为（由 `ad-hoc Task Run -Batch` 提供证据）。

### 3.1 T1–T4 本工程选档与存量验收资产增量同步规则

- **全档位三层质量基石与 T1 补账铁律**：本工程坚持**「规格/文档驱动开发 → 测试用例保底 → T4 验收资产（GM 测试页 + 双轨验收套件）加固质量」**；**任何档位最终都须保持三类资产同步不腐烂（无免同步档位）**。`T1` 仅用于等客户端联调/QA 测 Bug 等抢时效场景，属于**先急交付、后补账**：允许当次先不改文档/用例/验收资产，但凡改动影响了三类资产，**必须**在 `Complete` 前用 `AddFollowUp` 明确记清欠项并在联调/急修结束后补齐同步与 `CloseFollowUp`；`T2`/`T3`/`T4` 须在当次完成同步。未指定档位默认 `T2`，**不自行升降档**；但动刀前 AI 须先按任务性质与下方探查判断是否更适合 `T3`（纯底座重设计）或 `T4`（业务功能 0→1 完整交付）并主动建议，确认后严格执行对应流程与门禁。
- **T2 改前轻量探查（只读速查，不增审批门禁）**：
  1. **存量资产盘点**：核对目标模块已有规格（`01`/`06`/`05`）、业务单测，以及是否已存在 `gm-console/panels/*.html`（按 `@gm-panel.modules` 或模块名检索）与 `game/src/main/java/cn/game/games/net/game/gm/acceptance/suites/*AcceptanceSuite.java`（及独立 `<Feature>ModuleAcceptanceTest.java`）；
  2. **高危止损信号**：检查是否命中新增多态类型/配置结构、公共分发路由变更、共享持久化结构与反序列化兼容、跨服拓扑变更或公共入口插分支；若明显超出 T2 安全线，先向用户提示风险并建议升 `T3`/`T4`。
- **T2/T3 已有验收资产增量同步（已有才同步、无则不强建，不拖成 T4）**：
  - 改动涉及协议字段、错误码、模块展示状态或造数入口，且该模块**已存在** `gm-console/panels/<id>.html` → 同步更新测试页并运行 `-Profile gm-panel-check`（秒级静检，不起真服）；
  - 改动涉及业务校验、计算公式、限购重置或新增多态分支，且该模块**已存在** `*AcceptanceSuite.java` → 同步更新 `CONTRACT` 断言或 `getDeclaredBranches()` 并运行对应进程内 JUnit `<Feature>ModuleAcceptanceTest`；
  - 模块尚未建立 GM 测试页或双轨验收套件时，**T2/T3 不强行新建**（首次新建完整验收资产走 `T4` 或按需手动调用 `feature-acceptance-gate` 模式 B）；
  - 若改动涉及跨服 RPC 或大范围正式配表逻辑，不在 T2 强塞真服集群门禁，但须在交付报告中显式提示可按需补跑 `run-live-module-acceptance.ps1` 或调用 `feature-acceptance-gate` 模式 B；
  - T2 完成前的 `RecordSync` 须一并注明 GM 测试页与模块验收套件的同步或“经核对无需变更 / 本模块暂无”结论。

## 4. 常用开发与测试脚本

- **模拟客户端**：沿用根 `run_client.ps1 -TestClass <完整类名>`（classpath 将各模块 `target/classes` 置于依赖 JAR 前，跨模块改动须编译完整依赖闭包）。在 SOP 任务内执行示例：
  ```powershell
  & ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -Kind test -Batch simulation -Executable pwsh -Arguments @('-NoProfile','-File','./run_client.ps1','-TestClass','<实际完整类名>') -TimeoutSeconds 600
  ```
- **运行实例联调**：`run_server.ps1` 默认仅 `Prepare` 独立制品快照；`Start`/`Stop` 规则见 [runtime-verification.md](runtime-verification.md)。
- **协议生成**：根 `protocol.bat`（先核对 `protocol/` 独立仓库状态；生成的 Java 代码及生效配置属于实现，不能当文档延期）。
- **核心 API 查询**：不维护静态全量签名快照；通过 [ai-coding.md](ai-coding.md) 第 16 节类路径速查表直接读取最新源码。

## 5. 五仓 Git 归属与同步

| 目录 | 仓库归属 | 说明 |
|---|---|---|
| `server/`（含 `doc/`、根 `README.md`） | `server.git`（宿主主仓） | `.gitignore` 已忽略 `.ai-workspace/`、`protocol/` 与投影目录（`ANTIGRAVITY.md`/`GEMINI.md`/`ai-sop.ps1` 由宿主跟踪，禁止手改）；仅提交本次任务改动 |
| `protocol/` | `protocol.git`（独立仓库） | 改协议或配置生成类前先 `git -C protocol status`，须独立提交 |
| `.ai-sop/` | `agent-sop.git`（Git Submodule） | 版本由 `tools/ai-sop/ai-sop.lock.json` 锁定；**严禁在宿主投影副本修改** |
| `.ai-workspace/`（不含 `specs/`） | `ai-workspace.git`（独立仓库） | 存放本服领域上下文、自建 Skill 与校验脚本 |
| `.ai-workspace/specs/` | `game_specs.git`（独立仓库） | 外层 `.gitignore` 隔离；仅存放本服功能设计与任务，见 [specs/README.md](../specs/README.md) |

- `.ai-workspace/` 与 `specs/` 各自提供 `commit.cmd` / `pull.cmd`（前者只提交已手动暂存文件并 push，不执行 `git add .`；后者要求工作树干净且只做 fast-forward）。
- 保留 `.artifacts/` 输入证据与任务记录；本机 Session/Grant/owner、日志与 `.runtime/` 不作为可迁移权限。
- 跨任务发现保存在 `specs/features/<Feature>/findings/<编号>.json`，修改前按范围核对未关闭项；通用规则见 `.ai-sop/docs/REVIEW_AND_FINDINGS.md`。
- 独立功能并行开发遵循 [parallel-development.md](../workflows/parallel-development.md)。

## 6. 安装诊断与常用运维命令

```powershell
pwsh -NoProfile -File ./ai-sop.ps1 Verify   # 检查安装版本、manifest 与投影一致性
pwsh -NoProfile -File ./ai-sop.ps1 Doctor   # 检查本机依赖与接入状态
```

- Hook 配置文件存在不代表客户端已启用，接入详见 `.ai-sop/docs/HARNESS_ADAPTERS.md`。
- **只读探索阶段防误触 PreToolUse Guard**：未执行 `Task Start/Resume` 前，只读排查优先使用原生文件读取工具；如需执行只读命令，使用**单条无分号、无变量 `$`、无脚本块 `{}`、无重定向 `>`、不越界 `..`** 的命令（如 `rg`、`git status|diff|log`、`Get-ChildItem`、`Select-String`）。Antigravity 客户端若遇 `update_focus`/`update_steps` 被报 `AI_SOP_GUARD_TOOL_UNKNOWN`，属上游 `agent-sop` Hook 工具白名单范围（不得在宿主 `.ai-sop/` 副本手改）。
- 审查导出（`export-review.ps1`）、证据打包（`pack-review-evidence.ps1`）、大型输入基线预算（`start-inputs.json`）及底层测试清理细节见 [tooling-reference.md](tooling-reference.md)。
