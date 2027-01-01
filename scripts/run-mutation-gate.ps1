#Requires -Version 7.0
<#
.SYNOPSIS
    SOP 变异反证门禁与净室 AST 隔离验证入口（支持平台自检模式与业务功能靶向反证模式）。
.DESCRIPTION
    1. 无参默认模式（SOP Profile `mutation-gate`）：先全量编译生产代码，再运行 `MutationGatePlatformTest` 并逐方法核对 `test-suites/mutation-gate.json`；
    2. 业务靶向模式（传 `-Feature <FeatureName>` 或 `-TargetClasses ...`）：解析 `06_design_contract.md` 中的 `<!-- mutation-target: {...} -->`
       （或显式命令行覆写参数），校验三张可执行结构化契约表，驱动 `DynamicMutationTargetRunner#runConfiguredMutationGate` 对目标业务类实施同进程内存热变异门禁。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$TargetClasses = '',
    [string]$TestClasses = '',
    [string]$AcceptanceModuleIds = '',
    [ValidateSet('CONTRACT', 'MATRIX_SCAN', 'ALL')]
    [string]$AcceptanceMode = 'CONTRACT',
    [string]$TargetMethods = '',
    [string]$CleanRoomTestFiles = '',
    [string]$ForbiddenPackages = '',
    [double]$MinMutationScore = 0.0,
    [double]$MaxTimedOutRatio = 0.0,
    [int]$MaxMutantsPerClass = 0,
    [string]$ReportPath = '',
    [switch]$AllowCriticalSurvivors,
    [switch]$RequireCleanRoom,
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

function Strip-MarkdownCodeBlocks([string]$Text) {
    $lines = $Text -split "`r?`n"
    $clean = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})') {
                $marker = $Matches[1]
                $fc = $marker.Substring(0, 1)
                $rest = $line.Substring($line.IndexOf($marker) + $marker.Length)
                if ($fc -eq '`' -and $rest -match '`') {
                    $clean.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = $fc
                $fenceLen = $marker.Length
                continue
            }
            $clean.Add($line)
        } else {
            if ($line -match ('^\s{0,3}(' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',})\s*$')) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) { throw "MUTATION_GATE_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract" }
    $joined = $clean -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

if (-not [string]::IsNullOrWhiteSpace($Feature) -and ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$')) {
    throw "INVALID_MUTATION_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name without path separators"
}

$hasMinScoreParam = $PSBoundParameters.ContainsKey('MinMutationScore')
if ($hasMinScoreParam -and ([double]::IsNaN($MinMutationScore) -or [double]::IsInfinity($MinMutationScore) -or $MinMutationScore -le 0.0 -or $MinMutationScore -gt 1.0)) {
    throw "INVALID_MUTATION_MIN_SCORE: -MinMutationScore ($MinMutationScore) must be within (0.0, 1.0]"
}
$hasMaxTimedOutParam = $PSBoundParameters.ContainsKey('MaxTimedOutRatio')
if ($hasMaxTimedOutParam -and ([double]::IsNaN($MaxTimedOutRatio) -or [double]::IsInfinity($MaxTimedOutRatio) -or $MaxTimedOutRatio -le 0.0 -or $MaxTimedOutRatio -gt 1.0)) {
    throw "INVALID_MUTATION_MAX_TIMED_OUT_RATIO: -MaxTimedOutRatio ($MaxTimedOutRatio) must be within (0.0, 1.0]"
}
$hasMaxMutantsParam = $PSBoundParameters.ContainsKey('MaxMutantsPerClass')
if ($hasMaxMutantsParam -and $MaxMutantsPerClass -le 0) {
    throw "INVALID_MUTATION_MAX_MUTANTS_PER_CLASS: -MaxMutantsPerClass ($MaxMutantsPerClass) must be > 0"
}

