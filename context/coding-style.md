<!-- context-meta owner:jitawangzi reviewedAt:2026-12-14 expiresAt:2027-06 -->
# 编码规范（本服第 3 层适配规则）

本文件属于三层架构中的第 3 层（`.ai-workspace/context/`），**完整继承第 2 层通用编码与维护红线** [coding-style-base.md](../../.ai-stack/rules/coding-style-base.md)（外科手术式精准修改、遗留系统增量扩展三铁律、中文 What + Local Why 注释规范、禁 AI 工具水印、每个 `catch` 至少使用 `warn` 并传入异常对象），并在此基础上补充当前 Java 游戏服务端的项目专属 API、线程与持久化适配规则。

> 宿主补充规则不得削弱 `.ai-stack/rules/coding-style-base.md` 确立的通用工程底线。

---

## 1. 异常处理规范

- **业务异常**：所有业务逻辑错误（如“金币不足”、“等级不够”）必须抛出 `LogicException` 或其子类。
- **推荐写法**：使用 `player.fail(ErrorMsgEnum.xxx)`，它会自动抛出异常并中断流程，由最上层 Handler 捕获并返回错误码给客户端。
- **禁止写法**：禁止在业务代码中捕获 `LogicException` 后静默“吞掉”异常，除非是为了做明确的补偿逻辑（且须按 L2 规范至少使用 `warn` 记录日志并传入异常对象）。
- **未知异常日志**：捕获未知异常时，日志必须携带业务上下文与完整异常对象（保留堆栈与原因链，不仅记录 `e.getMessage()`）。

## 2. 核心 API 使用规范

- **禁止静态导入**：本次新增或直接修改代码不使用 `import static`，常量和静态方法通过类名引用，保持来源可见；不为这一规则批量整顿未触达的历史测试。
- **时间获取**：
  - 禁止：`System.currentTimeMillis()`、`new Date()`
  - 必须：`DateUtil.currentTimeMillis()`、`DateUtil.currentTimeSeconds()`、`DateUtil.nowDateTime()` 或 `DateUtil.nowDateObj()`（支持非生产虚拟时钟偏移）
- **随机数**：
  - 必须：`cn.game.util.Rnd` 工具类（支持非生产可控随机种子/序列）
- **日志输出**：
  - 禁止：`System.out.println`、`e.printStackTrace()`
  - 必须：SLF4J/Log4j2 的 `log.info()`、`log.warn()`、`log.error()`、`log.debug()`
  - 要求：尽量在日志中包含 `playerId` 等业务追踪标识。

## 3. 资源操作规范（`PlayerHelper`）

- **增加资源**：使用 `PlayerHelper.addResources(player, itemId, count, OpType.XXX, true)`。
  - 参数说明：`notify` 控制既有资源通知；业务响应仍按协议契约显式填入返回的 `RewardInfo`，不要假设该参数会替 Handler 填充 Response。
- **扣除资源**：使用 `PlayerHelper.delResources(player, costId, costNum, OpType.XXX)`。
  - 特性：如果资源不足，该方法会自动抛出 `LogicException`（`ErrorMsgEnum.resource_not_enough`），无需手动 `if (count < need)` 重复判断。
  - 批量消耗：复用 `PlayerHelper.delResources` 对应的数组重载，避免 `for` 循环逐项扣除造成部分成功；动态拼接数组如含重复物品 ID 需先聚合再校验/扣除。
- **检查资源**：仅检查不扣除时，使用 `PlayerHelper.isEnough(...)`。

## 4. 注释与中文成句约定

- 严格遵循 [coding-style-base.md](../../.ai-stack/rules/coding-style-base.md) 的中文注释规范（中文成句、What + Local Why、JavaDoc、属性注释、禁连续数字编号、禁日期与 AI 工具水印）。
- 所有对外 `public` 方法与核心协作方法必须编写 JavaDoc，说明参数约束、返回值与可能抛出的异常。
- 历史示例中的机械编号不作为新增代码模板；新增或直接修改的代码统一遵守本规范与 L2 基线。

## 5. 线程、分层与持久化

- 本项目采用 **JDK 21**、**Maven**、**Handler / Module / Helper** 与 **Protobuf**；详细入口见 [ai-coding.md](ai-coding.md)。
- **单玩家虚拟线程队列**：玩家对象只在所属队列修改；Handler / Manager 单例不保存请求级可变状态。异步操作使用 `AsyncUtils.await(...)`（`RFuture`/JDK `CompletionStage` 先经 `AsyncUtils.toVertxFuture(...)` 适配）；外部回调先回投玩家队列。串行玩家队列不自动保证跨玩家或跨节点业务原子性。
- **双轨持久化契约**：常规 `BasePlayerModule` 由框架**定时全量保存**；声明 `alwaysStoreDataInStandaloneTable()` 的独立表走 `DbEntity` 显式写入契约。确认保存完成后再做冷重载断言（如 `CborSnappyUtil.decompress(...)` / `flushAndColdReload(...)`），不能把读取同一内存对象当作落库验证。
- **错误码规范**：通用错误码先检查 `ErrorMsgEnum` 是否精确匹配；不同失败原因必须可辨识，不照搬其他项目的数值码或 JSON 失败响应格式。
- **双轨跨天口径**：时间统一走 `DateUtil`。默认按服务器自然日（`00:00`）跨天：`PlayerHelper.refreshDay` 使用 `DateUtil.getDay()` 并触发 `EventTypeEnum.NewDay`；自然日比较使用 `isSameDay` / `nextDayStartTime`。已有明确 `05:00` 业务日的功能沿用 `getDayCustom` / `isSameBusinessDay` 与 `NewDay5`，不得混用两套日标识或为套默认值改变旧规则。部署时区按服务器配置确认，新增活动窗口在功能规则中明确。
- **生成产物禁手改**：配表生成类（`*Config` / `*Manager`）与协议生成类属于工具生成产物，不得手工修改生成结果来规避源配置或协议问题。

## 6. 兼容、性能与维护经验

- 同一调用链复用已加载对象，先做参数/内存/开关等低成本检查，再读存储或做重计算。
- 新增持久化字段优先增量扩展；兼容缺省值和旧记录，迁移必须幂等。明确新旧服务端是否并行写入、旧代码保存是否丢失新字段，必要时在兼容窗口内保留双写或等价回写。
- 发布顺序与客户端是否允许回退须按具体任务先核实，不套用其他项目的滚动发布前提。
- 查看他人数据时按接收方客户端能力过滤展示，存储保留真实值；缺失静态配置的 ID 使用协议约定的安全值或过滤列表，不改写拥有者的真实状态。
- 埋点、日志字段优先复用同语义约定；无既有约定且影响外部消费时，在相应需求/设计中确认，不临时自造同义名。
