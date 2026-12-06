#requires -Version 7.0
<#
.SYNOPSIS
    静态校验 gm-console/panels/*.html 业务功能测试页：文件名规范、@gm-panel 元数据与分类白名单、业务页四段式结构与能力契约、@gm-panel-coverage 声明与实现交叉核验、Node vm.Script 语法与三主题色值硬编码检查。
#>
[CmdletBinding()]
param(
    [string[]]$PanelFile = @(),
    [string]$PanelsDir = '',
    [switch]$StrictCoverage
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

function Remove-JsCommentsPreservingStrings([string]$Code) {
    if ([string]::IsNullOrEmpty($Code)) { return '' }
    $pattern = '"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''|`(?:\\.|[^`\\])*`|(?<=[=(,:!&|?{\[;\r\n]\s*)/(?:\\.|\[(?:\\.|[^\]\\])*\]|[^/\\\r\n])+/[gimsuy]*|/\*[\s\S]*?\*/|//[^\r\n]*'
    return [regex]::Replace($Code, $pattern, {
        param($m)
        $val = $m.Value
        if ($val.StartsWith('"') -or $val.StartsWith("'") -or $val.StartsWith('`')) {
            return $val
        }
        if ($val.StartsWith('/') -and -not $val.StartsWith('//') -and -not $val.StartsWith('/*')) {
            return $val
        }
        return ' '
    })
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

$allowedCategories = @('核心玩法', '养成系统', '运营活动', '跨服玩法', '通用工具')
$businessCategories = @('核心玩法', '养成系统', '运营活动', '跨服玩法')
$failures = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()
$checkedCount = 0

