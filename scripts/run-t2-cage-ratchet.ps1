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
    [string]$BaseRef = '',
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
    return (($RawPath.Trim().Trim('"') -replace '\\', '/') -replace '^(?:\./)+', '').TrimStart('/')
}

$effectiveBaseRef = if ([string]::IsNullOrWhiteSpace($BaseRef)) { 'HEAD' } else { $BaseRef.Trim() }

function Test-GitPathExistsAtRef([string]$GitDir, [string]$Ref, [string]$RepoRelPath) {
    if (-not (Test-Path -LiteralPath (Join-Path $GitDir '.git'))) { return $false }
    & git -C $GitDir cat-file -e ("${Ref}:${RepoRelPath}") 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Get-GitChangedEntries([string]$GitDir, [string]$Prefix = '', [string]$Ref = 'HEAD') {
    $entries = [System.Collections.Generic.List[pscustomobject]]::new()
    if (-not (Test-Path -LiteralPath (Join-Path $GitDir '.git'))) { return $entries }
    $seenRels = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if ($Ref -ne 'HEAD') {
        $diffNameStatus = @(& git -C $GitDir -c core.quotepath=false diff --name-status $Ref -- 2>&1)
        if ($LASTEXITCODE -ne 0) {
            throw "T2_RATCHET_GIT_COMMAND_FAILED: git diff --name-status $Ref failed in '$GitDir' (exit=$LASTEXITCODE): $($diffNameStatus -join ' ')"
        }
        foreach ($rawDline in $diffNameStatus) {
            if ($rawDline -is [System.Management.Automation.ErrorRecord]) { continue }
            $dline = [string]$rawDline
            if ([string]::IsNullOrWhiteSpace($dline)) { continue }
            $parts = $dline -split "`t"
            if ($parts.Count -lt 2) { continue }
            $stRaw = $parts[0].Trim()
            if ($stRaw.StartsWith('R') -and $parts.Count -ge 3) {
                $oldRel = Normalize-RelPath $parts[1]
                $newRel = Normalize-RelPath $parts[2]
                if ($seenRels.Add($oldRel)) {
                    $entries.Add([pscustomobject]@{ Status = 'R'; Path = (Normalize-RelPath ($Prefix + $oldRel)); GitRoot = $GitDir; RepoRelPath = $oldRel })
                }
                if ($seenRels.Add($newRel)) {
                    $entries.Add([pscustomobject]@{ Status = 'A'; Path = (Normalize-RelPath ($Prefix + $newRel)); GitRoot = $GitDir; RepoRelPath = $newRel })
                }
            } else {
                $rel = Normalize-RelPath $parts[1]
                $st = $stRaw.Substring(0, 1)
                if ($seenRels.Add($rel)) {
                    $entries.Add([pscustomobject]@{ Status = $st; Path = (Normalize-RelPath ($Prefix + $rel)); GitRoot = $GitDir; RepoRelPath = $rel })
                }
            }
        }
    }

    $porcelain = @(& git -C $GitDir -c core.quotepath=false status --porcelain=v1 -uall 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "T2_RATCHET_GIT_COMMAND_FAILED: git status --porcelain=v1 failed in '$GitDir' (exit=$LASTEXITCODE): $($porcelain -join ' ')"
    }
    foreach ($rawLine in $porcelain) {
        if ($rawLine -is [System.Management.Automation.ErrorRecord]) { continue }
        $line = [string]$rawLine
        if ([string]::IsNullOrWhiteSpace($line) -or $line.Length -lt 4) { continue }
        $xy = $line.Substring(0, 2)
        if ($Ref -ne 'HEAD' -and $xy -ne '??') { continue }
        $rest = $line.Substring(3).Trim()
        if ($rest -match '^(.*?)\s+->\s+(.*)$') {
            $oldRel = Normalize-RelPath $Matches[1]
            $newRel = Normalize-RelPath $Matches[2]
            if ($seenRels.Add($oldRel)) {
                $entries.Add([pscustomobject]@{ Status = 'R'; Path = (Normalize-RelPath ($Prefix + $oldRel)); GitRoot = $GitDir; RepoRelPath = $oldRel })
            }
            if ($seenRels.Add($newRel)) {
                $entries.Add([pscustomobject]@{ Status = 'A'; Path = (Normalize-RelPath ($Prefix + $newRel)); GitRoot = $GitDir; RepoRelPath = $newRel })
            }
        } else {
            $rel = Normalize-RelPath $rest
            $st = $xy.Trim()
            if ($seenRels.Add($rel)) {
                $entries.Add([pscustomobject]@{ Status = $st; Path = (Normalize-RelPath ($Prefix + $rel)); GitRoot = $GitDir; RepoRelPath = $rel })
            }
        }
    }
    return $entries
}

$specsRef = if ($effectiveBaseRef -ne 'HEAD' -and (Test-Path -LiteralPath (Join-Path $effectiveSpecsRoot '.git'))) {
    & git -C $effectiveSpecsRoot rev-parse --verify --quiet $effectiveBaseRef 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $effectiveBaseRef } else { 'HEAD' }
} else { 'HEAD' }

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
    foreach ($e in (Get-GitChangedEntries -GitDir $effectiveHostRoot -Prefix '' -Ref $effectiveBaseRef)) { $changeEntries.Add($e) }
    foreach ($se in (Get-GitChangedEntries -GitDir $effectiveSpecsRoot -Prefix '.ai-specs/' -Ref $specsRef)) { $changeEntries.Add($se) }
}

