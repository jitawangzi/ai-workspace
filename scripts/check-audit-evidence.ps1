#Requires -Version 7.0
<#
.SYNOPSIS
    反证式审计证据卡（Proof-Carrying Audit）静态硬校验门禁。
.DESCRIPTION
    核验三路正交窄域猎手（NUMERICAL_ASSET / CROSS_TABLE_LEGACY / ASYNC_VIEW_SYNC）产出的
    audit-evidence-card-*.json：
    1. 强校验 JSON Schema、合法角色枚举、非空 checks[]（防敷衍 PASS）与合法 findings[]；
    2. 逐条核验 file 路径在宿主源码根内物理存在（防路径穿越）、line 为有效非空非注释代码行、symbol 在目标源码中真实存在；
    3. 核验 CONFIRMED_RED 项必须附具体非空 reproTest；
    4. 支持 -RequireAllThreeRoles（强制三路正交角色齐备）、-RequireCrossModel（强制审计与编码模型异构）
       及 -RequireConfirmedRedForFix（阻止未跑出 RED 复现的 HIGH 级猜测项直接触发改码）。
.PARAMETER Feature
    目标功能名（默认扫描 .ai-specs/features/<Feature>/findings/audit-evidence-card-*.json）。
.PARAMETER FindingsDir
    显式指定 findings 目录路径（优先于 -Feature 与 AI_SOP_SPEC_DIR）。
.PARAMETER CardPath
    显式指定单个或多个证据卡 JSON 文件路径（最高优先级）。
.PARAMETER SourceRoot
    源码校验根目录（默认当前宿主工程根；单测可注入临时目录）。
.PARAMETER RequireAllThreeRoles
    强制同时存在且不重复覆盖 NUMERICAL_ASSET、CROSS_TABLE_LEGACY、ASYNC_VIEW_SYNC 三路证据卡。
.PARAMETER RequireCrossModel
    强制每张证据卡均声明非空且互不相同的 auditorModel 与 implementerModel。
.PARAMETER RequireConfirmedRedForFix
    强制要求全部 severity=HIGH 的 findings 均已为 CONFIRMED_RED（拦截未验证幻觉误报直接改生产源码）。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$FindingsDir = '',
    [string[]]$CardPath = @(),
    [string]$SourceRoot = '',
    [switch]$RequireAllThreeRoles,
    [switch]$RequireCrossModel,
    [switch]$RequireConfirmedRedForFix
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$effectiveSourceRoot = if ([string]::IsNullOrWhiteSpace($SourceRoot)) {
    [IO.Path]::GetFullPath($hostRoot)
} else {
    [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SourceRoot))
}
$sourceRootPrefix = $effectiveSourceRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar

$validRoles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
foreach ($r in @('NUMERICAL_ASSET', 'CROSS_TABLE_LEGACY', 'ASYNC_VIEW_SYNC')) {
    [void]$validRoles.Add($r)
}

$fileLinesCache = @{}

function Get-ValidatedSourceLines([string]$RelFile, [string]$CardFile) {
    if ([string]::IsNullOrWhiteSpace($RelFile) -or $RelFile -match 'TODO_AUDIT_') {
        throw "AUDIT_EVIDENCE_INVALID_FILE: Empty or placeholder file path '$RelFile' in $CardFile"
    }
    if ([IO.Path]::IsPathRooted($RelFile) -or $RelFile -match '(^|[\\/])\.\.([\\/]|$)') {
        throw "AUDIT_EVIDENCE_PATH_TRAVERSAL: File path '$RelFile' must be relative without '..' in $CardFile"
    }
    $fullPath = [IO.Path]::GetFullPath((Join-Path $effectiveSourceRoot $RelFile))
    if (-not $fullPath.StartsWith($sourceRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "AUDIT_EVIDENCE_PATH_TRAVERSAL: Resolved path '$fullPath' escapes source root in $CardFile"
    }
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "AUDIT_EVIDENCE_FILE_NOT_FOUND: Source file '$RelFile' does not exist under '$effectiveSourceRoot' (card: $CardFile)"
    }
    if (-not $fileLinesCache.ContainsKey($fullPath)) {
        $fileLinesCache[$fullPath] = [IO.File]::ReadAllLines($fullPath, [Text.Encoding]::UTF8)
    }
    return ,$fileLinesCache[$fullPath]
}

