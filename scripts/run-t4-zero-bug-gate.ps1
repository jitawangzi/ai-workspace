#Requires -Version 7.0
<#
.SYNOPSIS
    SOP T4 引擎级动态分级零缺陷聚合门禁（t4-zero-bug-gate）。
.DESCRIPTION
    依据目标功能 06_design_contract.md 的三表契约与元数据靶点，自动完成静态契约校验并按特征动态强绑四阶段质量底座：
    1. 必跑静态契约校验（三表完备 + PFS-* 客户端同步契约列 + 零 TODO_CONTRACT_ 占位符）；
    2. 必跑 arch-guard（五大字节码静态门禁 + 运行时串行域/双域持久化/20 类奖励对账）；
    3. T4 强制声明 <!-- mutation-target: {...} --> 且 enforceZeroCriticalSurvivors=true，必跑 mutation-gate（高危变异 0 存活）；
    4. 状态机/跨周期特征契约强制声明 <!-- pbt-target: {...} --> 并自动串联 stateful-pbt；
    5. 跨服/异步锁/超时故障特征契约强制声明 <!-- dst-target: {...} --> 或 <!-- quint-spec: {...} --> 并自动串联 dst-gate / check-quint-spec；
    6. 声明 <!-- exploit-target: {...} --> 时自动串联 run-exploit-gate.ps1（或直接经 run-jvm-tests.ps1 运行声明的 fuzzerTestClasses）。
.PARAMETER Feature
    可选功能目录名；未传且未传 -ContractPath 时自动读取 $env:AI_SOP_SPEC_DIR/06_design_contract.md。
.PARAMETER ContractPath
    可选设计契约文件路径（优先于 -Feature 与 $env:AI_SOP_SPEC_DIR）。
.PARAMETER RequireSpecGrill
    强制要求契约包含已通过（checkedItems=10, status=PASSED）的 <!-- spec-grill: {...} --> 留痕块。
.PARAMETER RequireCleanRoom
    向 mutation-gate 透传 -RequireCleanRoom 强制物理净室 AST 门禁。
.PARAMETER RequireQuintCli
    向 dst-gate / check-quint-spec 透传 -RequireCli。
.PARAMETER SkipCompile
    跳过前置统一 Maven 生产编译（仅用于外层已完成编译或隔离单测）。
.PARAMETER PlanOnly
    仅解析契约、执行静态与动态必填特征核验并输出 JSON 执行计划，不启动 JVM 门禁。
.PARAMETER ScriptsDir
    可选子门禁脚本目录覆写（默认当前 .ai-workspace/scripts，仅供隔离自动化回归测试注入 mock runner）。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$ContractPath = '',
    [switch]$RequireSpecGrill,
    [switch]$RequireCleanRoom,
    [switch]$RequireQuintCli,
    [switch]$SkipCompile,
    [switch]$PlanOnly,
    [string]$ScriptsDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$effectiveScriptsDir = if ([string]::IsNullOrWhiteSpace($ScriptsDir)) { $PSScriptRoot } else { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ScriptsDir) }

function Strip-MarkdownCodeBlocksAndSpans([string]$Text) {
    $lines = $Text -split "`r?`n"
    $cleanLines = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*(```|~~~)') {
            $inFence = -not $inFence
            continue
        }
        if (-not $inFence) {
            $cleanLines.Add($line)
        }
    }
    $joined = $cleanLines -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Strip-MarkdownFencesOnly([string]$Text) {
    $lines = $Text -split "`r?`n"
    $cleanLines = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*(```|~~~)') {
            $inFence = -not $inFence
            continue
        }
        if (-not $inFence) {
            $cleanLines.Add($line)
        }
    }
    return $cleanLines
}

function Try-ParseSingleLineTarget([string]$StrippedContent, [string]$TagName) {
    $pattern = '(?s)<!--\s*' + [regex]::Escape($TagName) + ':(.*?)-->'
    $matches = [regex]::Matches($StrippedContent, $pattern)
    if ($matches.Count -eq 0) {
        return $null
    }
    $rawInner = $matches[0].Groups[1].Value.Trim()
    return (ConvertFrom-Json -InputObject $rawInner -ErrorAction Stop)
}

