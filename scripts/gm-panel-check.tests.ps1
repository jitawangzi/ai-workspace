#requires -Version 7.0
<#
.SYNOPSIS
    回归验证 check-gm-panel.ps1 的分类白名单、占位符拦截、简陋业务页拦截、去注释单封装兼容、@gm-panel-coverage 声明与实现交叉校验、noStaticConfig、三主题色值、JS 语法错误、标准骨架实例化以及仓库真实面板全量通过率。
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
$checkScript = Join-Path $PSScriptRoot 'check-gm-panel.ps1'
$starterTemplate = Join-Path $aiRoot 'templates/gm-panel-starter.html.txt'

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "ASSERT_FAILED: $Message" }
}

function New-FilledStarter([string]$PanelId) {
    $tpl = [IO.File]::ReadAllText($starterTemplate, [Text.UTF8Encoding]::new($false))
    $replacements = @{
        'TODO_PANEL_ID'              = $PanelId
        'TODO_PANEL_TITLE'           = '示例竞技场测试台'
        'TODO_PANEL_MODULE_KEY'      = 'arena'
        'TODO_PANEL_MODULE_HEX'      = '0x2a'
        'TODO_PANEL_TAG_1'           = '竞技场'
        'TODO_PANEL_TAG_2'           = '排行'
        'TODO_PANEL_REQ_INFO_NAME'   = 'ArenaInfoRequest_2a000001'
        'TODO_PANEL_REQ_ACTION_NAME' = 'ArenaChallengeRequest_2a000003'
        'TODO_PANEL_REQ_EXTRA_NAME'  = 'ArenaRankRequest_2a000005'
        'TODO_PANEL_NAMESPACE'       = 'DemoArenaQaPanel'
        'TODO_PANEL_CONFIG_TABLE'    = 'ArenaReward'
        'TODO_PANEL_MODULE_CLASS'    = 'ArenaModule'
        'TODO_PANEL_TAB1_BUTTONS'    = '已补齐主链路按钮'
        'TODO_PANEL_UPDATE_KPIS'     = 'KPI已渲染'
    }
    foreach ($k in $replacements.Keys) {
        $tpl = $tpl.Replace($k, $replacements[$k])
    }
    return $tpl
}

