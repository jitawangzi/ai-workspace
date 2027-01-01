#requires -Version 7.0
# 校验 T4 动态分级零缺陷聚合门禁（run-t4-zero-bug-gate.ps1）的契约特征强绑、Fail-Closed 拦截与模拟全链执行正反例。
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$gateScript = Join-Path $PSScriptRoot 'run-t4-zero-bug-gate.ps1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('t4-zero-bug-gate-test-' + [guid]::NewGuid().ToString('N'))
$savedSpecDir = $env:AI_SOP_SPEC_DIR

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    # 1. 缺失 AI_SOP_SPEC_DIR 且无显式参数必须 fail-closed
    $env:AI_SOP_SPEC_DIR = ''
    $noEnvOut = (& pwsh -NoProfile -File $gateScript -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noEnvOut -match 'T4_GATE_SPEC_DIR_MISSING') "Missing AI_SOP_SPEC_DIR must fail: $noEnvOut"

    # 准备一份简单无状态合规契约（仅需 arch-guard + mutation-gate）
    $simpleDir = Join-Path $tempRoot 'simple'
    New-Item -ItemType Directory -Path $simpleDir -Force | Out-Null
    $simpleContract = Join-Path $simpleDir '06_design_contract.md'
    $simpleBody = @'
# Simple T4 Contract
<!-- mutation-target: {"targetClasses":["cn.game.games.net.game.module.demo.DemoHandler"],"testClasses":["cn.game.games.net.game.module.demo.DemoTest"],"acceptanceModuleIds":["0x55"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | READY | DemoRename | 名称合法 | RENAMED | 0 | BR-01 |
| `STM-02` | READY | DemoRename | 名称非法 | READY | 1001 | EX-01 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 状态 | 名称符合长度约束 | WhiteBox | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | DemoModule | 定时快照 | 无 | 无 | 快照回滚 | `PlayerAllInfo全量 + 写协议Response回传` | CborSnappyUtil |
'@
    [IO.File]::WriteAllText($simpleContract, $simpleBody, [Text.UTF8Encoding]::new($false))

    # 2. 反例：漏声明 mutation-target 必须硬拦截
    $noMutFile = Join-Path $tempRoot 'no_mut_06.md'
    $noMutBody = ($simpleBody -replace '<!-- mutation-target:.*?-->', '')
    [IO.File]::WriteAllText($noMutFile, $noMutBody, [Text.UTF8Encoding]::new($false))
    $noMutOut = (& pwsh -NoProfile -File $gateScript -ContractPath $noMutFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noMutOut -match 'T4_GATE_MUTATION_TARGET_MISSING') "Missing mutation-target must fail: $noMutOut"

    # 3. 反例：enforceZeroCriticalSurvivors=false 必须硬拦截
    $weakMutFile = Join-Path $tempRoot 'weak_mut_06.md'
    [IO.File]::WriteAllText($weakMutFile, ($simpleBody -replace '"enforceZeroCriticalSurvivors":true', '"enforceZeroCriticalSurvivors":false'), [Text.UTF8Encoding]::new($false))
    $weakMutOut = (& pwsh -NoProfile -File $gateScript -ContractPath $weakMutFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $weakMutOut -match 'T4_GATE_CRITICAL_SURVIVORS_NOT_ENFORCED') "enforceZeroCriticalSurvivors=false must fail: $weakMutOut"

    # 4. 反例：缺失 PFS-* 客户端同步契约列必须硬拦截
    $noSyncFile = Join-Path $tempRoot 'no_sync_06.md'
    $noSyncBody = ($simpleBody -replace '\| 客户端同步契约 \| 冷读 \|', '| 冷读 |') -replace '\|---\|---\|---\|---\|---\|---\|---\|---\|', '|---|---|---|---|---|---|---|' -replace '\| `PlayerAllInfo全量 \+ 写协议Response回传` \| CborSnappyUtil \|', '| CborSnappyUtil |'
    [IO.File]::WriteAllText($noSyncFile, $noSyncBody, [Text.UTF8Encoding]::new($false))
    $noSyncOut = (& pwsh -NoProfile -File $gateScript -ContractPath $noSyncFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noSyncOut -match 'MISSING_PFS_CLIENT_SYNC_COLUMN') "Missing client sync column must fail in T4 gate: $noSyncOut"

    # 5. 反例：多状态跨周期契约（STM>=3 且含限购/跨天）漏声明 pbt-target 必须硬拦截
    $statefulNoPbtFile = Join-Path $tempRoot 'stateful_no_pbt_06.md'
    $statefulNoPbtBody = @'
# Stateful T4 Contract Missing PBT
<!-- mutation-target: {"targetClasses":["cn.game.games.net.game.module.shop.ShopHandler"],"testClasses":["cn.game.games.net.game.module.shop.ShopTest"],"acceptanceModuleIds":["0x15"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | ShopBuy | 货币充足 | BOUGHT | 0 | BR-01 |
| `STM-02` | MAX | ShopBuy | 达到限购上限 | MAX | 1002 | EX-01 |
| `STM-03` | OLD_DAY | ShopBuy | 跨天自愈重置后购买 | BOUGHT | 0 | BR-02 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 资产 | delta == -price | assertResourceDelta | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | ShopModule | 定时快照 | 00:00 NewDay | 写前自愈 | 快照回滚 | `PlayerAllInfo全量 + Response` | CborSnappyUtil |
'@
    [IO.File]::WriteAllText($statefulNoPbtFile, $statefulNoPbtBody, [Text.UTF8Encoding]::new($false))
    $statefulNoPbtOut = (& pwsh -NoProfile -File $gateScript -ContractPath $statefulNoPbtFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $statefulNoPbtOut -match 'T4_GATE_PBT_TARGET_REQUIRED_FOR_STATEFUL_CONTRACT') "Stateful cyclic contract without pbt-target must fail: $statefulNoPbtOut"

    # 6. 反例：跨服/异步锁 PFS-* 漏声明 dst-target / quint-spec 必须硬拦截
    $crossNoDstFile = Join-Path $tempRoot 'cross_no_dst_06.md'
    $crossNoDstBody = ($simpleBody -replace '快照回滚', '跨服 CrossServer RPC 超时幂等对账')
    [IO.File]::WriteAllText($crossNoDstFile, $crossNoDstBody, [Text.UTF8Encoding]::new($false))
    $crossNoDstOut = (& pwsh -NoProfile -File $gateScript -ContractPath $crossNoDstFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $crossNoDstOut -match 'T4_GATE_DST_TARGET_REQUIRED_FOR_ASYNC_OR_CROSS') "Cross-server/async contract without dst-target/quint-spec must fail: $crossNoDstOut"

    # 7. 反例：-RequireSpecGrill 时缺失 spec-grill 块必须硬拦截
    $noGrillOut = (& pwsh -NoProfile -File $gateScript -ContractPath $simpleContract -RequireSpecGrill -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noGrillOut -match 'MISSING_SPEC_GRILL_METADATA') "Missing spec-grill must fail under -RequireSpecGrill: $noGrillOut"

    # 8. 正例：简单无状态契约通过 AI_SOP_SPEC_DIR 自动定位并生成最小 2 门禁计划
    $env:AI_SOP_SPEC_DIR = $simpleDir
    $simplePlanOut = (& pwsh -NoProfile -File $gateScript -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $simplePlanOut -match 'T4_ZERO_BUG_GATE_PLAN_READY: feature=simple gates=arch-guard,mutation-gate') "Simple T4 plan failed: $simplePlanOut"

    # 准备隔离 mock 子门禁目录，验证真实串联执行与失败阻断行为
    $mockScriptsDir = Join-Path $tempRoot 'mock-scripts'
    New-Item -ItemType Directory -Path $mockScriptsDir -Force | Out-Null
    $callLogPath = Join-Path $tempRoot 'mock-calls.log'

    $writeMock = {
        param([string]$FileName, [string]$Tag, [int]$ExitCode = 0)
        $body = @"
param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)
Add-Content -LiteralPath '$callLogPath' -Value ("$Tag|" + (`$Rest -join ' '))
if ($ExitCode -ne 0) {
    Write-Error "${Tag}_SIMULATED_FAILURE"
    exit $ExitCode
}
Write-Output "${Tag}_OK"
exit 0
"@
        [IO.File]::WriteAllText((Join-Path $mockScriptsDir $FileName), $body, [Text.UTF8Encoding]::new($false))
    }

    & $writeMock 'run-arch-guard.ps1' 'ARCH' 0
    & $writeMock 'run-mutation-gate.ps1' 'MUTATION' 0
    & $writeMock 'run-stateful-pbt.ps1' 'PBT' 0
    & $writeMock 'run-dst-gate.ps1' 'DST' 0
    & $writeMock 'run-exploit-gate.ps1' 'EXPLOIT' 0
    & $writeMock 'check-quint-spec.ps1' 'QUINT' 0

    # 9. 正例：全特征复杂契约（spec-grill + mutation + pbt + dst + exploit）按序跑通全部 5 道门禁
    $fullDir = Join-Path $tempRoot 'FullFeature'
    New-Item -ItemType Directory -Path $fullDir -Force | Out-Null
    $fullContract = Join-Path $fullDir '06_design_contract.md'
    $fullBody = @'
# Full Zero-Bug T4 Contract
<!-- spec-grill: {"checkedItems":10,"resolvedQuestions":4,"status":"PASSED"} -->
<!-- mutation-target: {"targetClasses":["cn.game.games.net.game.module.shop.ShopHandler"],"testClasses":["cn.game.games.net.game.module.shop.ShopTest"],"acceptanceModuleIds":["0x15"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->
<!-- pbt-target: {"testClasses":["cn.game.games.net.game.module.shop.ShopStatefulPbtTest"],"minTrials":25,"stepsPerTrial":40,"requireClientViewOracle":true} -->
<!-- dst-target: {"suiteClass":"cn.game.games.core.dst.DeterministicSimulationPlatformTest","defaultSeeds":50,"crossRpcSeeds":30,"lincheckTargetClasses":["cn.game.core.async.ActorMailbox"],"replayProperty":"dst.replay.seed"} -->
<!-- exploit-target: {"moduleIds":["0x15"],"fuzzerTestClasses":["cn.game.games.core.guard.exploit.ExploitRedTeamPlatformTest"],"vectors":["EXP-01","EXP-02","EXP-03","EXP-08"]} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | ShopBuy | 货币充足 | BOUGHT | 0 | BR-01 |
| `STM-02` | MAX | ShopBuy | 达到限购上限 | MAX | 1002 | EX-01 |
| `STM-03` | OLD_DAY | ShopBuy | 跨天自愈重置后购买 | BOUGHT | 0 | BR-02 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 资产 | delta == -price | assertResourceDelta | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | ShopModule | 跨服同步 + 主表快照 | 00:00 NewDay | 写前自愈 | CrossServer RPC 幂等重试 | `PlayerAllInfo全量 + 主动ShopPush` | CborSnappyUtil |
'@
    [IO.File]::WriteAllText($fullContract, $fullBody, [Text.UTF8Encoding]::new($false))
    $fullOut = (& pwsh -NoProfile -File $gateScript -ContractPath $fullContract -RequireSpecGrill -RequireCleanRoom -SkipCompile -ScriptsDir $mockScriptsDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $fullOut -match 'T4_ZERO_BUG_GATE_PASS: feature=FullFeature gates=arch-guard,mutation-gate,stateful-pbt,dst-gate,exploit-gate') "Full mock T4 gate should pass: $fullOut"

    $calls = @(Get-Content -LiteralPath $callLogPath)
    Assert-Check ($calls.Count -eq 5) "Expected exactly 5 sub-gate invocations, got $($calls.Count): $($calls -join '; ')"
    Assert-Check ($calls[0] -match '^ARCH\|.*-SkipCompile') "Gate 1 must be arch-guard with -SkipCompile: $($calls[0])"
    Assert-Check ($calls[1] -match '^MUTATION\|.*-SkipCompile.*-RequireCleanRoom') "Gate 2 must be mutation-gate with -SkipCompile -RequireCleanRoom: $($calls[1])"
    Assert-Check ($calls[2] -match '^PBT\|.*-Tries 25 -MaxSteps 40') "Gate 3 must be stateful-pbt with Tries=25 MaxSteps=40: $($calls[2])"
    Assert-Check ($calls[3] -match '^DST\|.*-Feature FullFeature') "Gate 4 must be dst-gate: $($calls[3])"
    Assert-Check ($calls[4] -match '^EXPLOIT\|.*-Feature FullFeature') "Gate 5 must be exploit-gate: $($calls[4])"

    # 10. 反例：arch-guard 失败必须立即阻断且不得继续执行 mutation-gate
    Remove-Item -LiteralPath $callLogPath -Force
    & $writeMock 'run-arch-guard.ps1' 'ARCH' 1
    $archFailOut = (& pwsh -NoProfile -File $gateScript -ContractPath $simpleContract -SkipCompile -ScriptsDir $mockScriptsDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $archFailOut -match 'T4_GATE_ARCH_GUARD_FAILED') "arch-guard failure must block T4 gate: $archFailOut"
    $archFailCalls = @(Get-Content -LiteralPath $callLogPath)
    Assert-Check ($archFailCalls.Count -eq 1 -and $archFailCalls[0] -match '^ARCH\|') "Must stop immediately after arch-guard failure: $($archFailCalls -join '; ')"

    # 11. 反例：mutation-gate 报高危变异存活（exit 1）必须立即阻断
    Remove-Item -LiteralPath $callLogPath -Force
    & $writeMock 'run-arch-guard.ps1' 'ARCH' 0
    & $writeMock 'run-mutation-gate.ps1' 'MUTATION' 1
    $mutFailOut = (& pwsh -NoProfile -File $gateScript -ContractPath $fullContract -SkipCompile -ScriptsDir $mockScriptsDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $mutFailOut -match 'T4_GATE_MUTATION_FAILED') "mutation-gate critical survivor failure must block T4 gate: $mutFailOut"
    $mutFailCalls = @(Get-Content -LiteralPath $callLogPath)
    Assert-Check ($mutFailCalls.Count -eq 2 -and $mutFailCalls[1] -match '^MUTATION\|') "Must stop immediately after mutation-gate failure: $($mutFailCalls -join '; ')"

    # 12. F-CTL-01 正例：Quint-only 契约调用真实 check-quint-spec.ps1（-ContractPath 而非不存在的 -SpecFile）必须全绿
    $quintOnlyDir = Join-Path $tempRoot 'QuintOnly'
    New-Item -ItemType Directory -Path $quintOnlyDir -Force | Out-Null
    $quintOnlyContract = Join-Path $quintOnlyDir '06_design_contract.md'
    $quintOnlyBody = ($simpleBody -replace '# Simple T4 Contract', "# Quint Only T4 Contract`n<!-- quint-spec: {`"specFiles`":[`".ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt`"],`"invariants`":[`"InvGlobalAssetConservation`",`"InvNoDoubleSpend`",`"InvTerminalConsistency`",`"InvNoLateCommitAfterRefund`",`"InvNoDeadlock`"]} -->") -replace '快照回滚', '跨服 CrossServer RPC 幂等对账'
    [IO.File]::WriteAllText($quintOnlyContract, $quintOnlyBody, [Text.UTF8Encoding]::new($false))
    $quintMockDir = Join-Path $tempRoot 'quint-real-scripts'
    New-Item -ItemType Directory -Path $quintMockDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $mockScriptsDir 'run-arch-guard.ps1') -Destination (Join-Path $quintMockDir 'run-arch-guard.ps1')
    $okMutBody = "param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nexit 0"
    [IO.File]::WriteAllText((Join-Path $quintMockDir 'run-mutation-gate.ps1'), $okMutBody, [Text.UTF8Encoding]::new($false))
    $realQuintScript = Join-Path $PSScriptRoot 'check-quint-spec.ps1'
    $quintShim = "param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`n& pwsh -NoProfile -File '$realQuintScript' @Rest`nexit `$LASTEXITCODE"
    [IO.File]::WriteAllText((Join-Path $quintMockDir 'check-quint-spec.ps1'), $quintShim, [Text.UTF8Encoding]::new($false))
    $quintRunOut = (& pwsh -NoProfile -File $gateScript -ContractPath $quintOnlyContract -SkipCompile -ScriptsDir $quintMockDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $quintRunOut -match 'QUINT_CHECK_PASS' -and $quintRunOut -match 'T4_ZERO_BUG_GATE_PASS: feature=QuintOnly gates=arch-guard,mutation-gate,quint-spec') "Quint-only T4 gate with real check-quint-spec.ps1 must pass: $quintRunOut"

    # 13. F-CTL-04/05 反例：嵌套 4 反引号示例块后的粗体 **PFS-02** 跨服行仍须触发 DST 强绑
    $nestedBoldFile = Join-Path $tempRoot 'nested_bold_06.md'
    $nestedPrefix = @'
````markdown
```java
int a = 1;
```
````
'@
    $nestedBoldBody = $nestedPrefix + "`n" + $simpleBody + "`n| **PFS-02** | CrossModule | 跨服 | 无 | 无 | CrossRpc 超时恢复 | ``无前端视图`` | CborSnappyUtil |"
    [IO.File]::WriteAllText($nestedBoldFile, $nestedBoldBody, [Text.UTF8Encoding]::new($false))
    $nestedBoldOut = (& pwsh -NoProfile -File $gateScript -ContractPath $nestedBoldFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $nestedBoldOut -match 'T4_GATE_DST_TARGET_REQUIRED_FOR_ASYNC_OR_CROSS') "Bold **PFS-02** after nested fence must require dst-target/quint-spec: $nestedBoldOut"

    # 14. F-CTL-08 正例与反例：非宿主含点号目录 v1.0 正确透传 -ContractPath 给真实 run-exploit-gate.ps1；缺失 run-exploit-gate.ps1 时 fail-closed
    $dottedDir = Join-Path $tempRoot 'v1.0'
    New-Item -ItemType Directory -Path $dottedDir -Force | Out-Null
    $dottedContract = Join-Path $dottedDir '06_design_contract.md'
    $dottedBody = ($simpleBody -replace '# Simple T4 Contract', "# Dotted Dir Contract`n<!-- exploit-target: {`"moduleIds`":[`"0x15`"],`"fuzzerTestClasses`":[`"cn.game.games.core.guard.exploit.ExploitRedTeamPlatformTest`"],`"vectors`":[`"EXP-01`"]} -->")
    [IO.File]::WriteAllText($dottedContract, $dottedBody, [Text.UTF8Encoding]::new($false))
    $missingExpDir = Join-Path $tempRoot 'missing-exp-scripts'
    New-Item -ItemType Directory -Path $missingExpDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $mockScriptsDir 'run-arch-guard.ps1') -Destination (Join-Path $missingExpDir 'run-arch-guard.ps1')
    [IO.File]::WriteAllText((Join-Path $missingExpDir 'run-mutation-gate.ps1'), $okMutBody, [Text.UTF8Encoding]::new($false))
    $missingExpOut = (& pwsh -NoProfile -File $gateScript -ContractPath $dottedContract -SkipCompile -ScriptsDir $missingExpDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $missingExpOut -match 'T4_GATE_RUNNER_MISSING') "Missing run-exploit-gate.ps1 must fail-closed: $missingExpOut"

    $expOnlyCallLog = Join-Path $tempRoot 'dotted-exp.log'
    [IO.File]::WriteAllText((Join-Path $missingExpDir 'run-exploit-gate.ps1'), "param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nSet-Content -LiteralPath '$expOnlyCallLog' -Value (`$Rest -join ' ')`nexit 0", [Text.UTF8Encoding]::new($false))
    $dottedOut = (& pwsh -NoProfile -File $gateScript -ContractPath $dottedContract -SkipCompile -ScriptsDir $missingExpDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $dottedOut -match 'T4_ZERO_BUG_GATE_PASS') "Dotted external contract dir should pass with -ContractPath forwarding: $dottedOut"
    $dottedArgs = Get-Content -LiteralPath $expOnlyCallLog -Raw
    Assert-Check ($dottedArgs -match '-ContractPath' -and $dottedArgs -notmatch '-Feature\s+v1\.0') "External dotted dir must pass -ContractPath without invalid -Feature v1.0: $dottedArgs"

    # 15. R2-CTL-02 正例：当 -ContractPath 与显式 -Feature（即使该 Feature 是宿主已存在目录）指向不同文件时，IsHostSpecPath 必须为 false：
    # Gate 2 必须传 -TargetClasses（不得传错配 -Feature），Gate 4/5 必须转发 -ContractPath
    $mismatchDir = Join-Path $tempRoot 'mismatch-scripts'
    New-Item -ItemType Directory -Path $mismatchDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $mockScriptsDir 'run-arch-guard.ps1') -Destination (Join-Path $mismatchDir 'run-arch-guard.ps1')
    $mismatchMutLog = Join-Path $tempRoot 'mismatch-mut.log'
    $mismatchDstLog = Join-Path $tempRoot 'mismatch-dst.log'
    [IO.File]::WriteAllText((Join-Path $mismatchDir 'run-mutation-gate.ps1'), "param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nSet-Content -LiteralPath '$mismatchMutLog' -Value (`$Rest -join ' ')`nexit 0", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $mismatchDir 'run-stateful-pbt.ps1'), $okMutBody, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $mismatchDir 'run-exploit-gate.ps1'), $okMutBody, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $mismatchDir 'run-dst-gate.ps1'), "param([Parameter(ValueFromRemainingArguments=`$true)][object[]]`$Rest)`nSet-Content -LiteralPath '$mismatchDstLog' -Value (`$Rest -join ' ')`nexit 0", [Text.UTF8Encoding]::new($false))
    $mismatchOut = (& pwsh -NoProfile -File $gateScript -ContractPath $fullContract -Feature 'DeterministicSimulationPlatform' -SkipCompile -ScriptsDir $mismatchDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $mismatchOut -match 'T4_ZERO_BUG_GATE_PASS') "Mismatched -ContractPath and -Feature should forward -ContractPath cleanly: $mismatchOut"
    $mismatchMutArgs = Get-Content -LiteralPath $mismatchMutLog -Raw
    Assert-Check ($mismatchMutArgs -match '-TargetClasses' -and $mismatchMutArgs -notmatch '-Feature\s+DeterministicSimulationPlatform') "Gate 2 must use -TargetClasses instead of mismatched -Feature: $mismatchMutArgs"
    $mismatchDstArgs = Get-Content -LiteralPath $mismatchDstLog -Raw
    Assert-Check ($mismatchDstArgs -match '-ContractPath') "Gate 4 must forward -ContractPath when IsHostSpecPath is false: $mismatchDstArgs"

    # 16. R2-CTL-03 & R2-CTL-05：run-dst-gate.ps1 从非仓库根 CWD 传入相对 -ContractPath 可正确解析（报 DST_TARGET_MISSING 而非 DST_CONTRACT_NOT_FOUND）；run-mutation-gate.ps1 拒绝路径穿越 -Feature
    $dstScript = Join-Path $PSScriptRoot 'run-dst-gate.ps1'
    $relDstOut = ''
    Push-Location $dottedDir
    try {
        $relDstOut = (& pwsh -NoProfile -File $dstScript -ContractPath './06_design_contract.md' -SkipCompile 2>&1) | Out-String
    } finally {
        Pop-Location
    }
    Assert-Check ($LASTEXITCODE -ne 0 -and $relDstOut -match 'DST_TARGET_MISSING' -and $relDstOut -notmatch 'DST_CONTRACT_NOT_FOUND') "run-dst-gate.ps1 must resolve relative -ContractPath from caller CWD before Push-Location: $relDstOut"

    $mutScript = Join-Path $PSScriptRoot 'run-mutation-gate.ps1'
    $badMutOut = (& pwsh -NoProfile -File $mutScript -Feature '../escape' -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badMutOut -match 'INVALID_MUTATION_FEATURE_NAME') "run-mutation-gate.ps1 must reject path-traversal -Feature: $badMutOut"

    # 17. 反例：开启 -RequireExploitForWrite 时，写协议契约漏声明 exploit-target 必须硬拦截
    $noExpWriteOut = (& pwsh -NoProfile -File $gateScript -ContractPath $simpleContract -RequireExploitForWrite -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noExpWriteOut -match 'T4_GATE_EXPLOIT_TARGET_REQUIRED_FOR_WRITE_CONTRACT') "Write contract without exploit-target must fail under -RequireExploitForWrite: $noExpWriteOut"

    # 18. 反例与正例：exploit-exempt 理由过短必须拦截；具名合法只读理由放行
    $weakExemptFile = Join-Path $tempRoot 'weak_exempt_06.md'
    [IO.File]::WriteAllText($weakExemptFile, ("<!-- exploit-exempt: {`"reason`":`"short`"} -->`n" + $simpleBody), [Text.UTF8Encoding]::new($false))
    $weakExemptOut = (& pwsh -NoProfile -File $gateScript -ContractPath $weakExemptFile -RequireExploitForWrite -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $weakExemptOut -match 'T4_GATE_INVALID_EXPLOIT_EXEMPT_REASON') "Short exploit-exempt reason must fail: $weakExemptOut"

    $validExemptFile = Join-Path $tempRoot 'valid_exempt_06.md'
    [IO.File]::WriteAllText($validExemptFile, ("<!-- exploit-exempt: {`"reason`":`"纯底层架构监控只读展示，不暴露任何客户端写协议与资产变更入口`"} -->`n" + $simpleBody), [Text.UTF8Encoding]::new($false))
    $validExemptOut = (& pwsh -NoProfile -File $gateScript -ContractPath $validExemptFile -RequireExploitForWrite -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $validExemptOut -match 'T4_ZERO_BUG_GATE_PLAN_READY') "Valid exploit-exempt reason should pass: $validExemptOut"

    # 19. 宿主 verification-commands.json 默认硬开关焊死校验
    $vcJson = Get-Content -LiteralPath (Join-Path $aiRoot 'context/verification-commands.json') -Raw | ConvertFrom-Json
    Assert-Check ($vcJson.tierGates.T4.requiredBatches -contains 'audit-evidence-check') 'tierGates.T4.requiredBatches must bind audit-evidence-check'
    $t4DefaultArgs = ($vcJson.commands.'t4-zero-bug-gate'.arguments -join ' ')
    Assert-Check ($t4DefaultArgs -match '-RequireSpecGrill' -and $t4DefaultArgs -match '-RequireCleanRoom' -and $t4DefaultArgs -match '-RequireExploitForWrite') "t4-zero-bug-gate profile must hard-enable switches: $t4DefaultArgs"
    $auditDefaultArgs = ($vcJson.commands.'audit-evidence-check'.arguments -join ' ')
    Assert-Check ($auditDefaultArgs -match '-RequireConfirmedRedForFix') "audit-evidence-check must enforce -RequireConfirmedRedForFix: $auditDefaultArgs"

    # 20. Batch B: T4 minMutationScore < 0.80 & unclosed Markdown fence must fail-closed; DST + Quint both present runs both gates
    $lowScoreFile = Join-Path $tempRoot 'low_score_06.md'
    [IO.File]::WriteAllText($lowScoreFile, ($simpleBody -replace '"minMutationScore":0\.85', '"minMutationScore":0.50'), [Text.UTF8Encoding]::new($false))
    $lowScoreOut = (& pwsh -NoProfile -File $gateScript -ContractPath $lowScoreFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $lowScoreOut -match 'T4_GATE_MIN_MUTATION_SCORE_TOO_LOW') "T4 minMutationScore < 0.80 must fail: $lowScoreOut"

    $unclosedFenceFile = Join-Path $tempRoot 'unclosed_fence_06.md'
    [IO.File]::WriteAllText($unclosedFenceFile, ($simpleBody + "`n``````markdown`n# unclosed fence"), [Text.UTF8Encoding]::new($false))
    $unclosedFenceOut = (& pwsh -NoProfile -File $gateScript -ContractPath $unclosedFenceFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $unclosedFenceOut -match 'T4_GATE_UNCLOSED_MARKDOWN_FENCE|UNCLOSED') "Unclosed Markdown fence in contract must fail: $unclosedFenceOut"

    $bothDstQuintFile = Join-Path $tempRoot 'both_dst_quint_06.md'
    $bothDstQuintBody = ($fullBody -replace '# Full Zero-Bug T4 Contract', "# Both DST and Quint`n<!-- quint-spec: {`"specFiles`":[`".ai-specs/features/DeterministicSimulationPlatform/models/cross_server_idempotent_transfer.qnt`"],`"invariants`":[`"InvGlobalAssetConservation`"]} -->")
    [IO.File]::WriteAllText($bothDstQuintFile, $bothDstQuintBody, [Text.UTF8Encoding]::new($false))
    $bothPlanOut = (& pwsh -NoProfile -File $gateScript -ContractPath $bothDstQuintFile -PlanOnly 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $bothPlanOut -match 'gates=arch-guard,mutation-gate,stateful-pbt,dst-gate,quint-spec,exploit-gate') "When both dst-target and quint-spec exist, both gates must be planned: $bothPlanOut"

    # 21. R2-B: run-mutation-gate 拒绝孤立靶向参数与负阈值
    $orphanMutOut = (& pwsh -NoProfile -File $mutScript -TestClasses 'cn.game.DemoTest' -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $orphanMutOut -match 'MUTATION_GATE_TARGET_REQUIRED') "Orphan -TestClasses without -Feature/-TargetClasses must fail-closed: $orphanMutOut"

    $negScoreMutOut = (& pwsh -NoProfile -File $mutScript -TargetClasses 'cn.game.Demo' -MinMutationScore -0.5 -SkipCompile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $negScoreMutOut -match 'INVALID_MUTATION_MIN_SCORE') "Negative -MinMutationScore must fail-closed: $negScoreMutOut"

    # 22. R2-Tradeoffs P2-9: dst-target 与 quint-spec 同在时，run-t4-zero-bug-gate 向 run-dst-gate 传入 -SkipQuint 且 check-quint-spec 仅执行一次
    Remove-Item -LiteralPath $callLogPath -Force -ErrorAction SilentlyContinue
    & $writeMock 'run-arch-guard.ps1' 'ARCH' 0
    & $writeMock 'run-mutation-gate.ps1' 'MUTATION' 0
    & $writeMock 'run-stateful-pbt.ps1' 'PBT' 0
    & $writeMock 'run-dst-gate.ps1' 'DST' 0
    & $writeMock 'check-quint-spec.ps1' 'QUINT' 0
    & $writeMock 'run-exploit-gate.ps1' 'EXPLOIT' 0
    $bothRunOut = (& pwsh -NoProfile -File $gateScript -ContractPath $bothDstQuintFile -SkipCompile -ScriptsDir $mockScriptsDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $bothRunOut -match 'T4_ZERO_BUG_GATE_PASS:') "Both DST and Quint T4 gate run should pass: $bothRunOut"
    $bothCalls = @(Get-Content -LiteralPath $callLogPath)
    $dstCallLine = ($bothCalls | Where-Object { $_ -match '^DST\|' } | Select-Object -First 1)
    $quintCallLines = @($bothCalls | Where-Object { $_ -match '^QUINT\|' })
    Assert-Check ($dstCallLine -match '-SkipQuint') "run-t4-zero-bug-gate must pass -SkipQuint to run-dst-gate when quint-spec is present: $dstCallLine"
    Assert-Check ($quintCallLines.Count -eq 1) "check-quint-spec must be invoked exactly once when both dst-target and quint-spec exist, got $($quintCallLines.Count)"

    Write-Output 'T4_ZERO_BUG_GATE_TESTS_PASS: checks=22'
} finally {
    $env:AI_SOP_SPEC_DIR = $savedSpecDir
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