function Resolve-TargetContract {
    if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
        $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath)
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "T4_GATE_CONTRACT_MISSING: Specified contract path does not exist: '$resolved'"
        }
        $derivedFeature = if (-not [string]::IsNullOrWhiteSpace($Feature)) { $Feature.Trim() } else { Split-Path -Leaf (Split-Path -Parent $resolved) }
        return [pscustomobject]@{
            ContractPath   = $resolved
            FeatureName    = $derivedFeature
            IsHostSpecPath = $resolved.StartsWith((Join-Path $hostRoot '.ai-specs/features'), [System.StringComparison]::OrdinalIgnoreCase)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Feature)) {
        if ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw "T4_GATE_INVALID_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name"
        }
        $candidate = Join-Path $hostRoot ".ai-specs/features/$Feature/06_design_contract.md"
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw "T4_GATE_CONTRACT_MISSING: Design contract not found for feature '$Feature': '$candidate'"
        }
        return [pscustomobject]@{
            ContractPath   = $candidate
            FeatureName    = $Feature.Trim()
            IsHostSpecPath = $true
        }
    }

    $specDir = [string]$env:AI_SOP_SPEC_DIR
    if ([string]::IsNullOrWhiteSpace($specDir) -or -not (Test-Path -LiteralPath $specDir -PathType Container)) {
        throw "T4_GATE_SPEC_DIR_MISSING: 未显式传入 -Feature/-ContractPath 且环境变量 AI_SOP_SPEC_DIR 未设置或目录不存在（'$specDir'）。请通过 SOP Task Run -Profile t4-zero-bug-gate 在 T4 功能任务中运行，或显式传入 -Feature / -ContractPath。"
    }
    $fromEnv = Join-Path $specDir '06_design_contract.md'
    if (-not (Test-Path -LiteralPath $fromEnv -PathType Leaf)) {
        throw "T4_GATE_CONTRACT_MISSING: 未找到设计契约文件 '$fromEnv'。"
    }
    return [pscustomobject]@{
        ContractPath   = $fromEnv
        FeatureName    = Split-Path -Leaf $specDir
        IsHostSpecPath = $fromEnv.StartsWith((Join-Path $hostRoot '.ai-specs/features'), [System.StringComparison]::OrdinalIgnoreCase)
    }
}

$targetInfo = Resolve-TargetContract
$resolvedContractPath = $targetInfo.ContractPath
$featureName = $targetInfo.FeatureName

# 1. 静态契约强校验（三表完备 + PFS-* 客户端同步契约列 + 各元数据块语法与约束）
$checkContractScript = Join-Path $PSScriptRoot 'check-design-contract.ps1'
$checkArgs = @(
    '-NoProfile',
    '-File', $checkContractScript,
    '-ContractPath', $resolvedContractPath,
    '-StrictStructuredTables',
    '-RequireClientSyncContract'
)
if ($RequireSpecGrill.IsPresent) {
    $checkArgs += '-RequireSpecGrill'
}
Write-Host "[t4-zero-bug-gate] 校验设计契约与同步契约列: $resolvedContractPath"
& pwsh @checkArgs
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

$rawContent = [IO.File]::ReadAllText($resolvedContractPath, [Text.Encoding]::UTF8)
$stripped = Strip-MarkdownCodeBlocksAndSpans -Text $rawContent
$unFencedLines = Strip-MarkdownFencesOnly -Text $rawContent

$mutationTarget = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'mutation-target'
$pbtTarget = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'pbt-target'
$dstTarget = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'dst-target'
$quintSpec = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'quint-spec'
$exploitTarget = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'exploit-target'
$specGrill = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'spec-grill'

# 2. T4 强制声明 mutation-target 且高危变异零存活
if ($null -eq $mutationTarget) {
    throw "T4_GATE_MUTATION_TARGET_MISSING: T4 业务功能 06_design_contract.md 必须声明 <!-- mutation-target: {...} --> 元数据块 ($resolvedContractPath)"
}
if ($true -ne $mutationTarget.enforceZeroCriticalSurvivors) {
    throw "T4_GATE_CRITICAL_SURVIVORS_NOT_ENFORCED: T4 门禁要求 mutation-target.enforceZeroCriticalSurvivors 必须为 true，严禁放行游戏服高危变异存活 ($resolvedContractPath)"
}

# 3. 扫描 STM-* 与 PFS-* 数据行特征，防止状态机/跨周期或跨服/异步锁玩法遗漏对应门禁声明
$stmRows = [System.Collections.Generic.List[string]]::new()
$pfsRows = [System.Collections.Generic.List[string]]::new()
foreach ($ln in $unFencedLines) {
    if ($ln -match '^\s*\|\s*`?STM-\d+`?(?:\s+[^|\r\n]+)?\s*\|') {
        $stmRows.Add($ln)
    } elseif ($ln -match '^\s*\|\s*`?PFS-\d+`?(?:\s+[^|\r\n]+)?\s*\|') {
        $pfsRows.Add($ln)
    }
}

