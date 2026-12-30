<!-- context-meta owner:jitawangzi reviewedAt:2026-12-30 expiresAt:2027-06 anchors:pom.xml,gm-console/panels/shop.html,game/src/main/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptanceEngine.java,game/src/test/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptancePlatformTest.java -->
# 项目工具与仓库边界

> 底层测试夹具、打包/增量复审导出参数、失败现场清理及历史性能测量细节已拆分至按需文档 [tooling-reference.md](tooling-reference.md)。

## 1. 工具链与编译

项目根 `pom.xml` 声明七个 Maven 模块（`hotupdate-agent`/`util`/`protocol`/`core`/`game`/`login`/`simulationclient`，其中 `CrossServer` 位于 `game` 模块内），Java release 为 25，流程脚本使用 PowerShell 7 (`pwsh`)。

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
- 交付汇总记录审核者、源码版本、发现及处理、复审结论、实际测试结果与未验证范围。宿主、`.ai-workspace` 与 `.ai-specs` 按真实 Git 归属与 `project-policy.json` 的 `vcsDeliveryPolicy` 分别提交（保留用户原有改动，不向未授权分支或 SVN 推送）。

## 3. SOP 验证入口与 Profile

[verification-commands.json](verification-commands.json) 提供以下 Profile（均从项目根通过 `ai-sop.ps1 Task -Operation Run ... -Profile <名>` 执行）。各入口的环境前提、资源写入与清理边界见 [verification-effects.md](verification-effects.md)。

