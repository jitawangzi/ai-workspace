<!-- context-meta owner:jitawangzi reviewedAt:2026-11-30 expiresAt:2027-06 -->
# T3/T4 业务调试、测试台与全量双轨验收提示词手册

> **适用时机**：既可用于 **原生 `T4` 全流程「开发 + 内审 + 全量验收返工 + 引擎硬门禁放行」**，也可在功能开发完成后按需单独补充业务测试台与双轨真服全量验收。
> 配套上层编排技能与底层细节详见 [feature-acceptance-gate](../skills/feature-acceptance-gate/SKILL.md)、[client-test.md](client-test.md)、[project-tooling.md](project-tooling.md)、[feature-test-panel-generator](../skills/feature-test-panel-generator/SKILL.md) 与 [module-acceptance-tester](../skills/module-acceptance-tester/SKILL.md)。

---

## 一、四层测试与 GM 工具分工速查表

| 阶段 / 工具 | 实际载体 | 是否随 T3/T4 自动完成 | 何时额外调用 AI |
|---|---|---|---|
| **1. 协议控制台（开发调协议）** | GM Web 控制台「功能协议工作台」（`http://127.0.0.1:18080/gm-console`） | `.proto` 带 `//@MessageModule` + 跑过 `protocol.bat` + 注册 `Handler` 即**自动收录**，无需手写页面 | 仅核查新协议/错误码是否已注册 |
| **2. 自动化测试用例（JUnit + 模拟客户端）** | `game/src/test/.../*Test.java`（Path A）<br>`simulationclient/.../*Test.java`（Path B） | **T3/T4 内置产出自测**（`quality-assurance` PLAN/VERIFY + 覆盖门禁） | 需补深度冷重载、五步状态矩阵或模拟客户端跨模块链路时 |
| **3. 业务功能测试台（QA 点测 + Dev 复现 Bug）** | `gm-console/panels/<panel-id>.html`（免重启热重载网页） | `T4` 必过批次 `gm-panel-check` **物理拦截**（`T3` 不强制，可独立按 `T2` 生成） | 需要给 QA 交付可视点测/造数页，或沉淀一键 Bug 复现脚本时 |
| **4. 全量双轨验收（契约 + 100% 正式配表）** | `game/.../gm/acceptance/suites/XxxModuleAcceptanceSuite.java` | `T4` 必过批次 `live-acceptance` **物理拦截**（`T3` 不强制，可独立按 `T2` 生成） | 要排除「第 N 行配表填错崩溃 / 兄弟策略分支漏测」时 |
| **★ 上层闭环编排：测试/验收闭环官** | [feature-acceptance-gate](../skills/feature-acceptance-gate/SKILL.md) | 人工以 **`-Tier T4`** 启动时自动衔接且由 `.ai-sop` 引擎硬校验放行，也支持对已有代码以 `T2` 独立调用 | 希望设计批准后无人值守自动完成 **3 + 4 + Bug 打回修复 + 夹具自修 + 引擎门禁放行** 时 |

> **通用 GM 与档位提示**：
> - 调等级/VIP/货币/道具/跳关/全解锁/跨天/虚拟时钟/固定随机/快照回滚/白盒透视 `gm.inspect`/模块重置 `gm.resetModule`/活动调度 `activity.*` **均已内置**，无需重造；只有通用 GM 覆盖不到的玩法专属快捷操作才需补 `@GmAction`（只读查询必须标 `readOnly = true`）。
> - 单独调用步骤 3、步骤 4 或对已有模块执行 `feature-acceptance-gate` 属于后置验收收尾，**默认使用 T2 档位执行即可**；当且仅当人工明确指定 **`T4`** 时，才启用「完整 T3 + `tierGates.T4.requiredBatches`（`gm-panel-check` + `live-acceptance`）引擎物理硬门禁」。
> - `feature-test-panel-generator` 与 `module-acceptance-tester` 均完全保留独立手动调用入口，互不绑死。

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

- **短口令 D — 从零开发：原生 `T4` 全流程硬门禁闭环（人工只把关设计，后续全自动跑完）** *(长程任务建议配合 `/goal` 命令防早停)*：
  ```text
  用 T4 开发功能 <FeatureName>（模块 <0x..>，跨服：<是/否>）：
  1. 我只在需求与设计（01/06）阶段审查拍板；
  2. 设计批准后全自动完成开发、编译与 T3/T4 内审，并由 feature-acceptance-gate 生成 gm-console/panels/<panel_id>.html 跑通 gm-panel-check、在 ModuleAcceptanceEngine 注册双轨套件并跑通独立 <FeatureName>ModuleAcceptanceTest 与 Task Run -Batch live-acceptance 真服 100% 配表验收（有浏览器能力时顺带点测业务测试页）；
  3. 遇到夹具或测试页问题由验收角色自修重跑，遇到源码逻辑 Bug 由开发修复并重新编译内审后重进验收，严禁弱化断言；只有遇到正式配表错、需求歧义或环境中间件缺失时才停机找我；
  4. 本项目已启用引擎级 T4 硬门禁（gm-panel-check + live-acceptance 必须基于最新工作区输入全绿，否则 Task Complete 会被物理拦截），全部 4 项硬证据全绿后交付报告。
  ```

