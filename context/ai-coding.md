<!-- context-meta owner:jitawangzi reviewedAt:2026-12-31 expiresAt:2027-06 anchors:game/src/main/java/cn/game/games/net/game/handler/GameBaseHandler.java,game/src/main/java/cn/game/games/net/game/helper/PlayerHelper.java,game/src/main/java/cn/game/games/net/game/helper/ServerHelper.java,game/src/main/java/cn/game/games/net/game/gm/command/GuardOpsGm.java,core/src/main/java/cn/game/core/util/AsyncUtils.java,util/src/main/java/cn/game/util/DateUtil.java -->
> 迁移说明：保留本服完整的架构、API、事件、GM、物品与条件知识。旧示例仅说明调用形态；新增代码的通用编码/架构/缺陷红线继承第 2 层 `.ai-stack/rules/`，本服适配遵循 [coding-style.md](coding-style.md) 与 [defect-checkpoints.md](defect-checkpoints.md)，任务流程遵循根 AGENTS.md。API 签名以当前源码为准。

# ai-coding.md

> **面向对象**：在本项目中协助编写/修改游戏业务功能的 AI 助手
> **核心目标**：在不深入底层框架细节的情况下，**安全且一致**地补全 `Handler` 方法体与 `Module` 逻辑，严格遵守线程模型、持久化机制与错误处理约定。
> **适用范围**：`core/`, `game/`, `login/`, `protocol/`, `simulationclient/`, `util/`

---

## 1. 总体架构与开发入口

### 1.1 仓库模块职责

**`game/`** 是主游戏服（核心业务），包含 `*Handler`（协议入口）、`*Module`（业务逻辑）、配置管理和 DB 访问。**`protocol/`** 存放 Protobuf 协议定义与生成产物。**`core/` 与 `util/`** 提供通用基础能力，如 `AsyncUtils`、`DateUtil`、`Rnd` 等。**`simulationclient/`** 用于压测和回归测试。

### 1.2 业务开发模式

**Handler（协议层）** 继承 `GameBaseHandler`，使用 `@Component` 注解标记为单例。AI 的任务是实现 `getModule()` 并在 **`inititialize()`**（注意 `BaseHandler` 历史拼写为双 `ti`，切勿写成 `initialize()`，否则编译报错或不会被框架调用）中通过 `putInvoker(...)` 注册协议，并实现处理方法（Invoker）。Handler 的职责是解析参数、获取 Player、校验、调用 Module/Helper、返回 Response。

**Module（逻辑层）** 由 `Player` 持有，职责是维护玩家状态、状态机流转、事件处理。大部分 Module 数据由框架定时全量持久化，内存修改会进入框架保存流程，但不等于已完成持久化；需要持久性保证时核对保存时机与重载结果。

**Helper（逻辑层）** 这个是可选的，封装一些模块级别的静态方法，方便跨模块调用。 例如 `PlayerHelper`（资源增删、消息推送） `TestHelper`（测试代码，可以用在gm指令中）

**Manager（工具层,工具生成）** 包括 `xxxManager`（静态配置读取，单例）。

### 1.3 常用基类与命名规范 (Base Classes & Naming)

*   **Module 基类**：
    *   **`BasePlayerModule`**：**默认基类**。绝大多数通用业务模块（如 Shop, Quest, Social）都必须继承此可以通过 `player.getModule(XxxModule.class)` 获取。
    *   **`GoodsModule`**：如果模块的主要功能是管理某种“类物品/背包容器”（如宝石包、卡牌包、特殊的碎片本），应继承此基类，它提供了标准的 `add/del/count` 接口。
*   **数据模型命名**：
    *   模块持有的核心数据对象（POJO），**不需要**添加 `Player` 前缀，因为它们本身就存在于 Player 的上下文中。
    *   *推荐*: `Shop` (对应的 Module 是 `ShopModule`), `Pet`, `Task`.
    *   *不推荐*: `PlayerShop`, `PlayerPet`.

---

## 2. 线程模型与并发契约（⭐ 最高优先级）

### 2.1 核心模型：ID 分队列 + JDK25 虚拟线程

框架按 `objectId`（通常是 `playerId`）将任务分配到固定队列，每个队列由 JDK25 虚拟线程串行消费。这意味着对同一玩家的代码是串行的，无需加锁，可直接修改 Player/Module 字段。但 Handler/Manager 是全局单例，必须保证线程安全（只读或使用并发容器）。

### 2.2 跨线程回投

当代码运行在非玩家队列（如 HTTP 回调、Quartz 线程）时，严禁直接修改玩家数据，必须回投到玩家队列：

    ServerContext.getInstance().getProcessor().process(playerId, () -> {
        // 此时已在玩家虚拟线程中，可安全读写 Player/Module
        return null;
    });

### 2.3 异步编程：同步化写法

由于运行在虚拟线程中，禁止使用 `CompletableFuture` 回调链（如 `.thenAccept`）直接修改玩家数据。统一使用 `AsyncUtils.await(...)` 将异步转同步。

