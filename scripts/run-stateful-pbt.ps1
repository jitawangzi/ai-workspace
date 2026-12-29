#Requires -Version 7.0
<#
.SYNOPSIS
    SOP 有状态属性测试基座（Stateful PBT）与确定性种子重放验证入口。
.DESCRIPTION
    1. 无参默认模式（SOP Profile `stateful-pbt`）：先执行全工程生产类编译，再运行 `StatefulPropertyPlatformTest`
       并逐方法核对 `test-suites/stateful-pbt.json`（覆盖路径坍缩、5 类经典状态 Bug 校准、真实 Player 冷重载/重登、
       真实商店 0x15 长序列轰炸、二阶段变异引擎协同、生产态 Fail-Closed 防护与首轮审计加固回归）；
    2. 业务靶向与种子重放模式：传 `-TestClass <类名>`（可选 `-Tries` / `-MaxSteps` / `-Seed` / `-MaxShrinkAttempts` / `-ExpectedTestsFile`），
       对指定基于 `PlayerStatefulTestBase` 的状态机属性测试执行长序列轰炸，或持失败报告中的 64 位 `Seed` 1 秒确定性复现。
    注意：`-Tries` / `-MaxSteps` / `-Seed` / `-MaxShrinkAttempts` 仅对配置中启用 `honorSystemPropertyOverrides(true)`
    的测试生效（默认开启）；平台自检 `StatefulPropertyPlatformTest` 中仅 `TC-SPT-04` 响应外部覆写，其余校准用例锁定固定种子。
#>
[CmdletBinding()]
param(
    [string]$TestClass = '',
    [int]$Tries = 0,
    [int]$MaxSteps = 0,
    [string]$Seed = '',
    [int]$MaxShrinkAttempts = -1,
    [string]$ExpectedTestsFile = '',
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

if ($Tries -lt 0) {
    throw "INVALID_STATEFUL_TRIES: -Tries must be >= 0 (0 means use test default), got '$Tries'"
}
if ($MaxSteps -lt 0) {
    throw "INVALID_STATEFUL_MAX_STEPS: -MaxSteps must be >= 0 (0 means use test default), got '$MaxSteps'"
}
if ($MaxShrinkAttempts -lt -1) {
    throw "INVALID_STATEFUL_MAX_SHRINK: -MaxShrinkAttempts must be >= -1 (-1 means use test default), got '$MaxShrinkAttempts'"
}

$extraArgs = [System.Collections.Generic.List[string]]::new()
if ($Tries -gt 0) {
    $extraArgs.Add("-Dstateful.pbt.tries=$Tries")
}
if ($MaxSteps -gt 0) {
    $extraArgs.Add("-Dstateful.pbt.maxSteps=$MaxSteps")
}
if (-not [string]::IsNullOrWhiteSpace($Seed)) {
    $parsedSeed = 0L
    if (-not [long]::TryParse($Seed.Trim(), [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSeed)) {
        throw "INVALID_STATEFUL_SEED: -Seed must be a signed 64-bit integer, got '$Seed'"
    }
    $extraArgs.Add("-Dstateful.pbt.seed=$parsedSeed")
    $extraArgs.Add("-Dpbt.seed=$parsedSeed")
}
if ($MaxShrinkAttempts -ge 0) {
    $extraArgs.Add("-Dstateful.pbt.maxShrinkAttempts=$MaxShrinkAttempts")
}

# 在 Push-Location $hostRoot 前按调用方工作目录预解析相对 -ExpectedTestsFile，兼容外部 CWD 与仓库相对路径
$preResolvedExpectedTestsFile = ''
if (-not [string]::IsNullOrWhiteSpace($ExpectedTestsFile)) {
    $trimmedExp = $ExpectedTestsFile.Trim()
    $callerExpAbs = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($trimmedExp))
    if (Test-Path -LiteralPath $callerExpAbs -PathType Leaf) {
        $preResolvedExpectedTestsFile = $callerExpAbs
    } else {
        $hostExpAbs = [IO.Path]::GetFullPath((Join-Path $hostRoot $trimmedExp))
        if (Test-Path -LiteralPath $hostExpAbs -PathType Leaf) {
            $preResolvedExpectedTestsFile = $hostExpAbs
        } else {
            $preResolvedExpectedTestsFile = $trimmedExp
        }
    }
}

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[stateful-pbt] 执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    if ([string]::IsNullOrWhiteSpace($TestClass)) {
        $invokeParams = @{
            Project           = 'game'
            Test              = 'StatefulPropertyPlatformTest,SwarmAndExhaustiveFaultTest'
            ExpectedTestsFile = './.ai-workspace/context/test-suites/stateful-pbt.json'
        }
        if ($extraArgs.Count -gt 0) {
            $invokeParams['ExtraArgs'] = $extraArgs.ToArray()
        }
        $global:LASTEXITCODE = 0
        & './.ai-stack/scripts/run-jvm-tests.ps1' @invokeParams
        if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
        exit 0
    }

    $targetParams = @{
        Project = 'game'
        Test    = $TestClass.Trim()
    }
    if (-not [string]::IsNullOrWhiteSpace($preResolvedExpectedTestsFile)) {
        $targetParams['ExpectedTestsFile'] = $preResolvedExpectedTestsFile
    }
    if ($extraArgs.Count -gt 0) {
        $targetParams['ExtraArgs'] = $extraArgs.ToArray()
    }
    $global:LASTEXITCODE = 0
    & './.ai-stack/scripts/run-jvm-tests.ps1' @targetParams
    if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    exit 0
} finally {
    Pop-Location
}
