<!-- context-meta owner:jitawangzi reviewedAt:2026-11-28 expiresAt:2027-05 -->
# T3 完工后 GM 调试、业务测试台与全量双轨验收提示词手册

> **适用时机**：功能按 **T3** 完整流程开发完成后（或存量模块补充验收时），用于按需补充自动化用例/专属 GM、生成 QA/Dev 共用业务测试页，以及编写与执行进程内契约 + 100% 正式配表扫描 + 真实集群双轨验收。
> 配套底层细节详见 [client-test.md](client-test.md)、[project-tooling.md](project-tooling.md)、[feature-test-panel-generator](../skills/feature-test-panel-generator/SKILL.md) 与 [module-acceptance-tester](../skills/module-acceptance-tester/SKILL.md)。

---

## 一、四层测试与 GM 工具分工速查表

| 阶段 / 工具 | 实际载体 | 是否随 T3 自动完成 | 何时额外调用 AI |
|---|---|---|---|
| **1. 协议控制台（开发调协议）** | GM Web 控制台「功能协议工作台」（`http://127.0.0.1:18080/gm-console`） | `.proto` 带 `//@MessageModule` + 跑过 `protocol.bat` + 注册 `Handler` 即**自动收录**，无需手写页面 | 仅核查新协议/错误码是否已注册 |
| **2. 自动化测试用例（JUnit + 模拟客户端）** | `game/src/test/.../*Test.java`（Path A）<br>`simulationclient/.../*Test.java`（Path B） | **T3 内置产出自测**（`quality-assurance` PLAN/VERIFY + 覆盖门禁） | 需补深度冷重载、五步状态矩阵或模拟客户端跨模块链路时 |
| **3. 业务功能测试台（QA 点测 + Dev 复现 Bug）** | `gm-console/panels/<panel-id>.html`（免重启热重载网页） | 否（按「1 玩法 = 1 独立页」生成，参考 `gm-console/panels/shop.html`） | 需要给 QA 交付可视点测/造数页，或沉淀一键 Bug 复现脚本时 |
| **4. 全量双轨验收（契约 + 100% 正式配表）** | `game/.../gm/acceptance/suites/XxxModuleAcceptanceSuite.java` | 否（覆盖全量多态策略分支 + 正式 XML 全配置行 + 真服跨服 RPC） | 要排除「第 N 行配表填错崩溃 / 兄弟策略分支漏测」时 |

> **通用 GM 与档位提示**：
> - 调等级/VIP/货币/道具/跳关/全解锁/跨天/虚拟时钟/固定随机/快照回滚/白盒透视 `gm.inspect`/模块重置 `gm.resetModule`/活动调度 `activity.*` **均已内置**，无需重造；只有通用 GM 覆盖不到的玩法专属快捷操作才需补 `@GmAction`（只读查询必须标 `readOnly = true`）。
> - T3 主功能收尾后的测试页生成、双轨验收套件编写与补用例属于独立收尾工作，**默认使用 T2 档位执行即可**，无需再走 T3 设计审批。

---

## 二、极简短口令（日常推荐，直接复制 1~2 句话）

> 上下文、文件路径和 `SPEC_CODE_MISMATCH` 铁律都已在对应 Skill 内固化，日常使用直接发以下短口令即可（把 `<>` 替换掉）：

- **短口令 A — 只生成业务测试台**：
  ```text
  用 feature-test-panel-generator（T2）为 <FeatureName>（模块 <0x..>）生成业务测试页 gm-console/panels/<panel_id>.html，参考 shop.html 动态读表并完成语法自检。
  ```

- **短口令 B — 只做模块全量双轨验收**：
  ```text
  用 module-acceptance-tester（T2）为 <FeatureName>（模块 <0x..>，跨服：<是/否>）编写并挂载双轨验收套件，按 SPEC_CODE_MISMATCH 铁律执行 JUnit 与 run-live-module-acceptance.ps1 真服全量验收。
  ```

