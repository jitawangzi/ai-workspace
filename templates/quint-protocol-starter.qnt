// 跨服高危协议 Quint 形式化规约起手模板（.ai-workspace/templates/quint-protocol-starter.qnt）
// 用途：在编写高危跨服/交易/竞拍/资产转移 Java 代码前，先形式化声明节点状态、在途消息袋 pendingMsgs、
// 取消墓碑 cancelledTxs、异步故障转换（含 COMMITTED_BUT_TIMEOUT、延迟旧消息晚到与发前崩溃）与安全不变量；
// 通过 check-quint-spec.ps1 校验后作为人工把关设计契约的数学附件。

module ProtocolStarter {
  pure val INITIAL_BALANCE: int = 100
  pure val TRANSFER_AMOUNT: int = 10
  pure val TX_IDS: Set[str] = Set("tx1", "tx2")

  var gameBalance: int
  var frozenEscrow: int
  var crossBalance: int
  var committedTxs: Set[str]
  var cancelledTxs: Set[str]
  var pendingMsgs: Set[str]
  var txCommitCount: str -> int
  var txStatus: str -> str

  action init = all {
    gameBalance' = INITIAL_BALANCE,
    frozenEscrow' = 0,
    crossBalance' = 0,
    committedTxs' = Set(),
    cancelledTxs' = Set(),
    pendingMsgs' = Set(),
    txCommitCount' = TX_IDS.mapBy(_ => 0),
    txStatus' = TX_IDS.mapBy(_ => "INIT"),
  }

  // 第一阶段：Game 节点冻结待转移资产并向网络投递在途消息
  action initiateTransfer(txId: str): bool = all {
    txStatus.get(txId) == "INIT",
    gameBalance >= TRANSFER_AMOUNT,
    gameBalance' = gameBalance - TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow + TRANSFER_AMOUNT,
    pendingMsgs' = pendingMsgs.union(Set(txId)),
    txStatus' = txStatus.set(txId, "IN_FLIGHT"),
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    cancelledTxs' = cancelledTxs,
    txCommitCount' = txCommitCount,
  }

  // 正常提交：Cross 节点消费在途消息幂等入账并向 Game 节点确认完成
  action commitSuccess(txId: str): bool = all {
    txStatus.get(txId) == "IN_FLIGHT",
    pendingMsgs.contains(txId),
    not(committedTxs.contains(txId)),
    not(cancelledTxs.contains(txId)),
    frozenEscrow >= TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow - TRANSFER_AMOUNT,
    crossBalance' = crossBalance + TRANSFER_AMOUNT,
    committedTxs' = committedTxs.union(Set(txId)),
    pendingMsgs' = pendingMsgs.exclude(Set(txId)),
    txCommitCount' = txCommitCount.set(txId, txCommitCount.get(txId) + 1),
    txStatus' = txStatus.set(txId, "CONFIRMED"),
    gameBalance' = gameBalance,
    cancelledTxs' = cancelledTxs,
  }

  // 经典分布式故障：Cross 节点消费在途消息真实提交入账，但调用方 Game 收到超时进入待对账态
  action commitButTimeout(txId: str): bool = all {
    txStatus.get(txId) == "IN_FLIGHT",
    pendingMsgs.contains(txId),
    not(committedTxs.contains(txId)),
    not(cancelledTxs.contains(txId)),
    frozenEscrow >= TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow - TRANSFER_AMOUNT,
    crossBalance' = crossBalance + TRANSFER_AMOUNT,
    committedTxs' = committedTxs.union(Set(txId)),
    pendingMsgs' = pendingMsgs.exclude(Set(txId)),
    txCommitCount' = txCommitCount.set(txId, txCommitCount.get(txId) + 1),
    txStatus' = txStatus.set(txId, "UNKNOWN_TIMEOUT"),
    gameBalance' = gameBalance,
    cancelledTxs' = cancelledTxs,
  }

  // 网络延迟超时：调用方先进入待对账态，但消息仍滞留于 pendingMsgs 随时晚到
  action delayTimeout(txId: str): bool = all {
    txStatus.get(txId) == "IN_FLIGHT",
    pendingMsgs.contains(txId),
    not(committedTxs.contains(txId)),
    txStatus' = txStatus.set(txId, "UNKNOWN_TIMEOUT"),
    pendingMsgs' = pendingMsgs,
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    cancelledTxs' = cancelledTxs,
    txCommitCount' = txCommitCount,
  }

