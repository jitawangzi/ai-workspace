#requires -Version 7.0
# 校验 check-design-contract.ps1 三表契约门禁与 invoke-clean-room-sandbox.ps1 物理净室双盲隔离全生命周期正反例。
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
. (Join-Path $hostRoot '.ai-sop/scripts/path-identity.ps1')

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$checkScript = Join-Path $PSScriptRoot 'check-design-contract.ps1'
$sandboxScript = Join-Path $PSScriptRoot 'invoke-clean-room-sandbox.ps1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('clean-room-test-' + [guid]::NewGuid().ToString('N'))

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    # 校验正式模板未填充占位符时在 StrictStructuredTables 下必须拦截
    $starterTemplate = Join-Path $aiRoot 'templates/design-contract-starter.md'
    $starterOut = (& pwsh -NoProfile -File $checkScript -ContractPath $starterTemplate -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0) "Unfilled starter template must fail check-design-contract.ps1: $starterOut"

    # 校验合法三表 + 合法单行 mutation-target 通过
    $validContract = Join-Path $tempRoot 'valid_06.md'
    $validBody = @'
# Demo Contract
<!-- mutation-target: {"targetClasses":["cn.game.games.net.game.module.shop.ShopHandler"],"testClasses":["cn.game.games.net.game.module.shop.ShopCleanRoomTest"],"acceptanceModuleIds":["0x15"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | ShopBuy | gold>=100 | BOUGHT | 0 | BR-01 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 资产 | delta == -100 | assertResourceDelta | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 冷读 |
|---|---|---|---|---|---|---|
| `PFS-01` | ShopModule | 定时快照 | 00:00 | 写前自愈 | 快照回滚 | CborSnappyUtil |
'@
    [IO.File]::WriteAllText($validContract, $validBody, [Text.UTF8Encoding]::new($false))
    $validOut = (& pwsh -NoProfile -File $checkScript -ContractPath $validContract -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $validOut -match 'DESIGN_CONTRACT_CHECK_PASS') "Valid structured contract should pass: $validOut"

    # 校验缺 INV-* 表行时硬拦截
    $missingInvContract = Join-Path $tempRoot 'missing_inv_06.md'
    [IO.File]::WriteAllText($missingInvContract, ($validBody -replace 'INV-01', 'OTHER-01'), [Text.UTF8Encoding]::new($false))
    $missingInvOut = (& pwsh -NoProfile -File $checkScript -ContractPath $missingInvContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $missingInvOut -match 'MISSING_CONSERVATION_INVARIANT_ROW') "Missing INV-* row must fail: $missingInvOut"

    # 校验非法 minMutationScore 硬拦截
    $badScoreContract = Join-Path $tempRoot 'bad_score_06.md'
    [IO.File]::WriteAllText($badScoreContract, ($validBody -replace '0\.85', '1.5'), [Text.UTF8Encoding]::new($false))
    $badScoreOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badScoreContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badScoreOut -match 'INVALID_MIN_MUTATION_SCORE') "Out-of-range minMutationScore must fail: $badScoreOut"

    # 校验 S1 完整七章契约：spec-grill + pbt-target + exploit-target + PFS-* 客户端同步契约列全通过
    $s1ValidContract = Join-Path $tempRoot 's1_valid_06.md'
    $s1ValidBody = @'
# Demo S1 Contract
<!-- spec-grill: {"checkedItems":10,"resolvedQuestions":3,"status":"PASSED"} -->
<!-- mutation-target: {"targetClasses":["cn.game.games.net.game.module.shop.ShopHandler"],"testClasses":["cn.game.games.net.game.module.shop.ShopCleanRoomTest"],"acceptanceModuleIds":["0x15"],"minMutationScore":0.85,"enforceZeroCriticalSurvivors":true} -->
<!-- pbt-target: {"testClasses":["cn.game.games.net.game.module.shop.ShopStatefulPbtTest"],"minTrials":20,"stepsPerTrial":30,"requireClientViewOracle":true} -->
<!-- exploit-target: {"moduleIds":["0x15"],"fuzzerTestClasses":["cn.game.games.core.guard.exploit.ShopExploitTest"],"vectors":["EXP-01","EXP-02","EXP-03","EXP-08"]} -->

| 编号 | 当前 | 协议 | 前置 | 目标 | 错误码 | 条款 |
|---|---|---|---|---|---|---|
| `STM-01` | INIT | ShopBuy | gold>=100 | BOUGHT | 0 | BR-01 |

| ID | 域 | 恒等式 | 入口 | 级别 |
|---|---|---|---|---|
| `INV-01` | 资产 | delta == -100 | assertResourceDelta | FATAL |

| ID | 单元 | 模式 | 跨天 | 懒重置 | 故障恢复 | 客户端同步契约 | 冷读 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | ShopModule | 定时快照 | 00:00 | 写前自愈 | 快照回滚 | `PlayerAllInfo全量 + 写协议Response回传` | CborSnappyUtil |
'@
    [IO.File]::WriteAllText($s1ValidContract, $s1ValidBody, [Text.UTF8Encoding]::new($false))
    $s1ValidOut = (& pwsh -NoProfile -File $checkScript -ContractPath $s1ValidContract -StrictStructuredTables -RequireClientSyncContract -RequireSpecGrill 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $s1ValidOut -match 'DESIGN_CONTRACT_CHECK_PASS:.*clientSyncVerified=1') "Valid S1 contract with client sync & spec-grill should pass: $s1ValidOut"

    # 反例：历史 7 列契约（无客户端同步契约列）在 -RequireClientSyncContract 下硬拦截
    $noSyncColOut = (& pwsh -NoProfile -File $checkScript -ContractPath $validContract -StrictStructuredTables -RequireClientSyncContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $noSyncColOut -match 'MISSING_PFS_CLIENT_SYNC_COLUMN') "Missing client sync column must fail under -RequireClientSyncContract: $noSyncColOut"

    # 反例：声明了 pbt-target(requireClientViewOracle=true) 但删除客户端同步契约列必须自动拦截
    $pbtNoSyncFile = Join-Path $tempRoot 'pbt_no_sync_06.md'
    $pbtNoSyncBody = ($validBody -replace '# Demo Contract', "# Demo Contract`n<!-- pbt-target: {`"testClasses`":[`"cn.game.games.net.game.module.shop.ShopStatefulPbtTest`"],`"minTrials`":20,`"stepsPerTrial`":30,`"requireClientViewOracle`":true} -->")
    [IO.File]::WriteAllText($pbtNoSyncFile, $pbtNoSyncBody, [Text.UTF8Encoding]::new($false))
    $pbtNoSyncOut = (& pwsh -NoProfile -File $checkScript -ContractPath $pbtNoSyncFile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $pbtNoSyncOut -match 'MISSING_PFS_CLIENT_SYNC_COLUMN') "pbt-target with requireClientViewOracle=true must require client sync column: $pbtNoSyncOut"

    # 反例：客户端同步契约列为占位符“待定”或缺少明确同步口径必须硬拦截
    $badSyncPlaceholder = Join-Path $tempRoot 'bad_sync_placeholder_06.md'
    [IO.File]::WriteAllText($badSyncPlaceholder, ($s1ValidBody -replace '`PlayerAllInfo全量 \+ 写协议Response回传`', '待定'), [Text.UTF8Encoding]::new($false))
    $badSyncPlaceholderOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badSyncPlaceholder 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badSyncPlaceholderOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Placeholder client sync cell must fail: $badSyncPlaceholderOut"

    $badSyncVague = Join-Path $tempRoot 'bad_sync_vague_06.md'
    [IO.File]::WriteAllText($badSyncVague, ($s1ValidBody -replace '`PlayerAllInfo全量 \+ 写协议Response回传`', '同步给客户端'), [Text.UTF8Encoding]::new($false))
    $badSyncVagueOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badSyncVague 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badSyncVagueOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Vague client sync cell without explicit mode must fail: $badSyncVagueOut"

    # 反例：pbt-target 非法 minTrials
    $badPbtTrials = Join-Path $tempRoot 'bad_pbt_trials_06.md'
    [IO.File]::WriteAllText($badPbtTrials, ($s1ValidBody -replace '"minTrials":20', '"minTrials":0'), [Text.UTF8Encoding]::new($false))
    $badPbtTrialsOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badPbtTrials 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badPbtTrialsOut -match 'INVALID_PBT_MIN_TRIALS') "Non-positive minTrials must fail: $badPbtTrialsOut"

    # 反例：exploit-target 非法模块号、未知向量与重复向量
    $badExpMod = Join-Path $tempRoot 'bad_exp_mod_06.md'
    [IO.File]::WriteAllText($badExpMod, ($s1ValidBody -replace '"moduleIds":\["0x15"\]', '"moduleIds":["15"]'), [Text.UTF8Encoding]::new($false))
    $badExpModOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badExpMod 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badExpModOut -match 'INVALID_EXPLOIT_MODULE_ID_ITEM') "Non-hex moduleId in exploit-target must fail: $badExpModOut"

    $badExpVec = Join-Path $tempRoot 'bad_exp_vec_06.md'
    [IO.File]::WriteAllText($badExpVec, ($s1ValidBody -replace '"EXP-08"', '"EXP-99"'), [Text.UTF8Encoding]::new($false))
    $badExpVecOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badExpVec 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badExpVecOut -match 'INVALID_EXPLOIT_VECTOR_ITEM') "Unknown exploit vector must fail: $badExpVecOut"

    $dupExpVec = Join-Path $tempRoot 'dup_exp_vec_06.md'
    [IO.File]::WriteAllText($dupExpVec, ($s1ValidBody -replace '"EXP-08"', '"EXP-01"'), [Text.UTF8Encoding]::new($false))
    $dupExpVecOut = (& pwsh -NoProfile -File $checkScript -ContractPath $dupExpVec 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $dupExpVecOut -match 'DUPLICATE_EXPLOIT_VECTOR_ITEM') "Duplicate exploit vector must fail: $dupExpVecOut"

    # 反例：spec-grill 检查数不足 10 / 状态非 PASSED / -RequireSpecGrill 缺失块
    $badGrillCount = Join-Path $tempRoot 'bad_grill_count_06.md'
    [IO.File]::WriteAllText($badGrillCount, ($s1ValidBody -replace '"checkedItems":10', '"checkedItems":9'), [Text.UTF8Encoding]::new($false))
    $badGrillCountOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badGrillCount 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badGrillCountOut -match 'INVALID_SPEC_GRILL_CHECKED_ITEMS') "spec-grill checkedItems != 10 must fail: $badGrillCountOut"

    $badGrillStatus = Join-Path $tempRoot 'bad_grill_status_06.md'
    [IO.File]::WriteAllText($badGrillStatus, ($s1ValidBody -replace '"status":"PASSED"', '"status":"DRAFT"'), [Text.UTF8Encoding]::new($false))
    $badGrillStatusOut = (& pwsh -NoProfile -File $checkScript -ContractPath $badGrillStatus 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badGrillStatusOut -match 'INVALID_SPEC_GRILL_STATUS') "spec-grill status != PASSED must fail: $badGrillStatusOut"

    $missingGrillOut = (& pwsh -NoProfile -File $checkScript -ContractPath $validContract -RequireSpecGrill 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $missingGrillOut -match 'MISSING_SPEC_GRILL_METADATA') "Missing spec-grill block must fail under -RequireSpecGrill: $missingGrillOut"

    # F-CTL-03 反例：minMutationScore 传 "NaN"/true 与 maxTimedOutRatio 传 true 必须硬拦截
    $nanScoreFile = Join-Path $tempRoot 'nan_score_06.md'
    [IO.File]::WriteAllText($nanScoreFile, ($s1ValidBody -replace '"minMutationScore":0\.85', '"minMutationScore":"NaN"'), [Text.UTF8Encoding]::new($false))
    $nanScoreOut = (& pwsh -NoProfile -File $checkScript -ContractPath $nanScoreFile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $nanScoreOut -match 'INVALID_MIN_MUTATION_SCORE') "String NaN minMutationScore must fail: $nanScoreOut"

    $boolScoreFile = Join-Path $tempRoot 'bool_score_06.md'
    [IO.File]::WriteAllText($boolScoreFile, ($s1ValidBody -replace '"minMutationScore":0\.85', '"minMutationScore":true'), [Text.UTF8Encoding]::new($false))
    $boolScoreOut = (& pwsh -NoProfile -File $checkScript -ContractPath $boolScoreFile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $boolScoreOut -match 'INVALID_MIN_MUTATION_SCORE') "Boolean minMutationScore must fail: $boolScoreOut"

    $boolToFile = Join-Path $tempRoot 'bool_to_06.md'
    [IO.File]::WriteAllText($boolToFile, ($s1ValidBody -replace '"enforceZeroCriticalSurvivors":true', '"enforceZeroCriticalSurvivors":true,"maxTimedOutRatio":true'), [Text.UTF8Encoding]::new($false))
    $boolToOut = (& pwsh -NoProfile -File $checkScript -ContractPath $boolToFile 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $boolToOut -match 'INVALID_MAX_TIMED_OUT_RATIO') "Boolean maxTimedOutRatio must fail: $boolToOut"

    # F-CTL-04 反例：STM-* 仅存在于代码块围栏内时必须硬拦截；且嵌套 4 反引号围栏不得反相吞掉后续真实内容
    $fencedStmFile = Join-Path $tempRoot 'fenced_stm_06.md'
    $fencedStmBody = ($s1ValidBody -replace '\| `STM-01`[^\r\n]+', "``````markdown`n| STM-01 | INIT | ShopBuy | gold>=100 | BOUGHT | 0 | BR-01 |`n``````")
    [IO.File]::WriteAllText($fencedStmFile, $fencedStmBody, [Text.UTF8Encoding]::new($false))
    $fencedStmOut = (& pwsh -NoProfile -File $checkScript -ContractPath $fencedStmFile -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $fencedStmOut -match 'MISSING_STATE_TRANSITION_MATRIX_ROW') "STM row inside fenced block must not satisfy contract: $fencedStmOut"

    # F-CTL-05 反例：行内反引号 `Retry | Push` 不得导致列偏移绕过同步契约 TODO；粗体 **PFS-02** 必须受检
    $pipeShiftFile = Join-Path $tempRoot 'pipe_shift_06.md'
    $pipeShiftBody = ($s1ValidBody -replace '\| 快照回滚 \| `PlayerAllInfo全量 \+ 写协议Response回传` \|', '| 失败时 `Retry | Push` | TODO |')
    [IO.File]::WriteAllText($pipeShiftFile, $pipeShiftBody, [Text.UTF8Encoding]::new($false))
    $pipeShiftOut = (& pwsh -NoProfile -File $checkScript -ContractPath $pipeShiftFile -StrictStructuredTables -RequireClientSyncContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $pipeShiftOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Inline backtick pipe must not shift column to bypass TODO sync cell: $pipeShiftOut"

    $boldPfsFile = Join-Path $tempRoot 'bold_pfs_06.md'
    $boldPfsBody = $s1ValidBody + "`n| **PFS-02** | CrossModule | 跨服 | 无 | 无 | 幂等 | TODO | CborSnappyUtil |"
    [IO.File]::WriteAllText($boldPfsFile, $boldPfsBody, [Text.UTF8Encoding]::new($false))
    $boldPfsOut = (& pwsh -NoProfile -File $checkScript -ContractPath $boldPfsFile -StrictStructuredTables -RequireClientSyncContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $boldPfsOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Bold **PFS-02** row with TODO sync cell must fail: $boldPfsOut"

    # 校验 invoke-clean-room-sandbox.ps1 针对本平台特性 CleanRoomMutationPlatform 的真实物理隔离导出
    $sandboxDir = Join-Path $tempRoot 'sandbox-instance'
    $prepOut = (& pwsh -NoProfile -File $sandboxScript -Action Prepare -Feature 'CleanRoomMutationPlatform' -SandboxPath $sandboxDir -ProtoFilter @('ItemMsg.proto') -ConfigFilter @('ItemConfig.java') -StrictContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $prepOut -match 'CLEAN_ROOM_PREPARED:') "Clean-room Prepare failed: $prepOut"

    $manifestFile = Join-Path $sandboxDir 'clean-room-manifest.json'
    Assert-Check (Test-Path -LiteralPath $manifestFile -PathType Leaf) 'clean-room-manifest.json must exist'
    $manifest = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json
    Assert-Check ([int]$manifest.exportedForbiddenMainFilesCount -eq 0) 'exportedForbiddenMainFilesCount must be 0'
    Assert-Check (Test-Path -LiteralPath (Join-Path $sandboxDir 'specs/06_design_contract.md') -PathType Leaf) 'Exported 06_design_contract.md must exist'
    Assert-Check (Test-Path -LiteralPath (Join-Path $sandboxDir 'test-sdk/InProcessAcceptanceKit.java') -PathType Leaf) 'Exported InProcessAcceptanceKit.java must exist'

    # 确认被隔离的 ItemHandler.java 绝不存在于净室中
    $anyItemHandler = @(Get-ChildItem -LiteralPath $sandboxDir -Recurse -Filter 'ItemHandler.java' -ErrorAction SilentlyContinue)
    Assert-Check ($anyItemHandler.Count -eq 0) 'Forbidden ItemHandler.java must NOT exist inside clean room'

    # 反例 1：往净室 output 写入含反射后门 setAccessible 的违规测试，Verify 必须拦截
    $badTestFile = Join-Path $sandboxDir 'output/cn/game/demo/BadReflectTest.java'
    New-Item -ItemType Directory -Path (Split-Path -Parent $badTestFile) -Force | Out-Null
    [IO.File]::WriteAllText($badTestFile, 'package cn.game.demo; public class BadReflectTest { void t() throws Exception { Object.class.getDeclaredField("x").setAccessible(true); org.junit.jupiter.api.Assertions.assertTrue(true); } }')
    $badVerifyOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badVerifyOut -match 'CLEAN_ROOM_REFLECTION_BACKDOOR_DETECTED') "Reflection backdoor in clean room output must fail Verify: $badVerifyOut"
    Remove-Item -LiteralPath $badTestFile -Force

    # 反例 2：往净室偷塞未授权源码文件（含隐藏/点文件），Verify 必须拦截
    $sneakFile = Join-Path $sandboxDir 'test-sdk/ItemHandler.java'
    [IO.File]::WriteAllText($sneakFile, 'class ItemHandler {}')
    $sneakOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $sneakOut -match 'CLEAN_ROOM_UNAUTHORIZED_FILE_INJECTED') "Unauthorized injected file must fail Verify: $sneakOut"
    Remove-Item -LiteralPath $sneakFile -Force

    $hiddenSneakFile = Join-Path $sandboxDir 'test-sdk/.hidden_leak.java'
    [IO.File]::WriteAllText($hiddenSneakFile, 'class HiddenLeak {}')
    try { [IO.File]::SetAttributes($hiddenSneakFile, [IO.FileAttributes]::Hidden) } catch {}
    $hiddenSneakOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $hiddenSneakOut -match 'CLEAN_ROOM_UNAUTHORIZED_FILE_INJECTED') "Hidden unauthorized injected file must fail Verify: $hiddenSneakOut"
    try { [IO.File]::SetAttributes($hiddenSneakFile, [IO.FileAttributes]::Normal) } catch {}
    Remove-Item -LiteralPath $hiddenSneakFile -Force

    # 正例：写入合规净室测试源码，Verify 与 Clean 全部通过
    $goodTestFile = Join-Path $sandboxDir 'output/cn/game/demo/GoodCleanRoomTest.java'
    [IO.File]::WriteAllText($goodTestFile, 'package cn.game.demo; public class GoodCleanRoomTest { @org.junit.jupiter.api.Test public void ok() { org.junit.jupiter.api.Assertions.assertEquals(1, 1); } }')
    $goodVerifyOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $goodVerifyOut -match 'CLEAN_ROOM_VERIFY_PASS') "Valid clean room test should pass Verify: $goodVerifyOut"

    # 反例 3（Batch B）：仅在注释/字符串内假装写 assertTrue(true) 的空壳测试必须被剥离注释后拦截
    $commentOnlyTest = Join-Path $sandboxDir 'output/cn/game/demo/CommentOnlyAssertTest.java'
    [IO.File]::WriteAllText($commentOnlyTest, 'package cn.game.demo; public class CommentOnlyAssertTest { @org.junit.jupiter.api.Test public void fake() { /* assertEquals(1, 1); */ String s = "assertTrue(true)"; } }')
    $commentVerifyOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $commentVerifyOut -match 'CLEAN_ROOM_VACUOUS_TEST_NO_ASSERTION') "Comment/string-only assertion must be rejected: $commentVerifyOut"
    Remove-Item -LiteralPath $commentOnlyTest -Force

    # 反例 4（Batch B）：篡改沙盒内 clean-room-manifest.json 必须被宿主侧信任封印拦截
    $origManifestText = [IO.File]::ReadAllText($manifestFile, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($manifestFile, ($origManifestText + "`n "), [Text.UTF8Encoding]::new($false))
    $tamperManifestOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $tamperManifestOut -match 'CLEAN_ROOM_MANIFEST_TAMPERED') "Tampered clean-room-manifest.json must be rejected by host trust seal: $tamperManifestOut"
    [IO.File]::WriteAllText($manifestFile, $origManifestText, [Text.UTF8Encoding]::new($false))

    # 反例 5（R2-B）：篡改 test-sdk/* 导出文件必须被 Verify 哈希校验拦截
    $sdkFile = Join-Path $sandboxDir 'test-sdk/InProcessAcceptanceKit.java'
    $origSdkText = [IO.File]::ReadAllText($sdkFile, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($sdkFile, ($origSdkText + "`n// tampered"), [Text.UTF8Encoding]::new($false))
    $tamperSdkOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $tamperSdkOut -match 'CLEAN_ROOM_EXPORTED_FILE_TAMPERED') "Tampered test-sdk file must be rejected: $tamperSdkOut"
    [IO.File]::WriteAllText($sdkFile, $origSdkText, [Text.UTF8Encoding]::new($false))

    # 反例 6（R2-B）：仅定义空方法 void assertHelper() {} 无真实断言调用必须被拦截
    $fakeAssertMethod = Join-Path $sandboxDir 'output/cn/game/demo/FakeAssertMethodTest.java'
    [IO.File]::WriteAllText($fakeAssertMethod, 'package cn.game.demo; public class FakeAssertMethodTest { void assertHelper() {} @org.junit.jupiter.api.Test public void t() {} }')
    $fakeMethodOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $fakeMethodOut -match 'CLEAN_ROOM_VACUOUS_TEST_NO_ASSERTION') "Declaration-only void assertHelper() {} must not satisfy assertion check: $fakeMethodOut"
    Remove-Item -LiteralPath $fakeAssertMethod -Force

    # 反例 7（R2-B）：Prepare 拒绝路径穿越 -Feature；Clean 拒绝无宿主信任封印的伪造目录
    $badFeatOut = (& pwsh -NoProfile -File $sandboxScript -Action Prepare -Feature '../escape' 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $badFeatOut -match 'CLEAN_ROOM_INVALID_FEATURE_NAME') "Path-traversal -Feature must fail Prepare: $badFeatOut"
    $fakeCleanDir = Join-Path $tempRoot 'unsealed-sandbox'
    New-Item -ItemType Directory -Path $fakeCleanDir -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $fakeCleanDir 'clean-room-manifest.json'), ("{`"schemaVersion`":`"1.0`",`"feature`":`"Fake`",`"sandboxRoot`":`"" + ($fakeCleanDir -replace '\\', '\\\\') + "`"}"), [Text.UTF8Encoding]::new($false))
    $unsealedCleanOut = (& pwsh -NoProfile -File $sandboxScript -Action Clean -SandboxPath $fakeCleanDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $unsealedCleanOut -match 'CLEAN_ROOM_UNTRUSTED_MANIFEST' -and (Test-Path -LiteralPath $fakeCleanDir)) "Clean must refuse unsealed forged directory: $unsealedCleanOut"

    # 反例 8（R2-B）：check-design-contract 拦截未闭合围栏、HTML 注释伪造 STM 行与空行拆离的孤立 PFS 行
    $unclosedContract = Join-Path $tempRoot 'unclosed_06.md'
    [IO.File]::WriteAllText($unclosedContract, ($s1ValidBody + "`n``````markdown`n# unclosed"), [Text.UTF8Encoding]::new($false))
    $unclosedOut = (& pwsh -NoProfile -File $checkScript -ContractPath $unclosedContract -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $unclosedOut -match 'DESIGN_CONTRACT_UNCLOSED_MARKDOWN_FENCE') "Unclosed fence in check-design-contract must fail: $unclosedOut"

    $htmlFakeStm = Join-Path $tempRoot 'html_fake_stm_06.md'
    $htmlFakeBody = $s1ValidBody -replace '\| `STM-01`[^\r\n]+', "<!--`n| STM-01 | INIT | ShopBuy | gold>=100 | BOUGHT | 0 | BR-01 |`n-->"
    [IO.File]::WriteAllText($htmlFakeStm, $htmlFakeBody, [Text.UTF8Encoding]::new($false))
    $htmlFakeOut = (& pwsh -NoProfile -File $checkScript -ContractPath $htmlFakeStm -StrictStructuredTables 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $htmlFakeOut -match 'MISSING_STATE_TRANSITION_MATRIX_ROW') "HTML-commented STM row must not satisfy contract: $htmlFakeOut"

    $orphanPfs = Join-Path $tempRoot 'orphan_pfs_06.md'
    [IO.File]::WriteAllText($orphanPfs, ($s1ValidBody + "`n`n| `PFS-02` | Orphan | 定时快照 | 无 | 无 | 无 | TODO | Cbor |"), [Text.UTF8Encoding]::new($false))
    $orphanPfsOut = (& pwsh -NoProfile -File $checkScript -ContractPath $orphanPfs -StrictStructuredTables -RequireClientSyncContract 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $orphanPfsOut -match 'INVALID_PFS_CLIENT_SYNC_CELL') "Blank-line detached orphan PFS row must fail: $orphanPfsOut"

    $cleanOut = (& pwsh -NoProfile -File $sandboxScript -Action Clean -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $sandboxDir)) "Clean action should remove sandbox directory: $cleanOut"

    Write-Output 'CLEAN_ROOM_CONTRACT_TESTS_PASS'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
