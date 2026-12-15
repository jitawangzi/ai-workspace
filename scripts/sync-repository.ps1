#requires -Version 7.0
<#
.SYNOPSIS
    在脚本所属仓库同步，仅提交已暂存内容或执行 fast-forward 拉取。
.PARAMETER Action
    Commit 提交暂存区并推送；Pull 要求工作树干净。
.PARAMETER Message
    提交说明，省略时交互输入。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Commit','Pull')][string]$Action,
    [string]$Message,
    [switch]$NoPush
)
$ErrorActionPreference='Stop'
$repo=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
function Invoke-Git([string[]]$GitArguments) {
    & git -C $repo @GitArguments
    if ($LASTEXITCODE -ne 0) { throw "Git failed ($LASTEXITCODE): $($GitArguments[0])" }
}
function Test-ShouldSkipPushByPolicy {
    $hostParent = Split-Path -Parent $repo
    $leaf = Split-Path -Leaf $repo
    $policyPath = Join-Path $hostParent '.ai-workspace/context/project-policy.json'
    if (-not (Test-Path -LiteralPath $policyPath -PathType Leaf)) { return $false }
    try {
        $pol = Get-Content -LiteralPath $policyPath -Raw | ConvertFrom-Json -ErrorAction Stop
        $vcs = $pol.vcsDeliveryPolicy
        if ($null -eq $vcs) { return $false }
        $modeVal = if ($leaf -ieq '.ai-workspace') { [string]$vcs.aiWorkspace } elseif ($leaf -ieq '.ai-specs') { [string]$vcs.aiSpecs } else { '' }
        return ($modeVal -in @('local-commit-only', 'manual'))
    } catch { return $false }
}
try {
    $actual=Invoke-Git @('rev-parse','--show-toplevel')
    if ([IO.Path]::GetFullPath(($actual -join '').Trim()) -ne $repo) { throw '脚本必须位于独立仓库的 scripts 目录，不能误操作父仓库。' }
    if ($Action -eq 'Pull') {
        $dirty=Invoke-Git @('status','--porcelain')
        if ($dirty) { throw '工作树有未提交内容，请先检查并处理，再拉取。' }
        $beforeHead = (& git -C $repo rev-parse --verify --quiet HEAD 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { $beforeHead = '' }
        Invoke-Git @('pull','--ff-only')
        $afterHead = (& git -C $repo rev-parse --verify --quiet HEAD 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { $afterHead = '' }
        $parentEntry = Join-Path (Split-Path -Parent $repo) 'ai-sop.ps1'
        if ((Split-Path -Leaf $repo) -ieq '.ai-workspace' -and -not [string]::IsNullOrEmpty($afterHead) -and $beforeHead -cne $afterHead -and (Test-Path -LiteralPath $parentEntry -PathType Leaf)) {
            $changed = if (-not [string]::IsNullOrEmpty($beforeHead)) { @(Invoke-Git @('diff','--name-only',$beforeHead,$afterHead)) } else { @(Invoke-Git @('ls-tree','-r','--name-only',$afterHead)) }
            if (@($changed | Where-Object { $_ -match '^(?:skills|agents)/' }).Count -gt 0) {
                Write-Host "提示：.ai-workspace/skills 或 agents 已更新，请回到宿主根目录执行 'pwsh -NoProfile -File ./ai-sop.ps1 Update'（或 Install）刷新三层 Skill 投影。" -ForegroundColor Yellow
            }
        }
    } else {
        & git -C $repo diff --cached --quiet
        $diffExit=$LASTEXITCODE
        if ($diffExit -eq 0) { throw '暂存区为空；先 git add -- <本任务文件> 并检查 git diff --cached。' }
        if ($diffExit -ne 1) { throw '无法检查暂存区。' }
        Invoke-Git @('diff','--cached','--stat')
        if ([string]::IsNullOrWhiteSpace($Message)) { $Message=Read-Host '提交说明' }
        if ([string]::IsNullOrWhiteSpace($Message)) { throw '提交说明不能为空。' }
        Invoke-Git @('commit','-m',$Message)
        if ($NoPush -or (Test-ShouldSkipPushByPolicy)) {
            Write-Host '已完成本地提交（按 -NoPush 或 vcsDeliveryPolicy 策略跳过 git push）。' -ForegroundColor Yellow
        } else {
            Invoke-Git @('push')
        }
    }
} catch {
    [Console]::Error.WriteLine($_.ToString())
    exit 1
}
