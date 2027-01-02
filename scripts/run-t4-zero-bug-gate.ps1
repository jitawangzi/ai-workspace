#Requires -Version 7.0
<#
.SYNOPSIS
    SOP T4 引擎级动态分级零缺陷聚合门禁（t4-zero-bug-gate）。
.DESCRIPTION
    依据目标功能 06_design_contract.md 的三表契约与元数据靶点，自动完成静态契约校验并按特征动态强绑四阶段质量底座：
    1. 必跑静态契约校验（三表完备 + PFS-* 客户端同步契约列 + 零 TODO_CONTRACT_ 占位符）；
    2. 必跑 arch-guard（五大字节码静态门禁 + 运行时串行域/双域持久化/20 类奖励对账 + S2 客户端三态视图预言机）；
    3. T4 强制声明 <!-- mutation-target: {...} --> 且 enforceZeroCriticalSurvivors=true，必跑 mutation-gate（高危变异 0 存活）；
    4. 状态机/跨周期特征契约强制声明 <!-- pbt-target: {...} --> 并自动串联 stateful-pbt；
    5. 跨服/异步锁/超时故障特征契约强制声明 <!-- dst-target: {...} --> 或 <!-- quint-spec: {...} --> 并自动串联 dst-gate / check-quint-spec；
    6. 声明 <!-- exploit-target: {...} --> 时强绑 run-exploit-gate.ps1（Fail-Closed，绝不静默降级）。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$ContractPath = '',
    [switch]$RequireSpecGrill,
    [switch]$RequireCleanRoom,
    [switch]$RequireExploitForWrite,
    [switch]$RequireQuintCli,
    [switch]$SkipCompile,
    [switch]$PlanOnly,
    [string]$ScriptsDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$hostSpecsFeaturesPrefix = [IO.Path]::GetFullPath((Join-Path $hostRoot '.ai-specs/features')).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
$effectiveScriptsDir = if ([string]::IsNullOrWhiteSpace($ScriptsDir)) { $PSScriptRoot } else { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ScriptsDir) }

function Strip-MarkdownFencesOnly([string]$Text) {
    $lines = $Text -split "`r?`n"
    $cleanLines = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})(.*)$') {
                $marker = $Matches[1]
                $info = $Matches[2]
                if ($marker[0] -eq '`' -and $info.Contains('`')) {
                    $cleanLines.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = [string]$marker[0]
                $fenceLen = $marker.Length
                continue
            }
            $cleanLines.Add($line)
        } else {
            $closePattern = '^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$'
            if ($line -match $closePattern) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw "T4_GATE_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract"
    }
    return $cleanLines
}

