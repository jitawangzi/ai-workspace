<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/core/event/EventTypeEnum.java,game/src/main/java/cn/game/games/net/game/module/player/CountingModule.java -->
# 事件系统实战配方与参数契约 (Event System Playbook)

## 1. 适用边界与入口

事件用于**一个成功动作引发多个系统联动**（登录、升级、充值、通关、跨天）。单一消费者、需要立即返回结果或强顺序的局部步骤优先直接调用 Module/Helper，不为解耦形式拆出隐蔽调用链。

- **玩家事件入口**：`player.fireAndHandleEvent(EventTypeEnum, Object...)`（`PlayerEventBus` + `PlayerEvent`，在当前玩家虚拟线程内**同步分发**，消费者异常/耗时直接影响上游）；
- **服务器事件入口**：`ServerEventBus`（全局/系统级事件，不天然处于玩家邮箱，跨服 `CrossActivityBase` 严禁直接注册）；
- **消费优先级**：默认普通优先级；需要抢先更新统计再给下游任务读取时覆写 `processOrder()` 返回 `EVENT_PROCESS_ORDER_HIGH`（见 `CountingModule`）。

---

## 2. 高频 `EventTypeEnum` 参数契约速查表

> 来源：[EventTypeEnum.java](../../../game/src/main/java/cn/game/games/core/event/EventTypeEnum.java) 与核心生产/消费点核对；新增或改参前务必复核实际生产点。

| 事件枚举 | 触发时机 | 参数下标与类型契约 | 关键注意 |
|---|---|---|---|
| `PLAYER_INIT` / `PLAYER_CREATE` | 首次创角（`INIT` 先于 `CREATE`） | 无 | 仅触发一次，勿在此放每次登录逻辑 |
| `LoginStart` / `LoginFinish` | 内存新加载玩家登录 | 无 | 常规登录初始化放 `LoginFinish` 或 `onLogin()` |
| `Relogin` / `Reconnect` | 内存仍有玩家时的重登 / 断线重连 | 无 | 不等同于从 DB 冷加载 |
| `LoginSuccess` | `LoginFinish` 或 `Relogin` 任一发生 | 无 | **严禁与 `LoginFinish`/`Relogin` 同时监听**，否则重复执行 |
| `NewDay` / `NewDay5` | 00:00 自然日跨天 / 05:00 业务日跨天 | 无 | 严禁混用两套跨天口径 |
| `NewWeek` / `NewMonth` | 跨周 / 跨月 | 无 | `CountingModule` 自动重置周/月桶 |
| `Charge` | 充值成功 | `0: int` 充值金额（RMB） | 先由 `CountingModule` 累加，再推累充活动/任务 |
| `FuncOpen` | 功能解锁 | `0: InitialUI` 功能枚举 | `FuncModule.setFuncOpen` 派发 |
| `LevelUp` | 任意经验对应等级提升 | `0: int` 经验资产 ID（如 `Asset.playerExp.ID`），`1: int` 新等级（`CurrencyModule` 另传 `2: int curExp`，但 `GinsengTreeModule` 不传） | **必须校验参数 0 区分玩家等级、VIP 等级等；勿假设参数 2 恒存在** |
| `GetItem` / `CostItem` | 获得 / 消耗可堆叠资源或道具 | `0: int` `configId`，`1: int` 数量 | 注意 `CostItem` 与 `CostUidItem` 区分 |
| `CostUidItem` | 消耗带 `uid` 实体物品 | `0: long` `uid`，`1: int` `configId` | 用于不可堆叠物品 |
| `BattleEnd` | 战斗结算完成 | `0: int` 战役 ID，`1: int` 关卡 ID，`2: boolean` 胜负，`3: int` 杀怪数，`4: int` 杀 Boss 数 | 参数多，消费前核对下标 |
| `ChapterWin` / `ChapterFirstWin` | 章节胜利 / 首次通关主线 | `ChapterWin`: `0: int attackingId`，`1: int attackingSubId`；`ChapterFirstWin`: `0: int battleId`（**仅 1 个参数**） | 以真实生产点（`BattleHandler` / `MainBattle`）为准，`EventTypeEnum` 原注释已过期；`HCChapterWin` / `HCChapterFirstWin` 对应合成主线 |
| `BuyItems` | 商店购买成功 | `0: int` 商店 ID，`1: int` 商品 ID，`2: int` 数量 | 失败/余额不足时不派发 |
| `Hero` / `HeroBreak` / `HeroLevelUp` | 获得英雄 / 突破 / 升级 | `Hero`: `0: int` `heroId`；`HeroBreak`: `0: int` 星级，`1: int` 品质；`HeroLevelUp`: `0: Hero` 对象 | 注意 `HeroLevelUp` 传对象而非 ID |
| `EquipWear` / `EquipPartStrength` / `GemWear` | 装备穿戴 / 部位强化 / 宝石穿戴 | `EquipWear`/`GemWear`: `0: int` `configId`；`EquipPartStrength`: `0: int` `pos`，`1: int` `level` | — |
| `Patrol` | 巡逻/挂机领奖 | `0: boolean` 是否快速巡逻 | — |
| `QuestReward` | 任务领奖完成 | `0: int` `questId` | `QuestModule.finish` 派发 |
| `GuildJoin` / `GuildDonate` | 加入公会 / 公会捐献 | `GuildJoin`: `0: long guildId`，`1: boolean isFirstJoin`（**仅 2 个参数，无公会名**）；`GuildDonate`: `0: int` 捐献 ID | `GuildJoin` 真实生产点在 `GuildModule`，`EventTypeEnum` 原注释（含公会名）已过期，切勿按注释取下标 2 |

---

## 3. 新事件接入 Checklist

1. 先核对第 2 节与 `EventTypeEnum` 是否已有可复用事件；确需新增时在 `EventTypeEnum` **写清参数数量、顺序、类型与单位注释**。
2. 仅在真实业务**成功点**投递（`player.fireAndHandleEvent(...)`），严禁在校验前或失败分支派发成功事件。
3. 消费者在 `BasePlayerModule` 覆写 `getEventTypes()` / `handleEvent(PlayerEvent)`；活动在 `PlayerActivityBase` 覆写并依赖 `registerEvent()` / `unregisterEvent()` 生命周期，**禁止在 `onLogin()` 手动重复注册**。
4. 外部异步回调（HTTP/RPC/定时）须先经 `ServerContext.getInstance().getProcessor().process(playerId, ...)` 回投玩家邮箱后再发事件。
5. 高频事件消费者先做低成本过滤（事件类型、资产 ID、活动窗口/资格），再访问复杂逻辑或存储。

---

## 4. 常见反例与回归

| 反例 | 修正 | 回归要求 |
|---|---|---|
| 请求刚进入就发“已领奖/已购买”事件 | 扣费与状态推进成功后再派发 | 失败不增长进度，重试不重复增长 |
| 监听 `LevelUp` 未检查 `event.getIntParameter(0)` | 显式校验 `Asset.playerExp.ID` 或目标经验 ID | VIP 升级不会误触发玩家等级任务 |
| 同时监听 `LoginFinish` 与 `LoginSuccess` | 二选一，优先只监听 `LoginFinish` 或覆写 `onLogin()` | 重登不重复触发初始化/发奖 |
| 测试只手工改条件值跳过事件生产点 | 从真实业务入口触发事件验证全链 | 覆盖 业务动作 → 事件 → 条件/计数 → 展示/红点 |