注意 `AsyncUtils.await(...)` 仅直接接收 **`io.vertx.core.Future<T>`**；如果是 Redisson 的 `RFuture` 或 JDK `CompletionStage` / `Future`，必须先通过 `AsyncUtils.toVertxFuture(...)` 适配再 `await`：

```java
// Vert.x Future（如 DAO / RPC 返回值）可直接 await
Object dbResult = AsyncUtils.await(daoFuture);

// Redisson RFuture / CompletionStage 须先转换为 Vert.x Future
RFuture<Long> rf = RedisUtil.getRedis().getAtomicLong("key").incrementAndGetAsync();
long value = AsyncUtils.await(AsyncUtils.toVertxFuture(rf)); // 虚拟线程挂起，不阻塞物理线程
```

### 2.4 定时任务

禁止直接使用 Quartz 或 ScheduledExecutorService 修改玩家数据。必须使用 `Player#setTimerTask(...)`（一次性）或 `Player#setPeriodicTask(...)`（周期性），这些 API 保证回调在玩家队列中执行。

### 2.5 默认业务逻辑线程

通常处理玩家请求时，也就是Handler类的逻辑入口，已经让玩家处在正常的队列中了，默认就是单线程并且线程安全的，通常不需要考虑并发模型。

### 2.6 禁止手动初始化线程
普通业务中，禁止直接声明新的线程或者线程池，应该使用已有的线程模型。

---

## 3. 资源与道具操作规范 (PlayerHelper)

**核心原则**：所有产出（资源/道具/奖励）的发放，必须通过 `PlayerHelper`。**严禁**直接调用 `RewardHelper` 或手动修改 `GoodsModule` 数据。

### 3.1 增加资源 (发放奖励)

使用 `PlayerHelper.addResources` 增加资源并处理相关逻辑（如任务触发、日志记录）。该方法返回 `List<RewardInfo>`（Protobuf 类型），必须将其放入 Response 返回给客户端用于展示。

    // 参数：player, configId, count, OpType, notify(是否推送)
    List<RewardInfo> rewards = PlayerHelper.addResources(player, itemId, count, OpType.GM, true);

    // 如果是列表形式的配置 (int[][])
    // List<RewardInfo> rewards = PlayerHelper.addResources(player, costs, OpType.ShopBuy);

    respBuilder.addAllRewards(rewards);

### 3.2 扣除资源

使用 `PlayerHelper.delResources` 扣除资源。如果资源不足，方法内部会直接抛出 `LogicException`（`ErrorMsgEnum.resource_not_enough`）。

*   **批量校验与重复 ID 聚合注意**：如果消耗是多个物品 (`int[][]` 或扁平 `int[]`), **必须**直接调用对应的数组重载方法，**严禁**使用 `for` 循环逐项扣除（避免先扣前项后失败）。
*   **边界提醒**：`PlayerHelper.isEnough(player, int[][])` 逐项检查余额，**不会自动合并数组中的重复物品 ID**；如果动态拼接的消耗列表可能包含同 ID 多条记录，调用前须先按物品 ID 聚合数量再传给 `delResources`。此外，批量接口也不提供跨模块/跨数据库表的事务回滚语义。

```java
    // 单个扣除
    PlayerHelper.delResources(player, costId, costNum, OpType.LevelUp);

    // 混合/批量扣除（传入已聚合重复 ID 的数组）
    // costArray 格式: {{ItemId, Count}, {ItemId, Count}...}
    PlayerHelper.delResources(player, costArray, OpType.ShopBuy);
```

### 3.3 检查资源

如果仅需检查而不扣除，使用 `PlayerHelper.isEnough(...)`。

---

## 4. 协议 Handler 编写模板

**职责划分**：
*   **Handler**: 负责协议解析、参数校验、调用 Module 核心逻辑、**构建响应包 (Response Builder)**、**发送回包 (sendProtocol)**。尽量避免将网络协议类 (`Request/Response`) 直接传递给 Module。
*   **Module**: 负责核心业务逻辑、状态变更、数据持久化。返回值应为 POJO 或通用数据结构 (如 `List<RewardInfo>`)，供 Handler 组装协议。

```java
@Component
public class PetHandler extends GameBaseHandler {

    @Override
    protected int getModule() {
        return 0x19;
    }

    /** 注意父类 BaseHandler 方法名拼写为 inititialize（双 ti），切勿改写为 initialize。 */
    @Override
    protected void inititialize() {
        putInvoker(PbProtocol.PetCompositeRequest_19000001, this::handleProcess);
    }

    private void handleProcess(NetClient client, Object message) {
        XxxRequest req = (XxxRequest) message;
        XxxResponse.Builder resp = XxxResponse.newBuilder();

        // 获取当前可信玩家（连接归属而非客户端入参）
        Player player = PlayerManager.getInstance().getPlayer(client.getPlayerId());

        // 基础参数与前置条件校验：业务错误默认用 player.fail 抛出
        if (req.getCount() <= 0) {
            player.fail(ErrorMsgEnum.param_error);
        }
        // 若协议明确要求失败时也回传完整 Response，改用 client.sendProtocol(resp.build(), ErrorMsgEnum.param_error.getId()); return;

        // 获取对应模块并执行核心逻辑
        PetModule module = player.getModule(PetModule.class);
        module.upgradePet(req.getPetId());

        // 组装并发送业务响应包
        // resp.setXXX(...);
        client.sendProtocol(resp.build());
    }
}
```

