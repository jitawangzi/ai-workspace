<!-- context-meta owner:jitawangzi reviewedAt:2027-01-02 expiresAt:2027-07 anchors:pom.xml,game/src/main/java/cn/game/games/net/game/helper/PaymentCapacityMonitor.java,game/src/main/java/cn/game/games/net/game/helper/PlayerDataSnapshot.java,game/src/main/resources/sql/update.sql,util/src/main/java/cn/game/util/CborSnappyUtil.java -->
# 项目目标与量化护栏（Project Goals & SLOs）

本文件属于第 3 层（`.ai-workspace/context/`），锚定本 Java 游戏服务端的业务生态画像、工程价值优先级与核心量化 SLO 红线，供架构设计（`design-architect`）、方案审查（`design-reviewer`）、开发前微实验（`empirical-research`）与压测调优（`perf-tuning-loop`）统一裁决。

## 1. 区服生态与运行画像

- **区服拓扑与承载模型**：**逻辑滚服 / 多区混部型**（物理节点 `LoginServer` / `GameServer` / `CrossServer` 集群 + `VirtualServerRegistry` 多逻辑服映射；单物理 `GameServer` 目标同时在线 PCU `2,000 ~ 5,000` 量级）。
- **核心资源成本敏感点**：滚服中后期老服众多，**单节点混部密度（单在线 CCU 老年代存活内存）**与**云 RDS/Redis 内网吞吐带宽（快照与批量读写体积）**比纯 CPU 更早触及成本瓶颈，严控常驻全服大缓存。
- **发布与在线热修模型**：常规版本采用**区服级短维护更新 + 零依赖 `hotupdate-agent` 在线字节码热修与 GM 在线修数兜底**（非特殊声明不假设新旧两个大版本的 `GameServer` 长期混跑同时读写同一在线角色）。

## 2. 工程价值优先级（方案冲突时的偏序关系）

1. **P0 资产与持久化状态正确性（零事故）**：严防刷道具/货币复制、越权领奖、并发重入与存档损坏；正确性与安全红线拥有一票否决权。
2. **P1 架构规整度与 AI 无人值守可维护/易测性**：一人成军驱动 AI 全流程交付，“严格遵守七段链路、无隐式状态黑魔法、双轨验收与净室/PBT 易测”优先于手搓拧巴的局部技巧。
3. **P2 实证驱动的性能与成本优化**：拒绝无数据支撑的过早微优化；仅在突破下方 SLO 红线，或经 `empirical-research` / `perf-tuning-loop` 实测收益显著超越噪声（`>= 3σ`）时引入额外复杂度。

## 3. 核心量化护栏（SLO 红线）

| 指标维度 | 常规目标 / 预警线 | 硬上限 / 严重红线 | 权威依据与代码锚点 |
|---|---|---|---|
| **协议往返延迟（RT）** | 单服常规 `P95 <= 15ms` | 单服 `P99 <= 50ms`；跨服/登录冷读 `P99 <= 120ms` | 见 [perf-tuning-loop](../skills/perf-tuning-loop/SKILL.md) 延迟分解 |
| **单请求外部 I/O 放大** | 常规热路径 `sqlPerRequest = 0` | `redisPerRequest <= 2`（禁循环内串行 `await` N+1） | 常规读写走内存 `BasePlayerModule`，异步批量/流水线合并 |
| **数据持久化 RPO** | 充值/核心交易 `RPO = 0`（实时落盘） | 常规个人养成：走 `PlayerSaveCoordinator` 定时快照窗口 | 支付凭证与快照提交分离，换取日常请求零 SQL 写入放大 |
| **GC 与停顿水位** | `gcPauseRatio < 1%` | 单次最大 `STW < 50ms` | 防止触发 ZooKeeper 会话、Vert.x EventBus 或 WebSocket 断连 |
| **单玩家快照压缩体积** | **压缩后 `<= 1 MiB`**（`bytesWarn`） | **压缩后 `<= 4 MiB`**（`bytesCritical`）；列物理上限 **`16 MiB`** | 与 [PaymentCapacityMonitor.java](../../game/src/main/java/cn/game/games/net/game/helper/PaymentCapacityMonitor.java) 同源（[CborSnappyUtil.java](../../util/src/main/java/cn/game/util/CborSnappyUtil.java) 压缩率 ~65%-85%，未压缩 JSON 曾超 8MB；`t_player_data.modules` 为 `MEDIUMBLOB` 16MiB，见 [update.sql](../../game/src/main/resources/sql/update.sql)） |

## 4. 明确非目标（Non-Goals）

- 不在未突破 SLO 红线前引入手工对象池、复杂无锁结构或破坏单玩家虚拟线程串行语义的自定义并发编排。
- 不为短期一次性运营活动侵入改写 `core/` 或 `Player` 核心公共底座。

配套多方案取舍规则见 [design-principles.md](design-principles.md) 与 [README.md](README.md)。
