#Requires -Version 7.0
<#
.SYNOPSIS
    T2/T1 日常迭代与 Bug 修复的「存量质量铁笼防退化棘轮 + 回归测试防篡改」门禁（t2-cage-ratchet）。
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [string]$SpecsRoot = '',
    [string[]]$ChangedFiles = @(),
    [switch]$AllowAuthorizedContractChange,
    [string]$ChangeReason = '',
    [switch]$SkipCompile,
    [switch]$SkipMutationGate,
    [switch]$PlanOnly,
    [string]$RunnerScript = '',
    [string]$MutationRunnerScript = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$aiRoot = Split-Path -Parent $PSScriptRoot
$effectiveHostRoot = if ([string]::IsNullOrWhiteSpace($RepoRoot)) { Split-Path -Parent $aiRoot } else { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RepoRoot)) }
$effectiveSpecsRoot = if ([string]::IsNullOrWhiteSpace($SpecsRoot)) { Join-Path $effectiveHostRoot '.ai-specs' } else { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SpecsRoot)) }
$effectiveJvmRunner = if ([string]::IsNullOrWhiteSpace($RunnerScript)) { Join-Path $effectiveHostRoot '.ai-stack/scripts/run-jvm-tests.ps1' } else { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RunnerScript)) }
$effectiveMutRunner = if ([string]::IsNullOrWhiteSpace($MutationRunnerScript)) { Join-Path $PSScriptRoot 'run-mutation-gate.ps1' } else { [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MutationRunnerScript)) }

if ($AllowAuthorizedContractChange.IsPresent) {
    $trimmedReason = if ($null -ne $ChangeReason) { $ChangeReason.Trim() } else { '' }
    if ($trimmedReason.Length -lt 10) {
        throw "T2_RATCHET_WEAK_AUTHORIZATION_REASON: 开启 -AllowAuthorizedContractChange 时必须提供不少于 10 个有效字符的 -ChangeReason 人工授权原因"
    }
}

function Normalize-RelPath([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return '' }
    return ($RawPath.Trim().Trim('"') -replace '\\', '/').TrimStart('./')
}

function Get-GitChangedEntries([string]$GitDir, [string]$Prefix = '') {
    $entries = [System.Collections.Generic.List[pscustomobject]]::new()
    if (-not (Test-Path -LiteralPath (Join-Path $GitDir '.git'))) { return $entries }
    $porcelain = @(& git -C $GitDir status --porcelain=v1 -uall 2>$null)
    if ($LASTEXITCODE -ne 0) { return $entries }
    foreach ($line in $porcelain) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.Length -lt 4) { continue }
        $xy = $line.Substring(0, 2)
        $rest = $line.Substring(3).Trim()
        if ($rest -match '^(.*?)\s+->\s+(.*)$') {
            $entries.Add([pscustomobject]@{ Status = 'R'; Path = (Normalize-RelPath ($Prefix + $Matches[1])); GitRoot = $GitDir; RepoRelPath = (Normalize-RelPath $Matches[1]) })
            $entries.Add([pscustomobject]@{ Status = 'A'; Path = (Normalize-RelPath ($Prefix + $Matches[2])); GitRoot = $GitDir; RepoRelPath = (Normalize-RelPath $Matches[2]) })
        } else {
            $entries.Add([pscustomobject]@{ Status = $xy.Trim(); Path = (Normalize-RelPath ($Prefix + $rest)); GitRoot = $GitDir; RepoRelPath = (Normalize-RelPath $rest) })
        }
    }
    return $entries
}