---

## 5. 错误处理约定

**`player.fail(ErrorMsgEnum.xxx)`** 是推荐的默认方式，它会抛出 `LogicException`，中断流程，框架自动捕获并发送错误码给客户端。

**`client.sendProtocol(resp, errorId)`** 仅当客户端协议明确要求"即使失败也要收到完整 Response 包（含错误码字段）"时使用。

---

## 6. 模块（Module）与持久化

通过 `player.getModule(XxxModule.class)` 或 `player.getXxxModule()` 获取数据。默认情况下无需手动 `save()` 或 `update()`，框架会定时全量保存 Module 数据。例外情况是当 Module 声明了 `alwaysStoreDataInStandaloneTable()`（如邮件系统），则需通过Mybatis-Generator生成的java类（实现了DbEntity接口）， 使用DbEntity接口的`insert/update`等方法进行数据库操作。

事件监听通过 `getEventTypes()` 方法注册需要监听的事件类型。

通过`player.fireAndHandleEvent(EventTypeEnum eventType, Object... params)` 发起事件并处理，事件处理仍在当前线程中，是线程安全的。

---

## 7. 消息推送

非响应式推送（即 Server 主动通知 Client）使用 `PlayerHelper.sendProtocol(long playerId, Object message)`，内部会自动查找 `GameClient` 并发送。

---

## 8. 静态数据配置表

### 8.1 配置表结构

Excel 静态数据配置表定义功能的静态数据，每行代表一条记录。以任务模块为例，`Quest.xlsx` 定义了任务结构，工具会将其解析为 `QuestConfig` 类：

    public class QuestConfig {
        public final int ID;              // 任务ID
        public final int Type;            // 任务类型，对应 QuestTypeEnum
        public final int Condition;       // 任务完成条件，对应 Condition 表ID
        public final int Reward;          // 任务奖励ID，掉落id
        public final int Group;           // 分组，不同类型的任务分组不能相同
        public final int[] OpenQuests;    // 完成时开启的新任务id
        public final boolean IsDeleteOnFinish; // 完成时是否删除
        // ...
    }

### 8.2 配置读取方式

每个配置表都有对应的 Manager 类用于数据读取。第一列始终是数字类型的 ID，用于按 ID 获取数据。

    // 按 ID 获取，不存在时抛出异常
    QuestConfig config = QuestManager.instance().get(id);

    // 按 ID 获取，允许返回 null
    QuestConfig config = QuestManager.instance().getNullable(id);

    // 获取所有数据
    Collection<QuestConfig> allQuests = QuestManager.instance().list();

    // 按索引字段获取列表（如果配置了索引）
    List<QuestConfig> dailyQuests = QuestManager.instance().getTypeList(QuestTypeEnum.Daily.getId());

    // 获取原始索引 Map
    Map<Integer, List<QuestConfig>> typeMap = QuestManager.instance().getTypes();

这些 Manager 类和方法由工具生成，不应手动修改。

### 8.3 特殊配置类

**常量表** 用于存储全局常量：

    public class GlobalConst extends ResourceListener {
        public volatile static int UpHeroID;          // 强制下阵霸波奔
        public volatile static int[] CreateUID;       // UID创建取值参数
        public volatile static int PayVIPExp;         // 充值1人民币兑换的VIP经验
        public volatile static int[][] PlayerName;    // 修改名字花费
        // ...
    }

**枚举类型表** 用于定义枚举常量：

    public enum QuestTypeEnum {
        Daily(1, "Daily", "日常任务"),
        Weekly(2, "Weekly", "周常任务"),
        Achievement(3, "Achievement", "成就任务"),
        // ...
    }

这些类在 AI 编写代码前会由人工生成并提供。

---
## 9. 事件系统

游戏事件系统主要分为两个层级：系统级事件与玩家级事件。实际开发中，绝大多数业务逻辑围绕**玩家事件**展开。

### 9.1 事件分类

* **系统级事件 (`ServerEvent`)**
    * **作用范围**：全局，影响整个服务器系统。
    * **典型场景**：修改系统时间、服务器状态变更等。
* **玩家级事件 (`PlayerEvent`)**
    * **作用范围**：仅在当前玩家对象范围内触发和处理。
    * **定义位置**：所有类型均在 `EventTypeEnum` 枚举中预先定义 (`cn.game.games.core.event.EventTypeEnum`)。如有新需求，需手动在该枚举中添加。

---

### 9.2 常用玩家事件详解

以下是 `EventTypeEnum` 中常用的事件类型分类：