- **短口令 E — 已有 T3 代码：直接启动 `feature-acceptance-gate` 验收返工闭环**：
  ```text
  功能 <FeatureName>（模块 <0x..>，跨服：<是/否>）已开发完。请按 T2 调用 feature-acceptance-gate 执行验收闭环：生成 gm-console/panels/<panel_id>.html（过 gm-panel-check）+ 注册 ModuleAcceptanceEngine 并跑通独立 JUnit 回归与 Task Run -Batch live-acceptance 真服 100% 配表验收（有浏览器能力时顺带点测）；测试/夹具问题你直接自修，代码 Bug 自动路由回修复并重编重验，直到 4 项硬证据全绿后交付报告。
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
1. 先读取标准四段式填空骨架 .ai-workspace/templates/gm-panel-starter.html.txt（复杂玩法辅以参考 gm-console/panels/shop.html），禁止从零手搓简陋页面，完整清除全部 TODO_PANEL_* 占位符。
2. 严格结合 .ai-workspace/specs/features/<FeatureName>/ 下的规格文档、真实 Handler/Module 源码与最新 XML 配表字段，先在顶部补全 <!-- @gm-panel-coverage ... --> 协议覆盖与边界复现对照清单，并分页调用 window.GmConsole.queryConfigList 拉取配表（禁止硬编码死配置行）。
3. 包含完整四段式结构：顶部中文业务反馈条、快捷造数/快照/模块重置/跨天与白盒 KPI + <details> 状态看板、分业务子页签操作、以及 3~4 条高频边界/Bug 复现一键脚本（带 try/finally 快照还原）。
4. 严格兼容暗色/晴日浅灰/暖纸三套 CSS 变量主题，做好 IIFE 隔离与 __gmPanelCleanup 清理。
5. 生成后运行 `./.ai-workspace/scripts/check-gm-panel.ps1 -PanelFile <panel_id>.html -StrictCoverage` 与 `Task Run -Profile gm-panel-check` 完成结构门禁自检，并告诉我如何免重启热重载验收该页面。
```

### 模板 3：编写并执行「模块级双轨全量验收」（契约 + 100% 正式配表 + 真服集群）
```text
请调用 module-acceptance-tester 技能（默认 T2 档位），为模块 <模块名>（模块号：<0x..>，关联规格：.ai-workspace/specs/features/<FeatureName>/）编写并挂载模块级双轨自动化验收套件，并完成真实集群全量验收：
1. 必须执行“规格文档 + 源码 + 正式 XML 配表”双源交叉比对：如果发现代码漏校验或违背规格，严格按 SPEC_CODE_MISMATCH 暴露失败，严禁为了凑 100% 绿灯删改断言迁就 Bug。
2. 轨道一（CONTRACT）：覆盖正向主链路（响应码 + 资源流水净额 + 模块状态）、资源/条件不足拦截、上限拦截、跨周期重置、重复提交幂等；如涉及跨服（<是/否>），必须重写 getRequiredServerTypes() 并 100% 走正式协议或跨服 RPC 代理，严禁直读 Cross 本地单例。
3. 轨道二（MATRIX_SCAN）：扫描关联配表的 100% 正式配置行，声明全部分支键 getDeclaredBranches()，确保无 UNCOVERED_BRANCH，并做好每行沙盒复位与跨服测试实体清理。
4. 在 ModuleAcceptanceEngine 构造器注册套件，在 server.git 内新建独立 <FeatureName>ModuleAcceptanceTest.java 回归用例（不改动 .ai-workspace.git 共享清单），跑通 compile-tests 与 Task Run -Batch module-acceptance-<key>。
5. 通过 Task Run -Kind test -Batch live-acceptance 调用 ./.ai-workspace/scripts/run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL -AutoStartServers -ForceRestartServers -AutoCompile 执行真服全量验收，汇报：集群拓扑、规格漂移清单、契约结果、全表扫描行数/分支覆盖率，以及发现的真实代码或配表缺陷。
```

### 模板 4：一键串联完整交付版
```text
功能 <FeatureName>（协议模块 <0x..>，是否跨服：<是/否>）的 T3 开发已完成，规格位于 .ai-workspace/specs/features/<FeatureName>/。
现在进入测试与全量验收交付阶段，请按默认 T2 档位分阶段完成以下整套工作（不要升 T3，如发现真实代码或配表 Bug 先保留失败证据并向我汇报清单，不要擅自弱化断言）：

【阶段 1：协议台核查 & 专属 GM / 用例查漏（quality-assurance）】
- 核对协议工作台自动发现、错误码与 Handler 注册；仅补充通用 GM 无法覆盖的专属 @GmAction（只读标 readOnly=true）；
- 检查 05_test_plan.md 与现有 JUnit/冷重载断言是否有漏项并补齐。

【阶段 2：生成 QA/Dev 业务功能测试页（feature-test-panel-generator）】
- 生成 gm-console/panels/<panel_id>.html（动态读表 + 造数/重置/白盒看板 + 边界复现脚本 + 三主题适配），完成 check-gm-panel.ps1 / gm-panel-check 静态自检（有浏览器能力时可顺带真服点测）。

【阶段 3：模块级双轨全量验收（module-acceptance-tester）】
- 编写 XxxModuleAcceptanceSuite 并在 ModuleAcceptanceEngine 注册（CONTRACT 契约 + 100% 正式配表 MATRIX_SCAN），在 server.git 内补充独立 <FeatureName>ModuleAcceptanceTest 回归；
- 执行 compile-tests、Task Run -Batch module-acceptance-<key>，并通过 Task Run -Kind test -Batch live-acceptance 运行 run-live-module-acceptance.ps1 -ModuleId <0x..> -Mode ALL -AutoStartServers -ForceRestartServers -AutoCompile -ExpectedPanelFile <panel_id>.html 完成真实集群全量验收。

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