$changeEntries = [System.Collections.Generic.List[pscustomobject]]::new()
if ($null -ne $ChangedFiles -and $ChangedFiles.Count -gt 0) {
    foreach ($cf in $ChangedFiles) {
        foreach ($token in ($cf -split ',')) {
            $norm = Normalize-RelPath $token
            if ([string]::IsNullOrWhiteSpace($norm)) { continue }
            $status = 'M'
            if ($norm -match '^([AMD\?R]):(.*)$') { $status = $Matches[1]; $norm = Normalize-RelPath $Matches[2] }
            $isSpecs = $norm.StartsWith('.ai-specs/', [System.StringComparison]::OrdinalIgnoreCase)
            $gitRoot = if ($isSpecs) { $effectiveSpecsRoot } else { $effectiveHostRoot }
            $repoRel = if ($isSpecs) { $norm.Substring('.ai-specs/'.Length) } else { $norm }
            $changeEntries.Add([pscustomobject]@{ Status = $status; Path = $norm; GitRoot = $gitRoot; RepoRelPath = $repoRel })
        }
    }
} else {
    foreach ($e in (Get-GitChangedEntries -GitDir $effectiveHostRoot -Prefix '')) { $changeEntries.Add($e) }
    foreach ($se in (Get-GitChangedEntries -GitDir $effectiveSpecsRoot -Prefix '.ai-specs/')) { $changeEntries.Add($se) }
}

if (-not $AllowAuthorizedContractChange.IsPresent) {
    foreach ($entry in $changeEntries) {
        $p = $entry.Path
        $st = $entry.Status
        if ($p -match '(?i)(?:QualityCageTest|ExploitRegressionTest|ExploitTest)\.java$') {
            if ($st -eq '??' -or $st -eq 'A') {
                $fullNew = Join-Path $entry.GitRoot $entry.RepoRelPath
                if ((Test-Path -LiteralPath $fullNew -PathType Leaf) -and ([IO.File]::ReadAllText($fullNew, [Text.Encoding]::UTF8) -match '@(?:org\.junit\.jupiter\.api\.)?Disabled\b')) {
                    throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 新增铁笼/红队回归测试禁止包含 @Disabled 跳过注解 ($p)"
                }
                continue
            }
            if ($st -match 'D|R') {
                throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁在常规任务中删除或重命名既有铁笼/红队回归测试文件 ($p)"
            }
            if (Test-Path -LiteralPath (Join-Path $entry.GitRoot '.git')) {
                $headLines = @(& git -C $entry.GitRoot show ("HEAD:" + $entry.RepoRelPath) 2>$null)
                $lastContentLineInHead = 0
                for ($hi = $headLines.Count - 1; $hi -ge 0; $hi--) {
                    $ht = $headLines[$hi].Trim()
                    if (-not [string]::IsNullOrWhiteSpace($ht) -and $ht -ne '}') {
                        $lastContentLineInHead = $hi + 1
                        break
                    }
                }
                $diffLines = @(& git -C $entry.GitRoot diff -U0 HEAD -- $entry.RepoRelPath 2>$null)
                foreach ($dl in $diffLines) {
                    if ($dl.StartsWith('---') -or $dl.StartsWith('+++')) { continue }
                    if ($dl -match '^@@\s+-(\d+)(?:,(\d+))?\s+\+(\d+)(?:,(\d+))?\s+@@') {
                        $oldStart = [int]$Matches[1]
                        $oldCount = if ([string]::IsNullOrEmpty($Matches[2])) { 1 } else { [int]$Matches[2] }
                        if ($oldCount -eq 0 -and $lastContentLineInHead -gt 0 -and $oldStart -lt $lastContentLineInHead) {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁在既有铁笼/红队测试文件中间行插入代码（防 /*...*/ 注释包裹或提前 return 绕过既有测试，line=$oldStart < tail=$lastContentLineInHead in $p）；新增 @Test 回归方法请追加至类末尾"
                        }
                        continue
                    }
                    if ($dl.StartsWith('+')) {
                        $addedTrimmed = $dl.Substring(1).Trim()
                        if ($addedTrimmed -match '@(?:org\.junit\.jupiter\.api\.)?Disabled\b' -or $addedTrimmed -match '\bAssumptions\.assume') {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁向既有铁笼/红队回归测试注入 @Disabled 或 Assumptions 跳过逻辑 ($p)"
                        }
                    } elseif ($dl.StartsWith('-')) {
                        $removedCode = $dl.Substring(1).Trim()
                        if (-not [string]::IsNullOrWhiteSpace($removedCode) -and $removedCode -ne '}') {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 检测到既有铁笼/红队回归测试行被删改或削弱断言 ('$removedCode' in $p)；若确属合法需求变更，请显式传入 -AllowAuthorizedContractChange -ChangeReason"
                        }
                    }
                }
            } else {
                throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 非 Git 跟踪环境下检测到既有铁笼/红队测试文件变更 ($p)"
            }
        }
        if ($p -match '(?i)(?:^|/)06_design_contract\.md$' -and $st -notin @('??', 'A')) {
            throw "T2_RATCHET_LOCKED_CONTRACT_MODIFIED: 检测到已签字锁定的设计契约被修改 ($p)；常规 Bug 修复严禁篡改契约迁就代码，确属需求变更请传入 -AllowAuthorizedContractChange -ChangeReason"
        }
    }
}

