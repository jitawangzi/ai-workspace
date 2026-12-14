<!-- context-meta owner:jitawangzi reviewedAt:2026-12-14 expiresAt:2027-06 -->
# 游戏服务器逻辑专项审计（兼容索引）

本文件已随三层架构演进拆分为两层维护，保留本路径以兼容历史引用：

1. **第 2 层通用 17 项缺陷模式库（定义、正反例伪代码与严重度标准）**：[defect-catalog.md](../../.ai-stack/rules/defect-catalog.md)
2. **第 3 层本服具体类与校验点映射**：[defect-checkpoints.md](defect-checkpoints.md)

实际测试载体、覆盖边界和保存前崩溃验收见 [状态一致性验证](state-integrity-testing.md)；运行版本与发布恢复分别见 [运行目标证据](runtime-verification.md) 和 [发布与恢复](../workflows/release-recovery.md)。
