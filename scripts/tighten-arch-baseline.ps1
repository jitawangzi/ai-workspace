#Requires -Version 7.0
<#
.SYNOPSIS
    单向不可逆收紧静态字节码架构冻结基线（arch-guard-baseline.json）。
#>
[CmdletBinding()]
param(
    [switch]$SkipCompile
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[tighten-arch-baseline] 编译生产与测试字节码...'
        & mvn -B '-DskipTests' test-compile
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    $mvnArgs = @(
        '-B', '-pl', 'game',
        'org.codehaus.mojo:exec-maven-plugin:3.5.0:java',
        '-Dexec.classpathScope=test',
        '-Dexec.cleanupDaemonThreads=false',
        '-Dexec.mainClass=cn.game.games.core.guard.arch.FrozenBaselineStore',
        "-Dexec.args=`"$hostRoot`""
    )
    & mvn @mvnArgs
    exit $LASTEXITCODE
} finally {
    Pop-Location
}