- **短口令 C — T3 完工后一键做完 3 + 4 全套验收**：
  ```text
  功能 <FeatureName>（模块 <0x..>，跨服：<是/否>）T3 已开发完。请按 T2 先用 feature-test-panel-generator 生成业务测试页，再用 module-acceptance-tester 编写双轨验收套件并跑通 JUnit + 真服全量验收；发现代码或配表 Bug 如实暴露不弱化断言，最后汇总报告。
  ```

---

## 三、完整标准版提示词模板（需要显式控细节时选用）

### 模板 1：核查协议台 + 按需补专属 GM + 补齐自动化测试用例
```text
我已按 T3 完成功能 <FeatureName>（规格目录：.ai-workspace/specs/features/<FeatureName>/，协议模块：<如 0x15 / ShopMsg.proto>）。
请按默认 T2 档位，调用 quality-assurance 技能，帮我做以下测试收口（不要升 T3）：
1. 核对 01_server_rules.md、06_design_contract.md 与现有测试，检查以下覆盖缺口并补齐 Path A（JUnit 5，含真实落盘冷重载断言）用例：
   - 通用五步状态矩阵（初始态 / 达上限 / 跨周期冷加载查询 / 绕过查询直接写自愈 / 重复请求幂等）
   - 每个 EX-* 异常拦截、旧类型回归（如有）
2. 确认新协议已正确配置 //@MessageModule 并注册 Handler，能被 GM 控制台「功能协议工作台」自动发现；检查是否需要为本玩法补充专属 @GmAction（仅补通用 GM 覆盖不到的调试指令，只读查询必须标 readOnly=true）。
3. 若涉及跨服/多模块完整联动，再补充一条 simulationclient（ClientBaseScenarioTest）端到端场景脚本。
4. 编译并运行新增与相关 JUnit 用例验证全绿，最后汇报覆盖矩阵与剩余未测项。
```

### 模板 2：生成「业务功能测试台」热重载网页（QA 点测 + Dev 复现）
```text
请调用 feature-test-panel-generator 技能（默认 T2 档位），为功能 <FeatureName>（对应玩法：<玩法中文名>，协议模块：<如 0x11 / ActivityMsg.proto>）生成业务功能测试页 gm-console/panels/<panel_id>.html。
要求：
1. 严格结合 .ai-workspace/specs/features/<FeatureName>/ 下的规格文档、真实 Handler/Module 源码与最新 XML 配表字段，动态调用 window.GmConsole.queryConfigList 拉取配表（禁止硬编码死配置行）。
2. 参考 gm-console/panels/shop.html 标杆，包含：顶部中文业务反馈条、快捷造数/模块重置/跨天与白盒 KPI 状态看板、分业务子页签操作、以及 3~4 条高频边界/Bug 复现一键脚本（如余额不足拦截、重复提交幂等、上限+跨天恢复）。
3. 严格兼容暗色/晴日浅灰/暖纸三套 CSS 变量主题，做好 IIFE 隔离与 __gmPanelCleanup 清理。
4. 生成后执行 JS 语法校验与硬编码色值检查，并告诉我如何免重启热重载验收该页面。
```

