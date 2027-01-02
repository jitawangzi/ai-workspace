<!-- context-meta owner:jitawangzi reviewedAt:2027-01-02 expiresAt:2027-07 anchors:pom.xml,game/src/main/java/cn/game/games/net/game/helper/PlayerSaveCoordinator.java,game/src/main/java/cn/game/games/net/game/helper/PaymentCapacityMonitor.java -->
# 架构方案取舍原则（Design Principles & Trade-offs）

本文件属于第 3 层（`.ai-workspace/context/`），**完整继承第 2 层游戏服取舍框架** [tradeoff-rubric.md](../../.ai-stack/rules/tradeoff-rubric.md)，结合 [project-goals.md](project-goals.md) 固化本服在多个合法技术方案间的**默认偏序判决表（`Default A > B, unless C`）**。

> **自主决策契约**：凡落入下方“默认首选”或明确命中“切换条件”的方案，AI 在架构设计、代码实现与性能优化中**直接采用并注明条款编号**，无需反复打断询问；仅在触及“升级人工拍板边界”或两条原则正面冲突时，提炼带 `[推荐]` 与依据的选择题请人工裁决。

## 六大核心取舍偏序判决表

| 编号与维度 | 默认首选方案（Default） | 切换备选方案的定量/定性条件（Unless） | 必须升级人工拍板边界 |
|---|---|---|---|
| **DP-01 存储载体选型**<br>（聚合快照 vs 独立表） | 玩家私有且条目有界的养成/活动状态，默认进 **`BasePlayerModule` 聚合快照**（CBOR+Snappy 托管保存，日常零额外 SQL） | 命中任一条强制拆**独立 `DbEntity` 表（或 Redis）**：① 集合无硬上限或单玩家可超 `200` 条（防逼近 `1MiB/4MiB` 快照预算，如邮件/流水/战报）；② 离线期间仍会被他人/系统修改；③ 需跨玩家按字段 SQL 检索或全局排行；④ 真实货币充值与高价值订单（要求 `RPO = 0`） | 修改 `CborSnappyUtil` / `PlayerSaveCoordinator` 公共快照契约，或新增高频跨服全局共享表 |
| **DP-02 跨服与共享一致性**<br>（`Game` ↔ `Cross`） | **写链路**（扣资源、`PlayerHelper.addResources`、公会核心权益）强制 **`Fail-Closed` + 本地预扣/冻结 + 幂等凭证重放**；**公共展示读链路**（跨服排行、公会推荐列表）默认允许 **`Game` 本地短 TTL 缓存（`3~10s`）+ `Fail-Degrade` 安全降级** | 业务规则显式要求读界面强实时一致且请求频次可控时，方可直穿 `ServerHelper.get*Proxy(...)` + `AsyncUtils.await(...)`（在契约中注明不缓存理由或 TTL 秒数） | 变更扣费/跨服超时未知窗口（`COMMITTED_BUT_TIMEOUT`）补偿口径，或放宽任何资产写链路一致性 |
| **DP-03 内存空间 vs CPU**<br>（缓存与索引准入） | **静态不可变配表**在 Manager 加载/热更期预建只读 `Map`/分组索引（严禁热路径 `list().stream().filter` 全表遍历）；**动态玩家派生缓存默认克制**（保滚服单机混部密度） | 仅当热路径重复计算经实测为瓶颈（`>= 3σ`），且动态缓存具备明确容量上限（Bounded）与周期/重登失效清理钩子时方可引入 | 引入常驻全服玩家大内存缓存，或改变在线 `Player` 驻留/离线驱逐生命周期 |
| **DP-04 抽象复用 vs 隔离**<br>（Rule of Three） | **长线核心底座**（`@ConditionType`、`PlayerHelper`、`QuestHelper`、红点、事件、`DateUtil`/`Rnd`）**强制走标准扩展点复用，零旁路特判**；**短期运营活动**优先保持 `PlayerActivityBase` 子类内聚隔离 | 遵循 **三次法则（Rule of Three）**：两个限时活动仅局部相似但下架周期独立时，不强行改公共底座或往 `Player` 塞活动私有字段；待出现第 3 个同构长线需求再抽公共组件 | 为单一业务玩法重构 `core/`、`GameBaseHandler` 或多模块共用的公共基础设施主链路 |
| **DP-05 发版与兼容成本**<br>（老存档升级 vs 混跑） | **强制 100% 向后兼容**：新代码反序列化任何老版本 CBOR 快照、遇到已下架旧配表 ID 时必须平滑赋默认值/安全过滤（零登录崩溃、零 NPE）；**默认不额外编写“新旧双版本 `GameServer` 长期混跑双向读写同一角色”的复杂向前兼容层** | 仅当任务显式声明为“不停服跨版本滚动灰度专项”时，才设计“旧节点读新存档回写不丢新字段”的双写/未知字段保留机制 | 删除/重命名已有持久化字段、变更字段多态类型签名或破坏已上线 `.proto` 字段编号兼容 |
| **DP-06 可观测性 vs 热路径**<br>（审计留痕 vs 零噪音） | 资产增减、付费履约、核心养成突破与跨服事务**强制完整保留 `OpType` 与结构化审计日志**（严禁为压测跑分删减资产追查证据）；高频查询、定时 Tick 未命中分支与配表循环**严禁打 `INFO` 日志及大对象字符串拼接** | 热路径耗时与 I/O 放大统一通过零开销 `TimingMetrics` 与自定义 JFR 事件观测；排障需临时详细日志须走受控 `DEBUG` 或按玩家/开关采样的诊断入口 | 调整生产/测试服全局网络报文日志策略、连接池配额或削减现有异常/告警日志级别 |

## 开发前微实验裁决准则（联动 `empirical-research`）

- 当两个合法方案在 **单次分配字节、满养成玩家 CBOR+Snappy 快照体积增量或 JDK 25 虚拟线程/锁竞争尾延迟** 上单凭静态分析难以决断时，先按 [empirical-research](../../.ai-sop/skills/empirical-research/SKILL.md) 在 `src/test` 运行隔离微探针（`*PerfBenchmark` / Spike Test）；实测差距未显著超越噪声带时，一律按 [project-goals.md](project-goals.md) P1 原则选择更直白易维护的方案。
