#requires -Version 7.0
# 校验宿主反证式审计证据卡薄垫片（check-audit-evidence.ps1 -> L1 底座）的正交三路角色、契约真源先读、防源码冒充、真实行号/符号、异构模型与 RED 复现阻断正反例。
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$checkScript = Join-Path $PSScriptRoot 'check-audit-evidence.ps1'
$templatePath = Join-Path $aiRoot 'templates/audit-evidence-card.template.json'
$l1SchemaPath = Join-Path $hostRoot '.ai-sop/schemas/audit-evidence-card.schema.json'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('audit-evidence-test-' + [guid]::NewGuid().ToString('N'))

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    # 构造临时源码树（含契约 .proto、故意埋入的注释行、空行与真实业务方法行）
    $srcRoot = Join-Path $tempRoot 'src-root'
    $protoRel = 'protocol/src/main/resources/proto/DemoShopMsg.proto'
    $protoFull = Join-Path $srcRoot $protoRel
    New-Item -ItemType Directory -Path (Split-Path -Parent $protoFull) -Force | Out-Null
    [IO.File]::WriteAllLines($protoFull, @(
        'syntax = "proto3";'
        'message DemoShopBuyRequest {'
        '    int32 shopId = 1; // 商店ID'
        '    int32 itemId = 2; // 商品ID'
        '    int32 count = 3;  // 购买数量，必须大于0'
        '}'
    ), [Text.UTF8Encoding]::new($false))

    $sampleRel = 'game/src/main/java/cn/game/demo/DemoShopHandler.java'
    $sampleFull = Join-Path $srcRoot $sampleRel
    New-Item -ItemType Directory -Path (Split-Path -Parent $sampleFull) -Force | Out-Null
    $javaLines = @(
        'package cn.game.demo;'                              # line 1
        ''                                                   # line 2 (blank)
        '// 单行注释用于测试非代码行拦截'                        # line 3 (comment)
        '/*'                                                 # line 4 (block comment start)
        ' * 块注释内容'                                        # line 5 (block comment body)
        ' */'                                                # line 6 (block comment end)
        'public class DemoShopHandler {'                     # line 7
        '    public void buyItem(int shopId, int itemId, int count) {'  # line 8
        '        long totalCost = (long) price * count;'     # line 9
        '        verifyParentOwnership(shopId, itemId);'     # line 10
        '        buildPlayerAllInfoAndPush();'               # line 11
        '    }'                                              # line 12
        '}'                                                  # line 13
    )
    [IO.File]::WriteAllLines($sampleFull, $javaLines, [Text.UTF8Encoding]::new($false))

    $otherJavaRel = 'game/src/main/java/cn/game/demo/OtherImpl.java'
    $otherJavaFull = Join-Path $srcRoot $otherJavaRel
    [IO.File]::WriteAllLines($otherJavaFull, @('public class OtherImpl {}'), [Text.UTF8Encoding]::new($false))

    # 1. 反例：未填充模板（含 TODO_AUDIT_）必须失败
    $tplOut = (& pwsh -NoProfile -File $checkScript -CardPath $templatePath -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0) "Unfilled audit-evidence-card template must fail: $tplOut"

    # 2. 正例：三路正交猎手完整证据卡 + 契约真源先读 + 异构模型 + 真实行号/符号 + CONFIRMED_RED 全绿通过（含真 Schema 校验）
    $findingsDir = Join-Path $tempRoot 'findings'
    New-Item -ItemType Directory -Path $findingsDir -Force | Out-Null

    $cardNum = @{
        schemaVersion       = '1.0'
        feature             = 'DemoShop'
        auditorRole         = 'NUMERICAL_ASSET'
        auditorModel        = 'claude-opus-reviewer'
        implementerModel    = 'gemini-pro-builder'
        commitOrSnapshot    = 'abc1234'
        contractSourcesRead = @('spec:none', $protoRel)
        checks              = @(
            @{
                protocol   = 'PbProtocol.ShopBuyRequest'
                checkPoint = '乘法溢出防护检查'
                file       = $sampleRel
                line       = 9
                symbol     = 'buyItem'
                verdict    = 'OK'
            }
        )
        findings            = @(
            @{
                id          = 'F-NUM-01'
                severity    = 'HIGH'
                file        = $sampleRel
                line        = 9
                basis       = 'PROTO: DemoShopMsg.proto#count 必须大于0'
                summary     = 'count 未拦截负数导致反加钱'
                proofStatus = 'CONFIRMED_RED'
                reproTest   = 'cn.game.demo.DemoShopExploitTest#testNegativeCountRejected'
            }
        )
    }

    $cardCross = @{
        schemaVersion       = '1.0'
        feature             = 'DemoShop'
        auditorRole         = 'CROSS_TABLE_LEGACY'
        auditorModel        = 'gpt-reviewer'
        implementerModel    = 'gemini-pro-builder'
        commitOrSnapshot    = 'abc1234'
        contractSourcesRead = @($protoRel)
        checks              = @(
            @{
                protocol   = 'PbProtocol.ShopBuyRequest'
                checkPoint = '跨表父子归属校验'
                file       = $sampleRel
                line       = 10
                symbol     = 'verifyParentOwnership'
                verdict    = 'OK'
            }
        )
        findings            = @()
    }

    $cardAsync = @{
        schemaVersion       = '1.0'
        feature             = 'DemoShop'
        auditorRole         = 'ASYNC_VIEW_SYNC'
        auditorModel        = 'claude-sonnet-reviewer'
        implementerModel    = 'gemini-pro-builder'
        commitOrSnapshot    = 'abc1234'
        contractSourcesRead = @($protoRel)
        checks              = @(
            @{
                protocol   = 'PbProtocol.ShopBuyRequest'
                checkPoint = '全量登录视图与增量 Push 对齐'
                file       = $sampleRel
                line       = 11
                symbol     = 'buildPlayerAllInfoAndPush'
                verdict    = 'OK'
            }
        )
        findings            = @(
            @{
                id          = 'F-SYNC-01'
                severity    = 'LOW'
                file        = $sampleRel
                line        = 11
                summary     = '建议统一字段命名注释'
                proofStatus = 'UNPROVEN_OBSERVATION'
                reproTest   = ''
            }
        )
    }

    $pNum = Join-Path $findingsDir 'audit-evidence-card-numerical-asset.json'
    $pCross = Join-Path $findingsDir 'audit-evidence-card-cross-table-legacy.json'
    $pAsync = Join-Path $findingsDir 'audit-evidence-card-async-view-sync.json'
    $jNum = $cardNum | ConvertTo-Json -Depth 6
    $jCross = $cardCross | ConvertTo-Json -Depth 6
    $jAsync = $cardAsync | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($pNum, $jNum, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($pCross, $jCross, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($pAsync, $jAsync, [Text.UTF8Encoding]::new($false))

    Assert-Check (Test-Path -LiteralPath $l1SchemaPath -PathType Leaf) "Missing L1 JSON Schema at '$l1SchemaPath'"
    Assert-Check (Test-Json -Json ([IO.File]::ReadAllText($templatePath, [Text.Encoding]::UTF8)) -SchemaFile $l1SchemaPath -ErrorAction SilentlyContinue) 'audit-evidence-card.template.json must conform to L1 JSON Schema'
    Assert-Check (Test-Json -Json $jNum -SchemaFile $l1SchemaPath -ErrorAction SilentlyContinue) 'cardNum must pass L1 JSON Schema'
    Assert-Check (Test-Json -Json $jCross -SchemaFile $l1SchemaPath -ErrorAction SilentlyContinue) 'cardCross must pass L1 JSON Schema'
    Assert-Check (Test-Json -Json $jAsync -SchemaFile $l1SchemaPath -ErrorAction SilentlyContinue) 'cardAsync must pass L1 JSON Schema'

    $passOut = (& pwsh -NoProfile -File $checkScript -FindingsDir $findingsDir -SourceRoot $srcRoot -RequireAllThreeRoles -RequireContractSources -RequireCrossModel -RequireConfirmedRedForFix 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $passOut -match 'AUDIT_EVIDENCE_CHECK_PASS: cards=3.*checks=3.*confirmedRed=1 unprovenHigh=0') "Valid 3-role cross-model cards should pass: $passOut"

    # 3. 反例：行号超出范围必须拦截
    $badLineCard = Join-Path $tempRoot 'bad-line.json'
    $badLineObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $badLineObj.checks[0].line = 999
    [IO.File]::WriteAllText($badLineCard, ($badLineObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $badLineOut = (& pwsh -NoProfile -File $checkScript -CardPath $badLineCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badLineOut -match 'AUDIT_EVIDENCE_LINE_OUT_OF_RANGE') "Out-of-range line must fail: $badLineOut"

    # 4. 反例：行号指向空行或注释行必须拦截
    foreach ($nonCodeLine in @(2, 3, 5)) {
        $ncCard = Join-Path $tempRoot "non-code-$nonCodeLine.json"
        $ncObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $ncObj.checks[0].line = $nonCodeLine
        [IO.File]::WriteAllText($ncCard, ($ncObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $ncOut = (& pwsh -NoProfile -File $checkScript -CardPath $ncCard -SourceRoot $srcRoot 2>&1) | Out-String
        Assert-Check ($LASTEXITCODE -ne 0 -and $ncOut -match 'AUDIT_EVIDENCE_NON_CODE_LINE') "Blank/comment line $nonCodeLine must fail: $ncOut"
    }

    # 5. 反例：捏造不存在的 symbol 方法名必须拦截
    $badSymCard = Join-Path $tempRoot 'bad-symbol.json'
    $badSymObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $badSymObj.checks[0].symbol = 'nonExistentGhostMethod'
    [IO.File]::WriteAllText($badSymCard, ($badSymObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $badSymOut = (& pwsh -NoProfile -File $checkScript -CardPath $badSymCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badSymOut -match 'AUDIT_EVIDENCE_SYMBOL_NOT_FOUND') "Fabricated symbol must fail: $badSymOut"

    # 6. 反例：路径穿越必须拦截
    $travCard = Join-Path $tempRoot 'path-traversal.json'
    $travObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $travObj.checks[0].file = '../outside.java'
    [IO.File]::WriteAllText($travCard, ($travObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $travOut = (& pwsh -NoProfile -File $checkScript -CardPath $travCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $travOut -match 'AUDIT_EVIDENCE_PATH_TRAVERSAL') "Path traversal must fail: $travOut"

    # 7. 反例：-RequireAllThreeRoles 缺角色必须拦截
    $missingRoleOut = (& pwsh -NoProfile -File $checkScript -CardPath @($pNum, $pCross) -SourceRoot $srcRoot -RequireAllThreeRoles 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $missingRoleOut -match 'AUDIT_EVIDENCE_MISSING_ROLES.*ASYNC_VIEW_SYNC') "Missing ASYNC_VIEW_SYNC role must fail: $missingRoleOut"

    # 8. 反例：-RequireCrossModel 下同模型互审必须拦截
    $sameModelCard = Join-Path $tempRoot 'same-model.json'
    $sameObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $sameObj.auditorModel = 'gemini-pro-builder'
    [IO.File]::WriteAllText($sameModelCard, ($sameObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $sameOut = (& pwsh -NoProfile -File $checkScript -CardPath $sameModelCard -SourceRoot $srcRoot -RequireCrossModel 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $sameOut -match 'AUDIT_EVIDENCE_SAME_MODEL_VIOLATION') "Same auditor/implementer model must fail under -RequireCrossModel: $sameOut"

    # 9. 反例：CONFIRMED_RED 缺失 reproTest 必须拦截
    $noReproCard = Join-Path $tempRoot 'no-repro.json'
    $noReproObj = $cardNum | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $noReproObj.findings[0].reproTest = ''
    [IO.File]::WriteAllText($noReproCard, ($noReproObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $noReproOut = (& pwsh -NoProfile -File $checkScript -CardPath $noReproCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noReproOut -match 'AUDIT_EVIDENCE_MISSING_REPRO_TEST') "CONFIRMED_RED without reproTest must fail: $noReproOut"

    # 10. 反例：HIGH 级 UNPROVEN_OBSERVATION 在 -RequireConfirmedRedForFix 下拦截，初审（不带开关）允许通过
    $unprovenHighCard = Join-Path $tempRoot 'unproven-high.json'
    $uhObj = $cardNum | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $uhObj.findings[0].proofStatus = 'UNPROVEN_OBSERVATION'
    $uhObj.findings[0].reproTest = ''
    [IO.File]::WriteAllText($unprovenHighCard, ($uhObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $uhInitialOut = (& pwsh -NoProfile -File $checkScript -CardPath $unprovenHighCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $uhInitialOut -match 'unprovenHigh=1') "Initial blind audit allows UNPROVEN_OBSERVATION HIGH finding: $uhInitialOut"
    $uhFixOut = (& pwsh -NoProfile -File $checkScript -CardPath $unprovenHighCard -SourceRoot $srcRoot -RequireConfirmedRedForFix 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $uhFixOut -match 'AUDIT_EVIDENCE_UNPROVEN_HIGH_FINDING') "UNPROVEN_OBSERVATION HIGH finding must be blocked under -RequireConfirmedRedForFix: $uhFixOut"

    # 11. 反例：空 checks[] 试图敷衍 PASS 必须拦截
    $emptyChkCard = Join-Path $tempRoot 'empty-checks.json'
    $emptyChkJson = '{"schemaVersion":"1.0","feature":"Demo","auditorRole":"CROSS_TABLE_LEGACY","checks":[],"findings":[]}'
    [IO.File]::WriteAllText($emptyChkCard, $emptyChkJson, [Text.UTF8Encoding]::new($false))
    $emptyChkOut = (& pwsh -NoProfile -File $checkScript -CardPath $emptyChkCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $emptyChkOut -match 'AUDIT_EVIDENCE_EMPTY_CHECKS') "Empty checks[] must fail: $emptyChkOut"

    # 12. F-CTL-06 反例：Java /* ... */ 无前导 * 中间行、PowerShell # / <# ... #> 注释行与超 Int32 行号均须拦截
    $multiCommentRel = 'game/src/main/java/cn/game/demo/Commented.java'
    $multiCommentFull = Join-Path $srcRoot $multiCommentRel
    [IO.File]::WriteAllLines($multiCommentFull, @(
        'public class Commented {'
        '    /*'
        '    int hiddenCommentCode = 42;'
        '    */'
        '    public void realMethod() {}'
        '}'
    ), [Text.UTF8Encoding]::new($false))
    $psRel = 'scripts/Sample.ps1'
    $psFull = Join-Path $srcRoot $psRel
    New-Item -ItemType Directory -Path (Split-Path -Parent $psFull) -Force | Out-Null
    [IO.File]::WriteAllLines($psFull, @(
        '<#'
        '.SYNOPSIS'
        '    block comment body'
        '#>'
        '# single line comment'
        'function Invoke-RealWork { return 1 }'
    ), [Text.UTF8Encoding]::new($false))

    $mcCard = Join-Path $tempRoot 'java-block-mid.json'
    $mcObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $mcObj.checks[0].file = $multiCommentRel; $mcObj.checks[0].line = 3; $mcObj.checks[0].symbol = 'realMethod'
    [IO.File]::WriteAllText($mcCard, ($mcObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $mcOut = (& pwsh -NoProfile -File $checkScript -CardPath $mcCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $mcOut -match 'AUDIT_EVIDENCE_NON_CODE_LINE') "Interior Java /* */ comment line without leading * must fail: $mcOut"

    foreach ($psCommentLine in @(2, 5)) {
        $psCard = Join-Path $tempRoot "ps-comment-$psCommentLine.json"
        $psObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
        $psObj.checks[0].file = $psRel; $psObj.checks[0].line = $psCommentLine; $psObj.checks[0].symbol = 'Invoke-RealWork'
        [IO.File]::WriteAllText($psCard, ($psObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
        $psOut = (& pwsh -NoProfile -File $checkScript -CardPath $psCard -SourceRoot $srcRoot 2>&1) | Out-String
        Assert-Check ($LASTEXITCODE -ne 0 -and $psOut -match 'AUDIT_EVIDENCE_NON_CODE_LINE') "PowerShell comment line $psCommentLine must fail: $psOut"
    }

    $bigLineCard = Join-Path $tempRoot 'big-line.json'
    $bigLineObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $bigLineObj.checks[0].line = [long]2147483648
    [IO.File]::WriteAllText($bigLineCard, ($bigLineObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $bigLineOut = (& pwsh -NoProfile -File $checkScript -CardPath $bigLineCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $bigLineOut -match 'AUDIT_EVIDENCE_LINE_OUT_OF_RANGE') "Int64 overflow line number must throw AUDIT_EVIDENCE_LINE_OUT_OF_RANGE: $bigLineOut"

    # 13. F-CTL-07 反例：大小写错误符号、标点符号、裸关键字、仅存于注释的符号、重复 checks[]、伪造 finding.symbol 均须拦截
    $wrongCaseCard = Join-Path $tempRoot 'wrong-case-symbol.json'
    $wcObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $wcObj.checks[0].symbol = 'VERIFYPARENTOWNERSHIP'
    [IO.File]::WriteAllText($wrongCaseCard, ($wcObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $wcOut = (& pwsh -NoProfile -File $checkScript -CardPath $wrongCaseCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $wcOut -match 'AUDIT_EVIDENCE_SYMBOL_NOT_FOUND') "Wrong-case symbol must fail case-sensitive check: $wcOut"

    $punctCard = Join-Path $tempRoot 'punct-symbol.json'
    $pObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $pObj.checks[0].symbol = ';'
    [IO.File]::WriteAllText($punctCard, ($pObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $pOut = (& pwsh -NoProfile -File $checkScript -CardPath $punctCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $pOut -match 'AUDIT_EVIDENCE_INVALID_SYMBOL') "Punctuation symbol ';' must fail: $pOut"

    $commentSymCard = Join-Path $tempRoot 'comment-only-symbol.json'
    $csObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $csObj.checks[0].file = $multiCommentRel; $csObj.checks[0].line = 5; $csObj.checks[0].symbol = 'hiddenCommentCode'
    [IO.File]::WriteAllText($commentSymCard, ($csObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $csOut = (& pwsh -NoProfile -File $checkScript -CardPath $commentSymCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $csOut -match 'AUDIT_EVIDENCE_SYMBOL_NOT_FOUND') "Symbol only inside block comment must fail: $csOut"

    $dupCheckCard = Join-Path $tempRoot 'dup-check.json'
    $dcObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $dcObj.checks = @($dcObj.checks[0], $dcObj.checks[0])
    [IO.File]::WriteAllText($dupCheckCard, ($dcObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $dcOut = (& pwsh -NoProfile -File $checkScript -CardPath $dupCheckCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $dcOut -match 'AUDIT_EVIDENCE_DUPLICATE_CHECK') "Duplicate check entry must fail: $dcOut"

    $badFindingSymCard = Join-Path $tempRoot 'bad-finding-sym.json'
    $bfsObj = $cardNum | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $bfsObj.findings[0] | Add-Member -NotePropertyName 'symbol' -NotePropertyValue 'NonExistentGhostMethod' -Force
    [IO.File]::WriteAllText($badFindingSymCard, ($bfsObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $bfsOut = (& pwsh -NoProfile -File $checkScript -CardPath $badFindingSymCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $bfsOut -match 'AUDIT_EVIDENCE_SYMBOL_NOT_FOUND') "Fabricated finding.symbol must fail: $bfsOut"

    # 14. Contract-Before-Code 反例：缺失 contractSourcesRead、仅写 spec:none、伪造不存在 .proto、纯 Java 实现冒充契约、重复契约与默认 CONFIRMED_RED 缺 basis
    $noContractCard = Join-Path $tempRoot 'no-contract-sources.json'
    $ncSrcObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $ncSrcObj.PSObject.Properties.Remove('contractSourcesRead')
    [IO.File]::WriteAllText($noContractCard, ($ncSrcObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $ncSrcOut = (& pwsh -NoProfile -File $checkScript -CardPath $noContractCard -SourceRoot $srcRoot -RequireContractSources 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $ncSrcOut -match 'AUDIT_EVIDENCE_MISSING_CONTRACT_SOURCES') "Missing contractSourcesRead must fail under -RequireContractSources: $ncSrcOut"

    $onlyNoneCard = Join-Path $tempRoot 'only-spec-none.json'
    $onObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $onObj.contractSourcesRead = @('spec:none')
    [IO.File]::WriteAllText($onlyNoneCard, ($onObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $onOut = (& pwsh -NoProfile -File $checkScript -CardPath $onlyNoneCard -SourceRoot $srcRoot -RequireContractSources 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $onOut -match 'AUDIT_EVIDENCE_MISSING_CONTRACT_SOURCES') "spec:none without real proto/spec must fail: $onOut"

    $ghostProtoCard = Join-Path $tempRoot 'ghost-proto.json'
    $gpObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $gpObj.contractSourcesRead = @('protocol/src/main/resources/proto/GhostMsg.proto')
    [IO.File]::WriteAllText($ghostProtoCard, ($gpObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $gpOut = (& pwsh -NoProfile -File $checkScript -CardPath $ghostProtoCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $gpOut -match 'AUDIT_EVIDENCE_CONTRACT_SOURCE_NOT_FOUND') "Non-existent proto path in contractSourcesRead must fail: $gpOut"

    $implAsContractCard = Join-Path $tempRoot 'impl-as-contract.json'
    $iacObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $iacObj.contractSourcesRead = @($otherJavaRel)
    [IO.File]::WriteAllText($implAsContractCard, ($iacObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $iacOut = (& pwsh -NoProfile -File $checkScript -CardPath $implAsContractCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $iacOut -match 'AUDIT_EVIDENCE_CONTRACT_SOURCE_FORBIDDEN') "Pure src/main/java implementation file posing as contract must fail: $iacOut"

    $dupProtoCard = Join-Path $tempRoot 'dup-proto.json'
    $dpObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $dpObj.contractSourcesRead = @($protoRel, $protoRel)
    [IO.File]::WriteAllText($dupProtoCard, ($dpObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $dpOut = (& pwsh -NoProfile -File $checkScript -CardPath $dupProtoCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $dpOut -match 'AUDIT_EVIDENCE_DUPLICATE_CONTRACT_SOURCE') "Duplicate contractSourcesRead must fail: $dpOut"

    $noBasisCard = Join-Path $tempRoot 'no-basis.json'
    $nbObj = $cardNum | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $nbObj.findings[0].PSObject.Properties.Remove('basis')
    [IO.File]::WriteAllText($noBasisCard, ($nbObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $nbOut = (& pwsh -NoProfile -File $checkScript -CardPath $noBasisCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $nbOut -match 'AUDIT_EVIDENCE_MISSING_FINDING_BASIS') "CONFIRMED_RED without basis must always fail: $nbOut"

    $implSlashDotCard = Join-Path $tempRoot 'impl-slash-dot.json'
    $isdObj = $cardCross | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $isdObj.contractSourcesRead = @('game/src/main/./java/cn/game/demo/OtherImpl.java')
    [IO.File]::WriteAllText($implSlashDotCard, ($isdObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $isdOut = (& pwsh -NoProfile -File $checkScript -CardPath $implSlashDotCard -SourceRoot $srcRoot 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $isdOut -match 'AUDIT_EVIDENCE_CONTRACT_SOURCE_FORBIDDEN') "/./ bypass on src/main/java must be blocked by L3 shim: $isdOut"

    Write-Output 'AUDIT_EVIDENCE_TESTS_PASS: checks=15'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
