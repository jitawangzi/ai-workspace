#requires -Version 7.0
<#
.SYNOPSIS
    宿主层 Quint 形式化协议规约校验入口（薄包装，统一委托 L2 .ai-stack/scripts/check-quint-spec.ps1 消除分叉漂移）。
#>
[CmdletBinding()]
param(
    [string[]]$SpecPath = @(),
    [string[]]$Invariants = @(),
    [string]$ContractPath = '',
    [string]$HostRoot = '',
    [switch]$RequireCli,
    [int]$MaxSteps = 20,
    [int]$MaxSamples = 1000
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$defaultHostRoot = Split-Path -Parent $aiRoot
$stackScript = Join-Path $defaultHostRoot '.ai-stack/scripts/check-quint-spec.ps1'
if (-not (Test-Path -LiteralPath $stackScript -PathType Leaf)) {
    throw "QUINT_STACK_SCRIPT_MISSING: Missing L2 script '$stackScript'"
}

$forward = @{}
foreach ($kv in $PSBoundParameters.GetEnumerator()) {
    $forward[$kv.Key] = $kv.Value
}
if ([string]::IsNullOrWhiteSpace($HostRoot)) {
    $forward['HostRoot'] = $defaultHostRoot
}

$global:LASTEXITCODE = 0
& $stackScript @forward
if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
exit 0
