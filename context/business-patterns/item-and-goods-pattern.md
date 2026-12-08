<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/core/GoodsModule.java,game/src/main/java/cn/game/games/net/game/module/item/ItemModule.java,game/src/main/java/cn/game/games/net/game/module/item/ItemUse.java,game/src/main/java/cn/game/games/net/game/module/item/AbstractItemModule.java,game/src/main/java/cn/game/games/net/game/module/item/AbstractItemNoStackModule.java,game/src/main/java/cn/game/games/net/game/module/item/AbstractItemOnlyOneModule.java,game/src/main/java/cn/game/games/net/game/module/item/AbstractItemIdModule.java,protocol/src/main/java/cn/game/protocol/manual/GoodsTypeEnum.java -->
# 物品、资源与背包容器实战配方 (Item & Goods Playbook)

> **定位**：面向 AI 统一操作资源/道具、扩展背包道具使用效果或新增物品容器模块时的本服代码级实操指南。

---

## 1. 最外层统一入口（95% 业务场景只用这 3 个）

所有常规业务发放奖励、扣除成本、校验余额，**必须统一经 [PlayerHelper.java](../../../game/src/main/java/cn/game/games/net/game/helper/PlayerHelper.java)**，严禁直调 `RewardHelper` 发奖，也严禁私改 `CurrencyModule` / `ItemModule` 绕过事件与通知：

```java
// 1. 仅校验余额（不扣费）
boolean enough = PlayerHelper.isEnough(player, costId, costCount);
// 注意：isEnough(player, int[][]) 不会自动合并数组中重复的物品 ID！动态拼接的消耗须先按 ID 聚合。

// 2. 扣除资源/道具（不足自动抛 LogicException(ErrorMsgEnum.resource_not_enough)）
PlayerHelper.delResources(player, costId, costCount, OpType.ShopBuy);
PlayerHelper.delResources(player, aggregatedCostArray, OpType.ShopBuy); // 批量消耗严禁 for 循环逐项扣

// 3. 发放资源/道具/实体物品（返回值必须显式塞入 Response！）
List<RewardInfo> rewards = PlayerHelper.addResources(player, itemId, count, OpType.Quest, true);
List<RewardInfo> dropRewards = PlayerHelper.addReward(player, randomRewardConfigId, OpType.Quest);
respBuilder.addAllRewards(rewards);
```

- **物品类型路由公式**：`GoodsType = ConfigId / 100000`（如 `100001` → `GoodsTypeEnum.Resource(1)`，`200001` → `GoodsTypeEnum.Item(2)`），由 `player.getGoodsModule(configId)` 自动分派至对应 `GoodsModule` 子类。
- **暂未启用的枚举项**（[GoodsTypeEnum.java](../../../protocol/src/main/java/cn/game/protocol/manual/GoodsTypeEnum.java) 注释标明）：`Equipment(7)`、`Dragon(11)`、`DragonSkill(12)`、`Sword(36)`，新增业务勿误用。

---

## 2. 物品容器基类选型矩阵（新增一类实体物品/养成背包必看）

本服没有统一的“格子型大背包”，而是**按物品大类拆分为独立 `GoodsModule<E>` 子类**。新建物品/外观/养成容器时，按以下矩阵精准选型（**选错或误调不支持的 `del`/`get` 重载会直接抛 `UnsupportedOperationException`**）：

| 基类 | 适用形态 | 存储键与增删契约 | 重复获取行为 | 现行标杆子类 |
|---|---|---|---|---|
| **`AbstractItemModule<E>`** | 可堆叠、无唯一 `uid`（普通道具、碎片、宠物、仙友、神通、合并装备） | 按 `configId` 存 `id_items`；支持 `del(configId, count)`；**调 `del(uid)` 抛异常** | 数量累加 | `ItemModule`、`PetModule`、`MergeEquipModule`、`FairyFriendModule`、`SecretscriptModule` |
| **`AbstractItemNoStackModule<E>`** | 不可堆叠、每件有独立 `uid` 与动态属性（英雄、宝石、防线皮肤、时装） | 按 `uid` 存 `uid_items` + 瞬态 `id_items` 索引；**仅支持 `del(uid)`，调 `del(configId, count)` 抛异常** | 按 `count` 循环生成多个独立实例 | `HeroModule`、`HCHeroModule`、`GemModule`、`DefenceSkinModule`、`FashionModule` |
| **`AbstractItemOnlyOneModule<E>`** | 每 `configId` 全局唯一、数量恒为 `1`（头像框、称号、聊天框、形象） | 按 `configId` 存 `idItems`；`count > 1` 自动钳制为 `1`；**调 `del(uid)` / `get(uid)` 抛异常** | 回调子类 `addRepeated(itemId)` 转补偿资源或延长时效 | `HeadBoxModule`、`TitleModule`、`ChatBoxModule`、`FigureModule` |
| **`AbstractItemIdModule<E>`** | 极简拥有标记，仅将 `configId` 集合存在 `PlayerModule`（头像、英雄皮肤） | `count != 1` 直接抛异常；**`del(...)` 与 `get(...)` 全部抛异常**，仅支持 `getCount(id)`（0/1） | 回调子类 `addRepeated(itemId)` 转补偿资源 | `HeadPortraitModule`、`HeroSkinModule` |
| **`GoodsModule<Currency>`** | 数值货币、经验、体力（`Asset` 枚举） | 仅由 `CurrencyModule` 继承 | 累加并联动经验升级 / 体力上限与恢复 | `CurrencyModule` |