foreach ($file in $targetFiles) {
    $checkedCount++
    $name = $file.Name
    if ($name -notmatch '^[a-zA-Z0-9_-]+\.html$') {
        $failures.Add("${name}: 文件名不匹配 ^[a-zA-Z0-9_-]+\.html$")
        continue
    }

    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    $content = [IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
    $head = if ($content.Length -gt 8192) { $content.Substring(0, 8192) } else { $content }
    $meta = $null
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
            if ($meta.id -and ([string]$meta.id -ne $stem)) {
                $failures.Add("${name}: @gm-panel.id ('$($meta.id)') 必须与文件名主干 '$stem' 一致")
            }
            if ($meta.category -and ($allowedCategories -notcontains [string]$meta.category)) {
                $failures.Add("${name}: @gm-panel.category ('$($meta.category)') 不在允许的中文分类白名单内 ($($allowedCategories -join ' / '))")
            }
            if ($null -eq $meta.audience -or @($meta.audience).Count -eq 0) {
                $failures.Add("${name}: @gm-panel.audience 必须为非空数组（例如 [`"QA`", `"DEV`"]）")
            }
            if ($null -eq $meta.tags -or @($meta.tags).Count -eq 0) {
                $failures.Add("${name}: @gm-panel.tags 必须为非空数组")
            }
        } catch {
            $failures.Add("${name}: @gm-panel JSON 解析失败: $($_.Exception.Message)")
        }
    }

    # 拦截未替换的模板占位符（防止复制骨架后漏填）
    if ($content -match '\bTODO_PANEL_[A-Z0-9_]*\b|\{\{PANEL_[A-Z0-9_]*\}\}') {
        $failures.Add("${name}: 检测到未替换的模板占位符 ('$($Matches[0])')，请完整填充业务字段与逻辑")
    }

    # 剥离 HTML 注释与 JS 注释，防止注释/空行绕过结构门禁
    $htmlNoComments = [regex]::Replace($content, '<!--[\s\S]*?-->', '')
    $scriptBlocks = [System.Collections.Generic.List[string]]::new()
    foreach ($scrMatch in [regex]::Matches($htmlNoComments, '(?is)<script(?![^>]*\bsrc\s*=)[^>]*>([\s\S]*?)</script>')) {
        $scriptBlocks.Add($scrMatch.Groups[1].Value)
    }
    $jsCodeNoComments = Remove-JsCommentsPreservingStrings ($scriptBlocks -join "`n")
    $htmlWithoutScripts = [regex]::Replace($htmlNoComments, '(?is)<script(?![^>]*\bsrc\s*=)[^>]*>[\s\S]*?</script>', '')
    $effectiveBody = $htmlWithoutScripts + "`n" + $jsCodeNoComments
    $nonEmptyCodeLines = @($effectiveBody -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count

    # 业务玩法测试页（非 通用工具）执行四段式结构与能力硬门禁，防止生成简陋单按钮页面
    $isBusinessPanel = ($null -ne $meta) -and ($businessCategories -contains [string]$meta.category)
    if ($isBusinessPanel) {
        if ($null -eq $meta.modules -or @($meta.modules).Count -eq 0) {
            $failures.Add("${name}: 业务测试页 @gm-panel.modules 必须声明关联协议模块（非空数组，用于功能协议工作台反向关联）")
        }
        if ($nonEmptyCodeLines -lt 150) {
            $failures.Add("${name}: 业务测试页有效代码行数过少 (${nonEmptyCodeLines} < 150，不含注释与空行)，疑似简陋空壳；请基于 .ai-workspace/templates/gm-panel-starter.html.txt 补齐四段式结构")
        }

        # 1. 顶部业务反馈条 / 操作结果提示
        if ($htmlWithoutScripts -notmatch '(?i)(?:class|id)\s*=\s*["''][^"'']*(?:banner|feedback|status-bar)[^"'']*["'']' -and $jsCodeNoComments -notmatch 'GmConsole\.toast\s*\(') {
            $failures.Add("${name}: 缺少顶部自然中文业务反馈条（建议保留模板中的 #fpLastBanner 反馈条并调用 GmConsole.toast）")
        }

        # 2. 动态配表驱动（禁止硬编码死配置行；无静态表玩法需显式声明 "noStaticConfig": true）
        $noStaticConfig = ($null -ne $meta.PSObject.Properties['noStaticConfig']) -and ([bool]$meta.noStaticConfig)
        if (-not $noStaticConfig -and $jsCodeNoComments -notmatch 'GmConsole\.(?:queryConfigList|queryConfigGet)\s*\(') {
            $failures.Add("${name}: 业务测试页必须调用 GmConsole.queryConfigList(...) 或 queryConfigGet(...) 动态读表（如确无静态配表，请在 @gm-panel 显式声明 `"noStaticConfig`": true）")
        }

        # 3. 真实协议调用（兼容统一 invoke helper 封装：至少 1 处 invokeProto 调用 + 至少 2 个不同 *Request_* 协议字面量）
        $hasInvokeProto = ($jsCodeNoComments -match 'GmConsole\.invokeProto(?:Concurrent)?\s*\(')
        $distinctRequestProtos = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($pm in [regex]::Matches($jsCodeNoComments, '\b[A-Za-z0-9_]+Request_[0-9a-fA-F]+\b')) {
            [void]$distinctRequestProtos.Add($pm.Value)
        }
        if (-not $hasInvokeProto) {
            $failures.Add("${name}: 业务测试页 <script> 中缺少 GmConsole.invokeProto(...) 调用")
        }
        if ($distinctRequestProtos.Count -lt 2) {
            $failures.Add("${name}: 业务测试页 <script> 中覆盖的不同 *Request_* 协议过少 ($($distinctRequestProtos.Count) < 2)，请完整覆盖目标玩法核心 Request 协议")
        }

        # 4. 白盒状态看板（inspectPlayer + <details> 原始 JSON 折叠区）
        if ($jsCodeNoComments -notmatch 'GmConsole\.inspectPlayer\s*\(') {
            $failures.Add("${name}: 业务测试页缺少白盒状态自省 GmConsole.inspectPlayer([...]) 看板")
        }
        if ($htmlWithoutScripts -notmatch '(?i)<details\b') {
            $failures.Add("${name}: 业务测试页缺少 <details> 原始白盒 JSON 折叠区（供开发核查模块内存字段）")
        }

        # 5. 场景准备 / 造数 / 重置 / 跨周期（至少覆盖 2 类能力）
        $prepCapabilities = [System.Collections.Generic.List[string]]::new()
        if ($jsCodeNoComments -match 'GmConsole\.(?:addResource|delResource|setResource)\s*\(') { $prepCapabilities.Add('资源造数/扣除') }
        if ($jsCodeNoComments -match 'GmConsole\.resetModules\s*\(') { $prepCapabilities.Add('模块状态重置') }
        if ($jsCodeNoComments -match 'GmConsole\.(?:newDay|offsetTime)\s*\(') { $prepCapabilities.Add('跨天/虚拟时钟') }
        if ($jsCodeNoComments -match 'GmConsole\.(?:saveSnapshot|restoreSnapshot|flushAndColdReload)\s*\(') { $prepCapabilities.Add('快照/冷重载') }
        if ($jsCodeNoComments -match 'GmConsole\.executeAction\s*\(') { $prepCapabilities.Add('GM动作指令') }
        if ($jsCodeNoComments -match 'GmConsole\.(?:openAllFunc|setPlayerLevel|setVipLevel|setMainStage)\s*\(') { $prepCapabilities.Add('角色/功能解锁') }
        if ($prepCapabilities.Count -lt 2) {
            $failures.Add("${name}: 业务测试页场景准备与造数能力不足（仅命中 $($prepCapabilities.Count) 类，至少需 2 类：资源造数、模块重置、跨天/时钟、快照、GM指令、角色解锁）")
        }

        # 6. 多业务子页签 + 交互数据表/表单
        if ($htmlWithoutScripts -notmatch '(?i)(?:subtab|data-tab|data-subtab|switch(?:Sub)?Tab)' -and $jsCodeNoComments -notmatch '(?i)\bswitch(?:Sub)?Tab\b') {
            $failures.Add("${name}: 业务测试页缺少分业务子页签切换结构（subtab / data-tab / switchTab）")
        }
        if ($htmlWithoutScripts -notmatch '(?i)<(?:table|select)\b' -and $jsCodeNoComments -notmatch '(?i)<table\b') {
            $failures.Add("${name}: 业务测试页缺少动态配表渲染表格或下拉选择器（<table> / <select>）")
        }

        # 7. 一键边界 / Bug 复现脚本区（至少 2 个场景入口）
        $uniqueReproKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $definedScenarioFns = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($am in [regex]::Matches($htmlWithoutScripts, '(?i)data-repro-scenario\s*=\s*["'']([^"'']+)["'']')) {
            [void]$uniqueReproKeys.Add('attr:' + $am.Groups[1].Value.Trim())
        }
        foreach ($fm in [regex]::Matches($jsCodeNoComments, '\b(runScenario[A-Za-z0-9_]+)\s*(?:(?::|=)\s*(?:async\s+)?(?:\(|function\b|[A-Za-z_$][A-Za-z0-9_$]*\s*=>)|\()')) {
            [void]$uniqueReproKeys.Add('fn:' + $fm.Groups[1].Value)
            [void]$definedScenarioFns.Add($fm.Groups[1].Value)
        }
        foreach ($fm2 in [regex]::Matches($jsCodeNoComments, '\bfunction\s+(runScenario[A-Za-z0-9_]+)\s*\(')) {
            [void]$uniqueReproKeys.Add('fn:' + $fm2.Groups[1].Value)
            [void]$definedScenarioFns.Add($fm2.Groups[1].Value)
        }
        if ($uniqueReproKeys.Count -lt 2) {
            $failures.Add("${name}: 业务测试页至少需提供 2 个一键边界/Bug 复现场景入口（如 runScenario* 函数定义或 data-repro-scenario 属性，当前仅检测到 $($uniqueReproKeys.Count) 个）")
        }

        # 8. 脚本隔离、XSS 防护与热重载生命周期清理
        if ($jsCodeNoComments -notmatch '\(\s*(?:async\s+)?(?:function\s*\(|\(\s*\)\s*=>)') {
            $failures.Add("${name}: 业务测试页脚本必须使用 IIFE 包裹（(function () { ... })()），禁止污染全局命名空间")
        }
        if ($jsCodeNoComments -notmatch 'escapeHtml\s*\(') {
            $failures.Add("${name}: 业务测试页必须调用 GmConsole.escapeHtml(...) 转义服务端动态文本，防止 XSS 与渲染破坏")
        }
        if ($jsCodeNoComments -notmatch 'GmConsole\.onPlayerChange\s*\(' -or $jsCodeNoComments -notmatch 'window\.__gmPanelCleanup\s*=') {
            $failures.Add("${name}: 业务测试页必须订阅 GmConsole.onPlayerChange(...) 并在 window.__gmPanelCleanup 中清理，防止热重载切页泄漏")
        }
        if ($jsCodeNoComments -notmatch 'GmConsole\.(?:requirePlayerId|getSelectedPlayerId)\s*\(') {
            $failures.Add("${name}: 业务测试页必须调用 GmConsole.requirePlayerId() 或 getSelectedPlayerId() 校验调试玩家")
        }

        # 9. 结构化对照清单（@gm-panel-coverage）声明与实现交叉核验（含协议与 runScenario* 场景函数）
        $coverageMatch = [regex]::Match($content, '<!--\s*@gm-panel-coverage([\s\S]*?)-->')
        if (-not $coverageMatch.Success) {
            if ($StrictCoverage) {
                $failures.Add("${name}: 缺少 <!-- @gm-panel-coverage ... --> 协议与边界复现对照清单注释块")
            } else {
                $warnings.Add("${name}: 建议补充 <!-- @gm-panel-coverage ... --> 协议覆盖表与边界复现对照清单（新生成测试页推荐必填）")
            }
        } else {
            $covBody = $coverageMatch.Groups[1].Value
            $declaredProtos = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $declaredScenarioFns = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($covLine in ($covBody -split '\r?\n')) {
                if ($covLine -match '(?i)\bSKIP\s*:') { continue }
                foreach ($pm in [regex]::Matches($covLine, '\b[A-Za-z0-9_]+Request_[0-9a-fA-F]+\b')) {
                    [void]$declaredProtos.Add($pm.Value)
                }
                foreach ($sm in [regex]::Matches($covLine, '\brunScenario[A-Za-z0-9_]+\b')) {
                    [void]$declaredScenarioFns.Add($sm.Value)
                }
            }
            if ($declaredProtos.Count -eq 0 -or $covBody -notmatch '(?:EX-|BR-|TC-)') {
                $failures.Add("${name}: @gm-panel-coverage 对照清单内容不完整，需列出具体 *Request_<hex> 协议映射与 EX-*/BR-* 边界复现条目")
            } else {
                foreach ($dp in $declaredProtos) {
                    if (-not $distinctRequestProtos.Contains($dp)) {
                        $failures.Add("${name}: @gm-panel-coverage 声明了协议 '$dp'，但 <script> 实现中未调用/引用该协议（若有意跳过请标注 SKIP: 原因）")
                    }
                }
                foreach ($ds in $declaredScenarioFns) {
                    if (-not $definedScenarioFns.Contains($ds)) {
                        $failures.Add("${name}: @gm-panel-coverage 声明了复现函数 '$ds'，但 <script> 中未定义该函数")
                    }
                }
            }
        }
    }

    # 检查 <style> 与内联 style="..." 中是否存在裸写的硬编码背景色或纯黑白文字色（允许 var(--token, #fallback) 与 transparent/inherit/none/rgba）
    $styleSnippets = [System.Collections.Generic.List[string]]::new()
    foreach ($sm in [regex]::Matches($htmlWithoutScripts, '(?is)<style[^>]*>([\s\S]*?)</style>')) {
        $styleSnippets.Add([regex]::Replace($sm.Groups[1].Value, '/\*[\s\S]*?\*/', ''))
    }
    foreach ($im in [regex]::Matches($htmlWithoutScripts, '(?is)\bstyle\s*=\s*(?:"([^"]*)"|''([^'']*)'')')) {
        $styleSnippets.Add($(if ($im.Groups[1].Success) { $im.Groups[1].Value } else { $im.Groups[2].Value }))
    }
    $hardcodedBgPattern = '(?i)\bbackground(?:-color)?\s*:\s*(?:#[0-9a-f]{3,8}\b|rgb\s*\(|hsl\s*\(|white\b|black\b)'
    $hardcodedTextPattern = '(?i)(?<![a-z-])color\s*:\s*(?:#(?:000000|000|ffffff|fff)\b|white\b|black\b)'
    $reportedBgViolations = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $reportedTextViolations = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($snippet in $styleSnippets) {
        $withoutVars = [regex]::Replace($snippet, 'var\([^)]*\)', 'var(--ok)')
        foreach ($bgHit in [regex]::Matches($withoutVars, $hardcodedBgPattern)) {
            $token = $bgHit.Value.Trim()
            if ($reportedBgViolations.Add($token)) {
                $failures.Add("${name}: 检测到裸写三主题冲突背景色 '$token'，请改用 var(--card-bg/--surface-subtle/--code-bg 等 CSS 变量)")
            }
        }
        foreach ($txtHit in [regex]::Matches($withoutVars, $hardcodedTextPattern)) {
            $token = $txtHit.Value.Trim()
            if ($reportedTextViolations.Add($token)) {
                $failures.Add("${name}: 检测到裸写纯黑/纯白文字色 '$token'，请改用 var(--text-main/--primary-contrast 等 CSS 变量)")
            }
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

if ($warnings.Count -gt 0) {
    foreach ($w in $warnings) {
        Write-Host "[WARN] $w" -ForegroundColor Yellow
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
