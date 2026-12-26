#requires -Version 7.0
<#
.SYNOPSIS
    静态校验 06_design_contract.md 的可执行结构化设计契约三表（STM-* / INV-* / PFS-*）与 mutation-target 靶点元数据块。
.PARAMETER ContractPath
    待校验的单个 06_design_contract.md 文件路径；未传时扫描 .ai-specs/features/*/06_design_contract.md。
.PARAMETER StrictStructuredTables
    强制要求目标契约包含非空的三张核心结构化契约表（STM-*、INV-*、PFS-*）且不含 TODO_CONTRACT_ 占位符。
    注：凡声明了 <!-- mutation-target: {...} --> 的契约文件会自动启用三表完整性核验。
#>
[CmdletBinding()]
param(
    [string]$ContractPath = '',
    [switch]$StrictStructuredTables
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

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

function Test-JavaClassName([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    return ($Name -match '^[A-Za-z_$][A-Za-z0-9_$]*(\.[A-Za-z_$][A-Za-z0-9_$]*)+$')
}

function Assert-ValidDesignContract([string]$FilePath, [bool]$RequireTables) {
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "DESIGN_CONTRACT_NOT_FOUND: $FilePath"
    }
    $rawContent = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8)
    $stripped = Strip-MarkdownCodeBlocksAndSpans -Text $rawContent

    $mutMatches = [regex]::Matches($stripped, '(?s)<!--\s*mutation-target:(.*?)-->')
    if ($mutMatches.Count -gt 1) {
        throw "DUPLICATE_MUTATION_TARGET: Found $($mutMatches.Count) mutation-target blocks in $FilePath (at most 1 allowed)"
    }

    $hasMutationTarget = ($mutMatches.Count -eq 1)
    if ($hasMutationTarget) {
        $rawInner = $mutMatches[0].Groups[1].Value.Trim()
        if (($rawInner -match '[\r\n]') -or -not ($rawInner.StartsWith('{') -and $rawInner.EndsWith('}'))) {
            throw "INVALID_MUTATION_TARGET_FORMAT: mutation-target must be a single-line JSON object in $FilePath"
        }
        $parsed = $null
        try {
            $parsed = ConvertFrom-Json -InputObject $rawInner -ErrorAction Stop
        } catch {
            throw "INVALID_MUTATION_TARGET_JSON: $FilePath -> $($_.Exception.Message)"
        }
        if ($null -eq $parsed.PSObject.Properties['targetClasses'] -or -not ($parsed.targetClasses -is [array]) -or $parsed.targetClasses.Count -eq 0) {
            throw "INVALID_MUTATION_TARGET_CLASSES: targetClasses must be a non-empty string array of Java FQCNs in $FilePath"
        }
        foreach ($cls in $parsed.targetClasses) {
            if (-not ($cls -is [string]) -or -not (Test-JavaClassName $cls) -or $cls -match 'TODO_CONTRACT_') {
                throw "INVALID_MUTATION_TARGET_CLASS_ITEM: '$cls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        if ($null -eq $parsed.PSObject.Properties['testClasses'] -or -not ($parsed.testClasses -is [array])) {
            throw "INVALID_MUTATION_TEST_CLASSES: testClasses must be a string array in $FilePath"
        }
        foreach ($tcls in $parsed.testClasses) {
            if (-not ($tcls -is [string]) -or -not (Test-JavaClassName $tcls) -or $tcls -match 'TODO_CONTRACT_') {
                throw "INVALID_MUTATION_TEST_CLASS_ITEM: '$tcls' is not a valid concrete Java FQCN in $FilePath"
            }
        }
        $hasAcceptanceIds = ($null -ne $parsed.PSObject.Properties['acceptanceModuleIds'] -and ($parsed.acceptanceModuleIds -is [array]) -and $parsed.acceptanceModuleIds.Count -gt 0)
        if ($parsed.testClasses.Count -eq 0 -and -not $hasAcceptanceIds) {
            throw "EMPTY_MUTATION_PROBES: mutation-target must specify at least one testClasses entry or non-empty acceptanceModuleIds in $FilePath"
        }
        if ($null -ne $parsed.PSObject.Properties['acceptanceModuleIds']) {
            if (-not ($parsed.acceptanceModuleIds -is [array])) {
                throw "INVALID_MUTATION_ACCEPTANCE_IDS: acceptanceModuleIds must be a string array in $FilePath"
            }
            foreach ($mid in $parsed.acceptanceModuleIds) {
                if (-not ($mid -is [string]) -or [string]::IsNullOrWhiteSpace($mid)) {
                    throw "INVALID_MUTATION_ACCEPTANCE_ID_ITEM: '$mid' in $FilePath"
                }
            }
        }
        if ($null -eq $parsed.PSObject.Properties['minMutationScore']) {
            throw "MISSING_MIN_MUTATION_SCORE: mutation-target.minMutationScore is required in $FilePath"
        }
        $score = [double]$parsed.minMutationScore
        if ($score -le 0.0 -or $score -gt 1.0) {
            throw "INVALID_MIN_MUTATION_SCORE: minMutationScore ($score) must be within (0.0, 1.0] in $FilePath"
        }
        if ($null -eq $parsed.PSObject.Properties['enforceZeroCriticalSurvivors'] -or -not ($parsed.enforceZeroCriticalSurvivors -is [bool])) {
            throw "INVALID_CRITICAL_SURVIVORS_FLAG: enforceZeroCriticalSurvivors must be boolean in $FilePath"
        }
        if ($null -ne $parsed.PSObject.Properties['maxTimedOutRatio']) {
            $maxTo = [double]$parsed.maxTimedOutRatio
            if ([double]::IsNaN($maxTo) -or [double]::IsInfinity($maxTo) -or $maxTo -le 0.0 -or $maxTo -gt 1.0) {
                throw "INVALID_MAX_TIMED_OUT_RATIO: maxTimedOutRatio ($maxTo) must be within (0.0, 1.0] in $FilePath"
            }
        }
    }

    $effectiveStrict = $RequireTables -or $hasMutationTarget
    if ($effectiveStrict) {
        if ($rawContent -match 'TODO_CONTRACT_[A-Za-z0-9_\p{L}]+') {
            throw "UNRESOLVED_CONTRACT_PLACEHOLDER: Found unresolved TODO_CONTRACT_* placeholder in $FilePath"
        }
        # 校验三张核心结构化契约表格均至少拥有一行正式编号记录（STM-xx / INV-xx / PFS-xx）
        if ($rawContent -notmatch '(?m)^\s*\|\s*`?STM-\d+`?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_STATE_TRANSITION_MATRIX_ROW: Structured contract must contain at least one '| STM-01 | ... |' table row in $FilePath"
        }
        if ($rawContent -notmatch '(?m)^\s*\|\s*`?INV-\d+`?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_CONSERVATION_INVARIANT_ROW: Structured contract must contain at least one '| INV-01 | ... |' table row in $FilePath"
        }
        if ($rawContent -notmatch '(?m)^\s*\|\s*`?PFS-\d+`?(?:\s+[^|\r\n]+)?\s*\|') {
            throw "MISSING_PERSISTENCE_SEMANTICS_ROW: Structured contract must contain at least one '| PFS-01 | ... |' table row in $FilePath"
        }
    }
    return [pscustomobject]@{
        Path              = $FilePath
        HasMutationTarget = $hasMutationTarget
        TablesVerified    = $effectiveStrict
    }
}

$targets = [System.Collections.Generic.List[string]]::new()
if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath)
    $targets.Add($resolved)
} else {
    $featuresRoot = Join-Path $hostRoot '.ai-specs/features'
    if (Test-Path -LiteralPath $featuresRoot -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $featuresRoot -Recurse -File -Filter '06_design_contract.md' -ErrorAction SilentlyContinue)) {
            $targets.Add($f.FullName)
        }
    }
}

$verifiedCount = 0
$strictCount = 0
foreach ($target in $targets) {
    $res = Assert-ValidDesignContract -FilePath $target -RequireTables $StrictStructuredTables.IsPresent
    $verifiedCount++
    if ($res.TablesVerified) { $strictCount++ }
}

Write-Output "DESIGN_CONTRACT_CHECK_PASS: scanned=$verifiedCount strictVerified=$strictCount"