$stmText = ($stmRows -join "`n")
$pfsText = ($pfsRows -join "`n")
$requiresStatefulPbt = ($stmRows.Count -ge 3) -and (
    ($stmText -match '(跨天|周期|限购|上限|重置|刷新|冷却|保底|计数|次/日|次/周)') -or
    ($pfsText -match '(00:00|05:00|NewDay|NewDay5|懒重置|周期自愈)')
)
if ($requiresStatefulPbt -and $null -eq $pbtTarget) {
    throw "T4_GATE_PBT_TARGET_REQUIRED_FOR_STATEFUL_CONTRACT: 检测到多状态/跨周期契约特征（STM行数=$($stmRows.Count)），必须声明 <!-- pbt-target: {...} --> 并补齐 PlayerStatefulTestBase 属性测试 ($resolvedContractPath)"
}

$requiresDstOrQuint = ($pfsText -match '(跨服|CrossServer|LockUtil|AsyncUtils|COMMITTED_BUT_TIMEOUT|分布式锁|CrossRpc|跨进程|RPC)')
if ($requiresDstOrQuint -and ($null -eq $dstTarget) -and ($null -eq $quintSpec)) {
    throw "T4_GATE_DST_TARGET_REQUIRED_FOR_ASYNC_OR_CROSS: 检测到 PFS-* 涉及跨服/异步锁/超时恢复特征，必须声明 <!-- dst-target: {...} --> 或 <!-- quint-spec: {...} --> ($resolvedContractPath)"
}

# 4. 生成有序门禁执行计划
$plannedGates = [System.Collections.Generic.List[string]]::new()
$plannedGates.Add('arch-guard')
$plannedGates.Add('mutation-gate')
if ($null -ne $pbtTarget) {
    $plannedGates.Add('stateful-pbt')
}
if ($null -ne $dstTarget) {
    $plannedGates.Add('dst-gate')
} elseif ($null -ne $quintSpec) {
    $plannedGates.Add('quint-spec')
}
if ($null -ne $exploitTarget) {
    $plannedGates.Add('exploit-gate')
}

$planSummary = [ordered]@{
    feature              = $featureName
    contractPath         = $resolvedContractPath
    specGrillPresent     = ($null -ne $specGrill)
    stmRowCount          = $stmRows.Count
    pfsRowCount          = $pfsRows.Count
    requiresStatefulPbt  = $requiresStatefulPbt
    requiresDstOrQuint   = $requiresDstOrQuint
    plannedGates         = @($plannedGates.ToArray())
}

