#requires -Version 7.0
# 校验 TC-DST-07：Quint 形式化规约双模式门禁与 check-design-contract.ps1（dst-target / quint-spec）正反例回归。
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
. (Join-Path $hostRoot '.ai-sop/scripts/path-identity.ps1')

function Assert-DstCheck([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Test-QuintCliUsable {
    $cmd = Get-Command 'quint' -ErrorAction SilentlyContinue
    if ($null -eq $cmd) { return $false }
    try {
        & $cmd.Source '--version' 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Test-DstContractRegression {
    $quintScript = Join-Path $PSScriptRoot 'check-quint-spec.ps1'
    $contractScript = Join-Path $PSScriptRoot 'check-design-contract.ps1'
    $starterQnt = Join-Path $aiRoot 'templates/quint-protocol-starter.qnt'
    $formalQnt = Join-Path $hostRoot '.ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt'
    $platformContract = Join-Path $hostRoot '.ai-specs/features/DeterministicSimulationPlatform/06_design_contract.md'

    $tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('dst-contract-test-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

        # 1. 正例：Quint 起手模板与跨服幂等转移正式规约通过校验（含墓碑互斥不变量 InvNoLateCommitAfterRefund），且如实披露 CLI 状态
        $starterOut = (& pwsh -NoProfile -File $quintScript -SpecPath $starterQnt 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $starterOut -match 'QUINT_CHECK_PASS' -and $starterOut -match 'invariants=5') "Starter Quint template must pass with 5 invariants: $starterOut"

        $formalOut = (& pwsh -NoProfile -File $quintScript -SpecPath $formalQnt -Invariants 'InvGlobalAssetConservation,InvNoDoubleSpend,InvTerminalConsistency,InvNoLateCommitAfterRefund,InvNoDeadlock' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $formalOut -match 'QUINT_CHECK_PASS' -and $formalOut -match 'invariants=5') "Formal cross_server_idempotent_transfer.qnt must pass with 5 invariants: $formalOut"

        $byContractOut = (& pwsh -NoProfile -File $quintScript -ContractPath $platformContract 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $byContractOut -match 'QUINT_CHECK_PASS' -and $byContractOut -match 'invariants=5') "check-quint-spec.ps1 -ContractPath must pass on platform 06_design_contract.md: $byContractOut"

        # 验证离线披露与 -RequireCli Fail-Closed 行为（与脚本一致通过 quint --version 退出码探测）
        $hasQuintCli = Test-QuintCliUsable
        if (-not $hasQuintCli) {
            Assert-DstCheck ($formalOut -match 'mode=STATIC_OFFLINE\s+cliStatus=CLI_NOT_INSTALLED') "Offline check must disclose mode=STATIC_OFFLINE cliStatus=CLI_NOT_INSTALLED: $formalOut"
            $reqCliOut = (& pwsh -NoProfile -File $quintScript -SpecPath $formalQnt -RequireCli 2>&1) | Out-String
            Assert-DstCheck ($LASTEXITCODE -ne 0 -and $reqCliOut -match 'QUINT_CLI_REQUIRED_BUT_MISSING') "Missing quint CLI with -RequireCli must fail-closed: $reqCliOut"
        } else {
            Assert-DstCheck ($formalOut -match 'mode=QUINT_CLI\s+cliStatus=CLI_AVAILABLE') "Installed quint CLI must report CLI_AVAILABLE: $formalOut"
        }

        # 2. 核心 4 类 + 扩展反例 Quint 畸形夹具必须全部硬拦截
        $malformedBlocked = 0

        # 2.1 缺失 module 声明
        $qMissingModule = Join-Path $tempRoot 'missing_module.qnt'
        [IO.File]::WriteAllText($qMissingModule, "var x: int`naction init = { x' = 0 }`naction step = { x' = x }`nval InvOk = x >= 0`n", [Text.UTF8Encoding]::new($false))
        $out1 = (& pwsh -NoProfile -File $quintScript -SpecPath $qMissingModule 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $out1 -match 'QUINT_MISSING_MODULE_DECLARATION') "Missing module declaration must fail: $out1"
        $malformedBlocked++

        # 2.2 括号不平衡
        $qUnbalanced = Join-Path $tempRoot 'unbalanced.qnt'
        [IO.File]::WriteAllText($qUnbalanced, "module Broken {`n  var x: int`n  action init = { x' = 0`n  action step = { x' = x }`n  val InvOk = x >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        $out2 = (& pwsh -NoProfile -File $quintScript -SpecPath $qUnbalanced 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $out2 -match 'QUINT_UNBALANCED_DELIMITERS') "Unbalanced delimiters must fail: $out2"
        $malformedBlocked++

        # 2.3 缺失要求声明的不变量
        $qMissingInv = Join-Path $tempRoot 'missing_inv.qnt'
        [IO.File]::WriteAllText($qMissingInv, "module MissingInv {`n  var x: int`n  action init = { x' = 0 }`n  action step = { x' = x }`n  val InvPresent = x >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        $out3 = (& pwsh -NoProfile -File $quintScript -SpecPath $qMissingInv -Invariants 'InvRequiredButAbsent' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $out3 -match 'QUINT_MISSING_INVARIANT') "Missing required invariant must fail: $out3"
        $malformedBlocked++

        # 2.4 空壳恒真不变量（含同行 '}'、嵌套括号、not(false)、反射等式 x == x、纯常量比较 1 < 2）
        $trivialVariants = @(
            "module T1 { var x: int action init = { x' = 0 } action step = { x' = x } val InvStub = true }",
            "module T2 { var x: int`n action init = { x' = 0 }`n action step = { x' = x }`n val InvStub = ((true))`n}",
            "module T3 { var x: int`n action init = { x' = 0 }`n action step = { x' = x }`n val InvStub = not(false)`n}",
            "module T4 { var x: int`n action init = { x' = 0 }`n action step = { x' = x }`n val InvStub = x == x`n}",
            "module T5 { var x: int`n action init = { x' = 0 }`n action step = { x' = x }`n val InvStub = 1 < 2 and true`n}"
        )
        for ($ti = 0; $ti -lt $trivialVariants.Count; $ti++) {
            $qTriv = Join-Path $tempRoot "trivial_inv_$ti.qnt"
            [IO.File]::WriteAllText($qTriv, $trivialVariants[$ti], [Text.UTF8Encoding]::new($false))
            $tOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qTriv -Invariants 'InvStub' 2>&1) | Out-String
            Assert-DstCheck ($LASTEXITCODE -ne 0 -and $tOut -match 'QUINT_TRIVIAL_INVARIANT') "Trivial invariant variant #$ti must fail: $tOut"
        }
        $malformedBlocked++

        Assert-DstCheck ($malformedBlocked -eq 4) "Expected 4 core malformed Quint categories blocked, got $malformedBlocked"

        # 2.5 扩展静态防线：非法 const 赋值、未闭合块注释 /*、action 内部局部 val 伪装顶层不变量
        $qBadConst = Join-Path $tempRoot 'bad_const.qnt'
        [IO.File]::WriteAllText($qBadConst, "module BadConst {`n  const MAX: int = 10`n  var x: int`n  action init = { x' = 0 }`n  action step = { x' = x }`n  val InvOk = x <= MAX`n}`n", [Text.UTF8Encoding]::new($false))
        $constOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qBadConst 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $constOut -match 'QUINT_INVALID_CONST_ASSIGNMENT') "Invalid Quint const assignment must fail: $constOut"

        $qUnclosedComment = Join-Path $tempRoot 'unclosed_comment.qnt'
        [IO.File]::WriteAllText($qUnclosedComment, "module BadComment {`n  /* unclosed`n  var x: int`n  action init = { x' = 0 }`n  action step = { x' = x }`n  val InvOk = x >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        $commOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qUnclosedComment 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $commOut -match 'QUINT_UNCLOSED_BLOCK_COMMENT') "Unclosed block comment must fail: $commOut"

        $qLocalValOnly = Join-Path $tempRoot 'local_val_only.qnt'
        [IO.File]::WriteAllText($qLocalValOnly, "module LocalValOnly {`n  var x: int`n  action init = { x' = 0 }`n  action step = { val InvFake = x >= 0`n    x' = x }`n}`n", [Text.UTF8Encoding]::new($false))
        $localOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qLocalValOnly -Invariants 'InvFake' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $localOut -match 'QUINT_MISSING_INVARIANT') "Local val inside action must NOT satisfy top-level invariant requirement: $localOut"

        # 3. 合法 dst-target + quint-spec + 三表契约正例通过
        $validTables = @'

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | IDLE | Open | TEST | ACTIVE | 0 | BR-01 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 确定性 | Run1(s) == Run2(s) | SimTraceRecorder | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 冷读 |
|---|---|---|---|---|---|---|
| `PFS-01` | SimulatedDB | 内存字节 | 00:00/05:00 | N/A | 断电丢未提交 | CborSnappyUtil |
'@
        $validDstContract = Join-Path $tempRoot 'valid_dst_06.md'
        $validDstBody = @"
# Valid DST Contract
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.DeterministicSimulationPlatformTest","defaultSeeds":500,"crossRpcSeeds":300,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
<!-- quint-spec: {"specFiles":[".ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt"],"invariants":["InvGlobalAssetConservation"]} -->
$validTables
"@
        [IO.File]::WriteAllText($validDstContract, $validDstBody, [Text.UTF8Encoding]::new($false))
        $validContractOut = (& pwsh -NoProfile -File $contractScript -ContractPath $validDstContract -StrictStructuredTables 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $validContractOut -match 'DESIGN_CONTRACT_CHECK_PASS') "Valid dst-target + quint-spec contract must pass: $validContractOut"

        # 4. 核心 6 类 + 扩展 dst-target / quint-spec 非法元数据夹具必须全部硬拦截
        $invalidMetaBlocked = 0

        # 4.1 重复 dst-target 块
        $cDupDst = Join-Path $tempRoot 'dup_dst_06.md'
        $dupDstBody = @"
# Dup DST
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.DemoTest","defaultSeeds":100,"crossRpcSeeds":100,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.Demo2Test","defaultSeeds":100,"crossRpcSeeds":100,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
$validTables
"@
        [IO.File]::WriteAllText($cDupDst, $dupDstBody, [Text.UTF8Encoding]::new($false))
        $mOut1 = (& pwsh -NoProfile -File $contractScript -ContractPath $cDupDst 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut1 -match 'DUPLICATE_DST_TARGET') "Duplicate dst-target must fail: $mOut1"
        $invalidMetaBlocked++

        # 4.2 非法 suiteClass（非具体 Java FQCN）
        $cBadFqcn = Join-Path $tempRoot 'bad_fqcn_06.md'
        $badFqcnBody = @"
# Bad FQCN
<!-- dst-target: {"suiteClass":"NotAFqcnClass","defaultSeeds":100,"crossRpcSeeds":100,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
$validTables
"@
        [IO.File]::WriteAllText($cBadFqcn, $badFqcnBody, [Text.UTF8Encoding]::new($false))
        $mOut2 = (& pwsh -NoProfile -File $contractScript -ContractPath $cBadFqcn 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut2 -match 'INVALID_DST_SUITE_CLASS') "Invalid suiteClass FQCN must fail: $mOut2"
        $invalidMetaBlocked++

        # 4.3 defaultSeeds <= 0
        $cBadSeeds = Join-Path $tempRoot 'bad_seeds_06.md'
        $badSeedsBody = @"
# Bad Seeds
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.DemoTest","defaultSeeds":0,"crossRpcSeeds":100,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
$validTables
"@
        [IO.File]::WriteAllText($cBadSeeds, $badSeedsBody, [Text.UTF8Encoding]::new($false))
        $mOut3 = (& pwsh -NoProfile -File $contractScript -ContractPath $cBadSeeds 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut3 -match 'INVALID_DST_DEFAULT_SEEDS') "Non-positive defaultSeeds must fail: $mOut3"
        $invalidMetaBlocked++

        # 4.4 quint-spec 路径越界（含 ..），同时核验 check-design-contract.ps1 与 check-quint-spec.ps1 -ContractPath 直调均拦截
        $cPathTraversal = Join-Path $tempRoot 'path_traversal_06.md'
        $pathTravBody = @"
# Path Traversal
<!-- quint-spec: {"specFiles":["../outside/evil.qnt"],"invariants":["InvOk"]} -->
$validTables
"@
        [IO.File]::WriteAllText($cPathTraversal, $pathTravBody, [Text.UTF8Encoding]::new($false))
        $mOut4 = (& pwsh -NoProfile -File $contractScript -ContractPath $cPathTraversal 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut4 -match 'INVALID_QUINT_SPEC_PATH_TRAVERSAL') "Path traversal in quint-spec must fail check-design-contract: $mOut4"
        $qDirectTravOut = (& pwsh -NoProfile -File $quintScript -ContractPath $cPathTraversal 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $qDirectTravOut -match 'INVALID_QUINT_SPEC_PATH_TRAVERSAL') "Path traversal in quint-spec must fail direct check-quint-spec -ContractPath: $qDirectTravOut"
        $invalidMetaBlocked++

        # 4.5 quint-spec 指向不存在的 .qnt 文件
        $cMissingQnt = Join-Path $tempRoot 'missing_qnt_06.md'
        $missingQntBody = @"
# Missing Qnt
<!-- quint-spec: {"specFiles":[".ai-specs/features/DeterministicSimulationPlatform/models/does_not_exist.qnt"],"invariants":["InvOk"]} -->
$validTables
"@
        [IO.File]::WriteAllText($cMissingQnt, $missingQntBody, [Text.UTF8Encoding]::new($false))
        $mOut5 = (& pwsh -NoProfile -File $contractScript -ContractPath $cMissingQnt 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut5 -match 'QUINT_SPEC_FILE_NOT_FOUND') "Missing .qnt target file must fail: $mOut5"
        $invalidMetaBlocked++

        # 4.6 含未填充 TODO_CONTRACT_ 占位符
        $cPlaceholder = Join-Path $tempRoot 'placeholder_06.md'
        $placeholderBody = @"
# Placeholder
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.DemoTest","defaultSeeds":100,"crossRpcSeeds":100,"lincheckTargetClasses":["cn.game.games.net.game.helper.PlayerSaveCoordinator"],"replayProperty":"dst.replay.seed"} -->
TODO_CONTRACT_FILL_LATER
$validTables
"@
        [IO.File]::WriteAllText($cPlaceholder, $placeholderBody, [Text.UTF8Encoding]::new($false))
        $mOut6 = (& pwsh -NoProfile -File $contractScript -ContractPath $cPlaceholder 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $mOut6 -match 'UNRESOLVED_CONTRACT_PLACEHOLDER') "Unresolved TODO_CONTRACT_ placeholder must fail: $mOut6"
        $invalidMetaBlocked++

        Assert-DstCheck ($invalidMetaBlocked -eq 6) "Expected 6 core invalid metadata cases blocked, got $invalidMetaBlocked"

        # 4.7 扩展元数据边界：重复 quint-spec（直调 check-quint-spec -ContractPath 拦截）、crossRpcSeeds<=0、空 lincheckTargetClasses、非法 replayProperty
        $cDupQuint = Join-Path $tempRoot 'dup_quint_06.md'
        $dupQuintBody = @"
# Dup Quint
<!-- quint-spec: {"specFiles":[".ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt"],"invariants":["InvGlobalAssetConservation"]} -->
<!-- quint-spec: {"specFiles":[".ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt"],"invariants":["InvNoDoubleSpend"]} -->
$validTables
"@
        [IO.File]::WriteAllText($cDupQuint, $dupQuintBody, [Text.UTF8Encoding]::new($false))
        $dupQOut = (& pwsh -NoProfile -File $quintScript -ContractPath $cDupQuint 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $dupQOut -match 'DUPLICATE_QUINT_SPEC') "Duplicate quint-spec must fail direct check-quint-spec -ContractPath: $dupQOut"

        $cBadCross = Join-Path $tempRoot 'bad_cross_06.md'
        [IO.File]::WriteAllText($cBadCross, "# Bad Cross`n<!-- dst-target: {`"suiteClass`":`"cn.game.games.core.dst.DemoTest`",`"defaultSeeds`":100,`"crossRpcSeeds`":0,`"lincheckTargetClasses`":[`"cn.game.games.net.game.helper.PlayerSaveCoordinator`"],`"replayProperty`":`"dst.replay.seed`"} -->`n$validTables", [Text.UTF8Encoding]::new($false))
        $badCrossOut = (& pwsh -NoProfile -File $contractScript -ContractPath $cBadCross 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $badCrossOut -match 'INVALID_DST_CROSS_RPC_SEEDS') "Non-positive crossRpcSeeds must fail: $badCrossOut"

        $cEmptyLincheck = Join-Path $tempRoot 'empty_lincheck_06.md'
        [IO.File]::WriteAllText($cEmptyLincheck, "# Empty Lincheck`n<!-- dst-target: {`"suiteClass`":`"cn.game.games.core.dst.DemoTest`",`"defaultSeeds`":100,`"crossRpcSeeds`":100,`"lincheckTargetClasses`":[],`"replayProperty`":`"dst.replay.seed`"} -->`n$validTables", [Text.UTF8Encoding]::new($false))
        $emptyLcOut = (& pwsh -NoProfile -File $contractScript -ContractPath $cEmptyLincheck 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $emptyLcOut -match 'INVALID_DST_LINCHECK_TARGETS') "Empty lincheckTargetClasses must fail: $emptyLcOut"

        $cBadReplayProp = Join-Path $tempRoot 'bad_replay_prop_06.md'
        [IO.File]::WriteAllText($cBadReplayProp, "# Bad ReplayProp`n<!-- dst-target: {`"suiteClass`":`"cn.game.games.core.dst.DemoTest`",`"defaultSeeds`":100,`"crossRpcSeeds`":100,`"lincheckTargetClasses`":[`"cn.game.games.net.game.helper.PlayerSaveCoordinator`"],`"replayProperty`":`"bad;prop`"} -->`n$validTables", [Text.UTF8Encoding]::new($false))
        $badRpOut = (& pwsh -NoProfile -File $contractScript -ContractPath $cBadReplayProp 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $badRpOut -match 'INVALID_DST_REPLAY_PROPERTY') "Invalid replayProperty charset must fail: $badRpOut"

        # 5. 向后兼容：全仓库所有真实 06_design_contract.md 必须继续通过校验，且 strictVerified >= 2
        $repoAllOut = (& pwsh -NoProfile -File $contractScript 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $repoAllOut -match 'DESIGN_CONTRACT_CHECK_PASS:\s*scanned=\d+\s+strictVerified=(\d+)') "All existing repository 06_design_contract.md must remain valid: $repoAllOut"
        Assert-DstCheck ([int]$Matches[1] -ge 2) "Expected at least 2 strictVerified design contracts in repo, got $($Matches[1])"

        # 5b. Batch B: Quint 不变量包含 .type / .run 成员访问不得被顶层关键字扫描误截断
        $qMemberAccess = Join-Path $tempRoot 'member_access_type_run.qnt'
        [IO.File]::WriteAllText($qMemberAccess, "module MemberAccessOk {`n  var order: { kind: int, run: int, type: int }`n  action init = { order' = { kind: 1, run: 1, type: 1 } }`n  action step = { order' = order }`n  val InvTypeAndRun = order.type >= 1 and order.run >= 1`n}`n", [Text.UTF8Encoding]::new($false))
        $memOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qMemberAccess -Invariants 'InvTypeAndRun' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $memOut -match 'QUINT_CHECK_PASS') "Member access .type/.run inside Quint invariant must not truncate expression: $memOut"

        # 5c. R2-B: Quint 大小写敏感、all { true } 空壳拦截、-MaxSteps<=0 拦截及 -HostRoot 兼容参数
        $qCaseAndAll = Join-Path $tempRoot 'trivial_all.qnt'
        [IO.File]::WriteAllText($qCaseAndAll, "module TrivialAll {`n  var x: int`n  action init = { x' = 0 }`n  action step = { x' = x }`n  val InvAll = all { true }`n}`n", [Text.UTF8Encoding]::new($false))
        $allTrivOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qCaseAndAll -Invariants 'InvAll' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $allTrivOut -match 'QUINT_TRIVIAL_INVARIANT') "Quint 'all { true }' must be rejected as trivial: $allTrivOut"

        $qLowerInv = Join-Path $tempRoot 'lower_inv.qnt'
        [IO.File]::WriteAllText($qLowerInv, "module LowerInv {`n  var x: int`n  action init = { x' = 0 }`n  action step = { x' = x }`n  val invOnly = x >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        $lowerOut = (& pwsh -NoProfile -File $quintScript -SpecPath $qLowerInv 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $lowerOut -match 'QUINT_MISSING_INVARIANT') "Lowercase val invOnly must not satisfy case-sensitive Inv* discovery: $lowerOut"

        $badStepsOut = (& pwsh -NoProfile -File $quintScript -SpecPath $formalQnt -MaxSteps 0 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -ne 0 -and $badStepsOut -match 'QUINT_INVALID_MAX_STEPS') "Non-positive -MaxSteps must fail: $badStepsOut"

        $hostRootCompatOut = (& pwsh -NoProfile -File $quintScript -ContractPath $platformContract -HostRoot $hostRoot 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $hostRootCompatOut -match 'QUINT_CHECK_PASS') "check-quint-spec.ps1 must accept -HostRoot parameter cleanly: $hostRootCompatOut"

        # 5d. R3 D5-LOW-01: 多文件 Quint 规约支持分散在不同 .qnt 中的不变量联合校验
        $qMultiA = Join-Path $tempRoot 'multi_a.qnt'
        $qMultiB = Join-Path $tempRoot 'multi_b.qnt'
        [IO.File]::WriteAllText($qMultiA, "module MultiA {`n  var a: int`n  action init = { a' = 0 }`n  action step = { a' = a }`n  val InvA = a >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($qMultiB, "module MultiB {`n  var b: int`n  action init = { b' = 0 }`n  action step = { b' = b }`n  val InvB = b >= 0`n}`n", [Text.UTF8Encoding]::new($false))
        $multiOut = (& pwsh -NoProfile -File $quintScript -SpecPath "$qMultiA,$qMultiB" -Invariants 'InvA,InvB' 2>&1) | Out-String
        Assert-DstCheck ($LASTEXITCODE -eq 0 -and $multiOut -match 'QUINT_CHECK_PASS' -and $multiOut -match 'files=2\s+invariants=2') "Multi-file Quint specs with disjoint invariants must pass: $multiOut"

        Write-Output "DST_CONTRACT_TESTS_PASS: malformedQuintBlocked=$malformedBlocked invalidMetadataBlocked=$invalidMetaBlocked"
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            $physical = Resolve-PhysicalPathIdentity $tempRoot
            $sysTemp = (Resolve-PhysicalPathIdentity ([IO.Path]::GetTempPath())).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
            if ($physical.StartsWith($sysTemp, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $physical) -like 'dst-contract-test-*') {
                Remove-Item -LiteralPath $physical -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Test-DstContractRegression
