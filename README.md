# ai-workspace — 游戏服务端领域上下文与工作区

本目录保存当前 Java 游戏服务端的领域知识、自建 Skill、验证配置与校验脚本，位于宿主项目根 `.ai-workspace/`（三层平铺架构的第 3 层）。其中 **`context/` 是本服 AI 开发的唯一项目知识真源（SSOT）**（第 1 层通用治理引擎位于 `.ai-sop/`，第 2 层 Java 游戏服通用规则/工具链位于 `.ai-stack/`，宿主 `doc/` 定位为面向人类/运维的操作手册与历史专项档案，单功能需求与任务记录统一归口根目录 `.ai-specs/`）。

- **项目全景地图（人 + AI 首屏导航）**：[项目根 README](../README.md)
- **SOP 流程入口**：宿主根 [AGENTS.md](../AGENTS.md) 与 `ai-sop.ps1`（通用引擎位于 `.ai-sop/`，严禁宿主手改）
- **项目知识总索引**：[context/README.md](context/README.md)

## 目录结构

```text
.ai-workspace/
├── context/       本服领域知识、编码规范、业务模式、排障手册与验证 Profile
├── skills/        本服自建 Skill 真源（由安装器投影至宿主 .agents/ 与 .claude/）
├── scripts/       本服工作区校验、JUnit 报告门禁、本地运行时与回归脚本
├── templates/     本服标准资产骨架模板（如 GM 业务测试页四段式填空骨架）
├── workflows/     并行开发与发布恢复指南
├── commit.cmd     仅提交已手动暂存文件并推送
└── pull.cmd       干净工作树的 fast-forward 拉取
```

（单功能需求规格与任务账本已平铺于宿主根目录 `.ai-specs/`，不再嵌套在 `.ai-workspace/specs/` 下。）

## 快速开始

从宿主项目根 `server/` 执行：

```powershell
pwsh -NoProfile -File ./ai-sop.ps1 Verify
pwsh -NoProfile -File ./ai-sop.ps1 Doctor
pwsh -NoProfile -File ./ai-sop.ps1 Task -Operation Discover
```

纯问答或只读排查无需启动任务；准备修改代码、配置或文档时，由主会话执行 `Task Start` / `Resume`（默认 T2；T1/T3/T4 由人工显式指定）。

构建、测试与验证 Profile 用法见 [project-tooling.md](context/project-tooling.md)。

## 仓库边界与同步

- **本目录（`.ai-workspace`）**：`https://github.com/jitawangzi/ai-workspace.git`（分支 `main`），专供本服务端项目。
- **通用引擎（`.ai-sop`）**：`https://github.com/jitawangzi/agent-sop.git`，由宿主子模块与 `tools/ai-sop/ai-sop.lock.json` 共同固定版本，不在宿主直接修改。
- **技术栈层（`.ai-stack`）**：`https://github.com/jitawangzi/agent-sop-java-game.git`（分支 `main`），跨 Java 游戏服复用的通用规则、双轨验收方法论与 JVM 测试门禁（只读挂载；升级版本用 `ai-sop.ps1 SyncStack -StackRef main`，无参 `SyncStack` 在 detached HEAD 下仅刷新当前锁定提交投影）。
- **规格仓（`.ai-specs`）**：`https://github.com/jitawangzi/game_specs.git`（分支 `main`），根目录平铺、外层 `.gitignore` 已隔离，须独立同步任务与 `.artifacts/`；仅存放本服功能/平台资料，详见 [.ai-specs/README.md](../.ai-specs/README.md)。
- **宿主与协议仓**：宿主 `server.git` 与 `protocol/` 独立仓库不随本目录推送。

同步前先确认所在仓库并审阅暂存 diff，不要默认 `git add .`：

```powershell
git -C .ai-workspace status
git -C .ai-workspace add -- <本任务文件>
git -C .ai-workspace diff --cached
# 然后在目标仓库内执行 ./commit.cmd -Message "说明" 或普通 git commit / push；拉取用 ./pull.cmd
```

## 在新机器恢复完整工作区

1. 克隆宿主 `server.git` 与独立 `protocol.git`，核对本机 JDK 21、Maven、PowerShell 7 与可选外部兄弟目录 `../configs`、`../dic_generate`。
2. 克隆独立仓 `ai-workspace.git` 到 `.ai-workspace/`、克隆 `game_specs.git` 到 `.ai-specs/`。
3. 在宿主根执行一次 `pwsh -NoProfile -File ./ai-sop.ps1 Install`（一步自动初始化 `.ai-sop/` 子模块、按 `tools/ai-sop/ai-stack.lock.json` 恢复锁定版本 `.ai-stack/`、生成完整 `L1 → L2 → L3` 投影，并运行 `Verify` 与 `Doctor` 自检；若不慎先跑了 `Install` 才克隆 `.ai-workspace`，补跑一次 `./ai-sop.ps1 Update` 即可补齐 L3 Skill 投影）。
4. 按需运行 `pwsh -NoProfile -File ./ai-sop.ps1 Check` 与 `workspace-contract` 校验；客户端 Hook 按引擎 `HARNESS_ADAPTERS` 文档启用。
5. 跨机器续做任务须先在原处 `Suspend`，同步代码与 `.ai-specs` 后在接收处 `Resume`，不得复制本机 Session/Grant 权限文件。
