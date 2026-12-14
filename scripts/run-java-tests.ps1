#requires -Version 7.0
<#
.SYNOPSIS
    兼容薄转发垫片：保留历史参数签名并委托第 2 层 .ai-stack/scripts/run-jvm-tests.ps1 执行 JVM 测试与防假绿门禁。
.PARAMETER Project
    可选 Maven reactor 模块，传入时同时编译依赖。
.PARAMETER Test
    可选 Surefire 测试选择器；省略时执行所选模块的全部测试。
.PARAMETER ExpectedTestsFile
    可选 JSON 目标清单；逐项核对完整类名或完整类名#方法名在本轮报告中实际执行。
#>
[CmdletBinding()]
param(
    [string]$Project,
    [string]$Test,
    [string]$ExpectedTestsFile,
    [string]$SurefireVersion = '',
    [string[]]$ExtraArgs = @()
)

$ErrorActionPreference = 'Stop'
$hostRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$stackRunner = Join-Path $hostRoot '.ai-stack/scripts/run-jvm-tests.ps1'
if (-not (Test-Path -LiteralPath $stackRunner -PathType Leaf)) {
    throw "STACK_JVM_RUNNER_MISSING: 未找到第 2 层 JVM 测试执行器: $stackRunner"
}

$forwardArgs = @{
    WorkspaceRoot = $hostRoot
}
if (-not [string]::IsNullOrWhiteSpace($Project)) {
    $forwardArgs['Project'] = $Project
}
if (-not [string]::IsNullOrWhiteSpace($Test)) {
    $forwardArgs['Test'] = $Test
}
if (-not [string]::IsNullOrWhiteSpace($ExpectedTestsFile)) {
    $forwardArgs['ExpectedTestsFile'] = $ExpectedTestsFile
}
if (-not [string]::IsNullOrWhiteSpace($SurefireVersion)) {
    $forwardArgs['SurefireVersion'] = $SurefireVersion
}
if ($null -ne $ExtraArgs -and $ExtraArgs.Count -gt 0) {
    $forwardArgs['ExtraArgs'] = $ExtraArgs
}

& $stackRunner @forwardArgs
$exitCode = $LASTEXITCODE
if ($null -eq $exitCode) { $exitCode = 0 }
exit $exitCode