| Profile | 类型 | 实际范围 |
|---|---|---|
| `compile` | compile | Maven 生产编译（30 分钟） |
| `compile-tests` | compile | Maven 生产与测试源码编译，不执行测试（30 分钟） |
| `java-unit-smoke` | test | `core` 的 `TagManagerTest`（附 [目标清单](test-suites/java-unit-smoke.json)） |
| `java-tests` | test | reactor 全量 Maven 测试（运行前审查环境依赖，不默认用于每次任务） |
| `workspace-syntax` | compile | 本工作区脚本 PowerShell 解析、JSON 与 Profile Schema 校验 |
| `workspace-script-tests` | test | 临时 Git 仓库同步行为、真实 Java classpath 加载、`gm-panel-check`、净室/契约及 DST/Quint 门禁正反例回归 |
| `workspace-contract` | test | 目录、文档链接、知识完备性、`context-meta` 源码 `anchors` 存在性硬门禁与过期软提醒、项目适配与安装投影一致性 |
| `sop-tests` | test | 自动发现引擎全部测试套件（混合 VCS 回归需 `svn`/`svnadmin`） |
| `module-acceptance-platform` | test | 进程内模块双轨验收引擎（`CONTRACT` + `MATRIX_SCAN`）与已注册模块套件回归 |
| `gm-panel-check` | test | 静态校验 `gm-console/panels/*.html` 文件名、元数据与分类白名单、业务页四段式结构、`@gm-panel-coverage` 声明与实现交叉核验（`-StrictCoverage`）、JS 语法与三主题色值 |
| `t4-zero-bug-gate` | test | T4 引擎级动态分级零缺陷聚合门禁：默认强制开启 `-RequireSpecGrill`、`-RequireCleanRoom` 与 `-RequireExploitForWrite`，校验 `06_design_contract.md` 三表与客户端同步契约列、必跑 `arch-guard` 与净室 `mutation-gate`（强制高危变异 `0` 存活），并按契约特征自动强绑 `stateful-pbt`、`dst-gate`/`quint-spec` 与写协议 `exploit-target`（纯只读/底座可声明具名 `exploit-exempt`） |
| `t2-cage-ratchet` | test | T2/T1 存量质量铁笼防退化棘轮与回归测试防篡改门禁：默认锁定既有 `*QualityCageTest`/`*Exploit*Test` 已有断言与已签字 `06_design_contract.md` 防篡改/防 `@Disabled` 洗绿（允许纯增量追加新 `@Test`），并自动识别触达的已入笼业务模块与 `mutation-target` 定向回归 |
| `audit-evidence-check` | test | 反证式审计证据卡门禁（已纳入 T4 `requiredBatches`）：默认开启 `-RequireAllThreeRoles`、`-RequireContractSources` 与 `-RequireConfirmedRedForFix`，核验三路正交窄域猎手（`NUMERICAL_ASSET`/`CROSS_TABLE_LEGACY`/`ASYNC_VIEW_SYNC`）证据卡契约先读路径、非注释真实行号、符号存在性与 `CONFIRMED_RED` 反证依据（支持可选 `-RequireCrossModel`） |
| `exploit-gate` | test | 红队对抗与八大外挂攻击向量（`EXP-01`～`EXP-08`）门禁：运行 `ExploitRedTeamPlatformTest` 靶场或按 `06_design_contract.md` 的 `exploit-target` 驱动业务红队回归（支持 `-Feature` / `-Vectors` / `-Seed`） |
| `live-acceptance` | test | 无参触发 `run-live-module-acceptance.ps1`，默认从 `$env:AI_SOP_SPEC_DIR/06_design_contract.md` 的 `<!-- acceptance-target: {...} -->` 声明块解析目标模块/面板/拓扑并执行真服双轨验收（显式传 `-ModuleId` 优先级最高） |
| `arch-guard` | test | 先全量编译再跑 JDK 25 字节码静态门禁与运行时架构守卫套件（附 [目标清单](test-suites/arch-guard.json)） |
| `mutation-gate` | test | 先全量编译再跑双盲净室 AST 越界门禁与 JDK 25 同进程内存热变异反证套件（附 [目标清单](test-suites/mutation-gate.json)；支持传 `-Feature <Feature>` 对新业务类执行靶向变异杀死率门禁） |
| `stateful-pbt` | test | 先全量编译再跑第三阶段有状态属性测试基座（`PlayerStatefulTestBase`）、内置六类环境恶魔动作、Delta-Debugging 自动路径坍缩、真实商店 `0x15` 长序列实战与二阶段变异协同套件（附 [目标清单](test-suites/stateful-pbt.json)；支持传 `-TestClass` / `-Tries` / `-MaxSteps` / `-Seed` / `-MaxShrinkAttempts` / `-ExpectedTestsFile` 定向加压与精确种子重放） |
| `dst-gate` | test | 先全量编译再跑单 JVM 确定性仿真平台（异步/锁挂起混沌、跨服 RPC `COMMITTED_BUT_TIMEOUT`/分区、5 切点断电冷重载、共享内存并发模型检查、Fail-Closed 防线）与 Quint 跨服形式化协议校验（附 [目标清单](test-suites/dst-gate.json)；支持传 `-Seed <long>` 一键精确重放单种子与 `-Feature <Feature>`） |
| `state-integrity` | test | `game` 模块保存快照、保存顺序、风险恢复与支付幂等四组测试 |
| `payment-trial-tools` | test | 正式反证工具的退出、超时、清理与报告判定回归（不连业务服务） |
| `first-charge-calibration` | test | 在线首充分支的替身与正式买入契约校准 |
| `runtime-evidence-tests` | test | 本机 HTTP 夹具、失败证据与参数编码回归（不连游戏服） |
| `runtime-identity-java` | test | 制品与配置摘要、挑战/实例/玩家/逻辑区服绑定定向 Java 用例 |
| `runtime-concurrency-tests` | test | 独立 pwsh 控制器与持久状态夹具覆盖快照排他锁、清理归属与失败恢复 |

