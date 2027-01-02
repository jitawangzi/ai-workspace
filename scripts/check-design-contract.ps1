#requires -Version 7.0
<#
.SYNOPSIS
    宿主层设计契约三表与元数据校验入口（薄包装，统一委托 L2 .ai-stack/scripts/check-design-contract.ps1 消除分叉漂移）。
#>
[CmdletBinding()]
param(
    [string]$ContractPath = '',
    [string]$HostRoot = '',
    [switch]$StrictStructuredTables,
    [switch]$RequireClientSyncContract,
    [switch]$RequireSpecGrill
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$defaultHostRoot = Split-Path -Parent $aiRoot
$stackScript = Join-Path $defaultHostRoot '.ai-stack/scripts/check-design-contract.ps1'
if (-not (Test-Path -LiteralPath $stackScript -PathType Leaf)) {
    throw "DESIGN_CONTRACT_STACK_SCRIPT_MISSING: Missing L2 script '$stackScript'"
}

$forward = @{}
foreach ($kv in $PSBoundParameters.GetEnumerator()) {
    $forward[$kv.Key] = $kv.Value
}
if ([string]::IsNullOrWhiteSpace($HostRoot)) {
    $forward['HostRoot'] = $defaultHostRoot
}
if ([string]::IsNullOrWhiteSpace($ContractPath)) {
    $forward['RequireAtLeastOne'] = $true
}

$global:LASTEXITCODE = 0
& $stackScript @forward
if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
exit 0