#### A. 玩家生命周期事件

| 事件枚举 | 说明 | 备注 |
| :--- | :--- | :--- |
| **`PLAYER_INIT`** | 创建新玩家 | 优先级高，用于初始化核心数据 |
| **`PLAYER_CREATE`** | 创建新玩家 | 常规创建流程 |
| **`LoginFinish`** | **登录完成** | **最常用**，一般数据加载完毕后处理逻辑放在此处 |

#### B. 时间触发事件
用于处理定时刷新、周期性重置的逻辑。

* **`NewDay`**：午夜 0:00 跨天。
* **`NewWeek`**：跨周事件。
* **`NewMonth`**：跨月事件。

#### C. 业务行为事件
当玩家进行特定游戏行为时触发。

* **`Charge`**：充值。（参数：充值金额 RMB）
* **`FuncOpen`**：功能开启。
* **`GetItem`**：获得资源、道具等。（参数，id，value）
* **`LevelUp`**：角色升级。（参数：经验值、等级）
* **`Level`**：通关关卡。（参数：关卡 ID、回合数、剩余人数）

---

### 9.3 开发使用指南

#### 1. 定义事件
在 `EventTypeEnum` 中添加新事件时，**必须**添加详细注释，明确参数规范。

> **注释规范**：明确说明参数的数量、顺序以及每个参数的物理含义。

#### 2. 发起事件 (Fire)
根据业务场景，传入对应的事件类型及参数。

```java
// 方法签名
player.fireAndHandleEvent(EventTypeEnum eventType, Object... params);

// 调用示例：假设 GetItem 事件定义为参数0=道具id、参数1=道具数量
player.fireAndHandleEvent(EventTypeEnum.GetItem, id, count);
```

#### 3. 监听事件 (Handle)
在功能模块中重写 `getEventTypes()` 与 `handleEvent(PlayerEvent)`，通过 `switch-case` 结构处理特定事件。
```java
@Override
public void handleEvent(PlayerEvent event) {
    switch (event.getType()) {
        case GetItem: {
            // 根据定义好的顺序获取参数
            int itemId = event.getParameter(0);
            int itemCount = event.getParameter(1);
            // 执行获得物品后的业务逻辑
            break;
        }
        case LevelUp: {
            // 处理升级逻辑
            break;
        }
        default:
            break;
    }
}
```

---

## 10. 工具类使用规范

### 10.1 时间相关 (`DateUtil`)

**严禁**直接使用 `System.currentTimeMillis()` 或 `new Date()`。必须使用 `cn.game.util.DateUtil`（已内置虚拟时钟偏移）：

```java
DateUtil.currentTimeSeconds();   // 当前时间戳（秒）
DateUtil.currentTimeMillis();    // 当前时间戳（毫秒）
DateUtil.nowDateTime();          // 当前 LocalDateTime（含虚拟时钟偏移）
DateUtil.nowDateObj();           // 当前 Date 对象（替代 new Date()）
DateUtil.getDay();               // 自然日标识（00:00 跨天）
DateUtil.getDayCustom();         // 05:00 业务日标识
DateUtil.isSameDay(t1, t2);      // 检查是否同一自然日
DateUtil.isSameBusinessDay(dt1, dt2); // 检查是否同一 05:00 业务日
DateUtil.nextDayStartTime(1);    // 次日 00:00 毫秒时间戳
```

### 10.2 随机相关 (`Rnd`)

**严禁**使用 Java 原生 `Random` 或 `RandomUtil`。必须使用 `cn.game.util.Rnd` 类：

    Rnd.nextInt(min, max)            // 范围随机
    Rnd.randomElement(list)          // 列表随机
    Rnd.randomWeighableIndex(list)   // 权重随机

### 10.3 日志规范

严禁使用 `System.out.println` 或 `e.printStackTrace()`。Module 和 Handler 基类已声明：

    protected transient Logger log = LoggerFactory.getLogger(this.getClass());

直接使用 `log.info`、`log.error`、`log.debug` 即可。如果某些类没有声明 Logger，可以手动补全。日志级别规范：业务流程用 INFO，错误用 ERROR，调试用 DEBUG。记录日志时需要包含 playerId。

---

## 11. AI 编码自检清单

在生成代码前，请检查以下要点：

- **线程安全**：是否在 Handler/Module 中直接 `new Thread`？（禁止）
- **异步处理**：是否使用了 `AsyncUtils.await` 而不是回调链？（必须）
- **资源扣除**：是否依赖 `delResources` 的自动异常抛出机制？（推荐）
- **回包**：成功路径是否调用了 `client.sendProtocol`？
- **OpType**：涉及资源变动时，是否使用了正确的 `OpType` 枚举？
- **时间获取**：是否使用 `DateUtil` 而非 `System.currentTimeMillis()`？
- **日志输出**：是否使用 `log` 而非 `System.out.println`？

---

## 12. GM 与运维测试平台规范 (GM & Ops Platform)