- **JUnit 5 报告门禁**：Java Profile 统一指向第 2 层 `.ai-stack/scripts/run-jvm-tests.ps1`（自动破除 `<skipTests>true</skipTests>`，宿主 POM 未锁定 Surefire 时回退 3.5.2 以支持 JUnit 5，核对本轮新生成 XML，零执行/全跳过/拼错选择器/失败均不通过；`.ai-workspace/scripts/run-java-tests.ps1` 作为薄兼容转发垫片保留，供历史支付脚本调用）；定向验证可传 `-Project` / `-Test` / `-ExpectedTestsFile <JSON>`。
- **适用边界**：`workspace-*` 仅适用于只改工作流资料/脚本的任务，不能替代 Java 编译或行为测试。
- **T4 宿主门禁与适用边界**：[verification-commands.json](verification-commands.json) 的 `tierGates.T4.requiredBatches` 声明 `gm-panel-check`、`t4-zero-bug-gate`、`audit-evidence-check` 与 `live-acceptance`，四者均已注册命名 Profile（`Doctor` 零告警）。**适用范围**：`T4` 为具备业务测试页与模块双轨验收套件的**常规业务功能 0→1 完整交付主力**；无单一模块号/业务测试台的纯底层或跨模块基础改造按 `T3` 执行。T4 模式下在 `06_design_contract.md` 声明 `<!-- acceptance-target: {...} -->`、`<!-- mutation-target: {...} -->`（及按需 `pbt-target` / `dst-target` / `quint-spec` / `exploit-target`）后即可直接运行 `Task -Operation Run ... -Profile t4-zero-bug-gate` 与 `-Profile live-acceptance`；独立 T2 后置复测亦可显式传 `-ModuleId` 覆盖。

### 3.1 本工程存量验收资产增量同步与映射细则

通用四档定位（全档位三层质量基石、T1 先急交付后补账、默认 T2 不自行升降档及五大高危触发器）见根 [AGENTS.md](../../AGENTS.md)；本节定义本游戏服两类宿主验收资产的具体定位、验证命令与 SOP 参数映射（**已有才同步、无则不强建**）：

- **改前资产盘点（T2/T3 动刀前只读速查）**：
  1. **业务测试台**：检索 `gm-console/panels/*.html`（按顶部 `<!-- @gm-panel -->` 元数据 JSON 中的 `modules` 字段或文件名匹配目标模块）；
  2. **模块双轨验收套件**：检索 `game/src/main/java/cn/game/games/net/game/gm/acceptance/suites/*AcceptanceSuite.java`，并核查 `game/src/test/java/cn/game/games/net/game/gm/acceptance/` 下是否已有独立 `<Feature>ModuleAcceptanceTest.java`（存量 `Shop`/`Item`/`Guild`/`Cross*` 等套件当前统一由 `ModuleAcceptancePlatformTest` 回归）。
- **T2/T3 分层增量同步与轻检（不拖成 T4）**：
  - 改动涉及协议字段、错误码、模块展示状态或造数入口，且模块**已存在** `gm-console/panels/<id>.html` → 同步更新测试页并运行 `-Profile gm-panel-check`（秒级静检，不起真服）；
  - 改动涉及业务校验、计算公式、限购重置或新增多态分支，且模块**已存在** `*AcceptanceSuite.java` → 同步更新 `CONTRACT` 断言或 `getDeclaredBranches()`：若该模块已有独立 `<Feature>ModuleAcceptanceTest.java` 则定向运行之；若属于已纳入平台回归的存量套件，则运行 `-Profile module-acceptance-platform`；
  - 本模块尚未建立 GM 测试页或双轨验收套件时，**T2/T3 不强行新建**（首次新建完整验收资产走 `T4` 或按需手动调用 `feature-acceptance-gate` 模式 B）；
  - 涉及跨服 RPC 或大范围正式配表逻辑改动时，不在 T2 强塞真服集群门禁，但在交付说明中显式提示可按需补跑 `run-live-module-acceptance.ps1` 或调用 `feature-acceptance-gate` 模式 B。
