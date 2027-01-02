#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[arch-guard] 执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    & pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' `
        -Project 'game' `
        -Test 'ArchitectureGuardSuiteTest,RuntimeArchitectureGuardTest,ClientViewOraclePlatformTest,Wave5RuntimeSelfHealingTest,ZeroBugKitHostBridgeTest,ZeroBugBatchCEngineRegressionTest,ZeroBugR2RuntimeGuardRegressionTest,ZeroBugR2BatchCEngineAndPbtRegressionTest,ZeroBugR2TradeoffsRegressionTest,ZeroBugR3RuntimeGuardRegressionTest,ZeroBugR3EngineAndPbtRegressionTest,ZeroBugR3TradeoffsRegressionTest,ZeroBugR4RuntimeGuardRegressionTest,ZeroBugR4EngineAndPbtRegressionTest' `
        -ExpectedTestsFile './.ai-workspace/context/test-suites/arch-guard.json'
    exit $LASTEXITCODE
} finally {
    Pop-Location
}