function Strip-MarkdownCodeBlocksAndSpans([string]$Text) {
    $cleanLines = Strip-MarkdownFencesOnly -Text $Text
    $joined = $cleanLines -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Try-ParseSingleLineTarget([string]$StrippedContent, [string]$TagName) {
    $pattern = '(?s)<!--\s*' + [regex]::Escape($TagName) + ':(.*?)-->'
    $matches = [regex]::Matches($StrippedContent, $pattern)
    if ($matches.Count -eq 0) {
        return $null
    }
    if ($matches.Count -gt 1) {
        throw "T4_GATE_DUPLICATE_METADATA_BLOCK: Found $($matches.Count) <!-- ${TagName}: ... --> blocks (at most 1 allowed)"
    }
    $rawInner = $matches[0].Groups[1].Value.Trim()
    if (($rawInner -match '[\r\n]') -or -not ($rawInner.StartsWith('{') -and $rawInner.EndsWith('}'))) {
        throw "T4_GATE_INVALID_METADATA_FORMAT: <!-- ${TagName}: ... --> must be a single-line JSON object"
    }
    return (ConvertFrom-Json -InputObject $rawInner -ErrorAction Stop)
}

function Resolve-TargetContract {
    if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
        $resolved = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath))
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "T4_GATE_CONTRACT_MISSING: Specified contract path does not exist: '$resolved'"
        }
        $parentDir = Split-Path -Parent $resolved
        $parentFeature = Split-Path -Leaf $parentDir
        $derivedFeature = if (-not [string]::IsNullOrWhiteSpace($Feature)) { $Feature.Trim() } else { $parentFeature }
        $isCanonicalHostSpec = $false
        if ($derivedFeature -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            $canonicalPath = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$derivedFeature/06_design_contract.md"))
            $isCanonicalHostSpec = $resolved.Equals($canonicalPath, [System.StringComparison]::OrdinalIgnoreCase)
        }
        return [pscustomobject]@{
            ContractPath   = $resolved
            FeatureName    = $derivedFeature
            IsHostSpecPath = $isCanonicalHostSpec
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Feature)) {
        if ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw "T4_GATE_INVALID_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name"
        }
        $candidate = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$Feature/06_design_contract.md"))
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
    $fromEnv = [IO.Path]::GetFullPath((Join-Path $specDir '06_design_contract.md'))
    if (-not (Test-Path -LiteralPath $fromEnv -PathType Leaf)) {
        throw "T4_GATE_CONTRACT_MISSING: 未找到设计契约文件 '$fromEnv'。"
    }
    $envFeature = Split-Path -Leaf $specDir
    $isEnvCanonicalHostSpec = $false
    if ($envFeature -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
        $canonicalEnvPath = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$envFeature/06_design_contract.md"))
        $isEnvCanonicalHostSpec = $fromEnv.Equals($canonicalEnvPath, [System.StringComparison]::OrdinalIgnoreCase)
    }
    return [pscustomobject]@{
        ContractPath   = $fromEnv
        FeatureName    = $envFeature
        IsHostSpecPath = $isEnvCanonicalHostSpec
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
$exploitExempt = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'exploit-exempt'
$specGrill = Try-ParseSingleLineTarget -StrippedContent $stripped -TagName 'spec-grill'

# 2. T4 强制声明 mutation-target 且高危变异零存活
if ($null -eq $mutationTarget) {
    throw "T4_GATE_MUTATION_TARGET_MISSING: T4 业务功能 06_design_contract.md 必须声明 <!-- mutation-target: {...} --> 元数据块 ($resolvedContractPath)"
}
if ($true -ne $mutationTarget.enforceZeroCriticalSurvivors) {
    throw "T4_GATE_CRITICAL_SURVIVORS_NOT_ENFORCED: T4 门禁要求 mutation-target.enforceZeroCriticalSurvivors 必须为 true，严禁放行游戏服高危变异存活 ($resolvedContractPath)"
}
if ($null -eq $mutationTarget.PSObject.Properties['minMutationScore'] -or ([double]$mutationTarget.minMutationScore -lt 0.80)) {
    throw "T4_GATE_MIN_MUTATION_SCORE_TOO_LOW: T4 门禁要求 mutation-target.minMutationScore >= 0.80，当前值=$($mutationTarget.minMutationScore) ($resolvedContractPath)"
}
if ($null -ne $mutationTarget.PSObject.Properties['maxTimedOutRatio'] -and $null -ne $mutationTarget.maxTimedOutRatio -and ([double]$mutationTarget.maxTimedOutRatio -gt 0.50)) {
    throw "T4_GATE_MAX_TIMED_OUT_RATIO_TOO_HIGH: T4 门禁要求 mutation-target.maxTimedOutRatio <= 0.50，当前值=$($mutationTarget.maxTimedOutRatio) ($resolvedContractPath)"
}

# 3. 扫描 STM-* 与 PFS-* 数据行特征（支持粗体/斜体/反引号格式，剥离 HTML 注释防止注释伪造），防止状态机/跨周期或跨服/异步锁玩法遗漏对应门禁声明
$stmRows = [System.Collections.Generic.List[string]]::new()
$pfsRows = [System.Collections.Generic.List[string]]::new()
$unFencedNoHtml = [regex]::Replace(($unFencedLines -join "`n"), '(?s)<!--.*?-->', '')
foreach ($ln in ($unFencedNoHtml -split "`r?`n")) {
    if ($ln -match '^\s*\|\s*(?:[*_~`]+\s*)?STM-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
        $stmRows.Add($ln)
    } elseif ($ln -match '^\s*\|\s*(?:[*_~`]+\s*)?PFS-\d+(?:\s*[*_~`]+)?(?:\s+[^|\r\n]+)?\s*\|') {
        $pfsRows.Add($ln)
    }
}

$stmText = ($stmRows -join "`n")
$pfsText = ($pfsRows -join "`n")
$requiresStatefulPbt = ($stmRows.Count -ge 3) -and (
    ($stmText -match '(跨天|跨周期|跨周|跨月|日切|重置|限购|上限|NewDay|NewDay5|周期|保底|通行证|刷新|冷却|计数|次/日|次/周)') -or
    ($pfsText -match '(00:00|05:00|NewDay|NewDay5|懒重置|周期自愈)')
)
if ($requiresStatefulPbt -and $null -eq $pbtTarget) {
    throw "T4_GATE_PBT_TARGET_REQUIRED_FOR_STATEFUL_CONTRACT: 检测到多状态/跨周期契约特征（STM行数=$($stmRows.Count)），必须声明 <!-- pbt-target: {...} --> 并补齐 PlayerStatefulTestBase 属性测试 ($resolvedContractPath)"
}

$requiresDstOrQuint = ($pfsText -match '(跨服|分布式锁|CrossServer|CrossRpc|DistributedLock|LockUtil|AsyncUtils|Async|Future|CompletableFuture|COMMITTED_BUT_TIMEOUT|RPC\s*超时|独立表异步|跨进程|RPC)')
if ($requiresDstOrQuint -and ($null -eq $dstTarget) -and ($null -eq $quintSpec)) {
    throw "T4_GATE_DST_TARGET_REQUIRED_FOR_ASYNC_OR_CROSS: 检测到 PFS-* 涉及跨服/异步锁/超时恢复特征，必须声明 <!-- dst-target: {...} --> 或 <!-- quint-spec: {...} --> ($resolvedContractPath)"
}

$hasValidExploitExempt = $false
if ($null -ne $exploitExempt) {
    $exemptReason = if ($null -ne $exploitExempt.PSObject.Properties['reason'] -and ($exploitExempt.reason -is [string])) { $exploitExempt.reason.Trim() } else { '' }
    $compactReason = ($exemptReason -replace '\s+', '')
    if ($compactReason.Length -lt 10 -or $exemptReason -match '(?i)(TODO_CONTRACT_|\bTODO\b|\bTBD\b|待定|暂缓|跳过|\bskip\b|\btemp\b)') {
        throw "T4_GATE_INVALID_EXPLOIT_EXEMPT_REASON: exploit-exempt.reason 必须提供不少于 10 个有效非空白字符且无占位的具体纯只读/底座无写协议理由 ($resolvedContractPath)"
    }
    $hasValidExploitExempt = $true
}
$requiresExploitTarget = ($stmRows.Count -ge 1) -and (-not $hasValidExploitExempt) -and (
    ($stmText -match '(Request|购买|领奖|领取|扣费|扣除|消耗|发奖|奖励|合成|分解|穿戴|升级|强化|抽奖|招募|刷新|捐献|申请|删除|修改|设置|兑换|出售|使用|写入|提交|Buy|Claim|Receive|Draw|Upgrade|Use|Sell|Donate|Update|Set|Create|Delete)') -or
    ($pfsText -match '(写协议|写入口|写前|定时快照|独立表|DbEntity|DAO|落库|保存)')
)
if ($RequireExploitForWrite.IsPresent -and $requiresExploitTarget -and ($null -eq $exploitTarget)) {
    throw "T4_GATE_EXPLOIT_TARGET_REQUIRED_FOR_WRITE_CONTRACT: 检测到写协议/资产状态变更契约特征，T4 门禁强制要求声明 <!-- exploit-target: {...} --> 接入 EXP-01..EXP-08 红队对抗（纯只读/无客户端写协议底座可声明具名 <!-- exploit-exempt: {`"reason`":`"...`"} -->） ($resolvedContractPath)"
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
}
if ($null -ne $quintSpec) {
    $plannedGates.Add('quint-spec')
}
if ($null -ne $exploitTarget) {
    $plannedGates.Add('exploit-gate')
}

