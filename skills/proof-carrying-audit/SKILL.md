---
name: proof-carrying-audit
description: 三路正交窄域猎手 + 异构模型盲审 + 反证式审计门禁（Proof-Carrying Audit）专家。彻底淘汰大 Prompt 泛泛读代码，拆分为数值与资产守恒（NUMERICAL_ASSET）、跨表归属与遗留切面（CROSS_TABLE_LEGACY）、异步窗口与视图同步（ASYNC_VIEW_SYNC）三路正交只读猎手独立盲审，强制填报真实源码行号与符号证据卡并经 check-audit-evidence.ps1 硬校验防敷衍 PASS，且任何高危逻辑发现必须先经 RED 复现测试确认（CONFIRMED_RED）方可修改生产源码。
---

# Proof-Carrying Audit Skill（三路正交窄域盲审与反证式审计门禁）

> **真源与工程边界约定**：
> - 本 Skill 为本项目第 3 层自建 Skill，**唯一真源位于 `.ai-workspace/skills/proof-carrying-audit/SKILL.md`**（随 `ai-workspace.git` 独立版本控制，经 `ai-sop.ps1 SyncStack` 投影至客户端目录；严禁手改 `.ai-sop/`、`.ai-stack/` 或投影目录）。
> - **核心定位**：对应 [03_代码质量保障体系专题文档.md](../../../doc/03_代码质量保障体系专题文档.md) 第七章「增强二」与 [03_第七章双轨并行与SPI握手约定.md](../../../doc/03_第七章双轨并行与SPI握手约定.md) 第 2.4 节，解决传统单次 AI 代码审查的三大顽疾：**大 Prompt 清单疲劳漏审**、**同源模型盲区共振**、**敷衍 `PASS` 或靠脑补误报打回改坏代码**。
> - 本 Skill 既适用于单个 T3/T4 功能实现后的独立逻辑审查，也适用于多模块改造收官后的**多轮“盲审 → RED 复现 → 修复 → 复审”总闭环**。

---

## 一、 三路正交窄域猎手职责切分（Orthogonal Micro-Auditors）

每次审计严禁把所有规则塞进一个 Prompt；必须按以下 3 个互不重叠的窄域视角并行或分轮独立只读审阅，**首轮互不共享结论**：

| 猎手角色枚举 (`auditorRole`) | 聚焦单一靶点（绝不越界泛评） | 必填证据卡核查项 (`checks[]`) |
|---|---|---|
| **`NUMERICAL_ASSET`**<br>数值与资产守恒猎手 | ① `int * count` 32 位有符号整数乘法溢出与负数/0 绕过；<br>② 万分比/除法取整截断损益不对等；<br>③ 批量数组/列表含重复 ID 未先聚合即逐项校验扣费；<br>④ 满上限/满包静默截断吞玩家消耗；<br>⑤ `PlayerHelper.addResources` 真实入账与回包 `RewardInfo` 一致性。 | 每个写协议入口的：① 数量/参数合法性校验行号；② 批量去重或原子扣费调用行号；③ 发奖与回包映射行号。 |
| **`CROSS_TABLE_LEGACY`**<br>跨表归属与遗留切面猎手 | ① 含父子关联配置 ID（如 `shopId + itemId`、`activityId + taskId`）时是否严格校验 `child.parentId == parentId`；<br>② 增量扩展遗留模块是否用 `if (type == NEW)` 旁路公共前置门槛（`isFuncOpen` / 限购 / 支付校验）；<br>③ 对照 `04_change_impact.json` 逐一核对遗留系统 8 大生命周期切面是否漏改（创建/加载/跨天/查询/写入/事件/红点/清理）。 | 每个协议/扩展点的：① 跨表父子归属校验行号；② 公共前置校验链复用行号；③ 关联生命周期切面同步行号。 |
| **`ASYNC_VIEW_SYNC`**<br>异步窗口与重登同步猎手 | ① `AsyncUtils.await` / `LockUtil` 挂起恢复后是否复用挂起前过期 `Player`/模块快照覆写；<br>② 查询懒重置（Lazy-Reset）与写入口防卫性周期自愈是否统一时钟口径（`00:00` vs `05:00`）并闭合落库；<br>③ 写接口返回的增量 `Response`/`*Push` 与登录全量 `buildPlayerAllInfo` 字段、口径、单位是否严格等价。 | 每个异步/同步点的：① 周期自愈或挂起后重读校验行号；② 持久化或 `DAO` 写入行号；③ `buildPlayerAllInfo` 与增量推送/回包构造行号。 |

