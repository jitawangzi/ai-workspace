---
name: spec-grill
description: 审批前 AI 设计漏洞反诘消歧官（Pre-Approval Spec Grill）。在请求人工签字锁定 01_server_rules.md / 06_design_contract.md 之前，自动对照《游戏服 10 大高频漏定边界清单》做只读筛查，只把真正漏定或二义的 3~5 个边界浓缩为带推荐默认项的单选题供人工 1 分钟拍板，拍板后自动回填 STM-*/INV-*/PFS-*（含客户端同步契约列）与可选靶点元数据并通过 check-design-contract.ps1 硬校验。
---

# Spec-Grill Skill（审批前设计漏洞反诘消歧官）

> **真源与工程边界约定**：
> - 本 Skill 为本项目第 3 层自建 Skill，**唯一真源位于 `.ai-workspace/skills/spec-grill/SKILL.md`**（随 `ai-workspace.git` 独立版本控制，经 `ai-sop.ps1 Update` 投影至客户端目录；严禁手改 `.ai-sop/`、`.ai-stack/` 或投影目录）。
> - **核心定位**：把人工唯一参与的 `01_server_rules.md` / `06_design_contract.md` 审批环节打造成零歧义漏斗（对应 [03_代码质量保障体系专题文档.md](../../../doc/03_代码质量保障体系专题文档.md) 第七章「增强一」与 [03_第七章双轨并行与SPI握手约定.md](../../../doc/03_第七章双轨并行与SPI握手约定.md)）。**不在源码实现之后亡羊补牢，而在契约签字锁定之前消灭模糊需求**，防止下游实现 AI、审计猎手、红队攻击官与净室测试 AI 各自脑补口径。

---

## 一、 触发时机与前置原则

1. **触发时机**：
   - 在 T3/T4 流程起草完 `01_server_rules.md` 与 `06_design_contract.md` 草案之后、提交人工审批（`ApproveDesign`）之前自动激活；
   - 复杂 T2 需求动刀前若边界不清，也可手动调用本 Skill 做 1 分钟快速消歧。
2. **三项执行铁律**：
   - **先只读排查，不拿已知项打扰人工**：必须先通读 `01_server_rules.md`、`06_design_contract.md`、关联 `.proto`（含全部字段与消息注释）与相关配置表/既有同类模块规则；凡文档或协议已明确定义的边界直接标记为 `CLEAR`，**严禁把已写清的条款再拿去问用户**。
   - **高杠杆收敛（每次最多 3～5 题）**：仅把真正未定义、前后矛盾或高风险二义的漏点合并提炼为 **3～5 道单选题**（复杂场景如超 5 项按资产/持久化/同步风险排序取 Top 5，次要项给出显式默认策略由人工一键确认）；每道题必须给出 `(Recommended)` 工程推荐选项，让人工 1 分钟内拍板。
   - **回填即验证，零占位符残留**：人工拍板后，直接将裁决结果写入 `06_design_contract.md` 的 `STM-*` / `INV-*` / `PFS-*`（含 **`客户端同步契约`** 列）及对应靶点注释块，并运行 [check-design-contract.ps1](../../scripts/check-design-contract.ps1) 验证绿灯，再呈请人工最终锁定契约哈希。

---

## 二、 游戏服 10 大高频漏定边界核查清单（`GRILL-01` ～ `GRILL-10`）

每次反诘必须逐条静默过筛下表 10 项，并按映射目标精准回填契约：

| 清单编号 | 高频漏定边界维度 | 必查核心问题（是否已明确） | 拍板后回填目标 |
|---|---|---|---|
| **`GRILL-01`** | **上限与满包溢出策略** | 资源、货币、积分或背包槽位达到上限时：是前置报错阻断（哪条 `ErrorMsgEnum`）、静默截断丢弃，还是超出部分自动转邮件？ | `STM-*` + `INV-*` |
| **`GRILL-02`** | **跨周期临界毫秒与过期未领** | `23:59:59.999` → `00:00:00`（自然日）或 `05:00:00`（业务日）瞬间在途请求按发起还是完成归属？未领奖励过期是清空还是邮件补发？是否已区分自然日 `NewDay` 与 5 点业务日 `NewDay5`？ | `STM-*` + `PFS-*`（跨天口径列） |
| **`GRILL-03`** | **父子配置 ID 跨表归属校验** | 协议包含父子关联配置 ID（如 `shopId + itemId`、`activityId + taskId`、`poolId + rewardId`）时，是否已明确 `child.parentId == parentId` 强归属校验及非法错误码？ | `STM-*`（防 `EXP-03` 越权） |
| **`GRILL-04`** | **批量操作原子性与重复 ID** | 批量购买/分解/合成/领奖是全成全败还是允许部分成功？请求数组含重复 ID（`[idA, idA]`）时是直接报错拦截还是聚合去重后统一校验扣费？若协议使用特殊哨兵值（如 `""`/`0`/`-1` 表示一键全部或默认项），是否已在契约与 `.proto` 字段注释中显式写明？ | `STM-*` + `INV-*`（防 `EXP-02` 复制与下游误判）+ `.proto` 注释 |
| **`GRILL-05`** | **客户端数据同步分工** | 新增或变更的状态字段：哪些走 `PlayerLoginResponse`（`PlayerAllInfo`）登录全量下发、哪些走按需查询 `Response`、哪些走主动 `*Push` 增量推送？若存在非标准同步约定（如客户端本地读配表自算不推 `*Push`），是否已在契约与 `.proto` 注释中显式注明？是否保证「初始全量 ⊕ 增量折叠 ≡ 重登全量」？ | `PFS-*`（**客户端同步契约列**）+ `INV-*` + `.proto` 注释 + `pbt-target.requireClientViewOracle` |
| **`GRILL-06`** | **扣费与外部异步超时未知窗口** | 涉及跨服 RPC、分布式锁或独立表写库时，扣费后发生超时/结果未知（`COMMITTED_BUT_TIMEOUT`）：是挂起冻结待对账、幂等重放还是回滚补偿？ | `PFS-*`（超时/崩溃窗口列）+ `DR-*` + `dst-target`/`quint-spec` |
| **`GRILL-07`** | **关闭/下架/热更配置安全降级** | 功能开关关闭、活动结束或策划热更下架某配置行后，已持有旧状态/旧道具的玩家发包时如何安全降级（不抛 NPE、不卡死红点或登录）？ | `STM-*` + `DR-*` |
| **`GRILL-08`** | **灰度混跑与历史旧存档兼容** | 老玩家历史 CBOR 快照或旧表数据反序列化新增字段时的合法默认值是什么？灰度期间旧节点读新数据回写是否存在字段覆盖风险？ | `PFS-*` + `DR-*` |
| **`GRILL-09`** | **并发连点与重复请求幂等口径** | 同一高价值请求短时间并发或重复重发（如领奖、购买、升级）：第二次请求是返回幂等成功原结果，还是返回明确业务错误码且零重复扣费/发奖？ | `STM-*` + `INV-*`（防 `EXP-05`） |
| **`GRILL-10`** | **联动事件与派生副作用** | 该操作成功后是否需要触发 `EventTypeEnum.*` 推进任务、成就、排行榜、累计统计或红点刷新？哪些派生奖励走独立事件通道不混入主 `Response`？ | `STM-*` + 架构复用表 |

