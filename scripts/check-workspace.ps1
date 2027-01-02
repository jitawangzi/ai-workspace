#requires -Version 7.0
<#
.SYNOPSIS
    只读检查工作区脚本/配置或迁移契约（先委托 L1 check-workspace-base.ps1 执行通用基线，再叠加本服私有契约检查），不替代 Java 编译与业务测试。
.PARAMETER Mode
    Syntax 校验 PowerShell 语法、JSON 及验证命令/策略 Schema；Contract 校验三层平铺目录、链接、宿主知识适配、acceptance-target 块及安装一致性。
#>
[CmdletBinding()]
param([ValidateSet('Syntax', 'Contract')][string]$Mode = 'Contract')
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
. (Join-Path $hostRoot '.ai-sop/scripts/path-identity.ps1')
$aiRoot = Resolve-PhysicalPathIdentity $aiRoot
$hostRoot = Resolve-PhysicalPathIdentity $hostRoot
$specsRoot = Join-Path $hostRoot '.ai-specs'
$stackRoot = Join-Path $hostRoot '.ai-stack'
$checked = 0

function Assert-Contract([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checked++
}

# 先委托第 1 层通用基线校验（AST / JSON Schema / Markdown 链接与锚点 / context-meta / Installer Verify）
$baseCheckScript = Join-Path $hostRoot '.ai-sop/scripts/check-workspace-base.ps1'
Assert-Contract (Test-Path -LiteralPath $baseCheckScript -PathType Leaf) "Missing L1 check-workspace-base.ps1: $baseCheckScript"
$baseCheckArgs = @('-NoProfile', '-File', $baseCheckScript, '-WorkspaceRoot', $hostRoot, '-Mode', $Mode)
if ((Get-Command $baseCheckScript -ErrorAction SilentlyContinue).Parameters.ContainsKey('AllowedExternalSiblings')) {
    $baseCheckArgs += @('-AllowedExternalSiblings', 'dic_generate,configs')
}
& pwsh @baseCheckArgs
Assert-Contract ($LASTEXITCODE -eq 0) "L1 check-workspace-base.ps1 ($Mode) failed with exit code $LASTEXITCODE"

if ($Mode -eq 'Syntax') {
    # 补充检查根 run_client.ps1 与 .ai-specs/scripts 下的 PowerShell 语法（避免检查过程启动服务或改业务数据）。
    $extraScripts = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    $runClient = Join-Path $hostRoot 'run_client.ps1'
    if (Test-Path -LiteralPath $runClient -PathType Leaf) {
        $extraScripts.Add((Get-Item -LiteralPath $runClient))
    }
    $specsScriptsDir = Join-Path $specsRoot 'scripts'
    if (Test-Path -LiteralPath $specsScriptsDir -PathType Container) {
        foreach ($sf in (Get-ChildItem -LiteralPath $specsScriptsDir -Filter '*.ps1' -File -ErrorAction SilentlyContinue)) {
            $extraScripts.Add($sf)
        }
    }
    foreach ($file in $extraScripts) {
        $parseTokens = $null
        $parseErrors = $null
        [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$parseTokens, [ref]$parseErrors) | Out-Null
        Assert-Contract ($parseErrors.Count -eq 0) "PowerShell parse failed: $($file.FullName): $parseErrors"
    }
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Filter '*.json' -File -Recurse) {
        $body = [IO.File]::ReadAllText($file.FullName)
        Assert-Contract (Test-Json -Json $body) "Invalid JSON: $($file.FullName)"
    }
    $schemaChecks = @(
        @{ File = (Join-Path $aiRoot 'context/verification-commands.json'); Schema = (Join-Path $hostRoot '.ai-sop/schemas/verification-commands.schema.json'); Label = 'Verification profiles' },
        @{ File = (Join-Path $aiRoot 'context/verification-inputs.json');   Schema = (Join-Path $hostRoot '.ai-sop/schemas/verification-inputs.schema.json');   Label = 'Verification input policy' },
        @{ File = (Join-Path $aiRoot 'context/project-policy.json');        Schema = (Join-Path $hostRoot '.ai-sop/schemas/project-policy.schema.json');        Label = 'Host project policy' }
    )
    foreach ($sc in $schemaChecks) {
        Assert-Contract (Test-Path -LiteralPath $sc.File -PathType Leaf) "Missing required config: $($sc.File)"
        Assert-Contract (Test-Json -Json ([IO.File]::ReadAllText($sc.File)) -SchemaFile $sc.Schema) "$($sc.Label) violates engine Schema"
    }
} else {
    # 1. 三层平铺目录与核心资产存在性
    foreach ($relative in @('context', 'skills', 'scripts', 'templates', 'workflows')) {
        Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot $relative) -PathType Container) "Missing .ai-workspace directory: $relative"
    }
    Assert-Contract (Test-Path -LiteralPath $specsRoot -PathType Container) 'Missing flat root .ai-specs directory'
    Assert-Contract (Test-Path -LiteralPath $stackRoot -PathType Container) 'Missing flat root .ai-stack directory'
    Assert-Contract (Test-Path -LiteralPath (Join-Path $hostRoot 'protocol') -PathType Container) 'Missing independent protocol/ repository directory (clone protocol.git into host root per .ai-workspace/README.md before running Check)'
    Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot 'templates/gm-panel-starter.html.txt') -PathType Leaf) 'Missing GM panel starter template: templates/gm-panel-starter.html.txt'
    Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot 'templates/design-contract-starter.md') -PathType Leaf) 'Missing executable design contract starter template: templates/design-contract-starter.md'
    Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot 'templates/audit-evidence-card.template.json') -PathType Leaf) 'Missing audit evidence card template: templates/audit-evidence-card.template.json'
    foreach ($relative in @('project-summary.md', 'project-goals.md', 'design-principles.md', 'coding-style.md', 'business-logic-pattern.md', 'project-tooling.md', 'defect-checkpoints.md', 'logic-audit-game-server.md', 'ai-coding.md', 'client-test.md', 'config-rules.md', 'proto-rules.md', 'business-patterns/condition-system.md', 'project-policy.json')) {
        Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot "context/$relative") -PathType Leaf) "Host context asset missing: $relative"
    }

    # 2. 宿主根 README / doc / .ai-workspace / .ai-specs 链接与锚点检查（支持可选平级外部目录 dic_generate / configs）
    function Strip-MarkdownFenceLines([System.Collections.Generic.IEnumerable[string]]$Lines) {
        $clean = [System.Collections.Generic.List[string]]::new()
        $inFence = $false
        $fenceChar = ''
        $fenceLen = 0
        foreach ($line in $Lines) {
            if (-not $inFence) {
                if ($line -match '^\s{0,3}(`{3,}|~{3,})') {
                    $marker = $Matches[1]
                    $fc = $marker.Substring(0, 1)
                    $rest = $line.Substring($line.IndexOf($marker) + $marker.Length)
                    if ($fc -eq '`' -and $rest -match '`') {
                        $clean.Add($line)
                        continue
                    }
                    $inFence = $true
                    $fenceChar = $fc
                    $fenceLen = $marker.Length
                    continue
                }
                $clean.Add($line)
            } else {
                if ($line -match ('^\s{0,3}(' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',})\s*$')) {
                    $inFence = $false
                    $fenceChar = ''
                    $fenceLen = 0
                }
            }
        }
        return $clean
    }

    function Get-MarkdownAnchors([string]$FilePath, [hashtable]$Cache) {
        if ($Cache.ContainsKey($FilePath)) { return $Cache[$FilePath] }
        $anchors = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $counts = @{}
        foreach ($line in (Strip-MarkdownFenceLines ([IO.File]::ReadLines($FilePath)))) {
            if ($line -match '^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$') {
                $heading = $Matches[1]
                $heading = [regex]::Replace($heading, '\[([^\]]+)\]\([^)]+\)', '$1')
                $heading = $heading -replace '[`*~]', ''
                $slug = $heading.Trim().ToLowerInvariant()
                $slug = [regex]::Replace($slug, '[^\p{L}\p{N}\s\-_]', '')
                $slug = $slug -replace ' ', '-'
                if ([string]::IsNullOrEmpty($slug)) { continue }
                if ($counts.ContainsKey($slug)) {
                    $counts[$slug]++
                    [void]$anchors.Add("$slug-$($counts[$slug])")
                } else {
                    $counts[$slug] = 0
                    [void]$anchors.Add($slug)
                }
            }
        }
        $Cache[$FilePath] = $anchors
        return $anchors
    }

    $anchorCache = @{}
    $hostParent = Split-Path -Parent $hostRoot
    $optionalSiblingRoots = @(
        [IO.Path]::GetFullPath((Join-Path $hostParent 'dic_generate'))
        [IO.Path]::GetFullPath((Join-Path $hostParent 'configs'))
    )
    $documents = @(
        Get-Item -LiteralPath (Join-Path $hostRoot 'README.md')
        Get-ChildItem -LiteralPath (Join-Path $hostRoot 'doc') -File -Filter '*.md'
        Get-Item -LiteralPath (Join-Path $aiRoot 'README.md')
        Get-Item -LiteralPath (Join-Path $specsRoot 'README.md')
        foreach ($directory in @('context', 'workflows', 'skills')) {
            $dirPath = Join-Path $aiRoot $directory
            if (Test-Path -LiteralPath $dirPath -PathType Container) {
                Get-ChildItem -LiteralPath $dirPath -Recurse -File -Filter '*.md'
            }
        }
    )
    foreach ($document in $documents) {
        $cleanLines = [System.Collections.Generic.List[string]]::new()
        foreach ($line in (Strip-MarkdownFenceLines ([IO.File]::ReadLines($document.FullName)))) {
            $cleanLines.Add([regex]::Replace($line, '`+[^`]*`+', ''))
        }
        $body = $cleanLines -join "`n"
        foreach ($match in [regex]::Matches($body, '(?<!!)\[[^\]\r\n]+\]\(([^)\r\n]+)\)')) {
            $link = $match.Groups[1].Value.Trim('<', '>')
            if ($link -match '^[A-Za-z][A-Za-z0-9+.-]*:') { continue }
            $parts = $link -split '#', 2
            $pathPart = [Uri]::UnescapeDataString($parts[0])
            $anchorPart = if ($parts.Count -gt 1) { [Uri]::UnescapeDataString($parts[1]) } else { '' }

            if ([string]::IsNullOrEmpty($pathPart)) {
                $targetPath = $document.FullName
            } else {
                $candidatePath = [IO.Path]::GetFullPath((Join-Path $document.DirectoryName $pathPart))
                if (-not (Test-Path -LiteralPath $candidatePath)) {
                    $isOptionalSibling = $false
                    foreach ($sibRoot in $optionalSiblingRoots) {
                        $sibPrefix = $sibRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                        if ($candidatePath.Equals($sibRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
                            $candidatePath.StartsWith($sibPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                            $isOptionalSibling = $true
                            break
                        }
                    }
                    if ($isOptionalSibling) {
                        Write-Output "INFO: skipped absent external sibling link in $($document.Name): $link"
                        continue
                    }
                    $isUngeneratedCodegen = $false
                    foreach ($genRel in @('protocol/src/main/java/cn/game/protocol/generated', 'protocol/src/main/java/cn/game/protocol/protobuf')) {
                        $genRoot = [IO.Path]::GetFullPath((Join-Path $hostRoot $genRel))
                        $genPrefix = $genRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                        if ((-not (Test-Path -LiteralPath $genRoot)) -and $candidatePath.StartsWith($genPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                            $isUngeneratedCodegen = $true
                            break
                        }
                    }
                    if ($isUngeneratedCodegen) {
                        Write-Output "INFO: skipped ungenerated protocol codegen link in $($document.Name): $link"
                        continue
                    }
                }
                Assert-Contract (Test-Path -LiteralPath $candidatePath) "Broken link in $($document.FullName): $link"
                $targetPath = (Get-Item -LiteralPath $candidatePath).FullName
            }

            if (-not [string]::IsNullOrEmpty($anchorPart) -and (Test-Path -LiteralPath $targetPath -PathType Leaf) -and $targetPath.EndsWith('.md', [System.StringComparison]::OrdinalIgnoreCase)) {
                $anchors = Get-MarkdownAnchors -FilePath $targetPath -Cache $anchorCache
                Assert-Contract ($anchors.Contains($anchorPart)) "Broken anchor in $($document.FullName): $link"
            }
        }
    }

    # 3. 三层继承契约与防回退红线检查
    $style = [IO.File]::ReadAllText((Join-Path $aiRoot 'context/coding-style.md'))
    Assert-Contract ($style.Contains('.ai-stack/rules/coding-style-base.md')) 'Host coding-style.md must explicitly inherit L2 .ai-stack/rules/coding-style-base.md'
    Assert-Contract ($style.Contains('至少使用 `warn`') -and $style.Contains('中文注释')) 'Recent comment/logging experience is missing'
    Assert-Contract ($style.Contains('定时全量保存') -and $style.Contains('DbEntity')) 'Persistence adaptation is missing'

    $defects = [IO.File]::ReadAllText((Join-Path $aiRoot 'context/defect-checkpoints.md'))
    Assert-Contract ($defects.Contains('.ai-stack/rules/defect-catalog.md') -and $defects.Contains('LAZY_RESET_UNPERSISTED') -and $defects.Contains('CborSnappyUtil')) 'Host defect-checkpoints.md must map L2 defect-catalog.md to host classes'

    $principles = [IO.File]::ReadAllText((Join-Path $aiRoot 'context/design-principles.md'))
    Assert-Contract ($principles.Contains('.ai-stack/rules/tradeoff-rubric.md') -and $principles.Contains('DP-01')) 'Host design-principles.md must inherit L2 .ai-stack/rules/tradeoff-rubric.md'

    $goals = [IO.File]::ReadAllText((Join-Path $aiRoot 'context/project-goals.md'))
    Assert-Contract ($goals.Contains('PaymentCapacityMonitor') -and $goals.Contains('1 MiB') -and $goals.Contains('4 MiB')) 'Host project-goals.md snapshot thresholds must align with PaymentCapacityMonitor'

    $contextText = (Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Recurse -File -Filter '*.md' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Assert-Contract ($contextText -notmatch 'com\.joyfort|AirParam|ServerEntrance|updateAirData|AbsSinglePlayerModelMongoDao|AirExcelConfig|air_test_protocol\.jsp') 'Reference-project APIs leaked into active context'
    Assert-Contract ($contextText -notmatch 'D:\\work-all\\work_2025|\]\(human-sop\.md\)|\]\(protocol\.md\)') 'Obsolete paths survived migration'
    Assert-Contract ($contextText -notmatch '\.ai-workspace/specs') 'Legacy .ai-workspace/specs path survived in context docs'

    $allGuardDocs = @(
        Get-Item -LiteralPath (Join-Path $hostRoot 'README.md')
        Get-ChildItem -LiteralPath (Join-Path $hostRoot 'doc') -File -Filter '*.md'
        Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Recurse -File -Filter '*.md'
        Get-ChildItem -LiteralPath (Join-Path $aiRoot 'skills') -Recurse -File -Filter '*.md'
        foreach ($projSkills in @('.agents/skills', '.claude/skills')) {
            $projDir = Join-Path $hostRoot $projSkills
            if (Test-Path -LiteralPath $projDir -PathType Container) {
                Get-ChildItem -LiteralPath $projDir -Recurse -File -Filter '*.md'
            }
        }
    )
    $allGuardText = ($allGuardDocs | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Assert-Contract ($allGuardText -notmatch '990_000_000L|\b100023\b|\bprovisionArrayCost\b|\bprovisionFlatCost\b|\bclearCompetingFreeTicketIfNecessary\b|enume\.ItemUse|\bonDayReset\(|\bgetCrossServerInterface\(') 'Confirmed stale constants or non-existent APIs regressed into docs/skills'
    Assert-Contract ($allGuardText -notmatch 'pwsh\s+(?:-NoProfile\s+)?-File\s+\./ai-sop\.ps1[^\r\n]*-Arguments\s+@\(') 'Docs/skills must invoke & ./ai-sop.ps1 inside PowerShell when passing -Arguments @(...)'

    # 4. 验证 Profile 与策略契约
    $profiles = Get-Content -LiteralPath (Join-Path $aiRoot 'context/verification-commands.json') -Raw | ConvertFrom-Json
    Assert-Contract ($profiles.tierGates -and $profiles.tierGates.T4 -and @($profiles.tierGates.T4.requiredBatches).Count -gt 0) 'Host verification-commands.json must declare non-empty tierGates.T4.requiredBatches'
    foreach ($reqBatch in @('gm-panel-check', 't4-zero-bug-gate', 'audit-evidence-check', 'live-acceptance')) {
        Assert-Contract ($profiles.tierGates.T4.requiredBatches -contains $reqBatch) "Host tierGates.T4.requiredBatches must include '$reqBatch'"
    }
    $t4GateArgsJoined = ($profiles.commands.'t4-zero-bug-gate'.arguments -join ' ')
    foreach ($reqSw in @('-RequireSpecGrill', '-RequireCleanRoom', '-RequireExploitForWrite')) {
        Assert-Contract ($t4GateArgsJoined -match [regex]::Escape($reqSw)) "Host t4-zero-bug-gate Profile must enforce '$reqSw' by default"
    }
    $auditArgsJoined = ($profiles.commands.'audit-evidence-check'.arguments -join ' ')
    Assert-Contract ($auditArgsJoined -match '-RequireConfirmedRedForFix') "Host audit-evidence-check Profile must enforce '-RequireConfirmedRedForFix'"
    Assert-Contract (($profiles.commands.compile.arguments -join ' ') -match 'mvn.*compile') 'Java compile profile must invoke Maven'
    Assert-Contract (($profiles.commands.'java-unit-smoke'.arguments -join ' ') -match 'run-(?:jvm|java)-tests\.ps1.*core.*TagManagerTest') 'Java smoke profile must execute actual selected JUnit tests'
    Assert-Contract ($null -ne $profiles.commands.'t4-zero-bug-gate' -and $profiles.commands.'t4-zero-bug-gate'.batch -eq 't4-zero-bug-gate' -and (($profiles.commands.'t4-zero-bug-gate'.arguments -join ' ') -match 'run-t4-zero-bug-gate\.ps1')) 'Host verification-commands.json must map t4-zero-bug-gate Profile to run-t4-zero-bug-gate.ps1'
    Assert-Contract ($null -ne $profiles.commands.'exploit-gate' -and $profiles.commands.'exploit-gate'.batch -eq 'exploit-gate' -and (($profiles.commands.'exploit-gate'.arguments -join ' ') -match 'run-exploit-gate\.ps1')) 'Host verification-commands.json must map exploit-gate Profile to run-exploit-gate.ps1'
    Assert-Contract ($null -ne $profiles.commands.'live-acceptance' -and $profiles.commands.'live-acceptance'.batch -eq 'live-acceptance') 'Host verification-commands.json must map live-acceptance Profile for T4 gate'

    $hostPolicy = Get-Content -LiteralPath (Join-Path $aiRoot 'context/project-policy.json') -Raw | ConvertFrom-Json
    Assert-Contract ($hostPolicy.vcsDeliveryPolicy -and $hostPolicy.vcsDeliveryPolicy.hostCode -in @('manual', 'local-commit-only', 'auto-push')) 'Host project-policy.json must declare a valid vcsDeliveryPolicy.hostCode'

    # 5. context-meta 新鲜度与锚点 Git 过期软提醒（适配平铺 .ai-specs 与 .ai-stack，支持多行头）
    foreach ($name in @('project-summary.md', 'project-goals.md', 'design-principles.md', 'coding-style.md', 'business-logic-pattern.md', 'project-tooling.md', 'defect-checkpoints.md')) {
        $coreHead = ((Get-Content -LiteralPath (Join-Path $aiRoot "context/$name") -TotalCount 8) -join "`n")
        $metaInner = if ($coreHead -match '^\s*<!--\s*context-meta\s+([\s\S]+?)\s*-->') { $Matches[1] } else { '' }
        $hasMeta = (-not [string]::IsNullOrEmpty($metaInner)) -and ($metaInner -match '\breviewedAt:') -and ($metaInner -match '\bexpiresAt:')
        Assert-Contract $hasMeta "Missing freshness metadata: $name"
    }
    $hostRootPrefix = $hostRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $protocolRoot = Join-Path $hostRoot 'protocol'
    $hasProtocolGit = Test-Path -LiteralPath (Join-Path $protocolRoot '.git')
    $hasAiWorkspaceGit = Test-Path -LiteralPath (Join-Path $aiRoot '.git')
    $hasSpecsGit = Test-Path -LiteralPath (Join-Path $specsRoot '.git')
    $hasStackGit = Test-Path -LiteralPath (Join-Path $stackRoot '.git')
    $anchorDateCache = @{}
    foreach ($contextDoc in (Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Recurse -File -Filter '*.md')) {
        $headBlock = ((Get-Content -LiteralPath $contextDoc.FullName -TotalCount 8) -join "`n")
        if ($headBlock -notmatch '^\s*<!--\s*context-meta\s+([\s\S]+?)\s*-->') { continue }
        $metaBody = ($Matches[1] -replace '\s+', ' ').Trim()
        $docRel = [IO.Path]::GetRelativePath($aiRoot, $contextDoc.FullName).Replace('\', '/')
        $reviewedAt = if ($metaBody -match '\breviewedAt:\s*(\d{4}-\d{2}-\d{2})\b') { $Matches[1] } else { '' }
        if ($metaBody -notmatch '\banchors:') { continue }
        $anchorMatches = [regex]::Matches($metaBody, '\banchors:\s*([^\r\n]+?)(?=\s+[A-Za-z][A-Za-z0-9_-]*:|$)')
        Assert-Contract ($anchorMatches.Count -eq 1) "Expected single anchors entry in $($docRel)"
        $anchorSpec = $anchorMatches[0].Groups[1].Value.Trim()
        foreach ($rawAnchor in ($anchorSpec -split ',')) {
            $anchor = $rawAnchor.Trim().Replace('\', '/')
            Assert-Contract (-not [string]::IsNullOrEmpty($anchor)) "Empty context anchor in $($docRel)"
            $anchorFullPath = [IO.Path]::GetFullPath((Join-Path $hostRoot $anchor))
            Assert-Contract ($anchorFullPath.StartsWith($hostRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) "Context anchor escapes host root in $($docRel): $anchor"
            Assert-Contract (Test-Path -LiteralPath $anchorFullPath) "Broken context anchor in $($docRel): $anchor"
            if ([string]::IsNullOrEmpty($reviewedAt)) { continue }
            $normalizedRel = [IO.Path]::GetRelativePath($hostRoot, $anchorFullPath).Replace('\', '/')
            if (-not $anchorDateCache.ContainsKey($normalizedRel)) {
                $repoDir = $hostRoot
                $repoRel = $normalizedRel
                $canQueryGit = $true
                if ($normalizedRel.StartsWith('protocol/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canQueryGit = $hasProtocolGit
                    $repoDir = $protocolRoot
                    $repoRel = $normalizedRel.Substring('protocol/'.Length)
                } elseif ($normalizedRel.StartsWith('.ai-specs/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canQueryGit = $hasSpecsGit
                    $repoDir = $specsRoot
                    $repoRel = $normalizedRel.Substring('.ai-specs/'.Length)
                } elseif ($normalizedRel.StartsWith('.ai-stack/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canQueryGit = $hasStackGit
                    $repoDir = $stackRoot
                    $repoRel = $normalizedRel.Substring('.ai-stack/'.Length)
                } elseif ($normalizedRel.StartsWith('.ai-workspace/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canQueryGit = $hasAiWorkspaceGit
                    $repoDir = $aiRoot
                    $repoRel = $normalizedRel.Substring('.ai-workspace/'.Length)
                }
                if (-not $canQueryGit) {
                    $anchorDateCache[$normalizedRel] = ''
                } else {
                    $commitDate = [string](& git -C $repoDir log -1 --format=%cs -- $repoRel 2>$null | Select-Object -First 1)
                    if ($LASTEXITCODE -eq 0 -and $commitDate -match '^\d{4}-\d{2}-\d{2}$') {
                        $anchorDateCache[$normalizedRel] = $commitDate
                    } else {
                        $anchorDateCache[$normalizedRel] = ''
                    }
                }
            }
            $lastChanged = $anchorDateCache[$normalizedRel]
            if (-not [string]::IsNullOrEmpty($lastChanged) -and [string]::CompareOrdinal($lastChanged, $reviewedAt) -gt 0) {
                Write-Output "INFO: stale context anchor in $($docRel): reviewedAt=$reviewedAt, anchor=$normalizedRel changedAt=$lastChanged"
            }
        }
    }

    # 6. 校验 .ai-specs/features/*/06_design_contract.md 中非围栏代码块内已声明的 <!-- acceptance-target: {...} --> JSON 语法与字段类型
    $featuresRoot = Join-Path $specsRoot 'features'
    if (Test-Path -LiteralPath $featuresRoot -PathType Container) {
        foreach ($contractFile in (Get-ChildItem -LiteralPath $featuresRoot -Recurse -File -Filter '06_design_contract.md' -ErrorAction SilentlyContinue)) {
            $cleanContractLines = Strip-MarkdownFenceLines ([IO.File]::ReadLines($contractFile.FullName))
            $rawContract = $cleanContractLines -join "`n"
            # Multi-backtick-aware inline code span stripping (avoids swallowing content between two ``...`` spans)
            $rawContract = [regex]::Replace($rawContract, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
            $relContract = [IO.Path]::GetRelativePath($hostRoot, $contractFile.FullName).Replace('\', '/')
            $anyTargetMatches = [regex]::Matches($rawContract, '(?s)<!--\s*acceptance-target:(.*?)-->')
            Assert-Contract ($anyTargetMatches.Count -le 1) "Duplicate acceptance-target blocks ($($anyTargetMatches.Count)) in $relContract (at most 1 allowed)"
            foreach ($anyMatch in $anyTargetMatches) {
                $rawInner = $anyMatch.Groups[1].Value.Trim()
                Assert-Contract (-not ($rawInner -match '[\r\n]') -and $rawInner.StartsWith('{') -and $rawInner.EndsWith('}')) "acceptance-target block must be a single-line JSON object matching run-live-module-acceptance.ps1 in $relContract"
            }
            foreach ($atMatch in [regex]::Matches($rawContract, '<!--\s*acceptance-target:\s*(\{[^\r\n]*?\})\s*-->')) {
                $payload = $atMatch.Groups[1].Value.Trim()
                $parsed = $null
                try {
                    $parsed = ConvertFrom-Json -InputObject $payload -ErrorAction Stop
                } catch {
                    throw "Invalid acceptance-target JSON in $($relContract): $($_.Exception.Message)"
                }
                Assert-Contract ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['moduleIds'] -and $parsed.moduleIds -is [array] -and $parsed.moduleIds.Count -gt 0) "acceptance-target.moduleIds must be non-empty string array in $relContract"
                foreach ($m in $parsed.moduleIds) {
                    Assert-Contract ($m -is [string] -and -not [string]::IsNullOrWhiteSpace($m)) "acceptance-target.moduleIds contains invalid item in $relContract"
                }
                Assert-Contract ($null -ne $parsed.PSObject.Properties['expectedPanelFiles'] -and $parsed.expectedPanelFiles -is [array]) "acceptance-target.expectedPanelFiles must be string array in $relContract"
                foreach ($pf in $parsed.expectedPanelFiles) {
                    Assert-Contract ($pf -is [string] -and -not [string]::IsNullOrWhiteSpace($pf)) "acceptance-target.expectedPanelFiles contains invalid item in $relContract"
                }
                Assert-Contract ($null -ne $parsed.PSObject.Properties['includeLogin'] -and $parsed.includeLogin -is [bool]) "acceptance-target.includeLogin must be boolean in $relContract"
            }
        }
    }

    # 6b. 校验全部 06_design_contract.md 中已声明的 <!-- mutation-target / dst-target / quint-spec --> 与对应三张可执行结构化契约表
    $designContractCheckScript = Join-Path $aiRoot 'scripts/check-design-contract.ps1'
    Assert-Contract (Test-Path -LiteralPath $designContractCheckScript -PathType Leaf) "Missing design contract checker: $designContractCheckScript"
    & pwsh -NoProfile -File $designContractCheckScript
    Assert-Contract ($LASTEXITCODE -eq 0) "check-design-contract.ps1 failed with exit code $LASTEXITCODE"

    # 7. 独立仓库同步脚本入口
    foreach ($repo in @($aiRoot, $specsRoot)) {
        foreach ($relative in @('commit.cmd', 'pull.cmd', 'scripts/sync-repository.ps1')) {
            Assert-Contract (Test-Path -LiteralPath (Join-Path $repo $relative) -PathType Leaf) "Missing sync entry: $repo/$relative"
        }
    }
}
Write-Output "$Mode PASS: $checked checks; scope=AI workspace + L1 base"
