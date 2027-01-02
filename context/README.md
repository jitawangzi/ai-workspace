<!-- context-meta owner:jitawangzi reviewedAt:2027-01-02 expiresAt:2027-07 -->
# 共享项目知识索引（AI 开发唯一知识真源 / SSOT）

本目录保存本 Java 游戏服务端面向 AI 开发的领域知识、架构约束、模块地图与实战配方。

- **边界铁律（AI-First SSOT / 三层平铺）**：
  - **`.ai-sop/`（L1）** = 跨项目通用流程引擎（宿主根 [AGENTS.md](../../AGENTS.md)；默认 T2，人工指定优先；T1/T2 无独立审核，T3/T4 按引擎规范执行，其中 T4 额外强制宿主 `tierGates.T4.requiredBatches` 验收硬门禁）；
  - **`.ai-stack/`（L2）** = Java 游戏服务端通用编码规范、架构原则、6 轴方案取舍框架、17 项缺陷模式库、双轨验收方法论与 JVM 测试执行器（只读挂载）；
  - **`.ai-workspace/context/`（L3，本目录）** = 本服 AI 日常开发的**唯一项目工程与业务知识真源**；
  - **`.ai-specs/`（动态规格层）** = 具体功能/大类专项的活规格、任务与验证证据（[功能规格索引](../../.ai-specs/README.md)）；
  - **宿主 `doc/`** = 面向人类研发/运维的部署指南、在线热修手册、历史专项加固档案与阶段性全景汇读本（AI 仅在做部署/热更/支付加固等专项时按需查阅，日常编码规范与 API 配方一律以本目录 + `.ai-stack/rules/` + 当前源码为准，不再与 `doc/` 双边同步）。
- **项目全景与多仓边界**：[项目根 README](../../README.md) · [工作区说明](../README.md) · [功能规格索引](../../.ai-specs/README.md)

## 一、始终加载（精简核心，每次开发任务必读）

| 文档 | 内容 |
|---|---|
| [project-summary.md](project-summary.md) | 工程全景、七模块与外部目录、JDK 25、虚拟线程与保存模型 |
| [project-goals.md](project-goals.md) | 滚服混部承载画像、工程价值优先级与核心量化 SLO 红线（延迟、0-SQL 热路径、`1MiB/4MiB` 快照预算） |
| [design-principles.md](design-principles.md) | 继承 L2 [tradeoff-rubric.md](../../.ai-stack/rules/tradeoff-rubric.md) + 本服六大高频两难方案默认取舍天平与人工拍板边界 |
| [coding-style.md](coding-style.md) | 继承 L2 [coding-style-base.md](../../.ai-stack/rules/coding-style-base.md) + 本服 API、日志、异常与持久适配 |
| [business-logic-pattern.md](business-logic-pattern.md) | 继承 L2 [architecture-principles.md](../../.ai-stack/rules/architecture-principles.md) + 本服模块与专题路由 |
| [project-tooling.md](project-tooling.md) | Maven 编译、验证 Profile、T1–T4 存量验收资产同步、多 Agent 审核约定与多仓 Git 归属（含 `auto-push` 交付防漏清单） |
| [project-policy.json](project-policy.json) | 本服生产路径保护、私有高危触发器与 `vcsDeliveryPolicy` 交付策略（当前 `auto-push`，须在 `Task Complete` 后自动分仓 `commit`/`push`） |

## 二、按任务意图路由（按需加载：先命中再读，避免盲搜源码）

### 2.1 写业务功能与常见模块接入
| 我现在要做什么 | 优先必读（按顺序） |
|---|---|
| **快速定位业务归属 / 判断该改哪个模块**（27 Game 模块、5 Cross 子系统、Login 入口及废弃避雷） | [module-map.md](module-map.md) |
| **新增常规功能最小闭环 / 独立表 `DbEntity` / Login HTTP 路由 / Redis 与分布式锁 / GM 面板** | [dev-recipes.md](dev-recipes.md) |
| **新增或维护活动（个人 / 单服全局 / 跨服双端配对、`@ActivityType` 双桶注册）** | [business-patterns/activity-pattern.md](business-patterns/activity-pattern.md) |
| **新增任务类型、活动托管任务或条件实现（`@ConditionType`、`QuestHelper` 状态机）** | [business-patterns/quest-pattern.md](business-patterns/quest-pattern.md)、[business-patterns/condition-system.md](business-patterns/condition-system.md) |
| **操作资源/道具、扩展背包主动使用（`ItemUse`）或新增物品容器（`GoodsModule` 四大基类）** | [business-patterns/item-and-goods-pattern.md](business-patterns/item-and-goods-pattern.md)、[business-patterns/reward-pattern.md](business-patterns/reward-pattern.md) |
| **调用发邮件、排行榜、通用变量/累计统计/积分宝箱、功能开启、属性词条或查事件参数** | [business-patterns/common-services-pattern.md](business-patterns/common-services-pattern.md)、[business-patterns/event-system.md](business-patterns/event-system.md) |
| **接入红点或浏览全部业务实战配方索引** | [business-patterns/red-point-pattern.md](business-patterns/red-point-pattern.md)、[business-patterns/README.md](business-patterns/README.md) |
| **编写 Handler / Module、GM 注解、跨服代理与核心基础设施类路径速查** | [ai-coding.md](ai-coding.md) |
| **新增或修改 Protobuf 协议、编号规则与数据同步/兼容** | [proto-rules.md](proto-rules.md) |
| **读取或变更静态配表（Excel/XML/Manager/DataChecker）** | [config-rules.md](config-rules.md) |