$planSummary = [ordered]@{
    feature             = $featureName
    contractPath        = $resolvedContractPath
    specGrillPresent    = ($null -ne $specGrill)
    stmRowCount         = $stmRows.Count
    pfsRowCount         = $pfsRows.Count
    requiresStatefulPbt   = $requiresStatefulPbt
    requiresDstOrQuint    = $requiresDstOrQuint
    requiresExploitTarget = $requiresExploitTarget
    plannedGates          = @($plannedGates.ToArray())
}

if ($PlanOnly.IsPresent) {
    Write-Output ($planSummary | ConvertTo-Json -Depth 6 -Compress)
    Write-Output ("T4_ZERO_BUG_GATE_PLAN_READY: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
}

Push-Location $hostRoot
try {
    # 5. 统一执行一次生产编译，避免多个子门禁重复触发 Maven 编译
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
        if ($null -ne $mutationTarget.PSObject.Properties['maxTimedOutRatio'] -and $null -ne $mutationTarget.maxTimedOutRatio) {
            $mutArgs += @('-MaxTimedOutRatio', ([double]$mutationTarget.maxTimedOutRatio).ToString([System.Globalization.CultureInfo]::InvariantCulture))
        }
    }
    if ($RequireCleanRoom.IsPresent) {
        $mutArgs += '-RequireCleanRoom'
    }
    Write-Host '[t4-zero-bug-gate] [2] 执行 mutation-gate（高危算子 0 存活）...'
    & pwsh @mutArgs
    if ($LASTEXITCODE -ne 0) {
        throw "T4_GATE_MUTATION_FAILED: mutation-gate failed with exit code $LASTEXITCODE"
    }

    # Gate 3: stateful-pbt（声明 pbt-target 时按目标类执行）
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
        $dstArgs = @('-NoProfile', '-File', $dstScript, '-SkipCompile')
        if ($targetInfo.IsHostSpecPath) {
            $dstArgs += @('-Feature', $featureName)
        } else {
            if ($featureName -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
                $dstArgs += @('-Feature', $featureName)
            }
            $dstArgs += @('-ContractPath', $resolvedContractPath)
        }
        if ($RequireQuintCli.IsPresent) {
            $dstArgs += '-RequireCli'
        }
        if ($null -ne $quintSpec) {
            $dstArgs += '-SkipQuint'
        }
        Write-Host "[t4-zero-bug-gate] [4] 执行 dst-gate: feature=$featureName..."
        & pwsh @dstArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_DST_FAILED: dst-gate failed with exit code $LASTEXITCODE"
        }
    }
    if ($null -ne $quintSpec) {
        $quintScript = Join-Path $effectiveScriptsDir 'check-quint-spec.ps1'
        if (-not (Test-Path -LiteralPath $quintScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing check-quint-spec runner script: $quintScript"
        }
        $qArgs = @('-NoProfile', '-File', $quintScript, '-ContractPath', $resolvedContractPath)
        if ($RequireQuintCli.IsPresent) {
            $qArgs += '-RequireCli'
        }
        Write-Host "[t4-zero-bug-gate] [4] 校验 Quint 形式化规约与全部不变量: $resolvedContractPath..."
        & pwsh @qArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_QUINT_FAILED: check-quint-spec failed for '$resolvedContractPath' with exit code $LASTEXITCODE"
        }
    }

    # Gate 5: exploit-gate（Fail-Closed，绝不降级丢 vectors/moduleIds）
    if ($null -ne $exploitTarget) {
        $exploitScript = Join-Path $effectiveScriptsDir 'run-exploit-gate.ps1'
        if (-not (Test-Path -LiteralPath $exploitScript -PathType Leaf)) {
            throw "T4_GATE_RUNNER_MISSING: Missing exploit-gate runner script: $exploitScript"
        }
        $expArgs = @('-NoProfile', '-File', $exploitScript, '-SkipCompile')
        if ($targetInfo.IsHostSpecPath) {
            $expArgs += @('-Feature', $featureName)
        } else {
            if ($featureName -match '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
                $expArgs += @('-Feature', $featureName)
            }
            $expArgs += @('-ContractPath', $resolvedContractPath)
        }
        Write-Host "[t4-zero-bug-gate] [5] 执行 exploit-gate: feature=$featureName..."
        & pwsh @expArgs
        if ($LASTEXITCODE -ne 0) {
            throw "T4_GATE_EXPLOIT_FAILED: exploit-gate failed with exit code $LASTEXITCODE"
        }
    }

    Write-Output ("T4_ZERO_BUG_GATE_PASS: feature={0} gates={1}" -f $featureName, ($plannedGates -join ','))
    exit 0
} finally {
    Pop-Location
}
