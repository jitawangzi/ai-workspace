<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/core/clazz/ClassManager.java,game/src/main/java/cn/game/games/net/game/module/activity/ActivityBase.java,game/src/main/java/cn/game/games/net/game/module/activity/PlayerActivityBase.java,game/src/main/java/cn/game/games/net/cross/activity/CrossActivityBase.java -->
# 活动系统实战配方 (Activity Playbook)

> **定位**：面向 AI 新增或维护活动功能的本服代码级接入指南。所有基类、注解与注册约束均按当前源码核实；精确字段与重载签名修改前请点读第 5 节标杆源码。

---

## 1. 活动类型选型决策表

新增活动前，先按**状态归属与执行节点**选定基类与存放包：

| 活动形态 | 继承基类 | 存放目录 | 运行节点与持久化 |
|---|---|---|---|
| **个人活动**（累充、签到、七日狂欢、战令等） | `PlayerActivityBase` | `game/.../module/activity/impl/player/` | `GameServer` 玩家邮箱；随 `ActivityModule`（`PlayerActivityManager`）进入 `PlayerData.modules` 聚合快照 |
| **单服全局活动**（本服排行/限时开关控制） | `GameActivityBase`（或 `MultiPlayerActivityBase`） | `game/.../module/activity/impl/global/` | `GameServer`；`GameActivityBase` 主要管开关，具体业务数据通常存 Redis |
| **跨服活动（双端配对）** | **玩家侧**：`PlayerActivityBase`<br>**跨服权威侧**：`CrossActivityBase` | 玩家侧：`game/.../module/activity/impl/player/`<br>跨服侧：`game/.../net/cross/activity/impl/` | 玩家侧管个人次数/展示镜像；跨服权威实体在 `CrossServer` 按 `activityUid` 单邮箱串行，经 `CrossActivityStore` 持久化并由 `RedisCrossActivityDirectory` 寻址 |

### 核心注册机制：`@ActivityType` + `ClassManager` 双桶扫描
- [ClassManager.java](../../../game/src/main/java/cn/game/games/core/clazz/ClassManager.java) 启动时扫描 `cn.game.games` 下**所有非抽象 `ActivityBase` 子类**（跳过 `CrossActivityBase` 本身）。
- **强制铁律**：每个具体活动子类**必须**标注 `@ActivityType(type = ActivityTypeEnum.YourType)`，缺少注解或同桶重复注册会在启动期直接抛 `IllegalArgumentException`。
- **双桶规则**：继承 `PlayerActivityBase` 的类进入 `playerActivityClass` 桶，其余（`GameActivityBase` / `CrossActivityBase` 子类）进入 `serverActivityClass` 桶。因此**跨服活动的玩家侧代理类与跨服权威类必须共用同一个 `ActivityTypeEnum`**，分别落在双桶互不冲突。

---

## 2. 新增活动端到端接入 Checklist

### 2.1 新增个人活动（`PlayerActivityBase`）
1. **配表与枚举**：在 `Activity.xlsx` 登记活动配置（关注 `type`、`openType`、起止/销毁时间与 `resetType`），在 `ActivityTypeEnum` 确认/新增枚举项并导表同步。
2. **创建活动类**：放在 `game/.../module/activity/impl/player/`，继承 `PlayerActivityBase`，加 `@ActivityType(type = ActivityTypeEnum.XXX)` 与 `@JsonIgnoreProperties(ignoreUnknown = true)`，**必须保留公共无参构造**（CBOR/JSON 反序列化冷重载要求）。
3. **覆写核心钩子**：
   - `afterStart()`：首次开启或新周期初始化（若联动任务，先清旧任务再 `questModule.open(...)`）；
   - `init(int id, Object owner, boolean isNew)`：登录/冷重载恢复钩子（先 `super.init(...)`，再做防卫性周期自愈，切勿无条件清空存量进度）；
   - `newDay()`：跨天处理（写操作入口仍须做防卫性自愈，不能只依赖 `NewDay`）；
   - `afterEnd()` / `afterDestroy()`：区分结束（`CLOSE`，可保留领奖窗口）与销毁（`NONE`，清数据/注销监听）；
   - `getEventTypes()` / `handleEvent(PlayerEvent)`：按需订阅玩家事件（不订阅时返回空数组，避免无关事件转发）；
   - `buildActivityShowInfo()` / `receive(int id)` / `hasRed()`：展示、领奖与红点推导。
4. **接入协议**：在 `ActivityMsg.proto` 或独立协议文件新增协议并跑 `.\protocol.bat`；在 `ActivityHandler` 或专用 Handler 中处理协议边界，**不得只在首页查询协议里初始化活动**。
5. **保存与冷重载验证**：非持久运行态字段标 `transient` / `@JsonIgnore`；测试须覆盖首登、未查直写、边界时刻（`VIEW`/`START`/`CLOSE`/`NONE`）、离线跨期、重复领奖与冷重载。

