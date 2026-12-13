<!-- context-meta owner:jitawangzi reviewedAt:2026-12-14 expiresAt:2027-06 -->
# 业务逻辑通用模式（本服第 3 层映射总纲）

本文件属于第 3 层（`.ai-workspace/context/`），**完整继承第 2 层状态型游戏服通用架构原则** [architecture-principles.md](../../.ai-stack/rules/architecture-principles.md)（七段请求链路、条件/状态/展示分离、单玩家串行队列与跨服边界、懒重置持久化闭环与高频路径 Fast-Fail），并给出本服 Handler / Module / Helper、Protobuf、虚拟线程队列与保存模型的具体落点及专题配方索引。

> 专题配方提供本服代码级选型、接入 Checklist、标杆源码与回归检查，涉及具体模块开发时须按需阅读对应专题，不能只读本页摘要。

## 专题入口

| 场景 | 规则 |
|---|---|
| 公共动作通知多模块、登录与跨天联动、高频事件参数契约 | [事件系统配方](business-patterns/event-system.md) |
| 开放、资格、进度与完成判定（`@ConditionType` 多态体系） | [条件系统配方](business-patterns/condition-system.md) |
| 个人/单服全局/跨服活动、`@ActivityType` 双桶注册与收尾 | [活动系统配方](business-patterns/activity-pattern.md) |
| 任务状态机、活动挂任务、分组推进与晚开启补判 | [任务系统配方](business-patterns/quest-pattern.md) |
| 资源/道具统一入口、`GoodsModule` 四大容器基类与 `ItemUse` 扩展 | [物品与背包容器配方](business-patterns/item-and-goods-pattern.md) |
| 发邮件、排行榜、`VarModule`/`CountingModule`/`PointRewardModule`、`FuncModule`、`AttrModule` | [高频公共服务配方](business-patterns/common-services-pattern.md) |
| 总红点、模块聚合、已读状态 | [红点模式](business-patterns/red-point-pattern.md) |
| 配表、掉落计算、发奖、存储与回包 | [奖励模式](business-patterns/reward-pattern.md) |
| 高风险实现检查（L2 通用 17 项 + 本服映射） | [defect-checkpoints.md](defect-checkpoints.md) · [defect-catalog.md](../../.ai-stack/rules/defect-catalog.md) |

## 七段请求链路在本服的具体映射

（通用边界与反例准则见 [architecture-principles.md](../../.ai-stack/rules/architecture-principles.md)）

| 阶段 | 本服代码落点与责任边界 | 本服高频避雷 |
|---|---|---|
| 1. 协议边界 | `GameBaseHandler` 子类（`inititialize()` 注册 `putInvoker(PbProtocol.Xxx, ...)`），经 `PlayerManager.getInstance().getPlayer(client.getPlayerId())` 取可信玩家 | 信任客户端上报 `playerId`/奖励数量；将 `inititialize()` 拼成 `initialize()` |
| 2. 低成本校验 | `player.isFuncOpen(...)`、`@ConditionType`、活动窗口、参数范围；复用既有通用限购/支付校验链 | 新类型特判绕过旧资格/限购链路 |
| 3. 获取状态 | 玩家虚拟线程队列内通过 `player.getModule(XxxModule.class)` 获取并下传复用 | 同一调用链反复重载；Handler/Manager 单例存请求级可变状态 |
| 4. 统一周期 | 统一通过 `DateUtil`（自然日 `getDay`/`NewDay` 与 05:00 业务日 `getDayCustom`/`NewDay5` 严禁混用），查询与写入口均先重置旧计数再更新周期标识 | 假设客户端先调查询；在旧计数上累加后覆盖当前周期时间 |
| 5. 业务推进 | `BasePlayerModule` / `Helper` 执行资格复核、批量 `PlayerHelper.delResources` 扣费、`PlayerHelper.addResources` 发奖与领取状态流转 | `for` 循环逐项扣费；条件函数顺手发奖；直调 `RewardHelper` |
| 6. 保存与恢复 | 常规 `BasePlayerModule` 纳入框架定时全量保存与 `PlayerSaveCoordinator`；独立表遵循 `alwaysStoreDataInStandaloneTable()` + `DbEntity`；跨服统一走 `ServerHelper.get*Proxy(...)` + `AsyncUtils.await(...)` | 仅凭内存对象或回包宣称落库；在 `GameServer` 直取 `CrossServer` 本地单例 |
| 7. 展示与回包 | `PlayerHelper.addResources` 返回的 `List<RewardInfo>` 显式填入 Response，`notify` 与增量推送各负其责，经 `client.sendProtocol(...)` 回包 | 用计算预览冒充实际发放结果；为展示兼容改写拥有者持久化状态 |

核心基础设施类入口、线程模型与配置表加载器（`XxxManager.instance().get/getNullable/list`）速查见 [ai-coding.md](ai-coding.md)，具体 API 签名以源码为准。本总纲不为 T1/T2 追加独立审核或审批。