### 2.2 排查 Bug、测试验证与验收闭环
| 我现在要做什么 | 优先必读 |
|---|---|
| **校准/演进项目目标与架构取舍原则、开发前多方案微实验证伪（Spike），或新游戏服冷启动逆向测绘无损接入** | [decision-compass](../../.ai-sop/skills/decision-compass/SKILL.md)、[empirical-research](../../.ai-sop/skills/empirical-research/SKILL.md)、[game-project-bootstrap](../../.ai-stack/skills/game-project-bootstrap/SKILL.md)、[tradeoff-rubric.md](../../.ai-stack/rules/tradeoff-rubric.md) |
| **审批前设计漏洞反诘消歧（`01`/`06` 签字前 10 大边界快筛与同步契约补齐）** | [spec-grill](../skills/spec-grill/SKILL.md)、[design-contract-starter.md](../templates/design-contract-starter.md) |
| **独立 Bug 排查、疑似误报分诊、三类进程日志定位与 4 个 JUnit 5 最小复现样板** | [debugging-playbook.md](debugging-playbook.md) |
| **编写模拟客户端场景、使用白盒 SDK、双盲净室测试生成、有状态属性测试（Stateful PBT）或模块双轨验收（CONTRACT + MATRIX_SCAN）** | [client-test.md](client-test.md)、[clean-room-test-generator](../skills/clean-room-test-generator/SKILL.md)、[stateful-pbt-tester](../skills/stateful-pbt-tester/SKILL.md)、[module-acceptance-tester](../skills/module-acceptance-tester/SKILL.md) |
| **T3/T4 业务调试、测试台生成与全量双轨验收提示词模板** | [gm-acceptance-prompts.md](gm-acceptance-prompts.md) |
| **执行上层测试/验收闭环编排（串联测试台 + 双轨扫描 + 返工闭环）** | [feature-acceptance-gate](../skills/feature-acceptance-gate/SKILL.md) |
| **Linux 测试服运维部署、JDK 25 JFR/虚拟线程采样与自主压测调优闭环** | [linux-ops-and-perf.md](linux-ops-and-perf.md)、[perf-tuning-loop](../skills/perf-tuning-loop/SKILL.md) |
| **执行高风险逻辑审计（`logic-auditor` / 三路正交窄域盲审与行号证据卡反证）** | [proof-carrying-audit](../../.ai-sop/skills/proof-carrying-audit/SKILL.md) · [game-proof-carrying-audit](../../.ai-stack/skills/game-proof-carrying-audit/SKILL.md) · [defect-checkpoints.md](defect-checkpoints.md) · [defect-catalog.md](../../.ai-stack/rules/defect-catalog.md)（兼容入口：[logic-audit-game-server.md](logic-audit-game-server.md)） |
| **执行黑帽红队外挂对抗（八大攻击向量 `EXP-01`～`EXP-08` 与 `exploit-gate` 回归）** | [exploit-red-teamer](../skills/exploit-red-teamer/SKILL.md) |
| **确认验证 Profile 副作用边界、联调运行实例、保存完整性、单 JVM 确定性仿真（DST/Quint）或底层诊断工具** | [verification-effects.md](verification-effects.md)、[runtime-verification.md](runtime-verification.md)、[state-integrity-testing.md](state-integrity-testing.md)、[quint-protocol-starter.qnt](../templates/quint-protocol-starter.qnt)、[tooling-reference.md](tooling-reference.md) |
| **并行开发副本、跨机器 Suspend/Resume 或实际发布/灰度/恢复演练** | [parallel-development.md](../workflows/parallel-development.md)、[release-recovery.md](../workflows/release-recovery.md) |

### 2.3 宿主 `doc/` 运维与深度参考（按需查阅，非日常编码双边维护源）
| 专项场景 | 目标文档 |
|---|---|
| **Windows 本地环境搭建、CrossServer 启停与 GM Web 控制台（`18080`）** | [doc/deployment_guide.md](../../doc/deployment_guide.md) |
| **GM 在线修数、隔离补丁与 JVM 热更新（`hotupdate-agent`）边界与指南** | [doc/gm-hot-repair-and-hotupdate.md](../../doc/gm-hot-repair-and-hotupdate.md) |
| **Java 游戏服压力测试分级、云 DB/Redis 客户端观测与性能优化宏观方法论** | [doc/server-loadtest-and-perf-methodology.md](../../doc/server-loadtest-and-perf-methodology.md) |
| **充值跨进程崩溃恢复验收标准与 S2～S4 专项加固技术档案** | [doc/payment-process-recovery.md](../../doc/payment-process-recovery.md)、[doc/payment-save-hardening-notes.md](../../doc/payment-save-hardening-notes.md) |
| **代码质量保障全景（T4 测试台与双轨验收、零缺陷四阶段平台、17 项缺陷防线与持续演进）** | [doc/03_代码质量保障体系专题文档.md](../../doc/03_代码质量保障体系专题文档.md) |
| **深度系统架构全景 / 完整研发流程汇读本（人类审阅版；日常规范冲突时以本目录与源码为准）** | [doc/01_系统架构设计全景文档.md](../../doc/01_系统架构设计全景文档.md)、[doc/02_开发流程与研发规范手册.md](../../doc/02_开发流程与研发规范手册.md) |

> **事实优先原则**：文档负责“防漏链路与精准指路”，具体方法签名与运行行为必须结合当前源码核对；遇到文档与现行实现冲突先查证，不能为迎合旧文字改坏正确代码。中文注释、异常日志等规范以 [coding-style.md](coding-style.md) 为准。