# 在 Push-Location $hostRoot 与进入 game/ 子模块 Surefire basedir 前按调用方 CWD 预解析相对路径
$preResolvedCleanRoomFiles = ''
if (-not [string]::IsNullOrWhiteSpace($CleanRoomTestFiles)) {
    $resolvedCleanItems = [System.Collections.Generic.List[string]]::new()
    foreach ($rawEntry in ($CleanRoomTestFiles -split ',')) {
        $trimmedEntry = $rawEntry.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmedEntry)) { continue }
        $callerAbs = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($trimmedEntry))
        if (Test-Path -LiteralPath $callerAbs) {
            $resolvedCleanItems.Add($callerAbs)
        } else {
            $hostAbs = [IO.Path]::GetFullPath((Join-Path $hostRoot $trimmedEntry))
            if (Test-Path -LiteralPath $hostAbs) {
                $resolvedCleanItems.Add($hostAbs)
            } else {
                $resolvedCleanItems.Add($callerAbs)
            }
        }
    }
    $preResolvedCleanRoomFiles = ($resolvedCleanItems -join ',')
}
$preResolvedReportPath = ''
if (-not [string]::IsNullOrWhiteSpace($ReportPath)) {
    $preResolvedReportPath = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ReportPath))
}

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[mutation-gate] 执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    $isTargetedMode = (-not [string]::IsNullOrWhiteSpace($Feature)) -or (-not [string]::IsNullOrWhiteSpace($TargetClasses))
    if (-not $isTargetedMode) {
        $targetedOnlyParams = @('TestClasses', 'AcceptanceModuleIds', 'TargetMethods', 'CleanRoomTestFiles', 'ForbiddenPackages', 'MinMutationScore', 'MaxTimedOutRatio', 'MaxMutantsPerClass', 'ReportPath', 'AllowCriticalSurvivors', 'RequireCleanRoom')
        $orphanParams = @($targetedOnlyParams | Where-Object { $PSBoundParameters.ContainsKey($_) })
        if ($orphanParams.Count -gt 0) {
            throw "MUTATION_GATE_TARGET_REQUIRED: Targeted parameter(s) [$($orphanParams -join ', ')] require -Feature or -TargetClasses (refusing silent fallback to platform self-test)"
        }
        $defaultMutSuiteJson = Join-Path $aiRoot 'context/test-suites/mutation-gate.json'
        if (-not (Test-Path -LiteralPath $defaultMutSuiteJson -PathType Leaf)) {
            throw "MUTATION_GATE_EXPECTED_SUITE_MISSING: Missing required platform suite manifest: $defaultMutSuiteJson"
        }
        & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' `
            -Project 'game' `
            -Test 'MutationGatePlatformTest' `
            -ExpectedTestsFile './.ai-workspace/context/test-suites/mutation-gate.json'
        exit $LASTEXITCODE
    }

    $effTargets = $TargetClasses
    $effTests = $TestClasses
    $effModuleIds = $AcceptanceModuleIds
    $effMinScore = if ($hasMinScoreParam) { $MinMutationScore } else { 0.80 }
    $effMaxTimedOutRatio = if ($hasMaxTimedOutParam) { $MaxTimedOutRatio } else { 0.50 }
    $effZeroCritical = (-not $AllowCriticalSurvivors.IsPresent)

    if (-not [string]::IsNullOrWhiteSpace($Feature)) {
        $featuresRoot = [IO.Path]::GetFullPath((Join-Path $hostRoot '.ai-specs/features')).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        $contractPath = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$Feature/06_design_contract.md"))
        if (-not $contractPath.StartsWith($featuresRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "INVALID_MUTATION_FEATURE_PATH: resolved contract '$contractPath' escapes .ai-specs/features"
        }
        & pwsh -NoProfile -File './.ai-workspace/scripts/check-design-contract.ps1' `
            -ContractPath $contractPath `
            -StrictStructuredTables
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
        $raw = [IO.File]::ReadAllText($contractPath, [Text.Encoding]::UTF8)
        $stripped = Strip-MarkdownCodeBlocks -Text $raw
        $m = [regex]::Match($stripped, '<!--\s*mutation-target:\s*(\{[^\r\n]*?\})\s*-->')
        if (-not $m.Success -and [string]::IsNullOrWhiteSpace($effTargets)) {
            throw "MUTATION_TARGET_MISSING: No <!-- mutation-target: {...} --> declared in $contractPath and -TargetClasses not provided"
        }
        if ($m.Success) {
            $parsed = $m.Groups[1].Value | ConvertFrom-Json -ErrorAction Stop
            if ([string]::IsNullOrWhiteSpace($effTargets) -and $null -ne $parsed.targetClasses) {
                $effTargets = ($parsed.targetClasses -join ',')
            }
            if ([string]::IsNullOrWhiteSpace($effTests) -and $null -ne $parsed.testClasses) {
                $effTests = ($parsed.testClasses -join ',')
            }
            if ([string]::IsNullOrWhiteSpace($effModuleIds) -and $null -ne $parsed.PSObject.Properties['acceptanceModuleIds'] -and $null -ne $parsed.acceptanceModuleIds) {
                $effModuleIds = ($parsed.acceptanceModuleIds -join ',')
            }
            if (-not $hasMinScoreParam -and $null -ne $parsed.PSObject.Properties['minMutationScore']) {
                $effMinScore = [double]$parsed.minMutationScore
            }
            if (-not $hasMaxTimedOutParam -and $null -ne $parsed.PSObject.Properties['maxTimedOutRatio']) {
                $effMaxTimedOutRatio = [double]$parsed.maxTimedOutRatio
            }
            if (-not $AllowCriticalSurvivors.IsPresent -and $null -ne $parsed.PSObject.Properties['enforceZeroCriticalSurvivors']) {
                $effZeroCritical = [bool]$parsed.enforceZeroCriticalSurvivors
            }
        }
    }

    $envKeys = @(
        'AI_MUTATION_GATE_TARGET_CLASSES',
        'AI_MUTATION_GATE_TEST_CLASSES',
        'AI_MUTATION_GATE_ACCEPTANCE_MODULES',
        'AI_MUTATION_GATE_ACCEPTANCE_MODE',
        'AI_MUTATION_GATE_MIN_SCORE',
        'AI_MUTATION_GATE_MAX_TIMED_OUT_RATIO',
        'AI_MUTATION_GATE_ENFORCE_ZERO_CRITICAL',
        'AI_MUTATION_GATE_TARGET_METHODS',
        'AI_MUTATION_GATE_CLEAN_ROOM_FILES',
        'AI_MUTATION_GATE_FORBIDDEN_PACKAGES',
        'AI_MUTATION_GATE_REQUIRE_CLEAN_ROOM',
        'AI_MUTATION_GATE_MAX_MUTANTS_PER_CLASS',
        'AI_MUTATION_GATE_REPORT_PATH'
    )
    $savedEnv = @{}
    foreach ($ek in $envKeys) {
        $savedEnv[$ek] = if (Test-Path -LiteralPath ("Env:\" + $ek)) { (Get-Item -LiteralPath ("Env:\" + $ek)).Value } else { $null }
    }
    try {
        $env:AI_MUTATION_GATE_TARGET_CLASSES = $effTargets
        $env:AI_MUTATION_GATE_TEST_CLASSES = $effTests
        $env:AI_MUTATION_GATE_ACCEPTANCE_MODULES = $effModuleIds
        $env:AI_MUTATION_GATE_ACCEPTANCE_MODE = $AcceptanceMode
        $env:AI_MUTATION_GATE_MIN_SCORE = $effMinScore.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $env:AI_MUTATION_GATE_MAX_TIMED_OUT_RATIO = $effMaxTimedOutRatio.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $env:AI_MUTATION_GATE_ENFORCE_ZERO_CRITICAL = $effZeroCritical.ToString().ToLowerInvariant()
        $env:AI_MUTATION_GATE_TARGET_METHODS = $TargetMethods
        $env:AI_MUTATION_GATE_CLEAN_ROOM_FILES = $preResolvedCleanRoomFiles
        $env:AI_MUTATION_GATE_FORBIDDEN_PACKAGES = $ForbiddenPackages
        $env:AI_MUTATION_GATE_REQUIRE_CLEAN_ROOM = $RequireCleanRoom.IsPresent.ToString().ToLowerInvariant()
        if ($MaxMutantsPerClass -gt 0) { $env:AI_MUTATION_GATE_MAX_MUTANTS_PER_CLASS = [string]$MaxMutantsPerClass }
        else { Remove-Item -Path 'Env:\AI_MUTATION_GATE_MAX_MUTANTS_PER_CLASS' -ErrorAction SilentlyContinue }
        if (-not [string]::IsNullOrWhiteSpace($preResolvedReportPath)) { $env:AI_MUTATION_GATE_REPORT_PATH = $preResolvedReportPath }
        else { Remove-Item -Path 'Env:\AI_MUTATION_GATE_REPORT_PATH' -ErrorAction SilentlyContinue }

        & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' `
            -Project 'game' `
            -Test 'DynamicMutationTargetRunner#runConfiguredMutationGate'
        exit $LASTEXITCODE
    } finally {
        foreach ($ek in $envKeys) {
            if ($null -eq $savedEnv[$ek]) { Remove-Item -Path ("Env:\" + $ek) -ErrorAction SilentlyContinue }
            else { Set-Item -Path ("Env:\" + $ek) -Value $savedEnv[$ek] }
        }
    }
} finally {
    Pop-Location
}
