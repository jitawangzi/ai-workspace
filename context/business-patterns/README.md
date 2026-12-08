<!-- context-meta owner:jitawangzi reviewedAt:2026-12-08 expiresAt:2027-06 -->
# 业务实战配方与专题索引 (Business Playbooks)

本目录沉淀本服高频业务子系统的**代码级实战配方**（选型决策表、端到端接入 Checklist、隐性约束雷区与标杆源码指针），作为 AI 日常开发的唯一业务模式真源；精确方法签名在动笔前点读各配方指出的标杆源码即可。

| 业务领域 | 配方文档 | 解决什么问题 |
|---|---|---|
| **活动系统** | [activity-pattern.md](activity-pattern.md) | 个人/单服全局/跨服活动基类选型、`@ActivityType` 双桶注册、周期与跨服自愈、标杆与废弃避雷 |
| **任务系统** | [quest-pattern.md](quest-pattern.md) | `QuestModule` 与 `QuestHelper` 状态机、活动托管任务、新增任务大类接入与 `CountingModule` 联动 |
| **条件系统** | [condition-system.md](condition-system.md) | `@ConditionType` 多态架构、三种 `countType`、派生基类选型（含 `AbstractDayCountCondition` / `ConditionContainer`） |
| **物品与背包容器** | [item-and-goods-pattern.md](item-and-goods-pattern.md) | `PlayerHelper` 统一入口、`GoodsModule` 四大容器基类选型、`ItemUse` 扩展、`ItemModule` 自动展开与 `BackpackModule` 避雷 |
| **高频公共服务** | [common-services-pattern.md](common-services-pattern.md) | 发邮件（`MailHelper`）、排行榜（`RankService`）、`VarModule` / `CountingModule` / `PointRewardModule`、`FuncModule`、`AttrModule` |
| **事件系统** | [event-system.md](event-system.md) | `PlayerEventBus` 同步分发、高频 `EventTypeEnum` 参数下标契约速查表与生命周期约束 |
| **奖励与资源** | [reward-pattern.md](reward-pattern.md) | 配置/计算/发放三层边界、批量扣除聚合、回包与重试幂等 |
| **红点系统** | [red-point-pattern.md](red-point-pattern.md) | 状态派生、聚合入口、`repeated bool` 下标契约与性能过滤 |
