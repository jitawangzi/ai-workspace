<!-- context-meta owner:jitawangzi reviewedAt:2026-12-25 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/net/game/helper/MailHelper.java,game/src/main/java/cn/game/games/net/game/module/rank/RankService.java,game/src/main/java/cn/game/games/net/game/module/player/VarModule.java,game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java,game/src/main/java/cn/game/games/net/game/module/player/pointreward/PointRewardModule.java,game/src/main/java/cn/game/games/net/game/module/func/FuncModule.java,game/src/main/java/cn/game/games/net/game/module/develop/AttrModule.java -->
# 高频公共服务速查配方 (Common Services Playbook)

> **定位**：汇总业务开发最常跨模块复用的 7 个基础服务（邮件、排行榜、通用变量、累计统计、积分宝箱、功能开启、属性与词条），避免 AI 反复搜代码或重复造轮子。

---

## 1. 邮件发送（`MailHelper`）

- **唯一入口**：[MailHelper.java](../../../game/src/main/java/cn/game/games/net/game/helper/MailHelper.java)（底层经 `ServerHelper.getPlayerNodeProxy(receiverId)` 以无实体阻塞模式 `rpcObjectId=0` 路由至目标玩家所在 `GameServer`，目标节点对在线玩家通过 `PlayerWriteGuard.runOrSubmitAsync` 异步入箱、离线玩家直接按 `receiverId` 投递 `DAO.insert(mail)` 有序写通道，既支持在线/离线统一投递，又打破 `Player A <-> Player B` 跨玩家同步邮箱互锁）。
- **高频调用**：
  ```java
  // 纯配置模板邮件（标题/正文/附件均读 Mail.xlsx），同步返回是否成功受理投递
  boolean ok1 = MailHelper.sendMail(playerId, mailId, true);

  // 配置模板 + 正文占位符参数
  boolean ok2 = MailHelper.sendMail(playerId, mailId, true, arg1, arg2);

  // 配置模板 + 动态附件列表（List<Goods>）
  boolean ok3 = MailHelper.sendMail(playerId, mailId, goodsList, true);
  ```
- **隐性约束**：
  - `mailId == 0` 直接返回 `false`；
  - `MailHelper.sendMail(...)` 同步返回 `boolean` 表示目标节点已受理投递（失败自动记 `error` 日志），实际独立表写入进入接收方 `receiverId` 的 `DAO` 有序异步写队列（下线/迁出/停服由 `DAO.flushAsync(receiverId)` / `DAO.flushAll(...)` 兜底排空）；跨服 `CrossActivityBase` 结算批量发奖仍应保持幂等防重与补偿态设计（参考 [CrossMineMailSender.java](../../../game/src/main/java/cn/game/games/net/cross/activity/impl/CrossMineMailSender.java)）。

---

## 2. 排行榜上报与查询（`RankService` / `RankHelper`）

- **唯一入口**：`RankService.getInstance()`（[RankService.java](../../../game/src/main/java/cn/game/games/net/game/module/rank/RankService.java)）与展示组装门面 `RankHelper`（[RankHelper.java](../../../game/src/main/java/cn/game/games/net/game/module/rank/RankHelper.java)），Redis Key 统一走 `CacheType.SET_RANK.key("{" + serverId + "}", type.name())`。
- **高频调用（虚拟线程业务优先走同步 API）**：
  ```java
  // 覆盖设置主分数（自动附带“达成越早排名越靠前”的时间小数权重）
  RankService.getInstance().setScore(serverId, RankType.XXX, playerId, score);

  // 增量加减分数（正数加、负数减）
  RankService.getInstance().updateScore(serverId, RankType.XXX, playerId, delta);

  // 同步分页查询与玩家榜单展示组装
  RankInfo rankInfo = RankHelper.getRankInfo(player, RankType.XXX, page, pageSize);
  List<PlayerRankInfo> topPlayers = RankHelper.getRankPagePlayerInfos(serverId, RankType.XXX, 1, 3);
  ```
- **隐性约束与雷区**：
  - **安全分数上限 `20,000,000`**：合成 `double` 分数公式为 `primaryScore + timeDelta * 5.0E-9`，主分数超过 2000 万会触发 warn 且因 IEEE 754 `double` 精度限制丢失同分时间排序；
  - `setScoreAsync` 返回 JDK `CompletionStage`，若需在虚拟线程内等待须先 `AsyncUtils.toVertxFuture(...)` 再 `AsyncUtils.await(...)`；
  - `RankService` 已内置沙盒玩家静默（`PlayerSaveCoordinator.isSandboxPlayerId` / `SandboxExecutionGuard`），验收测试不会污染真实榜单。