> 常见本服 17 项缺陷具体类映射速查见 [defect-checkpoints.md](../../context/defect-checkpoints.md)。

---

## 二、 异构模型背靠背交叉与反证式四步闭环

### Step 1：只读盲审派发（异构模型优先）
- 三路猎手均为**纯只读审核角色**（严禁修改业务源码，不抢占父会话 SOP 写锁）；
- 优先为猎手分配与编码实现不同的底层模型家族，并在证据卡显式记录 `implementerModel` 与 `auditorModel`（便于脚本 `-RequireCrossModel` 核验模型异构）；
- 每路猎手参照模板 [audit-evidence-card.template.json](../../templates/audit-evidence-card.template.json) 独立输出证据卡至：
  - `.ai-specs/features/<Feature>/findings/audit-evidence-card-numerical-asset.json`
  - `.ai-specs/features/<Feature>/findings/audit-evidence-card-cross-table-legacy.json`
  - `.ai-specs/features/<Feature>/findings/audit-evidence-card-async-view-sync.json`

### Step 2：行号与符号真实性硬校验（消灭敷衍 `PASS`）
收齐三张证据卡后，立即运行 [check-audit-evidence.ps1](../../scripts/check-audit-evidence.ps1) 做机器核验：

```powershell
pwsh -NoProfile -File ./.ai-workspace/scripts/check-audit-evidence.ps1 -Feature <FeatureName> -RequireAllThreeRoles
# 若已启用异构模型交叉，叠加 -RequireCrossModel
pwsh -NoProfile -File ./.ai-workspace/scripts/check-audit-evidence.ps1 -Feature <FeatureName> -RequireAllThreeRoles -RequireCrossModel
```

任一证据卡出现以下情况即刻判无效并打回对应猎手重审：
- `checks[]` 为空；
- `file` 越界或物理不存在；
- `line` 超出文件行数，或指向空行 / 纯注释行；
- `symbol` 在目标源码文件中不存在；
- 缺少三路正交角色之一或同模型违反 `-RequireCrossModel`。

### Step 3：`RED` 反证立项铁律（消灭幻觉误报改坏代码）
对于证据卡 `findings[]` 中标出的业务/并发逻辑缺陷（非纯代码风格/注释问题）：
1. 猎手初报阶段一律记为 `"proofStatus": "UNPROVEN_OBSERVATION"`；
2. 凡 `severity == "HIGH"` 的逻辑缺陷，**严禁直接修改 `src/main` 生产源码**；必须先交给测试或红队角色编写最小复现 JUnit 用例（或攻击向量 PoC）真实跑出 **`RED`（断言失败 / `ArchitectureInvariantError` / 未捕获异常）**；
3. 跑出真实 `RED` 后，将该条发现更新为 `"proofStatus": "CONFIRMED_RED"` 并填入具体 `reproTest` 类与方法名，经以下门禁核验通过后方可驱动蓝队精准修复：
   ```powershell
   pwsh -NoProfile -File ./.ai-workspace/scripts/check-audit-evidence.ps1 -Feature <FeatureName> -RequireAllThreeRoles -RequireConfirmedRedForFix
   ```
4. 若穷尽合法协议输入与边界组合仍无法构造任何失败复现，该条目保留为 `UNPROVEN_OBSERVATION` 留档备查，**严禁仅凭静态脑补盲改生产代码**。

### Step 4：修复回归与多轮收官闭环
- 蓝队针对所有 `CONFIRMED_RED` 条目完成外科手术式修复，确认原先的 `RED` 复现用例全部转 `GREEN` 并纳入永久回归集；
- 重新运行受影响的编译与质量门禁（如 `arch-guard`、`mutation-gate`、`stateful-pbt`、`dst-gate` 及前置 [spec-grill](../spec-grill/SKILL.md) / [feature-acceptance-gate](../feature-acceptance-gate/SKILL.md) 必过批次）；
- 在多轮收官总闭环模式下，基于修复后的新提交启动下一轮三路只读盲审，直至新增 `CONFIRMED_RED` 数量连续归零后收口交付。
