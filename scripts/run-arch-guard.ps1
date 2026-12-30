#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'

# 先全量编译全部模块生产类，确保 mvn clean 后执行单 Profile 时五模块 target/classes 均完整就绪
if (-not $SkipCompile.IsPresent) {
    Write-Host '[arch-guard] 执行全工程生产代码编译...'
    & mvn -B '-DskipTests' compile
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

# 执行静态字节码架构门禁、运行时守卫与 S2 客户端三态视图等价预言机套件（通过 ExpectedTestsFile 阻止零执行或拼写错误）
& pwsh -NoProfile -File './.ai-stack/scripts/run-jvm-tests.ps1' `
    -Project 'game' `
    -Test 'ArchitectureGuardSuiteTest,RuntimeArchitectureGuardTest,ClientViewOraclePlatformTest,Wave5RuntimeSelfHealingTest' `
    -ExpectedTestsFile './.ai-workspace/context/test-suites/arch-guard.json'
exit $LASTEXITCODE