$moduleToCageSuites = @{}
function Add-ModuleSuiteMapping([string]$ModuleKey, [string]$SuiteFqcn) {
    $k = $ModuleKey.ToLowerInvariant()
    if (-not $moduleToCageSuites.ContainsKey($k)) {
        $moduleToCageSuites[$k] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    }
    [void]$moduleToCageSuites[$k].Add($SuiteFqcn)
}

$gameTestJavaRoot = Join-Path $effectiveHostRoot 'game/src/test/java'
if (Test-Path -LiteralPath $gameTestJavaRoot -PathType Container) {
    $normTestRoot = [IO.Path]::GetFullPath($gameTestJavaRoot).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($f in (Get-ChildItem -LiteralPath $gameTestJavaRoot -Recurse -File -Filter '*QualityCageTest.java' -ErrorAction SilentlyContinue)) {
        $full = [IO.Path]::GetFullPath($f.FullName)
        if (-not $full.StartsWith($normTestRoot, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $relJava = $full.Substring($normTestRoot.Length) -replace '\\', '/'
        $fqcn = ($relJava -replace '\.java$', '') -replace '/', '.'
        if ($relJava -match '^cn/game/games/net/game/module/([^/]+)/') {
            Add-ModuleSuiteMapping -ModuleKey $Matches[1] -SuiteFqcn $fqcn
        }
    }
}
if ($moduleToCageSuites.ContainsKey('item')) {
    foreach ($s in $moduleToCageSuites['item']) { Add-ModuleSuiteMapping -ModuleKey 'currency' -SuiteFqcn $s }
}
if ($moduleToCageSuites.ContainsKey('shop')) {
    Add-ModuleSuiteMapping -ModuleKey 'shop' -SuiteFqcn 'cn.game.games.core.guard.view.ClientViewOraclePlatformTest'
}

$classToMutationFeatures = @{}
$featuresDir = Join-Path $effectiveSpecsRoot 'features'
if (Test-Path -LiteralPath $featuresDir -PathType Container) {
    foreach ($cf in (Get-ChildItem -LiteralPath $featuresDir -Recurse -File -Filter '06_design_contract.md' -ErrorAction SilentlyContinue)) {
        $featureName = Split-Path -Leaf (Split-Path -Parent $cf.FullName)
        $rawContract = [IO.File]::ReadAllText($cf.FullName, [Text.Encoding]::UTF8)
        $m = [regex]::Match($rawContract, '<!--\s*mutation-target:\s*(\{[^\r\n]*?\})\s*-->')
        if ($m.Success) {
            try {
                $parsedMut = ConvertFrom-Json -InputObject $m.Groups[1].Value -ErrorAction Stop
                if ($null -ne $parsedMut.targetClasses) {
                    foreach ($tc in $parsedMut.targetClasses) {
                        $tcStr = ([string]$tc).Trim()
                        if ([string]::IsNullOrWhiteSpace($tcStr) -or $tcStr -match 'TODO_CONTRACT_') { continue }
                        if (-not $classToMutationFeatures.ContainsKey($tcStr)) {
                            $classToMutationFeatures[$tcStr] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
                        }
                        [void]$classToMutationFeatures[$tcStr].Add($featureName)
                    }
                }
            } catch {
                Write-Warning "解析契约 mutation-target 失败（交由 check-design-contract 校验）: $($cf.FullName) -> $($_.Exception.Message)"
            }
        }
    }
}

$selectedCageSuites = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$selectedMutationFeatures = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

foreach ($entry in $changeEntries) {
    $p = $entry.Path
    if ($entry.Status -eq 'D') { continue }
    if ($p -match '^game/src/main/java/cn/game/games/net/game/module/([^/]+)/') {
        $modKey = $Matches[1].ToLowerInvariant()
        if ($moduleToCageSuites.ContainsKey($modKey)) {
            foreach ($s in $moduleToCageSuites[$modKey]) { [void]$selectedCageSuites.Add($s) }
        }
    } elseif ($p -match '^game/src/main/java/cn/game/games/net/cross/([^/]+)/') {
        $crossKey = $Matches[1].ToLowerInvariant()
        if ($moduleToCageSuites.ContainsKey($crossKey)) {
            foreach ($s in $moduleToCageSuites[$crossKey]) { [void]$selectedCageSuites.Add($s) }
        }
    }
    if ($p -match '^game/src/test/java/(cn/game/.*QualityCageTest)\.java$') {
        [void]$selectedCageSuites.Add(($Matches[1] -replace '/', '.'))
    }
    if ($p -match '^(?:game|core|util|login)/src/main/java/(cn/game/.+)\.java$') {
        $prodFqcn = $Matches[1] -replace '/', '.'
        if ($classToMutationFeatures.ContainsKey($prodFqcn)) {
            foreach ($feat in $classToMutationFeatures[$prodFqcn]) { [void]$selectedMutationFeatures.Add($feat) }
        }
    }
}

$orderedSuites = @($selectedCageSuites | Sort-Object)
$orderedMutFeatures = if ($SkipMutationGate.IsPresent) { @() } else { @($selectedMutationFeatures | Sort-Object) }

$plan = [ordered]@{
    changedFileCount        = $changeEntries.Count
    testImmutabilityChecked = (-not $AllowAuthorizedContractChange.IsPresent)
    touchedCageSuites       = $orderedSuites
    touchedMutationFeatures = $orderedMutFeatures
}

if ($PlanOnly.IsPresent) {
    Write-Output ($plan | ConvertTo-Json -Depth 5 -Compress)
    Write-Output ("T2_CAGE_RATCHET_PLAN_READY: touchedSuites={0} mutationFeatures={1}" -f $orderedSuites.Count, $orderedMutFeatures.Count)
    exit 0
}

if ($orderedSuites.Count -eq 0 -and $orderedMutFeatures.Count -eq 0) {
    Write-Output 'T2_CAGE_RATCHET_PASS: touchedSuites=0 mutationFeatures=0 (未触及已入笼业务模块，写锁校验通过)'
    exit 0
}

Push-Location $effectiveHostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[t2-cage-ratchet] 检测到已入笼模块变更，执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    if ($orderedSuites.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $effectiveJvmRunner -PathType Leaf)) {
            throw "T2_RATCHET_RUNNER_MISSING: Missing JVM test runner script: $effectiveJvmRunner"
        }
        $suiteSelector = ($orderedSuites -join ',')
        Write-Host "[t2-cage-ratchet] 自动回归受影响模块质量铁笼套件: $suiteSelector"
        & pwsh -NoProfile -File $effectiveJvmRunner -Project 'game' -Test $suiteSelector
        if ($LASTEXITCODE -ne 0) {
            throw "T2_RATCHET_CAGE_REGRESSION_FAILED: 存量质量铁笼套件回归失败 ($suiteSelector), exitCode=$LASTEXITCODE"
        }
    }
    foreach ($feat in $orderedMutFeatures) {
        if (-not (Test-Path -LiteralPath $effectiveMutRunner -PathType Leaf)) {
            throw "T2_RATCHET_MUTATION_RUNNER_MISSING: Missing mutation-gate runner script: $effectiveMutRunner"
        }
        Write-Host "[t2-cage-ratchet] 自动回归受影响功能内存热变异门禁: feature=$feat"
        & pwsh -NoProfile -File $effectiveMutRunner -Feature $feat -SkipCompile
        if ($LASTEXITCODE -ne 0) {
            throw "T2_RATCHET_MUTATION_REGRESSION_FAILED: 功能 '$feat' 热变异门禁回归失败, exitCode=$LASTEXITCODE"
        }
    }
    Write-Output ("T2_CAGE_RATCHET_PASS: touchedSuites={0} mutationFeatures={1}" -f $orderedSuites.Count, $orderedMutFeatures.Count)
    exit 0
} finally {
    Pop-Location
}