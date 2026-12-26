#Requires -Version 7.0
<#
.SYNOPSIS
    SOP 有状态属性测试基座（Stateful PBT）与确定性种子重放验证入口。
.DESCRIPTION
    1. 无参默认模式（SOP Profile `stateful-pbt`）：先执行全工程生产类编译，再运行 `StatefulPropertyPlatformTest`
       并逐方法核对 `test-suites/stateful-pbt.json`（覆盖路径坍缩、5 类经典状态 Bug 校准、真实 Player 冷重载/重登、
       真实商店 0x15 长序列轰炸、二阶段变异引擎协同与生产态 Fail-Closed 防护）；
    2. 业务靶向与种子重放模式：传 `-TestClass <类名>`（可选 `-Tries` / `-MaxSteps` / `-Seed` / `-MaxShrinkAttempts`），
       对指定基于 `PlayerStatefulTestBase` 的状态机属性测试执行长序列轰炸，或持失败报告中的 64 位 `Seed` 1 秒确定性复现。
#>
[CmdletBinding()]
param(
    [string]$TestClass = '',
    [int]$Tries = 0,
    [int]$MaxSteps = 0,
    [string]$Seed = '',
    [int]$MaxShrinkAttempts = -1
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

Push-Location $hostRoot
try {
    Write-Host '[stateful-pbt] 执行全工程生产代码编译...'
    & mvn -B '-DskipTests' compile
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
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
        if (-not [long]::TryParse($Seed.Trim(), [ref]$parsedSeed)) {
            throw "INVALID_STATEFUL_SEED: -Seed must be a signed 64-bit integer, got '$Seed'"
        }
        $extraArgs.Add("-Dstateful.pbt.seed=$parsedSeed")
    }
    if ($MaxShrinkAttempts -ge 0) {
        $extraArgs.Add("-Dstateful.pbt.maxShrinkAttempts=$MaxShrinkAttempts")
    }

    if ([string]::IsNullOrWhiteSpace($TestClass)) {
        $invokeParams = @{
            Project           = 'game'
            Test              = 'StatefulPropertyPlatformTest'
            ExpectedTestsFile = './.ai-workspace/context/test-suites/stateful-pbt.json'
        }
        if ($extraArgs.Count -gt 0) {
            $invokeParams['ExtraArgs'] = $extraArgs.ToArray()
        }
        & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' @invokeParams
        exit $LASTEXITCODE
    }

    $targetParams = @{
        Project = 'game'
        Test    = $TestClass.Trim()
    }
    if ($extraArgs.Count -gt 0) {
        $targetParams['ExtraArgs'] = $extraArgs.ToArray()
    }
    & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' @targetParams
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