---

## 三、 四步标准执行流程

### Step 1：静默过筛与盘点（只读）
读取功能目录的 `01_server_rules.md`、`06_design_contract.md`（若尚未建稿则先参照 [design-contract-starter.md](../../templates/design-contract-starter.md) 起草）及关联协议（含 `.proto` 注释）/配表，逐条给出 `GRILL-01`～`GRILL-10` 判定：
- `CLEAR`：需求、设计稿或 `.proto` 注释已清晰写明，无需询问；
- `NOT_APPLICABLE`：本功能确实不涉及该维度（例如纯单服单玩家非异步功能不涉及跨服 RPC 超时，须写明理由）；
- `AMBIGUOUS`：存在漏定、冲突或默认假设，进入 Step 2 反诘。

### Step 2：浓缩 3～5 道高杠杆选择题请人工拍板
- 若所有 10 项均为 `CLEAR` / `NOT_APPLICABLE`，直接输出 10 项核查摘要并进入 Step 3；
- 若存在 `AMBIGUOUS` 项，将最关键的 **3～5 个问题** 合并为一次结构化提问（优先使用多选/单选交互工具或编号选项清单），每题包含：
  1. 对应编号与场景描述（一句话说清不定义会引发什么 Bug）；
  2. 2～3 个明确候选口径，**首项标注 `(Recommended)`**；
  3. 其余次要项列出“默认推荐口径（如无异议将一并写入）”。

### Step 3：回填三表契约、协议注释要求与元数据靶点
根据人工拍板结果更新 `06_design_contract.md`：
1. 将边界分支写入 **表 1（`STM-*`）** 与 **表 2（`INV-*`）**；
2. 补齐 **表 3（`PFS-*`）** 的 **`客户端同步契约`** 列（必须明确包含 `PlayerAllInfo` / `全量` / `Response` / `Push` / `无前端视图` 之一，禁止空白或 `待定`）；
3. **契约紧贴协议（防下游误判）**：凡拍板结果包含**协议特殊哨兵值**（如 `""` / `0` / `-1` 表示全部/默认/取消）或**非标准客户端同步分工**（如客户端读表自算不推 `*Push`），必须在 `06_design_contract.md` 的协议变更清单中写明并要求实现阶段同步写入对应 `.proto` 字段注释，让后续审计、红队与 PBT 始终有据可查；
4. 按玩法特征配置头部单行 JSON 靶点注释块：
   - 常规业务模块：`<!-- acceptance-target: {...} -->`、`<!-- mutation-target: {...} -->`；
   - 状态机/周期密集玩法：补充 `<!-- pbt-target: {...} -->`（有前端状态同步时设 `"requireClientViewOracle":true`）；
   - 含数值/批量/父子配置 ID 写协议玩法：补充 `<!-- exploit-target: {...} -->`；
   - 跨服/异步锁/存储一致性玩法：补充 `<!-- dst-target: {...} -->` 与可选 `<!-- quint-spec: {...} -->`；
5. 在 `06_design_contract.md` 头部写入反诘留痕单行 JSON 注释块：
   ```markdown
   <!-- spec-grill: {"checkedItems":10,"resolvedQuestions":3,"status":"PASSED"} -->
   ```

### Step 4：执行静态契约硬校验
回填后必须立即运行静态契约校验器，确认零占位符、三表完备、`客户端同步契约` 列合规且所有元数据块合法：

```powershell
pwsh -NoProfile -File ./.ai-workspace/scripts/check-design-contract.ps1 -ContractPath .ai-specs/features/<FeatureName>/06_design_contract.md -StrictStructuredTables -RequireClientSyncContract
```

校验返回 `DESIGN_CONTRACT_CHECK_PASS` 后，方可呈交人工执行最终设计批准，随后衔接 [clean-room-test-generator](../clean-room-test-generator/SKILL.md)、[stateful-pbt-tester](../stateful-pbt-tester/SKILL.md) 与 [feature-acceptance-gate](../feature-acceptance-gate/SKILL.md) 进入自动化实现与验证闭环。