### 模板 3：编写并执行「模块级双轨全量验收」（契约 + 100% 正式配表 + 真服集群）
```text
请调用 module-acceptance-tester 技能（默认 T2 档位），为模块 <模块名>（模块号：<0x..>，关联规格：.ai-workspace/specs/features/<FeatureName>/）编写并挂载模块级双轨自动化验收套件，并完成真实集群全量验收：
1. 必须执行“规格文档 + 源码 + 正式 XML 配表”双源交叉比对：如果发现代码漏校验或违背规格，严格按 SPEC_CODE_MISMATCH 暴露失败，严禁为了凑 100% 绿灯删改断言迁就 Bug。
2. 轨道一（CONTRACT）：覆盖正向主链路（响应码 + 资源流水净额 + 模块状态）、资源/条件不足拦截、上限拦截、跨周期重置、重复提交幂等；如涉及跨服（<是/否>），必须重写 getRequiredServerTypes() 并 100% 走正式协议或跨服 RPC 代理，严禁直读 Cross 本地单例。
3. 轨道二（MATRIX_SCAN）：扫描关联配表的 100% 正式配置行，声明全部分支键 getDeclaredBranches()，确保无 UNCOVERED_BRANCH，并做好每行沙盒复位与跨服测试实体清理。
4. 注册到 ModuleAcceptanceEngine，补齐 ModuleAcceptancePlatformTest 回归用例，跑通 compile-tests 与 module-acceptance-platform。
5. 使用 ./.ai-workspace/scripts/run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL -AutoStartServers 在真实服务器集群上执行一次全量验收，汇报：集群拓扑、规格漂移清单、契约结果、全表扫描行数/分支覆盖率，以及发现的真实代码或配表缺陷。
```

### 模板 4：一键串联完整交付版
```text
功能 <FeatureName>（协议模块 <0x..>，是否跨服：<是/否>）的 T3 开发已完成，规格位于 .ai-workspace/specs/features/<FeatureName>/。
现在进入测试与全量验收交付阶段，请按默认 T2 档位分阶段完成以下整套工作（不要升 T3，如发现真实代码或配表 Bug 先保留失败证据并向我汇报清单，不要擅自弱化断言）：

【阶段 1：协议台核查 & 专属 GM / 用例查漏（quality-assurance）】
- 核对协议工作台自动发现、错误码与 Handler 注册；仅补充通用 GM 无法覆盖的专属 @GmAction（只读标 readOnly=true）；
- 检查 05_test_plan.md 与现有 JUnit/冷重载断言是否有漏项并补齐。

【阶段 2：生成 QA/Dev 业务功能测试页（feature-test-panel-generator）】
- 生成 gm-console/panels/<panel_id>.html（动态读表 + 造数/重置/白盒看板 + 边界复现脚本 + 三主题适配），完成 JS 语法与主题自检。

【阶段 3：模块级双轨全量验收（module-acceptance-tester）】
- 编写并注册 XxxModuleAcceptanceSuite（CONTRACT 契约 + 100% 正式配表 MATRIX_SCAN），补充 JUnit 回归；
- 执行 compile-tests、module-acceptance-platform，并运行 run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL -AutoStartServers 完成真实集群全量验收。

【最终交付汇总】
请汇总：新增/修改文件清单、业务测试页访问路径、JUnit 与真服集群全量验收数据（总用例/配表扫描行数/分支覆盖率）、以及暴露出的 SPEC_CODE_MISMATCH / 配表缺陷清单。
```

---

## 四、GM 控制台手工验收 5 步速查

1. 启动非生产 `GameServer` 后访问 `http://127.0.0.1:18080/gm-console`，点顶部「`+ 测试登录`」创建或绑定沙盒测试玩家（免落盘号段 `>= 900_000_000_000` 或纯内存标记，不会触发 5 分钟写保护）。
2. 进入「`业务测试台`」找到对应玩法卡片点测主流程与边界一键复现脚本（`panels/*.html` 修改保存后点「♻️ 刷新目录」即可**免重启热生效**）。
3. 进入「`白盒数据透视与快照对比`」保存基线快照 → 执行业务操作 → 点击「与当前内存对比 Diff」核对隐藏字段改动（只读自省与快照列表即使在 `WRITE_PROTECTED` 下也保持可读）。
4. 进入「`功能协议工作台`」可用 **并发协议压测（2~20 虚拟线程同步起跑）** 直接检验限购/领奖是否会被并发刷重。
5. 涉及时间/活动测试直接使用「`虚拟时钟运维`」与「`活动调度`」面板；注意：**新增 `@GmAction`、新增 `ModuleAcceptanceSuite` 或改 Java 源码后须重新编译并重启 `GameServer`**（跑真服脚本时可加 `-ForceRestartServers` 自动重拉最新编译产物）。
