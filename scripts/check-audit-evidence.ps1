#Requires -Version 7.0
<#
.SYNOPSIS
    宿主反证式审计证据卡（Proof-Carrying Audit）薄转发门禁垫片。
.DESCRIPTION
    薄封装 L1 通用底座（.ai-sop/scripts/check-audit-evidence.ps1），默认绑定本游戏服三路正交窄域猎手角色
    （NUMERICAL_ASSET / CROSS_TABLE_LEGACY / ASYNC_VIEW_SYNC）并禁止纯 src/main/java 实现文件冒充契约真源。
#>
[CmdletBinding()]
param(
    [string]$Feature = '',
    [string]$FindingsDir = '',
    [string[]]$CardPath = @(),
    [string]$SourceRoot = '',
    [switch]$RequireAllThreeRoles,
    [switch]$RequireCrossModel,
    [switch]$RequireConfirmedRedForFix,
    [switch]$RequireContractSources,
    [string[]]$ForbiddenContractSourcePatterns = @('(?i)(?:^|/)src/main/java/.*\.java$')
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$l1Script = Join-Path $hostRoot '.ai-sop/scripts/check-audit-evidence.ps1'
if (-not (Test-Path -LiteralPath $l1Script -PathType Leaf)) {
    throw "AUDIT_EVIDENCE_L1_SCRIPT_MISSING: Expected L1 script at '$l1Script'"
}

$gameRoles = @('NUMERICAL_ASSET', 'CROSS_TABLE_LEGACY', 'ASYNC_VIEW_SYNC')
$mandatoryForbiddenPattern = '(?i)(?:^|/)src/main/java/.*\.java$'
$effectiveForbidden = [System.Collections.Generic.List[string]]::new()
$effectiveForbidden.Add($mandatoryForbiddenPattern)
if ($null -ne $ForbiddenContractSourcePatterns) {
    foreach ($pat in $ForbiddenContractSourcePatterns) {
        if (-not [string]::IsNullOrWhiteSpace($pat) -and -not $effectiveForbidden.Contains($pat)) {
            $effectiveForbidden.Add($pat)
        }
    }
}
$forwardArgs = @{
    AllowedRoles                    = $gameRoles
    ForbiddenContractSourcePatterns = $effectiveForbidden.ToArray()
}
if (-not [string]::IsNullOrWhiteSpace($Feature)) { $forwardArgs.Feature = $Feature }
if (-not [string]::IsNullOrWhiteSpace($FindingsDir)) { $forwardArgs.FindingsDir = $FindingsDir }
if ($null -ne $CardPath -and $CardPath.Count -gt 0) { $forwardArgs.CardPath = $CardPath }
if (-not [string]::IsNullOrWhiteSpace($SourceRoot)) { $forwardArgs.SourceRoot = $SourceRoot }
if ($RequireAllThreeRoles.IsPresent) { $forwardArgs.RequiredRoles = $gameRoles }
if ($RequireCrossModel.IsPresent) { $forwardArgs.RequireCrossModel = $true }
if ($RequireConfirmedRedForFix.IsPresent) { $forwardArgs.RequireConfirmedRedForFix = $true }
if ($RequireContractSources.IsPresent) { $forwardArgs.RequireContractSources = $true }

$global:LASTEXITCODE = 0
& $l1Script @forwardArgs
if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
exit 0
