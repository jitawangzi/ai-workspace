#requires -Version 7.0
<#
.SYNOPSIS
    静态校验 gm-console/panels/*.html 业务功能测试页：文件名规范、@gm-panel 元数据 JSON、Node vm.Script 语法与三主题背景硬编码检查。
#>
[CmdletBinding()]
param(
    [string[]]$PanelFile = @(),
    [string]$PanelsDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$resolvedPanelsDir = if ([string]::IsNullOrWhiteSpace($PanelsDir)) {
    Join-Path $hostRoot 'gm-console/panels'
} else {
    $PanelsDir
}

if (-not (Test-Path -LiteralPath $resolvedPanelsDir -PathType Container)) {
    throw "GM_PANEL_CHECK_DIR_NOT_FOUND: $resolvedPanelsDir"
}
$resolvedPanelsDir = (Get-Item -LiteralPath $resolvedPanelsDir).FullName

$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) {
    throw 'GM_PANEL_CHECK_NODE_MISSING: 需要 Node.js 执行 <script> 块 vm.Script 语法校验。'
}

$targetFiles = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
if ($PanelFile.Count -eq 0) {
    foreach ($f in (Get-ChildItem -LiteralPath $resolvedPanelsDir -Filter '*.html' -File | Sort-Object Name)) {
        $targetFiles.Add($f)
    }
} else {
    foreach ($entry in $PanelFile) {
        if ([string]::IsNullOrWhiteSpace($entry)) { continue }
        $candidate = if ([IO.Path]::IsPathRooted($entry)) {
            $entry
        } elseif (Test-Path -LiteralPath (Join-Path $hostRoot $entry) -PathType Leaf) {
            Join-Path $hostRoot $entry
        } else {
            Join-Path $resolvedPanelsDir $entry
        }
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw "GM_PANEL_CHECK_FILE_NOT_FOUND: $entry ($candidate)"
        }
        $targetFiles.Add((Get-Item -LiteralPath $candidate))
    }
}

if ($targetFiles.Count -eq 0) {
    throw "GM_PANEL_CHECK_EMPTY: 未找到任何可校验的业务测试页 ($resolvedPanelsDir)"
}

$nodeCheckScript = @'
const fs = require('fs');
const vm = require('vm');
const filePath = process.argv[1];
const html = fs.readFileSync(filePath, 'utf8');
const scriptRegex = /<script(?![^>]*\bsrc\s*=)[^>]*>([\s\S]*?)<\/script>/gi;
let match;
let idx = 0;
while ((match = scriptRegex.exec(html)) !== null) {
  idx++;
  const code = match[1];
  if (!code || !code.trim()) continue;
  const lineOffset = html.slice(0, match.index).split(/\r?\n/).length - 1;
  new vm.Script(code, { filename: `${filePath}#script${idx}`, lineOffset });
}
console.log(JSON.stringify({ scriptsChecked: idx }));
'@

$failures = [System.Collections.Generic.List[string]]::new()
$checkedCount = 0

foreach ($file in $targetFiles) {
    $checkedCount++
    $name = $file.Name
    if ($name -notmatch '^[a-zA-Z0-9_-]+\.html$') {
        $failures.Add("${name}: 文件名不匹配 ^[a-zA-Z0-9_-]+\.html$")
        continue
    }

    $content = [IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
    $head = if ($content.Length -gt 8192) { $content.Substring(0, 8192) } else { $content }
    $metaMatch = [regex]::Match($head, '<!--\s*@gm-panel\s*(\{[\s\S]*?\})\s*-->')
    if (-not $metaMatch.Success) {
        $failures.Add("${name}: 前 8KB 缺少 <!-- @gm-panel { ... } --> 元数据声明")
    } else {
        try {
            $meta = $metaMatch.Groups[1].Value | ConvertFrom-Json -ErrorAction Stop
            foreach ($reqKey in @('id', 'title', 'category', 'summary')) {
                $val = $meta.$reqKey
                if ($null -eq $val -or [string]::IsNullOrWhiteSpace([string]$val)) {
                    $failures.Add("${name}: @gm-panel 缺少非空字段 '$reqKey'")
                }
            }
        } catch {
            $failures.Add("${name}: @gm-panel JSON 解析失败: $($_.Exception.Message)")
        }
    }

    # 检查 <style> 与内联 style="..." 中是否存在裸写的硬编码深/浅色背景（允许 var(--token, #fallback)）
    $styleSnippets = [System.Collections.Generic.List[string]]::new()
    foreach ($sm in [regex]::Matches($content, '(?is)<style[^>]*>([\s\S]*?)</style>')) {
        $styleSnippets.Add($sm.Groups[1].Value)
    }
    foreach ($im in [regex]::Matches($content, '(?is)\bstyle\s*=\s*(?:"([^"]*)"|''([^'']*)'')')) {
        $styleSnippets.Add($(if ($im.Groups[1].Success) { $im.Groups[1].Value } else { $im.Groups[2].Value }))
    }
    $hardcodedBgPattern = '(?i)\bbackground(?:-color)?\s*:\s*(?:#(?:0f172a|1e293b|0b1120|111827|ffffff|fff\b|f8fafc|f1f5f9|000000|000\b)|white\b|black\b)'
    foreach ($snippet in $styleSnippets) {
        $withoutVars = [regex]::Replace($snippet, 'var\([^)]*\)', 'var(--ok)')
        $bgHit = [regex]::Match($withoutVars, $hardcodedBgPattern)
        if ($bgHit.Success) {
            $failures.Add("${name}: 检测到裸写三主题冲突背景色 '$($bgHit.Value)'，请改用 var(--card-bg/--surface-subtle/--code-bg 等 CSS 变量)")
        }
    }

    # Node vm.Script 校验所有内联 <script> 块语法（临时放宽 ErrorActionPreference，避免 2>&1 在首个报错即中断后续面板汇总）
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $nodeOut = $null
    $nodeExit = 0
    try {
        $nodeOut = & node -e $nodeCheckScript $file.FullName 2>&1
        $nodeExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($nodeExit -ne 0) {
        $errText = ($nodeOut | Out-String).Trim()
        $failures.Add("${name}: JS 语法校验失败: $errText")
    }
}

if ($failures.Count -gt 0) {
    foreach ($msg in $failures) {
        Write-Host "[FAIL] $msg" -ForegroundColor Red
    }
    throw "GM_PANEL_CHECK_FAILED: $($failures.Count) issue(s) across $checkedCount panel(s)"
}

Write-Output "GM_PANEL_CHECK PASS: $checkedCount panel(s) verified ($resolvedPanelsDir)"
exit 0