### 2.2 新增跨服活动（`PlayerActivityBase` + `CrossActivityBase`）
在 2.1 基础上额外遵守：
1. **跨服侧实现**：在 `game/.../net/cross/activity/impl/` 继承 `CrossActivityBase`，加 `@ActivityType(type = ActivityTypeEnum.XXX)` 与 `@JsonIgnoreProperties(ignoreUnknown = true)`，定义请求/响应 DTO（放 `net/cross/activity/dto/`）。
2. **跨服邮箱与状态变更**：覆写 `onStart()` / `onEnd()` / `onDestroy()` / `onNewDay()` / `afterLoadFromDb()` / `join(...)` / `executePlayerAction(playerId, actionType, payloadJson)`；**每次修改持久化字段后必须调用 `markDirty()`**。
3. **玩家侧绑定与自愈**：
   - 玩家侧继承 `PlayerActivityBase`，跨服写操作前调用 `ensureCrossActivityBinding()`；
   - 覆写 `onCrossActivityBound(long)`、`onCrossPeriodChanged(long oldUid, long newUid)`、`onCrossActivityExpired(long)` 处理首次绑定、换期清理旧状态与到期收尾；
   - 跨服 RPC 经 `ServerHelper.getCrossActivityProxy(crossActivityUid)` 调用并 `AsyncUtils.await(...)`，遇路由异常捕获并调用 `handleCrossRouteFailure(e)` 自愈驱逐 L1 路由缓存。
4. **生命周期配置核对**：在 `Activity.xlsx` 正确配置 `isCross = 1`（对应 Java `ActivityConfig.isCross == true`，遵守 [config-rules.md](../config-rules.md) 布尔列写 `0`/`1` 规范）与作用域（`DefaultActivityScopeResolver`）。

---

## 3. 生命周期与隐性约束雷区

- **`ActivityModule.onLogin()` 真实顺序**：`checkAndOpenActivitys(player)` → `endTimeTask()` → `destroyTimeTask()`；`initFromDbAfter()` 先 `checkExpired()` 再剔除配置缺失或未注册 `@ActivityType` 的废弃活动实例并调用 `activityBase.init(id, player, false)`。
- **状态语义（`ActivityState`）**：`NONE` / `VIEW` / `START` / `CLOSE`。`CLOSE` 允许“仅查看或补领奖励”，**不能一刀切把 `CLOSE` 当作隐藏或禁止领奖**；结束时间（`endTime`）与销毁时间（`destroyTime`）含义不同。
- **跨服红点与列表禁同步 RPC**：玩家侧 `hasRed()` 与 `buildActivityInfo()` **严禁发起同步跨服 RPC**（防止登录/切页雪崩），必须优先读取 `ActivityStateManager` 实时周期状态与玩家本地镜像字段。
- **跨服侧严禁反向阻塞与直连 EventBus**：`CrossActivityBase` 的 `registerEvent()` / `unregisterEvent()` 刻意为空实现，外部事件由 `CrossActivityService` 统一投递到 `activityUid` 邮箱；**严禁在 `CrossActivityBase` 内部向 `GameServer` 发起同步阻塞 `AsyncUtils.await` 调用**（防双向 RPC 死锁），也不要在 `afterLoadFromDb()` 中越过邮箱触发主动结算。
- **结算先于覆盖**：新周期开启/换期前必须先完成旧周期结算或补偿（幂等），严禁先清空旧数据再读结算依据。

---

## 4. 常见反例与必测场景

| 反例 | 修正 | 必测断言 |
|---|---|---|
| 新建活动类忘了加 `@ActivityType` | 补注解并核对双桶唯一性 | `ClassManager.getInstance().init()` 启动无异常 |
| 仅在首页查询接口里初始化或重置次数 | 统一幂等重置函数（如 `ensureDailyReset()`），在 `init`、`newDay` 与写入口均调用 | 玩家未打开活动页直接发写协议仍正确重置 |
| 过期立刻删数据导致未领奖励丢失 | 区分 `end()`（`CLOSE`）与 `destroy()`（`NONE`），结算走幂等邮件/窗口 | 跨期重登不丢奖、不重发 |
| 跨服活动 `CrossActivityBase` 改字段漏调 `markDirty()` | 所有状态修改路径显式 `markDirty()` | 落库重启/冷重载后状态不回滚 |
| 活动关闭后仍残留红点 | `hasRed()` 先检状态/窗口与资格，再判本地可领态 | `VIEW`/`START`/`CLOSE`/`NONE` 切换红点一致 |

---

## 5. 标杆源码指针与废弃避雷

### ✅ 推荐模仿（标杆源码）
- **个人活动 + 联动 `QuestModule`**：[ActivityLeiChong.java](../../../game/src/main/java/cn/game/games/net/game/module/activity/impl/player/ActivityLeiChong.java)（标准 `@ActivityType` + 任务刷新/领奖）
- **跨服活动玩家侧代理**：[CrossMinePlayerActivity.java](../../../game/src/main/java/cn/game/games/net/game/module/activity/impl/player/CrossMinePlayerActivity.java)（防卫性重置、零 RPC `buildActivityInfo`、`ensureCrossActivityBinding`、冷重载注解）
- **跨服活动权威实体**：[CrossMineActivity.java](../../../game/src/main/java/cn/game/games/net/cross/activity/impl/CrossMineActivity.java)（`executePlayerAction` 分发、`markDirty()`、幂等结算发邮）
- **核心底座**：[ActivityModule.java](../../../game/src/main/java/cn/game/games/net/game/module/activity/ActivityModule.java)、[PlayerActivityBase.java](../../../game/src/main/java/cn/game/games/net/game/module/activity/PlayerActivityBase.java)、[CrossActivityBase.java](../../../game/src/main/java/cn/game/games/net/cross/activity/CrossActivityBase.java)

### ❌ 禁止模仿（历史废弃/旧模式）
- `DeprecatedFirstChargeActivity`（历史废弃首充活动，勿参考）
- `ActivityModule.activities` / `ActivityModule.disposableIds`（已标 `@Deprecated`，新代码走 `PlayerActivityManager`）
- `PlayerActivityBase.asyncReceive(...)` / `canReceive(...)`（已标 `@Deprecated`，领奖资格校验按新活动显式编写）