function Assert-RealCodeLine([string[]]$Lines, [object]$LineObj, [string]$RelFile, [string]$CardFile) {
    if ($null -eq $LineObj -or (-not ($LineObj -is [int] -or $LineObj -is [long]))) {
        throw "AUDIT_EVIDENCE_INVALID_LINE: Line number must be a positive integer for '$RelFile' in $CardFile"
    }
    $lineNum = [int]$LineObj
    if ($lineNum -lt 1 -or $lineNum -gt $Lines.Length) {
        throw "AUDIT_EVIDENCE_LINE_OUT_OF_RANGE: Line $lineNum is out of range (1..$($Lines.Length)) for '$RelFile' in $CardFile"
    }
    $lineText = $Lines[$lineNum - 1].Trim()
    if ([string]::IsNullOrWhiteSpace($lineText) -or
        $lineText -match '^//' -or
        $lineText -match '^/\*' -or
        $lineText -match '^\*' -or
        $lineText -match '^\*/$') {
        throw "AUDIT_EVIDENCE_NON_CODE_LINE: Line $lineNum of '$RelFile' is blank or comment-only ('$lineText') in $CardFile"
    }
}

function Assert-SymbolExistsInSource([string[]]$Lines, [string]$Symbol, [string]$RelFile, [string]$CardFile) {
    if ([string]::IsNullOrWhiteSpace($Symbol) -or $Symbol -match 'TODO_AUDIT_|^TODO$') {
        throw "AUDIT_EVIDENCE_INVALID_SYMBOL: Empty or placeholder symbol '$Symbol' for '$RelFile' in $CardFile"
    }
    $joined = $Lines -join "`n"
    $pattern = '(?<![A-Za-z0-9_$])' + [regex]::Escape($Symbol.Trim()) + '(?![A-Za-z0-9_$])'
    if ($joined -notmatch $pattern) {
        throw "AUDIT_EVIDENCE_SYMBOL_NOT_FOUND: Symbol '$Symbol' not found in '$RelFile' (card: $CardFile)"
    }
}

function Resolve-TargetCards {
    $resolvedList = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $CardPath -and $CardPath.Count -gt 0) {
        foreach ($cp in $CardPath) {
            if ([string]::IsNullOrWhiteSpace($cp)) { continue }
            $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($cp)
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
                throw "AUDIT_EVIDENCE_CARD_NOT_FOUND: Evidence card not found: '$full'"
            }
            $resolvedList.Add($full)
        }
        if ($resolvedList.Count -eq 0) {
            throw 'AUDIT_EVIDENCE_NO_CARDS: -CardPath did not contain any valid file path'
        }
        return $resolvedList.ToArray()
    }

    $dirToScan = ''
    if (-not [string]::IsNullOrWhiteSpace($FindingsDir)) {
        $dirToScan = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($FindingsDir)
    } elseif (-not [string]::IsNullOrWhiteSpace($Feature)) {
        if ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw "AUDIT_EVIDENCE_INVALID_FEATURE: -Feature '$Feature' must be a single alphanumeric feature directory name"
        }
        $dirToScan = Join-Path $hostRoot ".ai-specs/features/$Feature/findings"
    } elseif (-not [string]::IsNullOrWhiteSpace($env:AI_SOP_SPEC_DIR)) {
        $dirToScan = Join-Path $env:AI_SOP_SPEC_DIR 'findings'
    } else {
        throw 'AUDIT_EVIDENCE_TARGET_MISSING: 请传入 -CardPath、-FindingsDir、-Feature，或在设置了 AI_SOP_SPEC_DIR 的 SOP 任务环境中运行。'
    }

    if (-not (Test-Path -LiteralPath $dirToScan -PathType Container)) {
        throw "AUDIT_EVIDENCE_DIR_NOT_FOUND: Findings directory not found: '$dirToScan'"
    }
    foreach ($f in (Get-ChildItem -LiteralPath $dirToScan -File -Filter 'audit-evidence-card-*.json' | Sort-Object Name)) {
        $resolvedList.Add($f.FullName)
    }
    if ($resolvedList.Count -eq 0) {
        throw "AUDIT_EVIDENCE_NO_CARDS: No audit-evidence-card-*.json files found under '$dirToScan'"
    }
    return $resolvedList.ToArray()
}

