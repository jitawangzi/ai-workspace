#requires -Version 7.0
# 校验 T2 存量质量铁笼防退化棘轮与回归测试防篡改门禁（run-t2-cage-ratchet.ps1）的写锁阻断、纯增量放行与模块自动感应路由。
$ErrorActionPreference = 'Stop'

function Assert-Ratchet([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-GitQuiet([string]$Repo, [string[]]$GitArgs) {
    & git -C $Repo @GitArgs | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Git command failed in ${Repo}: $($GitArgs -join ' ')"
    }
}

$ratchetScript = Join-Path $PSScriptRoot 'run-t2-cage-ratchet.ps1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('t2-cage-ratchet-test-' + [guid]::NewGuid().ToString('N'))

try {
    $fakeHost = Join-Path $tempRoot 'host'
    $fakeSpecs = Join-Path $fakeHost '.ai-specs'
    New-Item -ItemType Directory -Path $fakeHost -Force | Out-Null
    New-Item -ItemType Directory -Path $fakeSpecs -Force | Out-Null

    Invoke-GitQuiet $fakeHost @('init', '--quiet', '-b', 'main')
    Invoke-GitQuiet $fakeHost @('config', 'user.name', 'RatchetTest')
    Invoke-GitQuiet $fakeHost @('config', 'user.email', 'ratchet@example.invalid')
    Invoke-GitQuiet $fakeHost @('config', 'commit.gpgsign', 'false')
    Invoke-GitQuiet $fakeHost @('config', 'core.autocrlf', 'false')

    Invoke-GitQuiet $fakeSpecs @('init', '--quiet', '-b', 'main')
    Invoke-GitQuiet $fakeSpecs @('config', 'user.name', 'RatchetTest')
    Invoke-GitQuiet $fakeSpecs @('config', 'user.email', 'ratchet@example.invalid')
    Invoke-GitQuiet $fakeSpecs @('config', 'commit.gpgsign', 'false')
    Invoke-GitQuiet $fakeSpecs @('config', 'core.autocrlf', 'false')

    $drawMain = Join-Path $fakeHost 'game/src/main/java/cn/game/games/net/game/module/draw/DrawHandler.java'
    $currMain = Join-Path $fakeHost 'game/src/main/java/cn/game/games/net/game/module/currency/CurrencyModule.java'
    $crossGuildMain = Join-Path $fakeHost 'game/src/main/java/cn/game/games/net/cross/guild/service/GuildService.java'
    $drawCageTest = Join-Path $fakeHost 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java'
    $itemCageTest = Join-Path $fakeHost 'game/src/test/java/cn/game/games/net/game/module/item/ItemCurrencyQualityCageTest.java'
    $guildCageTest = Join-Path $fakeHost 'game/src/test/java/cn/game/games/net/game/module/guild/GuildQualityCageTest.java'

    foreach ($f in @($drawMain, $currMain, $crossGuildMain, $drawCageTest, $itemCageTest, $guildCageTest)) {
        New-Item -ItemType Directory -Path (Split-Path -Parent $f) -Force | Out-Null
    }
    $u = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText($drawMain, "package cn.game.games.net.game.module.draw;`npublic class DrawHandler {`n    public int calc() { return 1; }`n}`n", $u)
    [IO.File]::WriteAllText($currMain, "package cn.game.games.net.game.module.currency;`npublic class CurrencyModule {}`n", $u)
    [IO.File]::WriteAllText($crossGuildMain, "package cn.game.games.net.cross.guild.service;`npublic class GuildService {}`n", $u)

    $origCageLines = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '}'
    )
    $origCageBody = ($origCageLines -join "`n") + "`n"
    [IO.File]::WriteAllText($drawCageTest, $origCageBody, $u)
    [IO.File]::WriteAllText($itemCageTest, "package cn.game.games.net.game.module.item;`npublic class ItemCurrencyQualityCageTest {}`n", $u)
    [IO.File]::WriteAllText($guildCageTest, "package cn.game.games.net.game.module.guild;`npublic class GuildQualityCageTest {}`n", $u)
    [IO.File]::WriteAllText((Join-Path $fakeHost '.gitignore'), ".ai-specs/`n", $u)

    Invoke-GitQuiet $fakeHost @('add', '.')
    Invoke-GitQuiet $fakeHost @('commit', '--quiet', '-m', 'init host')

    $drawContract = Join-Path $fakeSpecs 'features/DrawQualityCage/06_design_contract.md'
    New-Item -ItemType Directory -Path (Split-Path -Parent $drawContract) -Force | Out-Null
    $contractBody = "# Draw Contract`n<!-- spec-grill: {`"checkedItems`":10,`"resolvedQuestions`":2,`"status`":`"PASSED`"} -->`n<!-- mutation-target: {`"targetClasses`":[`"cn.game.games.net.game.module.draw.DrawHandler`"],`"testClasses`":[`"cn.game.games.net.game.module.draw.DrawQualityCageTest`"],`"minMutationScore`":0.85,`"enforceZeroCriticalSurvivors`":true} -->`n"
    [IO.File]::WriteAllText($drawContract, $contractBody, $u)
    Invoke-GitQuiet $fakeSpecs @('add', '.')
    Invoke-GitQuiet $fakeSpecs @('commit', '--quiet', '-m', 'init specs')

    # 1. Clean tree check
    $cleanOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $cleanOut -match 'T2_CAGE_RATCHET_PASS: touchedSuites=0 mutationFeatures=0') "Clean tree should pass with 0 suites: $cleanOut"

    # 2. Auto-routing for draw, currency, and cross/guild
    $routeOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -ChangedFiles 'game/src/main/java/cn/game/games/net/game/module/draw/DrawHandler.java,game/src/main/java/cn/game/games/net/game/module/currency/CurrencyModule.java,game/src/main/java/cn/game/games/net/cross/guild/service/GuildService.java' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $routeOut -match 'DrawQualityCageTest' -and $routeOut -match 'ItemCurrencyQualityCageTest' -and $routeOut -match 'GuildQualityCageTest' -and $routeOut -match 'mutationFeatures=1') "Auto routing failed: $routeOut"

    # 3. Tampering existing assertion blocked
    $tamperedBody = $origCageBody -replace 'Assertions\.assertEquals\(1, 1\);', 'Assertions.assertTrue(true);'
    [IO.File]::WriteAllText($drawCageTest, $tamperedBody, $u)
    $tamperOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $tamperOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Weakening existing cage assertion must be blocked: $tamperOut"

    # 4. Injecting @Disabled blocked
    $disabledBody = $origCageBody -replace '@Test', "@org.junit.jupiter.api.Disabled`n    @Test"
    [IO.File]::WriteAllText($drawCageTest, $disabledBody, $u)
    $disOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $disOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Injecting @Disabled into cage test must be blocked: $disOut"

    # 4b. Mid-file /* ... */ comment-out or early-return insertion without deleting lines MUST ALSO be blocked
    $commentWrapLines = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    /*'
        '    @Test'
        '    public void testExistingInvariant() {'
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '    */'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($commentWrapLines -join "`n") + "`n"), $u)
    $wrapOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $wrapOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Wrapping existing @Test in /*...*/ without deleting lines must be blocked: $wrapOut"

    # 5. Pure additive @Test regression allowed
    $additiveLines = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '    @Test'
        '    public void testNewBugfixRegression() {'
        '        Assertions.assertEquals(2, 1 + 1);'
        '    }'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($additiveLines -join "`n") + "`n"), $u)
    $addOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $addOut -match 'T2_CAGE_RATCHET_PLAN_READY: touchedSuites=1') "Pure additive @Test regression should pass write-lock: $addOut"
    Invoke-GitQuiet $fakeHost @('checkout', '--', 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java')

    # 6. Locked 06_design_contract.md tampering blocked without authorization, allowed with valid reason
    [IO.File]::WriteAllText($drawContract, ($contractBody + "<!-- unauthorized edit -->`n"), $u)
    $contractTamperOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $contractTamperOut -match 'T2_RATCHET_LOCKED_CONTRACT_MODIFIED') "Unauthorized modification to committed 06_design_contract.md must fail: $contractTamperOut"

    $weakAuthOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -AllowAuthorizedContractChange -ChangeReason 'short' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $weakAuthOut -match 'T2_RATCHET_WEAK_AUTHORIZATION_REASON') "Short -ChangeReason must fail: $weakAuthOut"

    $validAuthOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -AllowAuthorizedContractChange -ChangeReason '策划确认调整至尊卡池每日保底次数上限契约' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $validAuthOut -match 'T2_CAGE_RATCHET_PLAN_READY') "Authorized contract change with valid reason must pass: $validAuthOut"
    Invoke-GitQuiet $fakeSpecs @('checkout', '--', 'features/DrawQualityCage/06_design_contract.md')

    # 7. Mock execution verification
    $jvmLog = Join-Path $tempRoot 'jvm.log'
    $mutLog = Join-Path $tempRoot 'mut.log'
    $mockJvm = Join-Path $tempRoot 'mock-jvm.ps1'
    $mockMut = Join-Path $tempRoot 'mock-mut.ps1'
    [IO.File]::WriteAllText($mockJvm, "param([string]`$Project,[string]`$Test)`nSet-Content -LiteralPath '$jvmLog' -Value `"`$Project|`$Test`"`nexit 0", $u)
    [IO.File]::WriteAllText($mockMut, "param([string]`$Feature,[switch]`$SkipCompile)`nSet-Content -LiteralPath '$mutLog' -Value `"`$Feature|`$(`$SkipCompile.IsPresent)`"`nexit 0", $u)

    $execOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -SkipCompile `
        -ChangedFiles @('game/src/main/java/cn/game/games/net/game/module/draw/DrawHandler.java') `
        -RunnerScript $mockJvm -MutationRunnerScript $mockMut 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $execOut -match 'T2_CAGE_RATCHET_PASS: touchedSuites=1 mutationFeatures=1') "Mock execution failed: $execOut"
    Assert-Ratchet ((Get-Content -LiteralPath $jvmLog -Raw) -match 'cn\.game\.games\.net\.game\.module\.draw\.DrawQualityCageTest') 'JVM runner did not receive DrawQualityCageTest'
    Assert-Ratchet ((Get-Content -LiteralPath $mutLog -Raw) -match 'DrawQualityCage\|True') 'Mutation runner did not receive DrawQualityCage with -SkipCompile'

    # 8. R2-B: replacing a genuinely mid-file blank line with plain code MUST be blocked (not masked by @BeforeEach)
    $blankInjectLines = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        ''
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($blankInjectLines -join "`n") + "`n"), $u)
    Invoke-GitQuiet $fakeHost @('add', 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java')
    Invoke-GitQuiet $fakeHost @('commit', '--quiet', '-m', 'add mid-method blank line')
    $sneakyMidLines = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        '        if (true) return;'
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($sneakyMidLines -join "`n") + "`n"), $u)
    $sneakyOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $sneakyOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Replacing genuinely mid-file blank line with early return must be blocked: $sneakyOut"
    Invoke-GitQuiet $fakeHost @('checkout', '--', 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java')

    # 9. Batch B: -BaseRef catches committed tamper on HEAD~1..HEAD
    $tailBeforeEach = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        '        Assertions.assertEquals(1, 1);'
        '    }'
        ''
        '    @org.junit.jupiter.api.BeforeEach'
        '    void sneakDisable() {}'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($tailBeforeEach -join "`n") + "`n"), $u)
    Invoke-GitQuiet $fakeHost @('add', 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java')
    Invoke-GitQuiet $fakeHost @('commit', '--quiet', '-m', 'commit sneaky beforeEach')
    $baseRefOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -BaseRef 'HEAD~1' -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $baseRefOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "-BaseRef HEAD~1 must catch committed @BeforeEach injection: $baseRefOut"
    Invoke-GitQuiet $fakeHost @('reset', '--hard', 'HEAD~1')

    # 10. R2-B: -ChangedFiles '.ai-specs/...' preserves leading dot and blocks locked contract tampering
    $changedSpecOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -ChangedFiles '.ai-specs/features/DrawQualityCage/06_design_contract.md' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $changedSpecOut -match 'T2_RATCHET_LOCKED_CONTRACT_MODIFIED') "-ChangedFiles .ai-specs/... must preserve leading dot and enforce contract lock: $changedSpecOut"

    # 11. R2-B: cross-line @\nBeforeEach, @RegisterExtension, and static { at tail MUST be blocked
    $crossLineTail = @(
        'package cn.game.games.net.game.module.draw;'
        'import org.junit.jupiter.api.Assertions;'
        'import org.junit.jupiter.api.Test;'
        'public class DrawQualityCageTest {'
        '    @Test'
        '    public void testExistingInvariant() {'
        ''
        '        Assertions.assertEquals(1, 1);'
        '    }'
        '    @'
        '    org.junit.jupiter.api.BeforeEach'
        '    void sneakCrossLine() {}'
        '}'
    )
    [IO.File]::WriteAllText($drawCageTest, (($crossLineTail -join "`n") + "`n"), $u)
    $crossLineOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $crossLineOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Cross-line @\nBeforeEach must be blocked: $crossLineOut"

    $staticInitTail = ($blankInjectLines[0..($blankInjectLines.Count - 2)] + @('    static {', '    }', '}')) -join "`n"
    [IO.File]::WriteAllText($drawCageTest, ($staticInitTail + "`n"), $u)
    $staticInitOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $staticInitOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Appending static initializer block must be blocked: $staticInitOut"

    # 12. R3 D5-HIGH-03: single-line static { ... } and trailing-comment static { // ... MUST be blocked
    $oneLineStaticTail = ($blankInjectLines[0..($blankInjectLines.Count - 2)] + @('    static { System.setProperty("x", "1"); }', '}')) -join "`n"
    [IO.File]::WriteAllText($drawCageTest, ($oneLineStaticTail + "`n"), $u)
    $oneLineStaticOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $oneLineStaticOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Single-line static initializer block must be blocked: $oneLineStaticOut"
    Invoke-GitQuiet $fakeHost @('checkout', '--', 'game/src/test/java/cn/game/games/net/game/module/draw/DrawQualityCageTest.java')

    # 13. R3 D5-HIGH-03: deleted prod source file (D:) still routes to cage & mutation features; cross-package cage test is discovered
    $crossArenaCage = Join-Path $fakeHost 'game/src/test/java/cn/game/games/net/cross/arena/ArenaQualityCageTest.java'
    New-Item -ItemType Directory -Path (Split-Path -Parent $crossArenaCage) -Force | Out-Null
    [IO.File]::WriteAllText($crossArenaCage, "package cn.game.games.net.cross.arena;`npublic class ArenaQualityCageTest {}`n", $u)
    $delAndCrossOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -ChangedFiles 'D:game/src/main/java/cn/game/games/net/game/module/draw/DrawHandler.java,game/src/main/java/cn/game/games/net/cross/arena/ArenaService.java' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $delAndCrossOut -match 'DrawQualityCageTest' -and $delAndCrossOut -match 'ArenaQualityCageTest' -and $delAndCrossOut -match 'mutationFeatures=1') "Deleted prod file and cross-package cage routing failed: $delAndCrossOut"
    Remove-Item -LiteralPath $crossArenaCage -Force

    # 14. R3 D5-HIGH-02/03: new ZeroBugR99RegressionTest mentioning @Disabled only inside comment is allowed, real @Disabled is blocked
    $newRegTest = Join-Path $fakeHost 'game/src/test/java/cn/game/games/core/guard/ZeroBugR99RegressionTest.java'
    New-Item -ItemType Directory -Path (Split-Path -Parent $newRegTest) -Force | Out-Null
    [IO.File]::WriteAllText($newRegTest, "package cn.game.games.core.guard;`n// note: never use @Disabled here`npublic class ZeroBugR99RegressionTest {}`n", $u)
    $commentRegOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $commentRegOut -match 'T2_CAGE_RATCHET_PLAN_READY') "Comment-only @Disabled in new ZeroBug*RegressionTest should be allowed: $commentRegOut"
    [IO.File]::WriteAllText($newRegTest, "package cn.game.games.core.guard;`n@org.junit.jupiter.api.Disabled`npublic class ZeroBugR99RegressionTest {}`n", $u)
    $realDisRegOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $realDisRegOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Real @Disabled in new ZeroBug*RegressionTest must be blocked: $realDisRegOut"

    # 15. R4 D5-HIGH-01: string literal containing "/*" must NOT swallow subsequent @Disabled; @EnabledIfSystemProperty must be blocked
    $strCommentBypass = @(
        'package cn.game.games.core.guard;'
        'public class ZeroBugR99RegressionTest {'
        '    String decoy = "/*";'
        '    @org.junit.jupiter.api.Disabled'
        '    void skipped() {}'
        '    String end = "*/";'
        '}'
    ) -join "`n"
    [IO.File]::WriteAllText($newRegTest, ($strCommentBypass + "`n"), $u)
    $strBypassOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $strBypassOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "String literal /* must not hide @Disabled: $strBypassOut"

    $condSkipTest = @(
        'package cn.game.games.core.guard;'
        'public class ZeroBugR99RegressionTest {'
        '    @org.junit.jupiter.api.condition.EnabledIfSystemProperty(named = "never", matches = "1")'
        '    void condSkipped() {}'
        '}'
    ) -join "`n"
    [IO.File]::WriteAllText($newRegTest, ($condSkipTest + "`n"), $u)
    $condSkipOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $condSkipOut -match 'T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED') "Conditional @EnabledIfSystemProperty must be blocked: $condSkipOut"
    Remove-Item -LiteralPath $newRegTest -Force

    # 16. R4 D5-MED-01: non-HEAD -BaseRef with a newly committed clean ZeroBug*RegressionTest further edited in working tree must NOT duplicate as A+M
    $newCleanReg = Join-Path $fakeHost 'game/src/test/java/cn/game/games/core/guard/ZeroBugR98RegressionTest.java'
    [IO.File]::WriteAllText($newCleanReg, "package cn.game.games.core.guard;`nimport org.junit.jupiter.api.Test;`npublic class ZeroBugR98RegressionTest { @Test void a() {} }`n", $u)
    Invoke-GitQuiet $fakeHost @('add', 'game/src/test/java/cn/game/games/core/guard/ZeroBugR98RegressionTest.java')
    Invoke-GitQuiet $fakeHost @('commit', '--quiet', '-m', 'add clean new regression test')
    [IO.File]::WriteAllText($newCleanReg, "package cn.game.games.core.guard;`nimport org.junit.jupiter.api.Test;`npublic class ZeroBugR98RegressionTest { @Test void a() {} @Test void b() {} }`n", $u)
    $nonHeadNewEditOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -BaseRef 'HEAD~1' -PlanOnly 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -eq 0 -and $nonHeadNewEditOut -match 'T2_CAGE_RATCHET_PLAN_READY') "Non-HEAD -BaseRef new file edited in working tree should pass without A+M duplication: $nonHeadNewEditOut"
    Invoke-GitQuiet $fakeHost @('reset', '--hard', 'HEAD~1')

    # 17. R4 D5-LOW-05: unclosed markdown code fence in 06_design_contract.md must fail closed
    $drawContract = Join-Path $fakeSpecs 'features/DrawQualityCage/06_design_contract.md'
    $origContract = [IO.File]::ReadAllText($drawContract, $u)
    [IO.File]::WriteAllText($drawContract, ($origContract + "`n``````text`nunclosed fence`n"), $u)
    $unclosedFenceOut = (& pwsh -NoProfile -File $ratchetScript -RepoRoot $fakeHost -SpecsRoot $fakeSpecs -PlanOnly -ChangedFiles 'game/src/main/java/cn/game/games/net/game/module/draw/DrawHandler.java' 2>&1) | Out-String
    Assert-Ratchet ($LASTEXITCODE -ne 0 -and $unclosedFenceOut -match 'T2_RATCHET_UNCLOSED_MARKDOWN_FENCE') "Unclosed markdown fence must throw T2_RATCHET_UNCLOSED_MARKDOWN_FENCE: $unclosedFenceOut"
    [IO.File]::WriteAllText($drawContract, $origContract, $u)

    Write-Output 'T2_CAGE_RATCHET_TESTS_PASS: checks=17'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}