- **`AddFollowUp` 与 `RecordSync` 参数口径映射**：
  - **T1 事后补账记账**：凡当次改动影响 GM 测试页或双轨验收套件且未同步，统一用 `AddFollowUp -FollowUpKind verification`（合法枚举仅 `documentation`/`test-cases`/`verification`）并在 `-Scope` 标明具体面板或套件路径；事后单独还账可开常规 T2 任务，补齐后执行 `CloseFollowUp -SourceTaskId <原T1任务ID>` 销账；
  - **T2 `RecordSync` 留痕**：GM 测试页与模块验收套件的同步统一归入 `-Tests`（仅更新验收资产未改普通单测时同样填 `UPDATED`），并在 `-Summary` 写明两类资产的同步或“经核对无需变更 / 本模块暂无”结论。

## 4. 常用开发与测试脚本

- **模拟客户端**：沿用根 `run_client.ps1 -TestClass <完整类名>`（classpath 将各模块 `target/classes` 置于依赖 JAR 前，跨模块改动须编译完整依赖闭包）。在 SOP 任务内执行示例：
  ```powershell
  & ./ai-sop.ps1 Task -Operation Run -Feature <Feature> -TaskId <TaskId> -Agent <Agent> -Kind test -Batch simulation -Executable pwsh -Arguments @('-NoProfile','-File','./run_client.ps1','-TestClass','<实际完整类名>') -TimeoutSeconds 600
  ```
- **运行实例联调**：`run_server.ps1` 默认仅 `Prepare` 独立制品快照；`Start`/`Stop` 规则见 [runtime-verification.md](runtime-verification.md)。
- **协议生成**：根 `protocol.bat`（先核对 `protocol/` 独立仓库状态；生成的 Java 代码及生效配置属于实现，不能当文档延期）。
- **核心 API 查询**：不维护静态全量签名快照；通过 [ai-coding.md](ai-coding.md) 第 16 节类路径速查表直接读取最新源码。

## 5. 多仓 Git 归属与同步（遵循 `project-policy.json`）

| 目录 | 仓库归属 | 说明 |
|---|---|---|
| `server/`（含 `doc/`、根 `README.md`） | `server.git`（宿主主仓） | `.gitignore` 已忽略 `.ai-stack/`、`.ai-workspace/`、`.ai-specs/`、`protocol/` 与投影目录（`AGENTS.md`/`CLAUDE.md`/`ANTIGRAVITY.md`/`GEMINI.md`/`ai-sop.ps1` 由宿主跟踪，禁止手改）；当前 `vcsDeliveryPolicy.hostCode = "auto-push"`，AI 验证通过 `Task Complete` 后默认自动 `git commit` & `git push` 至 `server.git`（严禁 `svn commit`） |
| `protocol/` | `protocol.git`（独立仓库） | 改协议或配置生成类前先 `git -C protocol status`，须独立提交 |
| `.ai-sop/`（L1） | `agent-sop.git`（Git Submodule） | 版本由 `tools/ai-sop/ai-sop.lock.json` 锁定；**只读治理层，严禁在宿主修改** |
| `.ai-stack/`（L2） | `agent-sop-java-game.git`（独立只读挂载） | Java 游戏服通用规则、双轨验收方法论与 JVM 测试门禁；**只读治理层**，升级版本用 `ai-sop.ps1 SyncStack -StackRef main`（无参在 detached HEAD 下仅刷新当前提交投影） |
| `.ai-workspace/`（L3） | `ai-workspace.git`（独立仓库） | 存放本服领域上下文、自建 Skill 与校验脚本；`vcsDeliveryPolicy.aiWorkspace = "auto-push"` |
| `.ai-specs/`（动态规格层） | `game_specs.git`（独立仓库） | 根目录平铺、外层 `.gitignore` 隔离；仅存放本服功能设计与任务，见 [.ai-specs/README.md](../../.ai-specs/README.md)；`vcsDeliveryPolicy.aiSpecs = "auto-push"` |
| `ops/`（Linux 运维与压测工具链） | `game-ops.git`（独立仓库） | 外层 `.gitignore` 忽略 `/ops/`；存放 Linux `bin/`、`config/`（含 JDK 25 `profile.sh`）与 Windows `deploy/deploy.ps1`、`run-loadtest.ps1`，经 `sync-ops` 同步至 Linux `/server/ops`，见 [linux-ops-and-perf.md](linux-ops-and-perf.md) |