if ($PlanOnly.IsPresent) {
    Write-Output ($planSummary | ConvertTo-Json -Depth 6 -Compress)
    Write-Output ("T4_ZERO_BUG_GATE_PLAN_READY: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
}

Push-Location $hostRoot
try {
    # 5. 统一执行一次生产编译，避免四个子门禁重复触发 Maven 编译
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[t4-zero-bug-gate] 执行全工程生产代码统一编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    # Gate 1: arch-guard（强制必跑）
    $archScript = Join-Path $effectiveScriptsDir 'run-arch-guard.ps1'
    if (-not (Test-Path -LiteralPath $archScript -PathType Leaf)) {
        throw "T4_GATE_RUNNER_MISSING: Missing arch-guard runner script: $archScript"
    }
    Write-Host '[t4-zero-bug-gate] [1] 执行 arch-guard...'
    & pwsh -NoProfile -File $archScript -SkipCompile
    if ($LASTEXITCODE -ne 0) {
        throw "T4_GATE_ARCH_GUARD_FAILED: arch-guard failed with exit code $LASTEXITCODE"
    }

    # Gate 2: mutation-gate（T4 强制必跑且 0 高危存活）
    $mutScript = Join-Path $effectiveScriptsDir 'run-mutation-gate.ps1'
    if (-not (Test-Path -LiteralPath $mutScript -PathType Leaf)) {
        throw "T4_GATE_RUNNER_MISSING: Missing mutation-gate runner script: $mutScript"
    }
    $mutArgs = @('-NoProfile', '-File', $mutScript, '-SkipCompile')
    if ($targetInfo.IsHostSpecPath) {
        $mutArgs += @('-Feature', $featureName)
    } else {
        $mutArgs += @('-TargetClasses', ($mutationTarget.targetClasses -join ','))
        if ($null -ne $mutationTarget.testClasses -and $mutationTarget.testClasses.Count -gt 0) {
            $mutArgs += @('-TestClasses', ($mutationTarget.testClasses -join ','))
        }
        if ($null -ne $mutationTarget.PSObject.Properties['acceptanceModuleIds'] -and $null -ne $mutationTarget.acceptanceModuleIds -and $mutationTarget.acceptanceModuleIds.Count -gt 0) {
            $mutArgs += @('-AcceptanceModuleIds', ($mutationTarget.acceptanceModuleIds -join ','))
        }
        $mutArgs += @('-MinMutationScore', ([double]$mutationTarget.minMutationScore).ToString([System.Globalization.CultureInfo]::InvariantCulture))
    }
    if ($RequireCleanRoom.IsPresent) {
        $mutArgs += '-RequireCleanRoom'
    }
    Write-Host '[t4-zero-bug-gate] [2] 执行 mutation-gate（高危算子 0 存活）...'
    & pwsh @mutArgs
    if ($LASTEXITCODE -ne 0) {
        throw "T4_GATE_MUTATION_FAILED: mutation-gate failed with exit code $LASTEXITCODE"
    }

    # Gate 3: stateful-pbt（声明 pbt-target 时按目标类逐一或批量执行）
    if ($null -ne $pbtTarget) {
        $pbtScript = Join-Path $effectiveScriptsDir 'run-stateful-pbt.ps1'
        if (-not (Test-Path -LiteralPath $pbtScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing stateful-pbt runner script: $pbtScript"
        }
        $pbtClassSelector = ($pbtTarget.testClasses -join ',')
        $pbtArgs = @(
            '-NoProfile', '-File', $pbtScript,
            '-SkipCompile',
            '-TestClass', $pbtClassSelector,
            '-Tries', ([string]$pbtTarget.minTrials),
            '-MaxSteps', ([string]$pbtTarget.stepsPerTrial)
        )
        Write-Host "[t4-zero-bug-gate] [3] 执行 stateful-pbt: $pbtClassSelector (tries=$($pbtTarget.minTrials), maxSteps=$($pbtTarget.stepsPerTrial))..."
        & pwsh @pbtArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_STATEFUL_PBT_FAILED: stateful-pbt failed with exit code $LASTEXITCODE"
        }
    }

    # Gate 4: dst-gate / quint-spec
    if ($null -ne $dstTarget) {
        $dstScript = Join-Path $effectiveScriptsDir 'run-dst-gate.ps1'
        if (-not (Test-Path -LiteralPath $dstScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing dst-gate runner script: $dstScript"
        }
        $dstArgs = @('-NoProfile', '-File', $dstScript, '-SkipCompile', '-Feature', $featureName)
        if ($RequireQuintCli.IsPresent) {
            $dstArgs += '-RequireCli'
        }
        Write-Host "[t4-zero-bug-gate] [4] 执行 dst-gate: feature=$featureName..."
        & pwsh @dstArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_DST_FAILED: dst-gate failed with exit code $LASTEXITCODE"
        }
    } elseif ($null -ne $quintSpec) {
        $quintScript = Join-Path $effectiveScriptsDir 'check-quint-spec.ps1'
        if (-not (Test-Path -LiteralPath $quintScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing check-quint-spec runner script: $quintScript"
        }
        foreach ($sf in $quintSpec.specFiles) {
            $qArgs = @('-NoProfile', '-File', $quintScript, '-SpecFile', $sf)
            if ($RequireQuintCli.IsPresent) {
                $qArgs += '-RequireCli'
            }
            Write-Host "[t4-zero-bug-gate] [4] 校验 Quint 形式化规约: $sf..."
            & pwsh @qArgs
            if ($LASTEXITCODE -ne 0) {
                throw "T4_GATE_QUINT_FAILED: check-quint-spec failed for '$sf' with exit code $LASTEXITCODE"
            }
        }
    }

    # Gate 5: exploit-gate（对接 Wave 2 S5 run-exploit-gate.ps1，未落地前直调 run-jvm-tests.ps1 防止静默跳过）
    if ($null -ne $exploitTarget) {
        $exploitScript = Join-Path $effectiveScriptsDir 'run-exploit-gate.ps1'
        if (Test-Path -LiteralPath $exploitScript -PathType Leaf) {
            $expArgs = @('-NoProfile', '-File', $exploitScript, '-SkipCompile', '-Feature', $featureName)
            if (-not $targetInfo.IsHostSpecPath) {
                $expArgs += @('-ContractPath', $resolvedContractPath)
            }
            Write-Host "[t4-zero-bug-gate] [5] 执行 exploit-gate: feature=$featureName..."
            & pwsh @expArgs
            if ($LASTEXITCODE -ne 0) {
                throw "T4_GATE_EXPLOIT_FAILED: exploit-gate failed with exit code $LASTEXITCODE"
            }
        } else {
            $fuzzerSelector = ($exploitTarget.fuzzerTestClasses -join ',')
            Write-Host "[t4-zero-bug-gate] [5] 执行 exploit-target JUnit 回归: $fuzzerSelector..."
            & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' -Project 'game' -Test $fuzzerSelector
            if ($LASTEXITCODE -ne 0) {
                throw "T4_GATE_EXPLOIT_FAILED: exploit-target JUnit tests failed with exit code $LASTEXITCODE"
            }
        }
    }

    Write-Output ("T4_ZERO_BUG_GATE_PASS: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
} finally {
    Pop-Location
}