$tmpDir = Join-Path ([IO.Path]::GetTempPath()) ('gm-panel-check-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($tmpDir) | Out-Null

try {
    # 1. 简陋单按钮 + 英文分类 + id不匹配页面必须被拦截
    $barebonesPath = Join-Path $tmpDir 'bare_feature.html'
    [IO.File]::WriteAllText($barebonesPath, @'
<!-- @gm-panel
{
  "id": "wrong_id",
  "title": "简陋测试页",
  "category": "Activity",
  "audience": ["QA"],
  "modules": [],
  "tags": ["test"],
  "summary": "barebones"
}
-->
<!DOCTYPE html>
<html><body>
<button onclick="GmConsole.invokeProto('DemoRequest_01000001', {})">Go</button>
<script>function test(){ return 1; }</script>
</body></html>
'@, [Text.UTF8Encoding]::new($false))

    $out1 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'bare_feature.html' 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -ne 0) '简陋页面应当被 check-gm-panel.ps1 拦截'
    Assert-True ($out1 -match '不在允许的中文分类白名单内') '应拦截英文 category'
    Assert-True ($out1 -match '必须与文件名主干') '应拦截 id 与文件名不一致'

    # 2. 中文业务分类但极简空壳（含注释伪装）必须触发全部四段式结构与能力拦截
    $shallowPath = Join-Path $tmpDir 'shallow_feature.html'
    [IO.File]::WriteAllText($shallowPath, @'
<!-- @gm-panel
{
  "id": "shallow_feature",
  "title": "极简活动页",
  "category": "运营活动",
  "audience": ["QA", "DEV"],
  "modules": ["activity"],
  "tags": ["活动"],
  "summary": "空壳测试"
}
-->
<!-- subtab queryConfigList inspectPlayer <details> runScenarioFake -->
<!DOCTYPE html>
<html><body>
<button onclick="GmConsole.invokeProto('DemoRequest_11000001', {})">Run</button>
<script>
// GmConsole.queryConfigList('Fake'); GmConsole.inspectPlayer(['Fake']);
// GmConsole.addResource(1,1); GmConsole.resetModules('Fake');
console.log('hi');
</script>
</body></html>
'@, [Text.UTF8Encoding]::new($false))

    $out2 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'shallow_feature.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -ne 0) '极简业务页应当被结构门禁拦截'
    foreach ($expectedToken in @(
        '有效代码行数过少',
        'queryConfigList',
        'GmConsole.invokeProto',
        '覆盖的不同 *Request_* 协议过少',
        'inspectPlayer',
        '<details>',
        '场景准备与造数能力不足',
        '分业务子页签',
        '复现场景入口',
        'IIFE',
        'escapeHtml',
        '__gmPanelCleanup',
        '@gm-panel-coverage'
    )) {
        Assert-True ($out2.Contains($expectedToken)) "极简业务页报错应包含 '$expectedToken'，实际输出:`n$out2"
    }

    # 3. 直接复制骨架未替换占位符必须被拦截
    $rawCopyPath = Join-Path $tmpDir 'raw_copy.html'
    Copy-Item -LiteralPath $starterTemplate -Destination $rawCopyPath
    $out3 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'raw_copy.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -ne 0) '未替换占位符的骨架副本必须失败'
    Assert-True ($out3 -match '未替换的模板占位符') '应报未替换的模板占位符错误'

    # 4. 完整替换骨架占位符后的新业务页必须以 -StrictCoverage 零警告通过
    $filledContent = New-FilledStarter 'demo_arena'
    $filledPath = Join-Path $tmpDir 'demo_arena.html'
    [IO.File]::WriteAllText($filledPath, $filledContent, [Text.UTF8Encoding]::new($false))
    $out4 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'demo_arena.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "骨架实例化后的业务页应通过 -StrictCoverage 校验，实际输出:`n$out4"
    Assert-True ($out4 -notmatch '\[WARN\]') "骨架实例化后的业务页应零警告，实际输出:`n$out4"

    # 5. 统一封装单个 invoke() helper（全文仅 1 次 GmConsole.invokeProto 调用 + 3 个不同 Request 协议）不应被误杀
    $wrappedContent = New-FilledStarter 'demo_wrapped'
    $wrappedContent = $wrappedContent.Replace(
        "const res = await window.GmConsole.invokeProto('ArenaInfoRequest_2a000001', {});",
        "const res = await callProto('ArenaInfoRequest_2a000001', {});"
    ).Replace(
        "const res = await window.GmConsole.invokeProto('ArenaChallengeRequest_2a000003', { id: Number(configId) });",
        "const res = await callProto('ArenaChallengeRequest_2a000003', { id: Number(configId) });"
    ).Replace(
        "const res = await window.GmConsole.invokeProto('ArenaRankRequest_2a000005', {});",
        "const res = await callProto('ArenaRankRequest_2a000005', {});"
    ).Replace(
        "const res = await window.GmConsole.invokeProto('ArenaChallengeRequest_2a000003', { id: 99999999 });",
        "const res = await callProto('ArenaChallengeRequest_2a000003', { id: 99999999 });"
    ).Replace(
        "const res = await window.GmConsole.invokeProto('ArenaChallengeRequest_2a000003', { id: firstId });",
        "const res = await callProto('ArenaChallengeRequest_2a000003', { id: firstId });"
    ).Replace(
        "function isProtoOk(res) {",
        "async function callProto(name, body) { return await window.GmConsole.invokeProto(name, body); }`n      function isProtoOk(res) {"
    )
    $wrappedPath = Join-Path $tmpDir 'demo_wrapped.html'
    [IO.File]::WriteAllText($wrappedPath, $wrappedContent, [Text.UTF8Encoding]::new($false))
    $out5 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'demo_wrapped.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "单 invoke helper 封装应当通过校验，实际输出:`n$out5"

    # 6. @gm-panel-coverage 声明了未在 <script> 中实现的 Request 协议或未定义的 runScenario* 函数必须被拦截；标注 SKIP: 允许放行
    $driftContent = (New-FilledStarter 'demo_drift').Replace(
        '- ArenaRankRequest_2a000005      -> Tab 3（辅助/榜单/记录查询）',
        "- ArenaRankRequest_2a000005      -> Tab 3（辅助/榜单/记录查询）`n- ArenaGhostRequest_2a000099     -> 漏实现协议`n- ArenaInternalRequest_2a000098  -> SKIP: 仅后台内部协议"
    ).Replace(
        '- EX-02: 上限/幂等拦截 + 跨天/快照还原 -> runScenarioEx02',
        "- EX-02: 上限/幂等拦截 + 跨天/快照还原 -> runScenarioEx02`n- EX-99: 幻影场景 -> runScenarioGhostMissing"
    )
    $driftPath = Join-Path $tmpDir 'demo_drift.html'
    [IO.File]::WriteAllText($driftPath, $driftContent, [Text.UTF8Encoding]::new($false))
    $out6 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'demo_drift.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -ne 0) '清单声明了未实现协议或未定义场景函数时必须拦截'
    Assert-True ($out6.Contains('ArenaGhostRequest_2a000099')) '应明确指出漏实现的协议名'
    Assert-True ($out6.Contains('runScenarioGhostMissing')) '应明确指出未定义的复现函数名'
    Assert-True (-not $out6.Contains('ArenaInternalRequest_2a000098')) '标注 SKIP: 的协议不应误报'

    # 7. noStaticConfig: true、含 // 的 JS 正则字面量（如 /https?:\/\//）与箭头函数 runScenario* 均应保真通过
    $noCfgContent = (New-FilledStarter 'demo_nocfg').Replace(
        '"order": 50,',
        '"order": 50,' + "`n  " + '"noStaticConfig": true,'
    ).Replace(
        'await window.GmConsole.queryConfigList(tableName, { page, pageSize: 200 })',
        '({ ok: true, data: { rows: [], totalPages: 1 } })'
    ).Replace(
        'function esc(v) {',
        'const urlPat = /https?:\/\//; const ratio = 10 / 2 / 5; function esc(v) {'
    ).Replace(
        'runScenarioEx02: async function () {',
        'runScenarioEx02: async () => {'
    )
    $noCfgPath = Join-Path $tmpDir 'demo_nocfg.html'
    [IO.File]::WriteAllText($noCfgPath, $noCfgContent, [Text.UTF8Encoding]::new($false))
    $out7 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'demo_nocfg.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "声明 noStaticConfig=true 且包含正则字面量应通过校验，实际输出:`n$out7"

    # 8. 单 <style> 块多处硬编码背景/纯黑白字色应全部报全，且拦截 JS 语法错误
    $badStyleAndJs = (New-FilledStarter 'demo_bad_theme_js').Replace(
        'background: var(--card-bg);',
        'background: #f5f5f5; color: #000;'
    ).Replace(
        'background: var(--surface-subtle);',
        'background: #1a1a2e; color: white;'
    ).Replace(
        "if (window.GmConsole) {",
        "if (window.GmConsole) { const broken = ;"
    )
    $badPath = Join-Path $tmpDir 'demo_bad_theme_js.html'
    [IO.File]::WriteAllText($badPath, $badStyleAndJs, [Text.UTF8Encoding]::new($false))
    $out8 = & pwsh -NoProfile -File $checkScript -PanelsDir $tmpDir -PanelFile 'demo_bad_theme_js.html' -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -ne 0) '硬编码色值与 JS 语法错必须拦截'
    Assert-True ($out8.Contains('#f5f5f5') -and $out8.Contains('#1a1a2e')) '同块中多处裸写背景色应一次报全'
    Assert-True ($out8.Contains('#000') -and $out8.Contains('white')) '同块中多处裸写纯黑白文字色应一次报全'
    Assert-True ($out8 -match 'JS 语法校验失败') '应拦截 JS 语法错误'

    # 9. 回归仓库真实目录 gm-console/panels/ 必须以 -StrictCoverage 零警告全绿
    $realPanelsDir = Join-Path $hostRoot 'gm-console/panels'
    $out9 = & pwsh -NoProfile -File $checkScript -PanelsDir $realPanelsDir -StrictCoverage 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0) "仓库真实 gm-console/panels/ 应全量通过 -StrictCoverage，实际输出:`n$out9"
    Assert-True ($out9 -notmatch '\[WARN\]') "仓库真实 gm-console/panels/ 应零警告，实际输出:`n$out9"

    Write-Output 'GM_PANEL_CHECK_TESTS PASS: 9 scenarios verified (including comment-stripping, single-wrapper invoke, coverage cross-check, noStaticConfig, theme/JS errors, and real gm-console/panels strict pass)'
} finally {
    if (Test-Path -LiteralPath $tmpDir) {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