- **VCS 交付防漏铁律（强制执行）**：
  1. **严守有效策略，禁止用通用保守习惯覆盖**：进入任何修改任务前必须先核对 [project-policy.json](project-policy.json) 的有效 `vcsDeliveryPolicy`（本服当前 `hostCode` / `aiWorkspace` / `aiSpecs` 均为 `auto-push`，`ops/` 同按独立 `game-ops.git` 归属同步）。只要有效策略为 `auto-push` 或 `local-commit-only`，**严禁**以“默认留本地等人工再确认”或“用户未显式说 commit/push”跳过交付；提交时必须逐仓核对 `git status`，仅暂存本次任务改动文件，保留用户原有未暂存修改，严禁 `svn commit`。
  2. **将分仓交付显式写入步骤清单末步（注意 Guard 顺序）**：制定任务步骤清单（checklist）时，只要有效策略为 `auto-push` 或 `local-commit-only`，**必须将“核对各仓分支并按归属分仓 `commit` / `push`”显式列入收尾步骤**；因 `Task Complete` 释放会话后 PreToolUse Guard 会拦截非只读 shell 命令，代码/运维/工作区仓库须在**全部验证通过后、`Task Complete` 之前**（仍处于 ACTIVE 会话内）完成 `commit` / `push`，未完成对应仓库交付前不得宣告任务收尾。
- `.ai-workspace/` 与 `.ai-specs/` 各自提供 `commit.cmd` / `pull.cmd`（前者只提交已手动暂存文件并 push，不执行 `git add .`；后者要求工作树干净且只做 fast-forward）。
- 保留 `.artifacts/` 输入证据与任务记录；本机 Session/Grant/owner、日志与 `.runtime/` 不作为可迁移权限。
- 跨任务发现保存在 `.ai-specs/features/<Feature>/findings/<编号>.json`，修改前按范围核对未关闭项；通用规则见 `.ai-sop/docs/REVIEW_AND_FINDINGS.md`。
- 独立功能并行开发遵循 [parallel-development.md](../workflows/parallel-development.md)。

## 6. 安装诊断与常用运维命令

```powershell
pwsh -NoProfile -File ./ai-sop.ps1 Verify     # 检查安装版本、manifest 与投影一致性
pwsh -NoProfile -File ./ai-sop.ps1 Doctor     # 检查本机依赖、分层策略、JDK/Maven 栈环境与门禁映射
pwsh -NoProfile -File ./ai-sop.ps1 Check      # 执行 L1 通用工作区基线检查（AST/Schema/链接/锚点）
pwsh -NoProfile -File ./ai-sop.ps1 SyncStack -StackRef main  # 升级 .ai-stack 技术栈到目标分支/标签并刷新锁与三层投影（无参在 detached HEAD 下仅刷新当前提交投影）
```

- Hook 配置文件存在不代表客户端已启用，接入详见 `.ai-sop/docs/HARNESS_ADAPTERS.md`。
- **只读探索阶段防误触 PreToolUse Guard**：未执行 `Task Start/Resume` 前，只读排查优先使用原生文件读取工具；如需执行只读命令，使用**单条无分号、无变量 `$`、无脚本块 `{}`、无重定向 `>`、不越界 `..`** 的命令（如 `rg`、`git status|diff|log`、`Get-ChildItem`、`Select-String`）。禁止在宿主工作区修改只读治理层 `.ai-sop/` 与 `.ai-stack/`。
- 审查导出（`export-review.ps1`）、证据打包（`pack-review-evidence.ps1`）、大型输入基线预算（`start-inputs.json`）及底层测试清理细节见 [tooling-reference.md](tooling-reference.md)。