---

## 3. 道具“自动展开”与“背包手动使用”扩展 Checklist

### 3.1 场景 A：玩家在背包里点击“使用”道具（`ItemUseRequest_0b000003`）
处理主链：[ItemHandler.java](../../../game/src/main/java/cn/game/games/net/game/module/item/ItemHandler.java) → `ItemUse.valueOf(item.ItemType)` → `itemUse.use(player, id, count, param)`。

1. 在 `Item.xlsx` 确认或新增道具的 `ItemType` 与参数列（`Para` / `Para1`）；
2. 在 [ItemUse.java](../../../game/src/main/java/cn/game/games/net/game/module/item/ItemUse.java)（位于 `module/item/`，**切勿误寻不存在的枚举表**）新增对应 `index = ItemType` 的枚举分支，覆写 `use(Player player, int id, int num, int param)` 并返回 `List<RewardInfo>`；
3. 核对 `ItemHandler#use` 的扣费前校验（如 `ItemType == 13` 手操卡这类带不消耗概率词条的特例，或常规先 `isEnough` 再 `delResources` 后调用 `itemUse.use`）；
4. 对多道具批量使用检查整数溢出、参数 `param` 越界校验（如自选箱下标 `Para1[param]`）、以及 `rewards` 完整写入 `ItemUseResponse_0b000004`。

### 3.2 场景 B：道具“获得时即自动展开/转化”（不进背包）
处理主链：[ItemModule.java](../../../game/src/main/java/cn/game/games/net/game/module/item/ItemModule.java) 的 `add(int itemId, int count, OpType opType)`：
- 现行已内置 4 类自动展开：`ItemType == 5`（挂机经验）、`6`（挂机金币）、`7`（随机道具）、`8`（自动开掉落包）；
- 新增自动展开道具时在 `ItemModule#add` 局部扩展，确保同时正确触发 `EventTypeEnum.GetItem` 并返回实际创建的 `Item` / `List<Object>` 供上游构造 `RewardInfo`。

### 3.3 场景 C：新增一个 `GoodsModule` 子类（新大类物品）
1. 在 `GoodsTypeEnum` 确认/新增大类 ID 段（对应 `ConfigId / 100000`）；
2. 按第 2 节选定 4 个抽象基类之一并覆写 `getGoodsTypeEnum()`、`checkConfig(int id)`、`newInstance()`、`buildPlayerAllInfo(...)`；
3. 如为 `AbstractItemNoStackModule`，确认 `initFromDbAfter()` 重建瞬态 `id_items` 索引，并在实体类中确保 JSON/CBOR 无参构造与冷重载兼容；
4. 检查 `Player` / `PlayerHelper` 中 `RewardInfo` 转换与客户端登录全量同步是否完整。

---

## 4. 隐性雷区与废弃避雷清单

- **❌ 严禁调用 `BackpackModule` / `AbstractBackpackGoodsModule`**（`game/.../module/backpack/`）：全仓暂无任何现行业务模块继承或调用该套格子背包原型（连其内部取 `BackpackModule` 的代码都是注释态）。**任何涉及“背包查物品/增删物品”的需求，都应走 `PlayerHelper` 或 `player.getItemModule()` / 对应 `GoodsModule`**。
- **⚠️ 限时过期物品两套并存提醒**：[GoodsModule.java](../../../game/src/main/java/cn/game/games/core/GoodsModule.java) 内置了 `expired(Item, int expiredSeconds)` 定时器机制，而 `module/item/` 下另存在 [ExpireItemModule.java](../../../game/src/main/java/cn/game/games/net/game/module/item/ExpireItemModule.java)（包含历史 `TODO` 注释及 `initFromDbAfter` 疑似过期判断符号问题）。新增限时物品前务必先核对两者现行调用点，切勿盲目照抄 `ExpireItemModule`。
- **⚠️ `GoodsModule#toRewardInfo` 已标记 `@Deprecated`**：构造 `RewardInfo` 以 `PlayerHelper` / `ItemModule` 现行转换路径为准。
- **⚠️ 批量消耗重复 ID 聚合**：动态拼出的 `int[][]` 若包含两个相同 `itemId` 条目，`PlayerHelper.isEnough` 逐项比较会误判余额充足，必须在调用 `delResources` 前先按 `itemId` 合并数量。
