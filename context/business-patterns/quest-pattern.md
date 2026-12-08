<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/net/game/module/quest/QuestModule.java,game/src/main/java/cn/game/games/net/game/helper/QuestHelper.java,game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java -->
# 任务系统实战配方 (Quest Playbook)

> **定位**：面向 AI 新增任务类型、接入活动任务或扩展条件联动时的本服代码级实操指南。接入前先同步阅读 [条件系统模式与架构指南](condition-system.md)。

---

## 1. 本服任务体系结构与状态机

- **核心类分布**（注意包路径差异，勿按包名猜空）：
  - 存储与调度：`QuestModule`（[QuestModule.java](../../../game/src/main/java/cn/game/games/net/game/module/quest/QuestModule.java)），内部维护二层 Map：`Map<Integer, Map<Integer, Quest>> quests`（**key1 = `QuestTypeEnum.ID`，key2 = `QuestConfig.ID`**）；
  - 状态机常量与辅助：`QuestHelper`（**位于 [QuestHelper.java](../../../game/src/main/java/cn/game/games/net/game/helper/QuestHelper.java)**，不在 `module/quest/` 下）；
  - 静态配置：`QuestConfig` / `QuestManager`（来自 `Quest.xlsx`）；
  - 条件判定：`Condition` / `ConditionFactory` / `ConditionContainer` / `quest/require/*`。

### `QuestHelper` 真实状态机常量
| 常量 | 值 | 语义 | 常用判定入口 |
|---|---|---|---|
| `DISABLED` | `-1` | 失效 | — |
| `INIT` | `0` | 初始不可看、不可接 | `QuestHelper.isStart(quest)` |
| `SHOW` | `1` | 可见但未接取 | — |
| `CAN_ACCEPT` | `2` | 可接取 | — |
| `ACCEPTED` | `3` | 进行中（监听条件推进） | `QuestHelper.isActive(quest)` / `watch(quest)` |
| `CAN_GIVEWARD` | `4` | 条件达成、可领奖（红点亮） | `QuestHelper.canReceive(quest)` / `isFinished(quest)` |
| `REWARDED` | `5` | 已领奖 | `QuestHelper.isFinished(quest)` |

> **关键原则**：不能把“已完成（`CAN_GIVEWARD`）”“已领取（`REWARDED`）”“应显示”“自动开下一段”混成同一个布尔值。是否领完删除由 `QuestConfig.IsDeleteOnFinish` 控制，后继任务由 `QuestConfig.OpenQuests` 控制。

---

## 2. 场景选型：该复用 `QuestModule` 还是独立 `ConditionContainer`？

| 业务需求 | 推荐方案 | 原因与落点 |
|---|---|---|
| 日常 / 周常 / 主线 / 成就 / 活动任务（配在 `Quest.xlsx`） | **直接复用 `QuestModule`** | 统一享有 `open`/`receive`/`finish`/`hasRed`、客户端推送 `QuestPush_20200008` 与后继开启链 |
| 活动内嵌的一组任务（如累充、七日目标） | **活动托管 `QuestModule`** | 活动 `afterStart()` 中 `questModule.remove(taskId)` + `questModule.open(taskId, true)`，领奖调 `questModule.receive(taskId)` |
| 某玩法自带非 `Quest.xlsx` 的纯条件进度条/多条件门槛 | **直接用 `ConditionContainer`** | 复用 `@ConditionType` 多态条件体系，不污染 `QuestModule.quests` |
| 需要“积分达标领阶段宝箱”（如日常活跃度） | **`QuestModule` + `PointRewardModule`** | 任务奖励产出积分资源，宝箱领取统一复用 `PointRewardModule.addReward(...)` |

---

## 3. 新增任务 / 接入活动任务端到端 Checklist

1. **确认配置表与枚举**：
   - 在 `Quest.xlsx` 核对/新增行：`ID`、`Type`（对应 `QuestTypeEnum`）、`Group`（不同类型任务分组互斥）、`Condition`（对应 `Condition.xlsx` ID）、`Reward`（掉落/奖励 ID）、`OpenQuests`、`IsDeleteOnFinish`；
   - 如为新任务大类，在 `QuestTypeEnum` 新增枚举并导表同步。
2. **补齐条件与事件生产点（最常见漏项！）**：
   - 核对目标 `ConditionConfig.type` 对应的 `ConditionTypeEnum` 是否已有 `@ConditionType` 实现类（`quest/require/`）；
   - 核对对应 `EventTypeEnum` 是否在真实业务成功点调用了 `player.fireAndHandleEvent(...)`；
   - 若为 **`countType == 2`（累计计数）**，必须同步检查 [CountingModule.java](../../../game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java) 是否已消费该事件并调用 `addCount(...)`！
