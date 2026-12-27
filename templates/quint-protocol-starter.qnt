// 跨服高危协议 Quint 形式化规约起手模板（.ai-workspace/templates/quint-protocol-starter.qnt）
// 用途：在编写高危跨服/交易/竞拍/资产转移 Java 代码前，先形式化声明节点状态、异步故障转换（含 COMMITTED_BUT_TIMEOUT）
// 与必须永真的安全不变量；通过 check-quint-spec.ps1 校验后作为人工把关设计契约的数学附件。

module ProtocolStarter {
  pure val INITIAL_BALANCE: int = 100
  pure val TRANSFER_AMOUNT: int = 10
  pure val TX_IDS: Set[str] = Set("tx1", "tx2")

  var gameBalance: int
  var frozenEscrow: int
  var crossBalance: int
  var committedTxs: Set[str]
  var txCommitCount: str -> int
  var txStatus: str -> str

  action init = all {
    gameBalance' = INITIAL_BALANCE,
    frozenEscrow' = 0,
    crossBalance' = 0,
    committedTxs' = Set(),
    txCommitCount' = TX_IDS.mapBy(_ => 0),
    txStatus' = TX_IDS.mapBy(_ => "INIT"),
  }

  // 第一阶段：Game 节点冻结待转移资产并进入在途态
  action initiateTransfer(txId: str): bool = all {
    txStatus.get(txId) == "INIT",
    gameBalance >= TRANSFER_AMOUNT,
    gameBalance' = gameBalance - TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow + TRANSFER_AMOUNT,
    txStatus' = txStatus.set(txId, "IN_FLIGHT"),
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    txCommitCount' = txCommitCount,
  }

  // 正常提交：Cross 节点幂等入账并向 Game 节点确认完成
  action commitSuccess(txId: str): bool = all {
    txStatus.get(txId) == "IN_FLIGHT",
    not(committedTxs.contains(txId)),
    frozenEscrow >= TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow - TRANSFER_AMOUNT,
    crossBalance' = crossBalance + TRANSFER_AMOUNT,
    committedTxs' = committedTxs.union(Set(txId)),
    txCommitCount' = txCommitCount.set(txId, txCommitCount.get(txId) + 1),
    txStatus' = txStatus.set(txId, "CONFIRMED"),
    gameBalance' = gameBalance,
  }

  // 经典分布式故障：Cross 节点真实提交入账，但调用方 Game 收到超时进入待对账态
  action commitButTimeout(txId: str): bool = all {
    txStatus.get(txId) == "IN_FLIGHT",
    not(committedTxs.contains(txId)),
    frozenEscrow >= TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow - TRANSFER_AMOUNT,
    crossBalance' = crossBalance + TRANSFER_AMOUNT,
    committedTxs' = committedTxs.union(Set(txId)),
    txCommitCount' = txCommitCount.set(txId, txCommitCount.get(txId) + 1),
    txStatus' = txStatus.set(txId, "UNKNOWN_TIMEOUT"),
    gameBalance' = gameBalance,
  }

  // 超时对账收敛：确认远端已提交后直接收敛为 CONFIRMED，绝不重复入账或误退款
  action reconcileConfirmed(txId: str): bool = all {
    txStatus.get(txId) == "UNKNOWN_TIMEOUT",
    committedTxs.contains(txId),
    txStatus' = txStatus.set(txId, "CONFIRMED"),
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    txCommitCount' = txCommitCount,
  }

  // 终态滞留动作：全部事务收敛为终态后允许空步推进，避免模型检验误报终态死锁
  action stutter = all {
    TX_IDS.forall(id => txStatus.get(id) == "CONFIRMED"),
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    txCommitCount' = txCommitCount,
    txStatus' = txStatus,
  }

  action step = {
    nondet txId = oneOf(TX_IDS)
    any {
      initiateTransfer(txId),
      commitSuccess(txId),
      commitButTimeout(txId),
      reconcileConfirmed(txId),
      stutter,
    }
  }

  // 不变量：全服资产总账守恒且各账户非负
  val InvGlobalAssetConservation =
    gameBalance >= 0 and frozenEscrow >= 0 and crossBalance >= 0
      and (gameBalance + frozenEscrow + crossBalance == INITIAL_BALANCE)

  // 不变量：同一幂等事务键至多入账一次（零双花）
  val InvNoDoubleSpend =
    TX_IDS.forall(id => txCommitCount.get(id) <= 1)

  // 不变量：终态一致性（已确认必已提交）
  val InvTerminalConsistency =
    TX_IDS.forall(id => txStatus.get(id) != "CONFIRMED" or committedTxs.contains(id))

  // 安全不变量（状态域与托管可达性，非时态活性 <>）：所有事务处于合法状态且托管余额精确匹配在途未提交笔数
  val InvNoDeadlock =
    TX_IDS.forall(id => Set("INIT", "IN_FLIGHT", "UNKNOWN_TIMEOUT", "CONFIRMED").contains(txStatus.get(id)))
      and (frozenEscrow == TX_IDS.filter(id =>
        txStatus.get(id) == "IN_FLIGHT"
          or (txStatus.get(id) == "UNKNOWN_TIMEOUT" and not(committedTxs.contains(id)))
      ).size() * TRANSFER_AMOUNT)
}