为了保障研发调试效率与生产环境的严格安全性，GM 指令全面采用**注解驱动自省架构 + 三级安全分级 + 统一调度器**体系，杜绝旧式无类型字符串拼接与硬编码注册。

### 12.1 架构与三级安全分级

*   **调度核心 `GmDispatcher`**：统一解析入口，负责命令分词、命名参数与位置参数绑定、类型转换、线程安全派发与全量 Schema 目录自描述暴露。
*   **命令命名与短名规则**：`GmDispatcher` 为每个 `@GmAction` 注册规范全名 `groupName.actionName`（如 `PlayerGm` 属于 `@GmGroup("player")`，其 `@GmAction("gm.resetModule")` 的规范 ID 为 `player.gm.resetModule`），同时对**不跨组冲突**的 `actionName` 自动注册短名索引（如 `gm.resetModule`、`time.set`、`gm.rng.seed`、`gm.trace.start`、`gm.snapshot.save`、`gm.flushAndColdReload` 等）及 `aliases`，且查找大小写不敏感；因此文档中 `player.time.set` 与 `time.set` 指向同一动作。
*   **GM Web 工作台入口**：非生产模式启动 `GameServer` 时默认启用内嵌 HTTP 工作台，默认地址 **`http://127.0.0.1:18080/gm-console`**（配置键 `gm.http.enabled/port/host/requireAuth/opsToken`，详见 [doc/deployment_guide.md](../../doc/deployment_guide.md)）。
*   **安全分级体系 `GmSecurityTier`**：
    *   **`DEV_TEST_ONLY`**（研发与测试专用）：全服/个人高危写操作、模块重置（`gm.resetModule`）、时间偏移修改（`time.set`/`time.offset`/`time.reset`）、可控随机序列注入（`gm.rng.*`）、请求 Trace 录制（`gm.trace.*`）及快照还原/冷重载（`gm.snapshot.*`、`gm.flushAndColdReload`）。**在生产环境（`RunMode.PRODUCTION`）启动或自省时自动强行裁剪与屏蔽，严防外部入侵**。
    *   **`OPS_SAFE`**（只读运维排查）：支持生产环境安全执行的只读指令，如配表自描述与分页检索（`config.tables`、`config.list`、`config.get`）、协议与错误码目录自省（`proto.catalog`、`proto.errors`）、时间查询（`time.status`）、修数算子清单与审计日志查询（`repair.list`、`repair.auditLog`）、运行期安全守卫状态与飞行轨迹导出（`guard.status`、`guard.flightexport`）等。
    *   **`OPS_REPAIR`**（受控具名修数）：生产环境下**唯一允许**的写操作，严禁开放通用任意写接口。修数必须封装为具名算子（`OpsRepairService`），强制执行 `dryRun` 沙箱内存演练、JSON Diff 比对、`PlayerWriteGuard` 隔离落盘与 JSONL 审计日志记录；运行期资产熔断调参、未知异常自愈灰度切换、单账号 `ANOMALY_FROZEN` 解冻落盘与强制安全驱逐统一由 `GuardOpsGm`（`guard.fusemode`/`guard.fusethreshold`/`guard.evictmode`/`guard.unfreeze`/`guard.forceevict`，均采用 `GmScope.GLOBAL`）管控。

### 12.2 注解体系与开发规范

1.  **分组注解 `@GmGroup`**：
    *   标注于 Spring Bean 类上（必须添加 `@Component`）。
    *   参数：`name`（分组英文标识，如 `player`, `config`, `repair`）、`description`。
2.  **动作注解 `@GmAction`**：
    *   标注于处理方法上。
    *   参数：
        *   `name`：动作短名（或两段名），系统自动注册 canonical ID `groupName.actionName`；
        *   `security`：安全分级（`DEV_TEST_ONLY`, `OPS_SAFE`, `OPS_REPAIR`）；
        *   `scope`：作用域（`GmScope.PLAYER` 或 `GmScope.GLOBAL`）；
        *   `aliases`：可选快捷别名（如 `timestatus`）；
        *   `dryRunSupported`：是否支持零副作用内存沙箱演练；
        *   `description` / `example`：自描述文档与使用示例。
3.  **参数注解 `@GmParam`**：
    *   标注于方法参数上，支持自动注入 `Player player` 上下文。
    *   参数：`name`、`description`、`required`、`defaultValue`、`example`。
    *   类型支持自动转换：`int`, `long`, `boolean`, `String`, 枚举, 结构化 JSON 等。

### 12.3 时间与可控随机源收敛强制约定

*   **时间统一收敛**：业务代码中**严禁直调** `System.currentTimeMillis()` 或 `new Date()`，必须统一调用 `DateUtil.currentTimeMillis()` / `DateUtil.currentTimeSeconds()` / `DateUtil.nowDateTime()` / `DateUtil.nowDateObj()`，以便研发与测试环境通过 `time.set` / `time.offset` 进行时间快进与跨天仿真。
*   **随机源统一收敛**：业务逻辑中**严禁私自** `new Random()` 或调用未经收敛的外部伪随机接口，必须统一使用 `Rnd` 系列方法。`Rnd` 支持在测试环境中注入确定性种子（`gm.rng.seed`）或指定预置随机数序列（`gm.rng.sequence`），以保障复杂业务测试的确定性复现。

