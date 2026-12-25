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

    # 反例 2：往净室偷塞未授权源码文件，Verify 必须拦截
    $sneakFile = Join-Path $sandboxDir 'test-sdk/ItemHandler.java'
    [IO.File]::WriteAllText($sneakFile, 'class ItemHandler {}')
    $sneakOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -ne 0 -and $sneakOut -match 'CLEAN_ROOM_UNAUTHORIZED_FILE_INJECTED') "Unauthorized injected file must fail Verify: $sneakOut"
    Remove-Item -LiteralPath $sneakFile -Force

    # 正例：写入合规净室测试源码，Verify 与 Clean 全部通过
    $goodTestFile = Join-Path $sandboxDir 'output/cn/game/demo/GoodCleanRoomTest.java'
    [IO.File]::WriteAllText($goodTestFile, 'package cn.game.demo; public class GoodCleanRoomTest { @org.junit.jupiter.api.Test public void ok() { org.junit.jupiter.api.Assertions.assertEquals(1, 1); } }')
    $goodVerifyOut = (& pwsh -NoProfile -File $sandboxScript -Action Verify -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and $goodVerifyOut -match 'CLEAN_ROOM_VERIFY_PASS') "Valid clean room test should pass Verify: $goodVerifyOut"

    $cleanOut = (& pwsh -NoProfile -File $sandboxScript -Action Clean -SandboxPath $sandboxDir 2>&1) | Out-String
    Assert-Check ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $sandboxDir)) "Clean action should remove sandbox directory: $cleanOut"

    Write-Output 'CLEAN_ROOM_CONTRACT_TESTS_PASS'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
