#requires -Version 7.0
<#
.SYNOPSIS
    只读检查工作区脚本/配置或迁移契约，不替代 Java 编译与业务测试。
.PARAMETER Mode
    Syntax 校验 PowerShell 语法、JSON 及验证命令 Schema；Contract 校验目录、链接、项目适配及安装一致性。
#>
[CmdletBinding()]
param([ValidateSet('Syntax', 'Contract')][string]$Mode = 'Contract')
$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot
. (Join-Path $hostRoot '.ai-sop/scripts/path-identity.ps1')
$aiRoot = Resolve-PhysicalPathIdentity $aiRoot
$hostRoot = Resolve-PhysicalPathIdentity $hostRoot
$checked = 0

function Assert-Contract([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checked++
}

if ($Mode -eq 'Syntax') {
    # 解析而不执行新增脚本，避免检查过程启动服务或改业务数据。
    $scriptFiles=@(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File -Recurse) +
        @(Get-Item -LiteralPath (Join-Path $hostRoot 'run_client.ps1')) +
        @(Get-ChildItem -LiteralPath (Join-Path $aiRoot 'specs/scripts') -Filter '*.ps1' -File)
    foreach ($file in $scriptFiles) {
        $parseTokens = $null
        $parseErrors = $null
        [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$parseTokens, [ref]$parseErrors) | Out-Null
        Assert-Contract ($parseErrors.Count -eq 0) "PowerShell parse failed: $($file.FullName): $parseErrors"
    }
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Filter '*.json' -File -Recurse) {
        $body = [IO.File]::ReadAllText($file.FullName)
        Assert-Contract (Test-Json -Json $body) "Invalid JSON: $($file.FullName)"
    }
    $profilePath = Join-Path $aiRoot 'context/verification-commands.json'
    $schemaPath = Join-Path $hostRoot '.ai-sop/schemas/verification-commands.schema.json'
    Assert-Contract (Test-Json -Json ([IO.File]::ReadAllText($profilePath)) -SchemaFile $schemaPath) 'Verification profiles violate engine Schema'
    $policyPath = Join-Path $aiRoot 'context/verification-inputs.json'
    $policySchema = Join-Path $hostRoot '.ai-sop/schemas/verification-inputs.schema.json'
    Assert-Contract (Test-Json -Json ([IO.File]::ReadAllText($policyPath)) -SchemaFile $policySchema) 'Verification input policy violates engine Schema'
} else {
    foreach ($relative in @('context', 'skills', 'scripts', 'specs', 'templates', 'workflows')) {
        Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot $relative) -PathType Container) "Missing directory: $relative"
    }
    Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot 'templates/gm-panel-starter.html.txt') -PathType Leaf) 'Missing GM panel starter template: templates/gm-panel-starter.html.txt'
    foreach ($relative in @('project-summary.md', 'coding-style.md', 'ai-coding.md', 'client-test.md', 'config-rules.md', 'proto-rules.md', 'business-patterns/condition-system.md')) {
        Assert-Contract (Test-Path -LiteralPath (Join-Path $aiRoot "context/$relative") -PathType Leaf) "Legacy knowledge missing: $relative"
    }
    function Get-MarkdownAnchors([string]$FilePath, [hashtable]$Cache) {
        if ($Cache.ContainsKey($FilePath)) { return $Cache[$FilePath] }
        $anchors = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $counts = @{}
        $inFence = $false
        foreach ($line in [IO.File]::ReadLines($FilePath)) {
            if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
            if ($inFence) { continue }
            if ($line -match '^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$') {
                $heading = $Matches[1]
                # 去除行内 Markdown 链接与格式符号（保留标识符中的下划线 _），按 GFM 规则生成 slug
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
        Get-Item -LiteralPath (Join-Path $aiRoot 'specs/README.md')
        foreach ($directory in @('context', 'workflows', 'skills')) {
            $dirPath = Join-Path $aiRoot $directory
            if (Test-Path -LiteralPath $dirPath -PathType Container) {
                Get-ChildItem -LiteralPath $dirPath -Recurse -File -Filter '*.md'
            }
        }
    )
    foreach ($document in $documents) {
        $lines = [IO.File]::ReadLines($document.FullName)
        $inFence = $false
        $cleanLines = [System.Collections.Generic.List[string]]::new()
        foreach ($line in $lines) {
            if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
            if (-not $inFence) {
                # 剔除行内反引号代码，避免正文举例的 Markdown 语法触发误报
                $cleanLines.Add([regex]::Replace($line, '`+[^`]*`+', ''))
            }
        }
        $body = $cleanLines -join "`n"
        # 校验非代码块内的 Markdown 文件链接与同文档/跨文档 #anchor 锚点。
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
    $style = [IO.File]::ReadAllText((Join-Path $aiRoot 'context/coding-style.md'))
    Assert-Contract ($style.Contains('## Part A.') -and $style.Contains('## Part B.')) 'Coding rules lost the portable/project distinction'
    Assert-Contract ($style.Contains('至少使用 `warn`') -and $style.Contains('中文注释')) 'Recent comment/logging experience is missing'
    Assert-Contract ($style.Contains('定时全量保存') -and $style.Contains('DbEntity')) 'Persistence adaptation is missing'
    $contextText = (Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Recurse -File -Filter '*.md' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Assert-Contract ($contextText -notmatch 'com\.joyfort|AirParam|ServerEntrance|updateAirData|AbsSinglePlayerModelMongoDao|AirExcelConfig|air_test_protocol\.jsp') 'Reference-project APIs leaked into active context'
    Assert-Contract ($contextText -notmatch 'D:\\work-all\\work_2025|\]\(human-sop\.md\)|\]\(protocol\.md\)') 'Obsolete paths survived migration'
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
    $profiles = Get-Content -LiteralPath (Join-Path $aiRoot 'context/verification-commands.json') -Raw | ConvertFrom-Json
    Assert-Contract ($profiles.tierGates -and $profiles.tierGates.T4 -and @($profiles.tierGates.T4.requiredBatches).Count -gt 0) 'Host verification-commands.json must declare non-empty tierGates.T4.requiredBatches'
    Assert-Contract (($profiles.commands.compile.arguments -join ' ') -match 'mvn.*compile') 'Java compile profile must invoke Maven'
    Assert-Contract (($profiles.commands.'java-unit-smoke'.arguments -join ' ') -match 'run-java-tests.ps1.*core.*TagManagerTest') 'Java smoke profile must execute actual selected JUnit tests'
    foreach ($name in @('project-summary.md','coding-style.md','business-logic-pattern.md','project-tooling.md')) {
        Assert-Contract ((Get-Content -LiteralPath (Join-Path $aiRoot "context/$name") -First 1) -match '^<!-- context-meta .*reviewedAt:.*expiresAt:') "Missing freshness metadata: $name"
    }
    # 校验所有 context 文档头部声明的 anchors 源码锚点存在性（硬门禁），并对晚于 reviewedAt 的源码变更输出只读软提醒（不阻断）。
    $hostRootPrefix = $hostRoot.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $protocolRoot = Join-Path $hostRoot 'protocol'
    $specsRoot = Join-Path $aiRoot 'specs'
    $hasProtocolGit = Test-Path -LiteralPath (Join-Path $protocolRoot '.git')
    $hasAiWorkspaceGit = Test-Path -LiteralPath (Join-Path $aiRoot '.git')
    $hasSpecsGit = Test-Path -LiteralPath (Join-Path $specsRoot '.git')
    $anchorDateCache = @{}
    foreach ($contextDoc in (Get-ChildItem -LiteralPath (Join-Path $aiRoot 'context') -Recurse -File -Filter '*.md')) {
        $firstLine = [string](Get-Content -LiteralPath $contextDoc.FullName -TotalCount 1)
        if ($firstLine -notmatch '^<!--\s*context-meta\s+(.+?)\s*-->') { continue }
        $metaBody = $Matches[1].Trim()
        $docRel = [IO.Path]::GetRelativePath($aiRoot, $contextDoc.FullName).Replace('\', '/')
        $reviewedAt = if ($metaBody -match '\breviewedAt:(\d{4}-\d{2}-\d{2})\b') { $Matches[1] } else { '' }
        if ($metaBody -notmatch '\banchors:') { continue }
        # 防止 anchors: 写空值、重复声明或逗号后带空格/用空格分隔导致后续锚点被静默截断。
        $metaTokens = @($metaBody -split '\s+' | Where-Object { -not [string]::IsNullOrEmpty($_) })
        foreach ($token in $metaTokens) {
            Assert-Contract ($token -match '^[A-Za-z][A-Za-z0-9_-]*:[^\s]+$') "Malformed context-meta token in $($docRel) (check empty value or stray whitespace in anchors): $token"
        }
        $anchorTokens = @($metaTokens | Where-Object { $_ -like 'anchors:*' })
        Assert-Contract ($anchorTokens.Count -eq 1) "Expected single anchors entry in $($docRel)"
        $anchorSpec = $anchorTokens[0].Substring('anchors:'.Length)
        foreach ($rawAnchor in ($anchorSpec -split ',')) {
            $anchor = $rawAnchor.Trim().Replace('\', '/')
            Assert-Contract (-not [string]::IsNullOrEmpty($anchor)) "Empty context anchor in $($docRel)"
            $anchorFullPath = [IO.Path]::GetFullPath((Join-Path $hostRoot $anchor))
            Assert-Contract ($anchorFullPath.StartsWith($hostRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) "Context anchor escapes host root in $($docRel): $anchor"
            Assert-Contract (Test-Path -LiteralPath $anchorFullPath -PathType Leaf) "Broken context anchor in $($docRel): $anchor"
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
                } elseif ($normalizedRel.StartsWith('.ai-workspace/specs/', [System.StringComparison]::OrdinalIgnoreCase)) {
                    $canQueryGit = $hasSpecsGit
                    $repoDir = $specsRoot
                    $repoRel = $normalizedRel.Substring('.ai-workspace/specs/'.Length)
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
    foreach ($repo in @($aiRoot,(Join-Path $aiRoot 'specs'))) {
        foreach ($relative in @('commit.cmd','pull.cmd','scripts/sync-repository.ps1')) {
            Assert-Contract (Test-Path -LiteralPath (Join-Path $repo $relative) -PathType Leaf) "Missing sync entry: $repo/$relative"
        }
    }
    & pwsh -NoProfile -File (Join-Path $hostRoot 'tools/ai-sop/install-ai-sop.ps1') -Mode Git -Action Verify -WorkspaceRoot $hostRoot -OutputFormat Json
    Assert-Contract ($LASTEXITCODE -eq 0) 'Installed SOP projections or version lock are inconsistent'
}
Write-Output "$Mode PASS: $checked checks; scope=AI workspace only"