3. **接入开放与刷新生命周期**：
   - 常规周期任务：确认 `QuestModule.handleEvent(...)`（监听 `PLAYER_CREATE`/`NewDay`/`NewWeek`/`FuncOpen`）是否通过 `refreshQuest(QuestTypeEnum.XXX, notify)` 刷新；
   - 活动专属任务：在活动 `afterStart()` / 换期钩子中先 `questModule.remove(taskId)` 再 `questModule.open(taskId, true)`，活动 `afterDestroy()` 时按规则清理。
4. **确认晚开启补判语义**：
   - `countType = 1`（实时状态）或 `2`（历史累计）：开启任务时由 `Condition.getValue(player, config)` 立即补判已有进度；
   - `countType = 0`（接取后计数）：严禁用历史累计值冒充接取后计数，必须从 0 开始监听。
5. **领奖、红点与冷重载验证**：
   - 走 `questModule.receive(id)`（内部调 `finish(id, index)`：置 `REWARDED` → 按 `IsDeleteOnFinish` 删除或 `close()` → 开放 `OpenQuests` → 发 `EventTypeEnum.QuestReward` → 调 `PlayerHelper.addReward(player, questConfig.Reward, OpType.Quest)`）；
   - 验证冷重载后 `QuestModule.initFromDbAfter()` 调用 `quest.initCondition()` 能正确重新注册条件监听。

---

## 4. `QuestModule` 高频 API 速查

```java
QuestModule questModule = player.getQuestModule();

// 1. 开启 / 移除任务（notify=true 时自动推送 QuestGroupPush 与 QuestPush）
Quest quest = questModule.open(questId, true);
questModule.remove(questId);

// 2. 查询单个任务或某大类全部任务
Quest q = questModule.get(questId);
Map<Integer, Quest> group = questModule.getGroup(QuestTypeEnum.Daily);

// 3. 周期刷新某大类任务（符合 checkOpen 则开启/清零，否则移除）
questModule.refreshQuest(QuestTypeEnum.Daily, true);

// 4. 校验与领奖（单个 / 批量）
if (QuestHelper.canReceive(q)) {
    List<RewardInfo> rewards = questModule.receive(questId);
}
List<RewardInfo> batchRewards = questModule.receive(questIdList);

// 5. 红点判定（遍历是否存在 CAN_GIVEWARD 任务）
boolean hasRed = questModule.hasRed();
```

---

## 5. 隐性雷区与废弃避雷

### 高频雷区
| 错误 | 后果 | 正确落点 |
|---|---|---|
| 仅在打开任务页时手动扫描最新进度 | 玩家不打开页面就永远无法触发红点或后继任务 | 依赖事件实时驱动，晚开启时按 `countType=1/2` 自动补判 |
| `QuestConfig.Type == 0` 调 `open(...)` | 直接抛 `IllegalArgumentException` | 先核对 `Quest.xlsx` 的 `Type` 字段非 0 且匹配 `QuestTypeEnum` |
| 重复调用 `open(id, ...)` 未先 `remove` | `QuestModule.open` 打 warn 日志并返回 `null`（容易引发下游 NPE） | 换期重开任务前先 `remove(id)`，或判空返回 |
| `receive(id)` 返回 `null` 未判空直接 `addAllRewards` | NPE 或客户端误以为领奖成功 | 先校验 `QuestHelper.canReceive(quest)` 或对返回值判空并 `player.fail(...)` |
| 收到重复事件二次发奖 | 事件与领奖耦合导致刷资源 | 条件只推进状态到 `CAN_GIVEWARD`，发奖严格收敛在 `receive()` 幂等入口 |

### ✅ 标杆源码 / ❌ 废弃避雷
- ✅ **常规任务与领奖主链**：[QuestModule.java](../../../game/src/main/java/cn/game/games/net/game/module/quest/QuestModule.java)、[QuestHandler.java](../../../game/src/main/java/cn/game/games/net/game/module/quest/QuestHandler.java)、[QuestHelper.java](../../../game/src/main/java/cn/game/games/net/game/helper/QuestHelper.java)
- ✅ **活动托管任务样板**：[ActivityLeiChong.java](../../../game/src/main/java/cn/game/games/net/game/module/activity/impl/player/ActivityLeiChong.java)
- ❌ **禁止使用的历史废弃成员**：`QuestModule.cumulativeCountMap`、`QuestModule.cumulativeCountExtMap`、`QuestModule.update(Quest)`（均标 `@Deprecated`，累计计数已迁移至 [CountingModule.java](../../../game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java)）。