$protectedTestPattern = '(?i)(?:QualityCageTest|ExploitRegressionTest|ExploitTest|AcceptanceSuite|StatefulPbtTest|StatefulPropertyPlatformTest|ModuleAcceptancePlatformTest|ArchitectureGuardSuiteTest|RuntimeArchitectureGuardTest|ClientViewOraclePlatformTest|Wave5RuntimeSelfHealingTest|ZeroBugKitHostBridgeTest|ZeroBug[A-Za-z0-9_]*RegressionTest|MutationGatePlatformTest|ExploitRedTeamPlatformTest|DeterministicSimulationPlatformTest|SwarmAndExhaustiveFaultTest|ActorEvictionAndSnapshotCompatTest)\.java$'
$skipOrAbortPattern = '@\s*(?:org\.junit\.jupiter\.api\.)?Disabled\b|@\s*(?:org\.junit\.jupiter\.api\.condition\.)?(?:Disabled|Enabled)(?:If|On|For)[A-Za-z]*\b|\bAssumptions\s*\.\s*(?:assume|abort)\b|\b(?:TestAbortedException|AssumptionViolatedException)\b'
$lifecycleHookPattern = '@\s*(?:org\.junit\.jupiter\.api\.)?(?:BeforeEach|BeforeAll|AfterEach|AfterAll)\b|@\s*(?:org\.junit\.jupiter\.api\.extension\.)?RegisterExtension\b'
$initBlockPattern = '(?m)^\s*(?:static\s*)?\{'