---

## 3. 通用变量 vs 累计统计 vs 积分宝箱（三选一决策表）

| 需求场景 | 使用模块 | Key / 枚举 | 生命周期与核心 API |
|---|---|---|---|
| **零散 `int` / `boolean` 标记或简单次数**（改名次数、引导标记、开关） | `player.getVarModule()`（[VarModule.java](../../../game/src/main/java/cn/game/games/net/game/module/player/VarModule.java)） | 统一登记在 `VarConstant` 枚举 | 永久聚合快照，不自动跨天重置：`setVar(k, v)`、`getVar(k)`、`getBoolVar(k)`、`addVar(k, delta)`、`clearVar(k)` |
| **带固定周期的多维度行为累计**（配合 `ConditionTypeEnum` `countType=2`） | `player.getCountingModule()`（[CountingModule.java](../../../game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java)） | `ConditionTypeEnum` + 可选 `extParam` | 内置 4 个重置桶：`0` 永久、`1` 每日（`NewDay`）、`2` 每周（`NewWeek`）、`3` 每月（`NewMonth`）；`addCount(type, count, ext...)`、`getCount(conditionId)`、`getCumulativeCount(type)` |
| **积分达标领阶段宝箱**（日常/周常活跃度、七日积分、玩法阶段奖） | `player.getPointRewardModule()`（[PointRewardModule.java](../../../game/src/main/java/cn/game/games/net/game/module/player/pointreward/PointRewardModule.java)） | `PointRewardType` + `subType`（配置 ID 或 `0`） | `addReward(type, subType, index...)`（`index = -1` 一键领全部可领档位）、`getActiveRewardList(type, subType)`、`clearActiveRewardList(type, subType)` |

- **避坑提醒**：
  - `CountingModule` 具有高事件优先级（`EVENT_PROCESS_ORDER_HIGH`），且会在类加载期强校验所有 `countType == 2` 的 `ConditionTypeEnum` 都存在 `@ConditionType` 实现类；
  - `PointRewardModule` 新增玩法档位时，须同步在 `PointRewardType` 与 `PointRewardData.valueOf(...)` 中登记配置解析规则。

---

## 4. 功能开启判断与监听（`FuncModule`）

- **入口**：[FuncModule.java](../../../game/src/main/java/cn/game/games/net/game/module/func/FuncModule.java)，对应枚举 `InitialUI`。
- **两种校验方式**：
  1. **Handler 入口自动拦截**（推荐）：在 `GameBaseHandler` 子类覆写 `getInitialUI()` 返回对应 `InitialUI`（或通过 `.proto` 顶部 `//@Function Xxx` 生成）；
  2. **业务内部主动查询**：`player.getFuncModule().isFuncOpen(InitialUI.XXX)`。
- **隐性约束**：
  - `FuncModule.isFuncOpen(type)` 对 `funcOpenMap` 中**不存在的 key 默认返回 `true`**，新增受控功能必须正确配置在 `InitialUI` 表中；
  - 解锁触发源目前由 `LevelUp`（仅 `Asset.playerExp`）、`ChapterWin`（仅 `FuncOpen[0] == 9001` 主线关卡条件）与 `LoginSuccess` 补判新功能驱动；解锁时会派发 `EventTypeEnum.FuncOpen`（参数 0 为 `InitialUI`）。

---

## 5. 属性汇总与词条读取（`AttrModule`）

- **入口**：`player.getAttrModule()`（[AttrModule.java](../../../game/src/main/java/cn/game/games/net/game/module/develop/AttrModule.java)）。
- **核心特征**：
  - 类标注 `@JsonIgnoreType`，**运行时动态计算、不写入玩家存档快照**（登录 `LoginFinish` / 养成变动后重算）；
  - 全量重算外围属性：`player.getAttrModule().calcAllAttr()`（逐个调用 `playerAttrCalcMap` 中各养成模块注册的 `PlayerAttrCalc#reCalcAttr()`）；
  - 读取词条加成值：`player.getAttrModule().getEntryEffectValue(EntryEffectEnum.XXX)`（如 [ItemHandler.java](../../../game/src/main/java/cn/game/games/net/game/module/item/ItemHandler.java#L70) 读取 `EntryEffectEnum.ReleaseFree` 判断手操卡不消耗概率）。
- **新增养成属性接入**：在 `game/.../module/develop/attr/` 下按现有 `AttrCalcType` / `PlayerAttrCalc` 模式新增计算器，切勿直接往 `AttrModule` 堆硬编码字段。