  // 超时对账收敛 A：确认远端已提交后直接收敛为 CONFIRMED，绝不重复入账或误退款
  action reconcileConfirmed(txId: str): bool = all {
    txStatus.get(txId) == "UNKNOWN_TIMEOUT",
    committedTxs.contains(txId),
    txStatus' = txStatus.set(txId, "CONFIRMED"),
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    cancelledTxs' = cancelledTxs,
    pendingMsgs' = pendingMsgs,
    txCommitCount' = txCommitCount,
  }

  // 超时对账收敛 B：先写入远端取消墓碑 cancelledTxs，再安全回滚退款至 Game
  action reconcileRefundWithTombstone(txId: str): bool = all {
    txStatus.get(txId) == "UNKNOWN_TIMEOUT",
    not(committedTxs.contains(txId)),
    not(cancelledTxs.contains(txId)),
    frozenEscrow >= TRANSFER_AMOUNT,
    frozenEscrow' = frozenEscrow - TRANSFER_AMOUNT,
    gameBalance' = gameBalance + TRANSFER_AMOUNT,
    cancelledTxs' = cancelledTxs.union(Set(txId)),
    txStatus' = txStatus.set(txId, "REFUNDED"),
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    pendingMsgs' = pendingMsgs,
    txCommitCount' = txCommitCount,
  }

  // 退款后滞留旧消息晚到：被 cancelledTxs 墓碑拦截丢弃，绝不双花
  action rejectLateMessageAfterRefund(txId: str): bool = all {
    pendingMsgs.contains(txId),
    cancelledTxs.contains(txId),
    pendingMsgs' = pendingMsgs.exclude(Set(txId)),
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    cancelledTxs' = cancelledTxs,
    txCommitCount' = txCommitCount,
    txStatus' = txStatus,
  }

  // 终态滞留动作：全部事务收敛为终态且在途消息排空后允许空步推进
  action stutter = all {
    TX_IDS.forall(id => txStatus.get(id) == "CONFIRMED" or txStatus.get(id) == "REFUNDED"),
    pendingMsgs == Set(),
    gameBalance' = gameBalance,
    frozenEscrow' = frozenEscrow,
    crossBalance' = crossBalance,
    committedTxs' = committedTxs,
    cancelledTxs' = cancelledTxs,
    pendingMsgs' = pendingMsgs,
    txCommitCount' = txCommitCount,
    txStatus' = txStatus,
  }

  action step = {
    nondet txId = oneOf(TX_IDS)
    any {
      initiateTransfer(txId),
      commitSuccess(txId),
      commitButTimeout(txId),
      delayTimeout(txId),
      reconcileConfirmed(txId),
      reconcileRefundWithTombstone(txId),
      rejectLateMessageAfterRefund(txId),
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

  // 不变量：终态一致性（已确认必已提交；已退款必写墓碑且未提交）
  val InvTerminalConsistency =
    TX_IDS.forall(id =>
      (txStatus.get(id) != "CONFIRMED" or (committedTxs.contains(id) and not(cancelledTxs.contains(id))))
        and (txStatus.get(id) != "REFUNDED" or (cancelledTxs.contains(id) and not(committedTxs.contains(id)))))

  // 不变量：取消墓碑与已提交集合严格互斥（杜绝退款后晚到旧消息导致双花）
  val InvNoLateCommitAfterRefund =
    TX_IDS.forall(id => not(cancelledTxs.contains(id) and committedTxs.contains(id)))

  // 安全不变量（状态域、托管匹配与无死锁推进前提）
  val InvNoDeadlock =
    TX_IDS.forall(id => Set("INIT", "IN_FLIGHT", "UNKNOWN_TIMEOUT", "CONFIRMED", "REFUNDED").contains(txStatus.get(id)))
      and (frozenEscrow == TX_IDS.filter(id =>
        txStatus.get(id) == "IN_FLIGHT"
          or (txStatus.get(id) == "UNKNOWN_TIMEOUT" and not(committedTxs.contains(id)))
      ).size() * TRANSFER_AMOUNT)
      and TX_IDS.forall(id =>
        (txStatus.get(id) != "INIT" or gameBalance >= TRANSFER_AMOUNT)
          and (txStatus.get(id) != "IN_FLIGHT" or (pendingMsgs.contains(id) and frozenEscrow >= TRANSFER_AMOUNT))
          and (txStatus.get(id) != "UNKNOWN_TIMEOUT" or committedTxs.contains(id) or (not(cancelledTxs.contains(id)) and frozenEscrow >= TRANSFER_AMOUNT)))
}