function Strip-JavaComments([string]$Code) {
    if ([string]::IsNullOrEmpty($Code)) { return $Code }
    $sb = [System.Text.StringBuilder]::new($Code.Length)
    $len = $Code.Length
    $i = 0
    $inLineComment = $false
    $inBlockComment = $false
    $inString = $false
    $inTextBlock = $false
    $inChar = $false
    while ($i -lt $len) {
        $ch = $Code[$i]
        $next = if (($i + 1) -lt $len) { $Code[$i + 1] } else { [char]0 }
        if ($inLineComment) {
            if ($ch -eq "`r" -or $ch -eq "`n") {
                $inLineComment = $false
                [void]$sb.Append($ch)
            }
            $i++
            continue
        }
        if ($inBlockComment) {
            if ($ch -eq '*' -and $next -eq '/') {
                $inBlockComment = $false
                [void]$sb.Append(' ')
                $i += 2
            } else {
                if ($ch -eq "`r" -or $ch -eq "`n") { [void]$sb.Append($ch) }
                $i++
            }
            continue
        }
        if ($inTextBlock) {
            if ($ch -eq '\' -and ($i + 1) -lt $len) {
                [void]$sb.Append($ch); [void]$sb.Append($next); $i += 2; continue
            }
            if ($ch -eq '"' -and ($i + 2) -lt $len -and $Code[$i + 1] -eq '"' -and $Code[$i + 2] -eq '"') {
                $inTextBlock = $false
                [void]$sb.Append('"""')
                $i += 3
                continue
            }
            [void]$sb.Append($ch); $i++; continue
        }
        if ($inString) {
            if ($ch -eq '\' -and ($i + 1) -lt $len) {
                [void]$sb.Append($ch); [void]$sb.Append($next); $i += 2; continue
            }
            if ($ch -eq '"') { $inString = $false }
            [void]$sb.Append($ch); $i++; continue
        }
        if ($inChar) {
            if ($ch -eq '\' -and ($i + 1) -lt $len) {
                [void]$sb.Append($ch); [void]$sb.Append($next); $i += 2; continue
            }
            if ($ch -eq "'") { $inChar = $false }
            [void]$sb.Append($ch); $i++; continue
        }
        if ($ch -eq '/' -and $next -eq '/') {
            $inLineComment = $true
            [void]$sb.Append(' ')
            $i += 2
            continue
        }
        if ($ch -eq '/' -and $next -eq '*') {
            $inBlockComment = $true
            [void]$sb.Append(' ')
            $i += 2
            continue
        }
        if ($ch -eq '"' -and ($i + 2) -lt $len -and $Code[$i + 1] -eq '"' -and $Code[$i + 2] -eq '"') {
            $inTextBlock = $true
            [void]$sb.Append('"""')
            $i += 3
            continue
        }
        if ($ch -eq '"') {
            $inString = $true
            [void]$sb.Append($ch); $i++; continue
        }
        if ($ch -eq "'") {
            $inChar = $true
            [void]$sb.Append($ch); $i++; continue
        }
        [void]$sb.Append($ch)
        $i++
    }
    return $sb.ToString()
}

function Assert-AddedHunkClean([System.Collections.Generic.List[string]]$AddedLines, [string]$RelPath) {
    if ($AddedLines.Count -eq 0) { return }
    $rawBlock = $AddedLines -join "`n"
    $compact = Strip-JavaComments -Code $rawBlock
    if ($compact -match $initBlockPattern) {
        throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁向既有铁笼/平台守卫回归测试追加 static/实例初始化块以防劫持既有断言 ($RelPath)"
    }
    if ($compact -match $skipOrAbortPattern) {
        throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁向既有铁笼/平台守卫回归测试注入 @Disabled、Assumptions 或 TestAbortedException 跳过逻辑 ($RelPath)"
    }
    if ($compact -match $lifecycleHookPattern) {
        throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁向既有铁笼/平台守卫回归测试追加 @BeforeEach/@BeforeAll/@AfterEach/@AfterAll/@RegisterExtension 生命周期钩子以防全局劫持既有断言 ($RelPath)"
    }
}

