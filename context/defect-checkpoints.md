<!-- context-meta owner:jitawangzi reviewedAt:2026-12-14 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/core/BasePlayerModule.java,game/src/main/java/cn/game/games/cache/base/DbEntity.java,game/src/main/java/cn/game/games/net/game/helper/PlayerSaveCoordinator.java,util/src/main/java/cn/game/util/CborSnappyUtil.java -->
# 本服缺陷专项检查点（Defect Checkpoints）

本文件属于第 3 层（`.ai-workspace/context/`），将第 2 层通用缺陷模式库 [defect-catalog.md](../../.ai-stack/rules/defect-catalog.md) 的 **17 项游戏服已知缺陷模式**映射到本服具体框架类、持久化链路与验证入口。

- 通用 17 项模式定义、伪代码正反例与严重度分级见 [defect-catalog.md](../../.ai-stack/rules/defect-catalog.md)；
- 实际测试载体、覆盖边界与保存前崩溃验收见 [state-integrity-testing.md](state-integrity-testing.md)；
- 运行版本证据与发布恢复见 [runtime-verification.md](runtime-verification.md) 与 [release-recovery.md](../workflows/release-recovery.md)。

---

## 17 项缺陷模式的本服代码映射与核验点

| # | L2 模式 / 标准标识 | 本服具体代码入口与检查点 | 本服回归 / 冷读验证手段 |
|---|---|---|---|
| 1 | 并发重入与竞态 (`CONCURRENT_REENTRANCY`) | 核查是否运行在 `IdVirtualThreadProcessor` 玩家虚拟线程队列内；外部回调经 `ServerContext.getInstance().getProcessor().process(playerId, ...)` 回投；跨玩家/跨服使用 `LockUtil` 与 `ServerHelper.get*Proxy` | `invokeProtoConcurrent` 并发压测、`PaymentIdempotencyTest` |
| 2 | 锁内外快照不一致 (`STALE_SNAPSHOT_ACROSS_LOCK`) | `LockUtil` 加锁或 `AsyncUtils.await(...)` 挂起恢复后，必须重新获取/核验 `Player`/`BasePlayerModule` 最新状态；禁止持锁执行慢 DB/HTTP IO | `PlayerSaveOrderingTest`、异步恢复单测 |
| 3 | 缓存/持久化不一致 (`CACHE_PERSISTENCE_DIVERGENCE`) | 核查常规 `BasePlayerModule` 定时全量保存、`PlayerSaveCoordinator` 提交顺序与写保护，以及 `alwaysStoreDataInStandaloneTable()` 模块的 `DbEntity` 显式读写 | `-Profile state-integrity`、`PlayerSaveSnapshotTest` / `PlayerSaveRiskTest` |
| 4 | 持久实体装配缺失 (`PERSISTENT_ENTITY_WIRING_MISSING`) | 核查新 `BasePlayerModule` 是否正确装配至 `Player` 加载/序列化链、独立表 `DbEntity` 是否接入 MyBatis Mapper 与生命周期钩子 | `CborSnappyUtil.decompress(...)` 序列化往返断言、`PlayerSaveDatabaseIT` |
| 5 | 恶意输入与跨账号越权 (`UNTRUSTED_INPUT_OR_CROSS_ACCOUNT`) | Handler 必须通过 `client.getPlayerId()` 取可信 `Player`；核查 `player.isFuncOpen(...)`、`Condition`、`ErrorMsgEnum` 参数与乱序拦截 | `ModuleAcceptanceSuite` `CONTRACT` 反例用例 |
| 6 | 测试入口污染 (`TEST_HOOK_PRODUCTION_POLLUTION`) | 生产逻辑禁止调用 `GmDispatcher` / `TestHelper` / `SandboxExecutionGuard`；调试指令须标 `GmSecurityTier.DEV_TEST_ONLY`，生产仅开放 `OPS_SAFE` / 受控 `OPS_REPAIR` | `GmSecurityTier` 裁剪检查、`check-gm-panel.ps1` |
| 7 | 关键副作用非原子 (`NON_ATOMIC_CRITICAL_SIDE_EFFECT`) | 多项消耗使用 `PlayerHelper.delResources(player, int[][], OpType)` 批量重载（重复 ID 先聚合）；枚举扣费后/发奖后/保存前/回包失败窗口与幂等键 | `PaymentProcessRecoveryIT`、`-Profile first-charge-calibration` |
| 8 | 奖励与回包不一致 (`REWARD_RESPONSE_MISMATCH`) | 奖励统一经 `PlayerHelper.addResources(...)` 发放并将实际返回的 `List<RewardInfo>` 填入 Response；核对 `notify` 参数与业务响应分工 | `InProcessAcceptanceKit.assertResourceDelta(...)` |
| 9 | **`LAZY_RESET_UNPERSISTED`** | 查询类 Handler 触发懒重置时，确认字段属于常规 `BasePlayerModule` 持久化字段（非 `transient`）或走 `DbEntity` 显式保存，并验证保存完成后新对象冷读 | `CborSnappyUtil.decompress(...)` / `gm.flushAndColdReload` 冷读断言 |
| 10 | **`LIMIT_STATE_POISONING`** | 限购/限次模块（如 `ShopModule`、`ActivityModule`）写入口先按 `DateUtil` 同一口径校验并重置旧周期计数，再校验限额并递增，最后更新周期标识 | 旧日打满 → `DateUtil`/跨天推进 → 不调查询直接调写接口回归 |
| 11 | **`IN_MEMORY_TEST_MIRAGE`** | 严禁仅断言同一内存 `Player` 或响应字段即声称已落库；须经 `CborSnappyUtil.decompress(...)` / `selectByPrimaryKey(...)` / `flushAndColdReload(...)` 冷重载新实例断言 | `verification-commands.json` `coldReloadPatterns` 门禁守护 |
| 12 | 补偿/迁移不幂等 (`NON_IDEMPOTENT_COMPENSATION_OR_MIGRATION`) | 核查活动结算/补发邮件/支付回调（`PayItem`）的已结算标记、订单去重凭证与跨天重放幂等性 | `PaymentIdempotencyTest`、`run-payment-sensitivity.ps1` |
| 13 | 周期口径不一致 (`CYCLE_BOUNDARY_MISMATCH`) | 核查自然日 `00:00`（`DateUtil.getDay` / `isSameDay` / `NewDay`）与业务日 `05:00`（`DateUtil.getDayCustom` / `isSameBusinessDay` / `NewDay5`）不混用 | 00:00 与 05:00 跨界虚拟时钟单测 |
| 14 | 重登重建缺失 (`RELOGIN_REBUILD_MISSING`) | 核查 `LoginFinish`、`getEventTypes()`、红点初始化（`red-point-pattern.md`）与登录初始推送在重登/切节点后幂等重建 | 模拟重登与多轮登录恢复单测 |
| 15 | 灰度回写覆盖 (`ROLLING_UPGRADE_OVERWRITE`) | 核查 CBOR/Protobuf/MySQL 新增字段缺省兼容，以及旧版本进程回写是否会静默丢失新增字段 | 新旧序列化快照互读单测、见 [release-recovery.md](../workflows/release-recovery.md) |
| 16 | 日志不可追溯 (`UNTRACEABLE_LOGGING`) | 核查所有 `catch` 至少 `log.warn(..., e)`/`log.error(..., e)` 并携带 `playerId` 与业务上下文，无 `System.out.println` / `e.printStackTrace()` | 静态审查与审计日志核对 |
| 17 | 自然稳定假设 (`NATURAL_STABILIZATION_FALLACY`) | 对已知异常窗口或脏数据明确止损/修数算子（`OpsRepairService` / `HotRepairPatch`）或恢复演练证据，禁止口头假设“次日/发版自愈” | 恢复步骤验证与 [doc/gm-hot-repair-and-hotupdate.md](../../doc/gm-hot-repair-and-hotupdate.md) |