### 12.4 生产受控具名修数、隔离热补丁与 JVM 热更新规范 (OPS_REPAIR / HotUpdate)

*   **一期具名修数算子（`gm/repair/`）**：常规运维修数任务定义于 `OpsRepairService.java`（批量调度由 `OpsRepairBatchManager` 负责），登记唯一 `repairId`（如 `tdlv`、`stuck_battle`）；默认建议 `dryRun=true` 沙箱深克隆演练并比对 JSON Diff，真实执行须提供非空 `reason`，经 `PlayerWriteGuard` 串行落盘并记录独立 JSONL 审计日志 `ops_repair_audit.jsonl`。可通过 `repair.list` 查询算子、`repair.rescan` 动态重扫 GM Schema。
*   **二期隔离热补丁（`gm/repair/patch/`）**：无法覆盖于既有固定算子的临时修数逻辑，可通过受控 `HotRepairPatch` 补丁包经 `HotRepairPatchClassLoader` / `HotRepairPatchRegistry` / `HotRepairPatchClusterCoordinator` 加载、演练、执行与卸载；修数执行对应 `GmSecurityTier.OPS_REPAIR` / `GmRole.REPAIR`，补丁包管理需 `GmRole.ADMIN`，全程留审计日志。
*   **三期受控 JVM 字节码热更新（`gm/hotupdate/` + `hotupdate-agent`）**：通过 `CodeHotUpdateManager`、`ClassFileCompatibilityChecker`、`HotUpdateArtifactLoader`、`HotUpdateSnapshotStore` 与 `HotUpdateClusterCoordinator` 配合独立零依赖 `hotupdate-agent` 实现兼容方法体重定义与快照回滚。该能力不走 `OPS_REPAIR`，默认关闭（`gm.hotupdate.enabled=false`），开启后须由 `GmRole.ADMIN` + 非空 `reason` + 全集群 DryRun 签发 `dryRunToken` 门禁放行（只读状态/审计为 `READONLY`）；运行期一旦发生字节码热替换将递增 `HotUpdateRuntimeState.redefineGeneration()` 并永久撤销严格运行身份。完整边界与操作指南见 [doc/gm-hot-repair-and-hotupdate.md](../../doc/gm-hot-repair-and-hotupdate.md)。

---

## 13. 物品系统架构 (Item System Architecture)

### 13.1 物品类型定义

所有物品（资源、道具、装备等）的类型由 `GoodsTypeEnum` 定义。类型 ID 与 物品 ID 存在固定映射关系：
*   **计算公式**: `ItemType = ConfigId / 100000`
*   **映射举例**:
    *   ID `100001` -> Type `1` (资源/Asset)
    *   ID `200001` -> Type `2` (道具/Item)

### 13.2 核心物品类型

#### 13.2.1 资源类 (GoodsType = 1, Asset)
玩家拥有的数值型资源，定义见枚举 `cn.game.protocol.generated.enume.Asset`，存储在 `CurrencyModule` 中。按 `Asset.Type` 分为三类：
*   **Type 1 (普通货币 / 积分 / 次数)**：元宝（`Asset.diamond=100001`）、金币（`Asset.gold=100002`）、代金券（`Asset.Vouchers=100008`）、各类代币、活动/任务积分与计数型资源均归入此类型。
*   **Type 2 (经验)**：玩家经验（`Asset.playerExp=100201`）、VIP 经验（`Asset.VIPExp=100007`）、人参果树经验等。**特殊逻辑**：添加经验类资源时会自动触发升级/等级处理链。
*   **Type 3 (体力)**：玩家体力（`Asset.playerEnergy=100301`）、游历体力（`Asset.TravelStamina=100303`），支持定时恢复与上限控制。

#### 13.2.2 道具类 (GoodsType = 2, Item)
可堆叠的物品，存储在 `ItemModule` 中。无唯一实例 ID，仅有 ConfigId。
细分类型 (`ItemType`) 以最新 `Item.xml` 与 `ItemModule` 为准，常见如：
*   `1`: 英雄突破通用道具、`2`: 英雄升级、`3`: 请神道具、`4`: 任选宝箱、`7`: 随机道具、`8`: 掉落包 (自动开启)、`11`: 神将碎片、`12`: 灵宠碎片。

#### 13.2.3 实体类物品
拥有独立实例或特定业务逻辑的物品，通常每个大类对应一个 `GoodsModule` 子类，枚举值以 `GoodsTypeEnum` 为准（如 `Hero(3)`、`HeadBox(4)`、`Pet(6)`、`HeroSkin(8)`、`HCHero(9)`、`HeadPortrait(13)`、`Figure(14)`、`Gem(15)`、`DefenceSkin(18)`、`Secretscript(35)`、`Merge_Equip(51)`、`Skin(88)`、`FairyFriend(100)` 等；`Equipment(7)` / `Dragon(11)` / `Sword(36)` 当前在 `GoodsTypeEnum` 注释中标明暂未启用）。