if (-not $AllowAuthorizedContractChange.IsPresent) {
    foreach ($entry in $changeEntries) {
        $p = $entry.Path
        $st = $entry.Status
        if ($p -match $protectedTestPattern) {
            $entryRef = if ($entry.GitRoot -eq $effectiveHostRoot) { $effectiveBaseRef } else { $specsRef }
            $existedInBase = Test-GitPathExistsAtRef -GitDir $entry.GitRoot -Ref $entryRef -RepoRelPath $entry.RepoRelPath
            if ((-not $existedInBase) -and ($st -in @('??', 'A', 'AM'))) {
                $fullNew = Join-Path $entry.GitRoot $entry.RepoRelPath
                if ((Test-Path -LiteralPath $fullNew -PathType Leaf) -and ((Strip-JavaComments -Code ([IO.File]::ReadAllText($fullNew, [Text.Encoding]::UTF8))) -match $skipOrAbortPattern)) {
                    throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 新增铁笼/平台守卫/红队回归测试禁止包含 @Disabled、Assumptions 或 TestAbortedException 跳过逻辑 ($p)"
                }
                continue
            }
            if ($st -match 'D|R') {
                throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁在常规任务中删除或重命名既有铁笼/平台守卫/红队回归测试文件 ($p)"
            }
            if (Test-Path -LiteralPath (Join-Path $entry.GitRoot '.git')) {
                $headLines = @(& git -C $entry.GitRoot show ("${entryRef}:" + $entry.RepoRelPath) 2>&1)
                if ($LASTEXITCODE -ne 0) {
                    throw "T2_RATCHET_GIT_COMMAND_FAILED: git show ${entryRef}:$($entry.RepoRelPath) failed (exit=$LASTEXITCODE): $($headLines -join ' ')"
                }
                $headLines = @($headLines | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
                $lastContentLineInHead = 0
                for ($hi = $headLines.Count - 1; $hi -ge 0; $hi--) {
                    $ht = $headLines[$hi].Trim()
                    if (-not [string]::IsNullOrWhiteSpace($ht) -and $ht -ne '}') {
                        $lastContentLineInHead = $hi + 1
                        break
                    }
                }
                $diffLines = @(& git -C $entry.GitRoot -c core.quotepath=false diff -U0 $entryRef -- $entry.RepoRelPath 2>&1)
                if ($LASTEXITCODE -ne 0) {
                    throw "T2_RATCHET_GIT_COMMAND_FAILED: git diff -U0 $entryRef -- $($entry.RepoRelPath) failed (exit=$LASTEXITCODE): $($diffLines -join ' ')"
                }
                $currentHunkOldStart = 0
                $currentHunkOldCount = 0
                $inMidFileHunk = $false
                $hunkAdded = [System.Collections.Generic.List[string]]::new()
                foreach ($rawDl in $diffLines) {
                    if ($rawDl -is [System.Management.Automation.ErrorRecord]) { continue }
                    $dl = [string]$rawDl
                    if ($dl.StartsWith('---') -or $dl.StartsWith('+++')) { continue }
                    if ($dl -match '^@@\s+-(\d+)(?:,(\d+))?\s+\+(\d+)(?:,(\d+))?\s+@@') {
                        Assert-AddedHunkClean -AddedLines $hunkAdded -RelPath $p
                        $hunkAdded.Clear()
                        $currentHunkOldStart = [int]$Matches[1]
                        $currentHunkOldCount = if ([string]::IsNullOrEmpty($Matches[2])) { 1 } else { [int]$Matches[2] }
                        $inMidFileHunk = ($lastContentLineInHead -gt 0 -and $currentHunkOldStart -lt $lastContentLineInHead)
                        if ($currentHunkOldCount -eq 0 -and $inMidFileHunk) {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁在既有铁笼/平台守卫测试文件中间行插入代码（防 /*...*/ 注释包裹或提前 return 绕过既有测试，line=$currentHunkOldStart < tail=$lastContentLineInHead in $p）；新增 @Test 回归方法请追加至类末尾"
                        }
                        continue
                    }
                    if ($dl.StartsWith('+')) {
                        $addedLine = $dl.Substring(1)
                        $addedTrimmed = $addedLine.Trim()
                        $hunkAdded.Add($addedLine)
                        if ($inMidFileHunk -and -not [string]::IsNullOrWhiteSpace($addedTrimmed) -and $addedTrimmed -ne '}') {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 严禁通过替换中间空行或右花括号向既有铁笼/平台守卫测试中间行注入代码 ('$addedTrimmed', line=$currentHunkOldStart < tail=$lastContentLineInHead in $p)；新增 @Test 请追加至类末尾"
                        }
                    } elseif ($dl.StartsWith('-')) {
                        $removedCode = $dl.Substring(1).Trim()
                        $isTailClosingBrace = (-not $inMidFileHunk) -and ($removedCode -eq '}')
                        if (-not [string]::IsNullOrWhiteSpace($removedCode) -and -not $isTailClosingBrace) {
                            throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 检测到既有铁笼/平台守卫回归测试行被删改或削弱断言 ('$removedCode' in $p)；若确属合法需求变更，请显式传入 -AllowAuthorizedContractChange -ChangeReason"
                        }
                    }
                }
                Assert-AddedHunkClean -AddedLines $hunkAdded -RelPath $p
            } else {
                throw "T2_RATCHET_EXISTING_CAGE_TEST_TAMPERED: 非 Git 跟踪环境下检测到既有铁笼/平台守卫测试文件变更 ($p)"
            }
        }
        if ($p -match '(?i)(?:^|/)06_design_contract\.md$') {
            $contractRef = if ($entry.GitRoot -eq $effectiveHostRoot) { $effectiveBaseRef } else { $specsRef }
            $contractTrackedInBase = Test-GitPathExistsAtRef -GitDir $entry.GitRoot -Ref $contractRef -RepoRelPath $entry.RepoRelPath
            if ($contractTrackedInBase -or ($st -notin @('??', 'A', 'AM'))) {
                throw "T2_RATCHET_LOCKED_CONTRACT_MODIFIED: 检测到已签字锁定的设计契约被修改 ($p)；常规 Bug 修复严禁篡改契约迁就代码，确属需求变更请传入 -AllowAuthorizedContractChange -ChangeReason"
            }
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
        if ($relJava -match '^cn/game/games/net/(?:game/module|cross)/([^/]+)/') {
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

function Strip-RatchetMarkdownCode([string]$Text) {
    $lines = $Text -split "`r?`n"
    $clean = [System.Collections.Generic.List[string]]::new()
    $inFence = $false; $fenceChar = ''; $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})(.*)$') {
                $marker = $Matches[1]; $info = $Matches[2]
                if ($marker[0] -eq '`' -and $info.Contains('`')) { $clean.Add($line); continue }
                $inFence = $true; $fenceChar = [string]$marker[0]; $fenceLen = $marker.Length; continue
            }
            $clean.Add($line)
        } else {
            if ($line -match ('^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$')) {
                $inFence = $false; $fenceChar = ''; $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw 'T2_RATCHET_UNCLOSED_MARKDOWN_FENCE: 检测到未闭合的 Markdown 代码围栏，拒绝静默吞没后续契约元数据'
    }
    return [regex]::Replace(($clean -join "`n"), '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

$classToMutationFeatures = @{}
$featuresDir = Join-Path $effectiveSpecsRoot 'features'
if (Test-Path -LiteralPath $featuresDir -PathType Container) {
    foreach ($cf in (Get-ChildItem -LiteralPath $featuresDir -Recurse -File -Filter '06_design_contract.md' -ErrorAction SilentlyContinue)) {
        $featureName = Split-Path -Leaf (Split-Path -Parent $cf.FullName)
        $rawContract = Strip-RatchetMarkdownCode -Text ([IO.File]::ReadAllText($cf.FullName, [Text.Encoding]::UTF8))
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
    if ($entry.Status -ne 'D' -and $p -match '^game/src/test/java/(cn/game/.*QualityCageTest)\.java$') {
        [void]$selectedCageSuites.Add(($Matches[1] -replace '/', '.'))
    }
    if ($p -match '^(?:game|core|util|login|protocol|hotupdate-agent)/src/main/java/(cn/game/.+)\.java$') {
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