$cards = Resolve-TargetCards
$seenRoles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$totalChecks = 0
$totalFindings = 0
$confirmedRedCount = 0
$unprovenHighCount = 0

foreach ($cardFile in $cards) {
    $rawJson = [IO.File]::ReadAllText($cardFile, [Text.Encoding]::UTF8)
    $parsed = $null
    try {
        $parsed = ConvertFrom-Json -InputObject $rawJson -ErrorAction Stop
    } catch {
        throw "AUDIT_EVIDENCE_INVALID_JSON: Failed to parse '$cardFile': $($_.Exception.Message)"
    }

    if ($null -eq $parsed -or $parsed.schemaVersion -ne '1.0') {
        throw "AUDIT_EVIDENCE_INVALID_SCHEMA_VERSION: schemaVersion must be '1.0' in $cardFile"
    }
    $role = [string]$parsed.auditorRole
    if (-not $validRoles.Contains($role)) {
        throw "AUDIT_EVIDENCE_INVALID_ROLE: auditorRole '$role' must be one of NUMERICAL_ASSET, CROSS_TABLE_LEGACY, ASYNC_VIEW_SYNC in $cardFile"
    }
    if (-not $seenRoles.Add($role)) {
        throw "AUDIT_EVIDENCE_DUPLICATE_ROLE: Duplicate auditorRole '$role' across cards (detected in $cardFile)"
    }

    $auditorModel = [string]$parsed.auditorModel
    $implementerModel = [string]$parsed.implementerModel
    if ($RequireCrossModel.IsPresent) {
        if ([string]::IsNullOrWhiteSpace($auditorModel) -or $auditorModel -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_MISSING_AUDITOR_MODEL: auditorModel is required under -RequireCrossModel in $cardFile"
        }
        if ([string]::IsNullOrWhiteSpace($implementerModel) -or $implementerModel -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_MISSING_IMPLEMENTER_MODEL: implementerModel is required under -RequireCrossModel in $cardFile"
        }
        if ($auditorModel.Trim() -ieq $implementerModel.Trim()) {
            throw "AUDIT_EVIDENCE_SAME_MODEL_VIOLATION: auditorModel ('$auditorModel') must differ from implementerModel ('$implementerModel') under -RequireCrossModel in $cardFile"
        }
    }

    if ($null -eq $parsed.PSObject.Properties['checks'] -or -not ($parsed.checks -is [array]) -or $parsed.checks.Count -eq 0) {
        throw "AUDIT_EVIDENCE_EMPTY_CHECKS: checks[] must be a non-empty array of verified code locations in $cardFile"
    }
    foreach ($chk in $parsed.checks) {
        if ([string]::IsNullOrWhiteSpace([string]$chk.protocol) -or [string]$chk.protocol -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_INVALID_CHECK_PROTOCOL: check.protocol must be non-empty concrete protocol/entry name in $cardFile"
        }
        if ([string]::IsNullOrWhiteSpace([string]$chk.checkPoint) -or [string]$chk.checkPoint -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_INVALID_CHECK_POINT: check.checkPoint must be non-empty in $cardFile"
        }
        $verdict = [string]$chk.verdict
        if ($verdict -notin @('OK', 'RISK')) {
            throw "AUDIT_EVIDENCE_INVALID_VERDICT: check.verdict '$verdict' must be 'OK' or 'RISK' in $cardFile"
        }
        $lines = Get-ValidatedSourceLines -RelFile ([string]$chk.file) -CardFile $cardFile
        Assert-RealCodeLine -Lines $lines -LineObj $chk.line -RelFile ([string]$chk.file) -CardFile $cardFile
        Assert-SymbolExistsInSource -Lines $lines -Symbol ([string]$chk.symbol) -RelFile ([string]$chk.file) -CardFile $cardFile
        $totalChecks++
    }

    if ($null -eq $parsed.PSObject.Properties['findings'] -or -not ($parsed.findings -is [array])) {
        throw "AUDIT_EVIDENCE_INVALID_FINDINGS: findings[] must be an array (may be empty) in $cardFile"
    }
    $seenFindingIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($fd in $parsed.findings) {
        $fid = [string]$fd.id
        if ([string]::IsNullOrWhiteSpace($fid) -or $fid -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_INVALID_FINDING_ID: finding.id must be non-empty in $cardFile"
        }
        if (-not $seenFindingIds.Add($fid)) {
            throw "AUDIT_EVIDENCE_DUPLICATE_FINDING_ID: Duplicate finding.id '$fid' in $cardFile"
        }
        $sev = [string]$fd.severity
        if ($sev -notin @('HIGH', 'MEDIUM', 'LOW')) {
            throw "AUDIT_EVIDENCE_INVALID_SEVERITY: finding '$fid' severity '$sev' must be HIGH, MEDIUM, or LOW in $cardFile"
        }
        if ([string]::IsNullOrWhiteSpace([string]$fd.summary) -or [string]$fd.summary -match 'TODO_AUDIT_') {
            throw "AUDIT_EVIDENCE_INVALID_SUMMARY: finding '$fid' summary must be non-empty in $cardFile"
        }
        $proofStatus = [string]$fd.proofStatus
        if ($proofStatus -notin @('UNPROVEN_OBSERVATION', 'CONFIRMED_RED')) {
            throw "AUDIT_EVIDENCE_INVALID_PROOF_STATUS: finding '$fid' proofStatus '$proofStatus' must be UNPROVEN_OBSERVATION or CONFIRMED_RED in $cardFile"
        }
        $reproTest = [string]$fd.reproTest
        if ($proofStatus -eq 'CONFIRMED_RED') {
            if ([string]::IsNullOrWhiteSpace($reproTest) -or $reproTest -match 'TODO_AUDIT_|^TODO$') {
                throw "AUDIT_EVIDENCE_MISSING_REPRO_TEST: CONFIRMED_RED finding '$fid' must provide concrete reproTest in $cardFile"
            }
            $confirmedRedCount++
        } elseif ($sev -eq 'HIGH') {
            $unprovenHighCount++
            if ($RequireConfirmedRedForFix.IsPresent) {
                throw "AUDIT_EVIDENCE_UNPROVEN_HIGH_FINDING: HIGH finding '$fid' is still UNPROVEN_OBSERVATION; reproduce a real RED test before editing src/main ($cardFile)"
            }
        }
        $fdLines = Get-ValidatedSourceLines -RelFile ([string]$fd.file) -CardFile $cardFile
        Assert-RealCodeLine -Lines $fdLines -LineObj $fd.line -RelFile ([string]$fd.file) -CardFile $cardFile
        $totalFindings++
    }
}

if ($RequireAllThreeRoles.IsPresent) {
    $missingRoles = [System.Collections.Generic.List[string]]::new()
    foreach ($reqRole in @('NUMERICAL_ASSET', 'CROSS_TABLE_LEGACY', 'ASYNC_VIEW_SYNC')) {
        if (-not $seenRoles.Contains($reqRole)) {
            $missingRoles.Add($reqRole)
        }
    }
    if ($missingRoles.Count -gt 0) {
        throw ("AUDIT_EVIDENCE_MISSING_ROLES: Missing required orthogonal hunter role(s): {0}" -f ($missingRoles -join ', '))
    }
}

Write-Output ("AUDIT_EVIDENCE_CHECK_PASS: cards={0} roles={1} checks={2} findings={3} confirmedRed={4} unprovenHigh={5}" -f $cards.Count, (($seenRoles | Sort-Object) -join ','), $totalChecks, $totalFindings, $confirmedRedCount, $unprovenHighCount)
exit 0