### 13.3 模块化设计与完整容器配方

每个大类物品通常由 `GoodsModule` 的特定子类管理（如 `ItemModule`, `HeroModule`）。通用操作（增删改查）在 `GoodsModule` 抽象基类中定义，但具体业务逻辑（如使用效果、属性计算）在子类中实现。

> **实操必读**：新增物品容器（`AbstractItemModule` / `AbstractItemNoStackModule` / `AbstractItemOnlyOneModule` / `AbstractItemIdModule` 四大基类选型）、扩展背包主动使用（`ItemUse` 枚举）、自动展开分支与 `BackpackModule` 未启用避雷，见唯一真源：[物品、资源与背包容器实战配方](business-patterns/item-and-goods-pattern.md)。

---

## 14. 跨服与全局社交/活动系统约定

跨服共享状态（如公会 `Guild`、跨服活动 `CrossActivity`、跨服匹配等）驻留在 `CrossServer` 节点，分布式对象类型由 `DistributedObjectType` 定义（`PLAYER`、`GUILD`、`CROSS_ACTIVITY`），并发模型同样按对象 ID（如 `guildId` / `activityUid`）串行执行：
- 在 `GameServer` 中严禁直接访问跨服本地内存单例（如 `GuildService.getInstance()` / `GuildManager` / `CrossActivityServiceImpl.getInstance()`）；
- 常规业务级跨服 RPC（`GuildServiceInterface`、`CrossServerInterface`、`GameServerInterface` 业务方法、`RemoteGameServerInterface`、`RemoteLoginServerInterface`）与本地二级缓存（`SimpleCacheManager`、`GameCacheService`、`RedisLocalCache`）在 JDK 25 虚拟线程下已**全面统一为纯同步签名**，业务直接按同步方法调用即可；仅全服并发扇出类运维/热更接口（返回 `Future`）保留 `AsyncUtils.await(...)` / `Future.all(...)` 聚合：
  - 公会代理：`ServerHelper.getGuildProxy(guildId)`
  - 跨服活动定向代理（路由缺失快速失败）：`ServerHelper.getCrossActivityProxy(activityUid)`
  - 跨服活动负载均衡代理（仅供创建分派）：`ServerHelper.getCrossActivityBalanceProxy()`
  - 跨服广播/遍历节点：`ServerHelper.getAllServerInterface(ServerType.Cross, XxxInterface.class)`
  - 跨服玩家代理：`ServerHelper.getPlayerProxy(playerId)`（单向跨玩家投递防 `Player A <-> Player B` 邮箱互锁请用 `ServerHelper.getPlayerNodeProxy(playerId)` + 目标节点 `PlayerWriteGuard.runOrSubmitAsync`）、登录服代理：`ServerHelper.getRemoteLoginInterfaceProxy()`

完整 27 个 Game 业务模块、5 个 Cross 子系统与 Login 模块归属地图见 [module-map.md](module-map.md)；独立表（`DbEntity`）、`LoginServer`、`RedisUtil`/`LockUtil` 与最小闭环开发模板见 [dev-recipes.md](dev-recipes.md)。

---

## 15. 条件系统架构 (Condition System Architecture)

条件系统（任务/成就/功能开启/活动资格）采用基于 `@ConditionType` 与 `ClassManager` 的多态架构，禁止在 `PlayerHelper` 中写 `switch-case` 硬编码。完整架构、三种 `countType` 模式、代码示例与反例清单见唯一真源：[条件系统模式与架构指南](business-patterns/condition-system.md)。

---

## 16. 核心基础设施类路径速查表（源码为唯一真源）

> 不维护静态方法签名快照；需要确认重载参数与行为时，直接读取下方对应源码。

| 类名 | 职责 | 源码路径 | 红线 / 关键提醒 |
|---|---|---|---|
| `GameBaseHandler` | 协议处理器基类 | `game/src/main/java/cn/game/games/net/game/handler/GameBaseHandler.java` | 单例无状态，禁止保存请求级可变字段 |
| `Player` | 玩家根对象 | `game/src/main/java/cn/game/games/cache/entity/Player.java` | 仅在所属虚拟线程队列修改；业务报错用 `player.fail(ErrorMsgEnum.xxx)` |
| `PlayerManager` | 在线玩家管理 | `game/src/main/java/cn/game/games/net/game/manager/PlayerManager.java` | 按 `playerId` 获取在线实例 |
| `BasePlayerModule` | 玩家模块默认基类 | `game/src/main/java/cn/game/games/core/BasePlayerModule.java` | 框架定时全量快照保存，不手工强加全量 `save()` |
| `GoodsModule` | 物品/背包容器基类 | `game/src/main/java/cn/game/games/core/GoodsModule.java` | 业务发奖/扣费统一走 `PlayerHelper`，不直接绕过操作 |
| `DbEntity` | 独立表实体契约 | `game/src/main/java/cn/game/games/cache/base/DbEntity.java` | 仅 `alwaysStoreDataInStandaloneTable()` 模块走此显式读写 |
| `PlayerHelper` | 资源、条件、发包公共入口 | `game/src/main/java/cn/game/games/net/game/helper/PlayerHelper.java` | 批量扣除用数组重载，禁 `for` 循环逐项扣；禁直调 `RewardHelper` |
| `ServerHelper` | 跨服 RPC / 节点代理入口 | `game/src/main/java/cn/game/games/net/game/helper/ServerHelper.java` | 跨服状态一律走远程代理，禁在 GameServer 本地直取跨服单例 |
| `ServerContext` | 线程队列与服务上下文 | `core/src/main/java/cn/game/core/base/ServerContext.java` | 外部回调先 `getProcessor().process(playerId, ...)` 回投队列 |
| `AsyncUtils` | 虚拟线程异步转同步 | `core/src/main/java/cn/game/core/util/AsyncUtils.java` | 统一 `AsyncUtils.await(...)`，禁 `CompletableFuture` 回调改玩家 |
| `DateUtil` | 统一时间与虚拟时钟 | `util/src/main/java/cn/game/util/DateUtil.java` | 禁 `System.currentTimeMillis()`；区分自然日与 05:00 业务日 |
| `Rnd` | 统一随机与可控随机 | `util/src/main/java/cn/game/util/Rnd.java` | 禁直接用 `Math.random` / 未受控随机源 |
| `CborSnappyUtil` | 模块快照序列化与冷重载 | `util/src/main/java/cn/game/util/CborSnappyUtil.java` | 单测验证常规模块持久化冷重载使用 `decompress(...)` |
| `JsonUtil` / `GameUtil` | JSON 与通用数组工具 | `util/src/main/java/cn/game/util/JsonUtil.java`、`GameUtil.java` | 复用既有数组合并/缩放工具 |
| `RedisUtil` / `LockUtil` | Redisson 客户端与分布式锁 | `util/src/main/java/cn/game/util/RedisUtil.java`、`LockUtil.java` | 异步 `RFuture` 须先 `AsyncUtils.toVertxFuture(...)` 再 `await`；Key 统一走 `CacheType.XXX.key(...)` |
| `CacheType` / `IdCache` | Redis Key 枚举与分布式路由 | `core/src/main/java/cn/game/core/cache/CacheType.java`、`id/IdCache.java` | 新增全局 Key 在 `CacheType` 统一登记；分布式对象类型见 `DistributedObjectType` |
| `GmDispatcher` / `GmWebConsoleServer` | 注解 GM 调度与 Web 控制台 | `game/src/main/java/cn/game/games/net/game/gm/GmDispatcher.java`、`web/GmWebConsoleServer.java` | 新 GM 用 `@GmGroup`/`@GmAction`/`@GmParam`；控制台默认 `http://127.0.0.1:18080/gm-console` |
| `OpsRepairService` / `HotRepairPatchRegistry` / `CodeHotUpdateManager` | 一/二/三期在线修数、隔离补丁与 JVM 热更新 | `game/src/main/java/cn/game/games/net/game/gm/repair/OpsRepairService.java`、`repair/patch/HotRepairPatchRegistry.java`、`hotupdate/CodeHotUpdateManager.java` | 一/二期受 `OPS_REPAIR`/`REPAIR`（补丁管理 `ADMIN`）与审计门禁约束；三期默认关闭，需 `gm.hotupdate.enabled=true` + `ADMIN` + `reason` + 全集群 DryRun 预检，详见 [doc/gm-hot-repair-and-hotupdate.md](../../doc/gm-hot-repair-and-hotupdate.md) |
| `GuardOpsGm` / `PlayerFlightRecorder` / `ProductionAssetFuse` | 运行期飞行记录仪、单账号资产熔断与异常冻结运维控制面 | `game/src/main/java/cn/game/games/net/game/gm/command/GuardOpsGm.java`、`core/guard/PlayerFlightRecorder.java`、`ProductionAssetFuse.java` | 线上支持 `guard.status`/`flightexport`（`OPS_SAFE`）与 `fusemode`/`fusethreshold`/`evictmode`/`unfreeze`/`forceevict`（`OPS_REPAIR`）；灰度开关 `-Dgame.asset.fuse.mode` / `-Dgame.dirty.evict.mode` |
| `ModuleAcceptanceEngine` | 进程内模块双轨验收引擎 | `game/src/main/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptanceEngine.java` | 模块级 `CONTRACT` + `MATRIX_SCAN` 验收与沙盒隔离 |
| `ErrorMsgEnum` / `OpType` | 通用错误码与流水原因枚举 | `protocol/src/main/java/cn/game/protocol/manual/ErrorMsgEnum.java`、`OpType.java` | 优先复用已有通用错误码，不随意造重复码 |
