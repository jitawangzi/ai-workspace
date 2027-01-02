#requires -Version 7.0
<#
.SYNOPSIS
    物理净室双盲测试隔离沙盒投影、防越界审计与测试产物受控回填工具（不触碰 .ai-sop / .ai-stack 只读层）。
.DESCRIPTION
    通过构建完全不含目标模块 src/main/java 业务实现源码的外部物理隔离目录，
    从物理文件层面阻断测试生成 Agent 读取业务实现代码产生“同源脑补污染（Tautological Tests）”。
.PARAMETER Action
    Prepare: 校验契约并导出仅含规格(01/06)、协议(.proto/PbProtocol/ErrorMsgEnum)、配表(Config/XML)与测试SDK的物理净室目录；
    Verify:  核验净室目录无 ReparsePoint 符号链接逃逸、无禁读实现类混入、规格哈希未篡改，并静态校验 output/ 下生成的测试文件；
    Harvest: 先执行 Verify，通过后将 output/ 下的测试源码回填至宿主测试目录（默认拒绝写入生产业务包）；
    Clean:   校验 clean-room-manifest.json 身份后安全清理外部临时净室目录。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Prepare', 'Verify', 'Harvest', 'Clean')]
    [string]$Action,

    [string]$Feature = '',
    [string]$SandboxPath = '',
    [string[]]$ForbiddenPackages = @(),
    [string[]]$ForbiddenClasses = @(),
    [string[]]$ProtoFilter = @(),
    [string[]]$ConfigFilter = @(),
    [switch]$StrictContract,
    [switch]$AllowAcceptanceSuiteHarvest,
    [switch]$AllowOverwriteExisting
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

function Get-Sha256Lower([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Assert-NoReparsePointsInTree([string]$RootDir) {
    $rootItem = Get-Item -LiteralPath $RootDir -Force
    if ($rootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "CLEAN_ROOM_SYMLINK_ESCAPE: Sandbox root itself is a ReparsePoint: $RootDir"
    }
    foreach ($entry in (Get-ChildItem -LiteralPath $RootDir -Recurse -Force -ErrorAction Stop)) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "CLEAN_ROOM_SYMLINK_ESCAPE: Forbidden symlink/junction detected inside clean room: $($entry.FullName)"
        }
    }
}

function Test-IsUnsafeSandboxPath([string]$CandidateFull, [string]$HostRootPath) {
    $normCand = [IO.Path]::GetFullPath($CandidateFull).TrimEnd('\', '/')
    $normHost = [IO.Path]::GetFullPath($HostRootPath).TrimEnd('\', '/')
    $pathRoot = [IO.Path]::GetPathRoot($CandidateFull)
    if ([string]::IsNullOrWhiteSpace($normCand) -or ($null -ne $pathRoot -and $normCand.Equals($pathRoot.TrimEnd('\', '/'), [System.StringComparison]::OrdinalIgnoreCase))) {
        return $true
    }
    $sep = [IO.Path]::DirectorySeparatorChar
    $candPrefix = $normCand + $sep
    $hostPrefix = $normHost + $sep
    if ($candPrefix.StartsWith($hostPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ($hostPrefix.StartsWith($candPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $false
}

function Get-HostSealPath([string]$SandboxFullPath) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(([IO.Path]::GetFullPath($SandboxFullPath).TrimEnd('\', '/')).ToLowerInvariant())
    $hashBytes = [System.Security.Cryptography.SHA256]::HashData($bytes)
    $hex = ([BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
    return (Join-Path $aiRoot ".runtime/clean-room-seals/$hex.json")
}

function Strip-JavaCommentsAndStrings([string]$Code) {
    $sb = [System.Text.StringBuilder]::new($Code.Length)
    $len = $Code.Length
    $i = 0
    while ($i -lt $len) {
        $c = $Code[$i]
        if ($c -eq [char]'"' -and ($i + 2) -lt $len -and $Code[$i + 1] -eq [char]'"' -and $Code[$i + 2] -eq [char]'"') {
            [void]$sb.Append('""'); $i += 3
            while ($i -lt $len) {
                if ($Code[$i] -eq [char]'\' -and ($i + 1) -lt $len) { $i += 2; continue }
                if ($Code[$i] -eq [char]'"' -and ($i + 2) -lt $len -and $Code[$i + 1] -eq [char]'"' -and $Code[$i + 2] -eq [char]'"') { $i += 3; break }
                if ($Code[$i] -eq [char]"`n") { [void]$sb.Append("`n") }
                $i++
            }
            continue
        }
        if ($c -eq [char]'"') {
            [void]$sb.Append('""'); $i++
            while ($i -lt $len) {
                if ($Code[$i] -eq [char]'\' -and ($i + 1) -lt $len) { $i += 2; continue }
                if ($Code[$i] -eq [char]'"') { $i++; break }
                $i++
            }
            continue
        }
        if ($c -eq [char]"'") {
            [void]$sb.Append("''"); $i++
            while ($i -lt $len) {
                if ($Code[$i] -eq [char]'\' -and ($i + 1) -lt $len) { $i += 2; continue }
                if ($Code[$i] -eq [char]"'") { $i++; break }
                $i++
            }
            continue
        }
        if ($c -eq [char]'/' -and ($i + 1) -lt $len -and $Code[$i + 1] -eq [char]'/') {
            $i += 2; while ($i -lt $len -and $Code[$i] -ne [char]"`n") { $i++ }; continue
        }
        if ($c -eq [char]'/' -and ($i + 1) -lt $len -and $Code[$i + 1] -eq [char]'*') {
            $i += 2
            while (($i + 1) -lt $len) {
                if ($Code[$i] -eq [char]'*' -and $Code[$i + 1] -eq [char]'/') { $i += 2; break }
                if ($Code[$i] -eq [char]"`n") { [void]$sb.Append("`n") }
                $i++
            }
            [void]$sb.Append(' '); continue
        }
        [void]$sb.Append($c); $i++
    }
    return $sb.ToString()
}

function Strip-MarkdownFencesAndInlineSpans([string]$Text) {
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
    if ($inFence) { throw "CLEAN_ROOM_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence in design contract" }
    return [regex]::Replace(($clean -join "`n"), '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

function Parse-MutationTargetFromContract([string]$ContractFile) {
    if (-not (Test-Path -LiteralPath $ContractFile -PathType Leaf)) { return $null }
    $stripped = Strip-MarkdownFencesAndInlineSpans -Text ([IO.File]::ReadAllText($ContractFile, [Text.Encoding]::UTF8))
    $m = [regex]::Match($stripped, '<!--\s*mutation-target:\s*(\{[^\r\n]*?\})\s*-->')
    if (-not $m.Success) { return $null }
    return ($m.Groups[1].Value | ConvertFrom-Json -ErrorAction Stop)
}

function Test-IsForbiddenMainPath([string]$NormalizedRelPath, [string[]]$PkgSlashes, [string[]]$ClassRelPaths) {
    $lower = $NormalizedRelPath.ToLowerInvariant()
    foreach ($cp in $ClassRelPaths) {
        if ($lower.EndsWith($cp.ToLowerInvariant())) {
            return $true
        }
    }
    if ($lower -match '(?:^|/)(?:game|core|login|util)/src/main/java/(.+)$') {
        $javaRel = $Matches[1]
        foreach ($pkg in $PkgSlashes) {
            $p = $pkg.ToLowerInvariant().TrimEnd('/')
            if ($javaRel.Equals($p, [System.StringComparison]::OrdinalIgnoreCase) -or
                $javaRel.StartsWith("$p/", [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
    }
    return $false
}

function Copy-WhitelistedFile([string]$SrcFull, [string]$DestFull, [string]$HostRoot, [System.Collections.Generic.List[object]]$ManifestFiles) {
    if (-not (Test-Path -LiteralPath $SrcFull -PathType Leaf)) { return }
    $item = Get-Item -LiteralPath $SrcFull -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "CLEAN_ROOM_SOURCE_REPARSE_UNSUPPORTED: $SrcFull"
    }
    $destDir = Split-Path -Parent $DestFull
    if (-not (Test-Path -LiteralPath $destDir -PathType Container)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    Copy-Item -LiteralPath $SrcFull -Destination $DestFull -Force
    $sha = Get-Sha256Lower $DestFull
    $hostRel = [IO.Path]::GetRelativePath($HostRoot, $SrcFull).Replace('\', '/')
    $ManifestFiles.Add([pscustomobject]@{
        sourceRelativePath = $hostRel
        sandboxPath        = $DestFull
        sha256             = $sha
    })
}

if ($Action -eq 'Prepare') {
    if ([string]::IsNullOrWhiteSpace($Feature)) {
        throw 'CLEAN_ROOM_FEATURE_REQUIRED: -Feature <FeatureName> is mandatory for Prepare'
    }
    if ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
        throw "CLEAN_ROOM_INVALID_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name without path separators"
    }
    $featuresRoot = [IO.Path]::GetFullPath((Join-Path $hostRoot '.ai-specs/features')).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $specDir = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$Feature"))
    if (-not $specDir.StartsWith($featuresRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "CLEAN_ROOM_INVALID_FEATURE_PATH: resolved specDir '$specDir' escapes .ai-specs/features"
    }
    $rulesFile = Join-Path $specDir '01_server_rules.md'
    $contractFile = Join-Path $specDir '06_design_contract.md'
    if (-not (Test-Path -LiteralPath $rulesFile -PathType Leaf)) {
        throw "CLEAN_ROOM_MISSING_RULES: $rulesFile"
    }
    if (-not (Test-Path -LiteralPath $contractFile -PathType Leaf)) {
        throw "CLEAN_ROOM_MISSING_CONTRACT: $contractFile"
    }

    $checkContractScript = Join-Path $PSScriptRoot 'check-design-contract.ps1'
    $checkArgs = @('-NoProfile', '-File', $checkContractScript, '-ContractPath', $contractFile)
    if ($StrictContract) { $checkArgs += '-StrictStructuredTables' }
    & pwsh @checkArgs | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "CLEAN_ROOM_CONTRACT_INVALID: 06_design_contract.md failed check-design-contract.ps1 validation"
    }

    $mutTarget = Parse-MutationTargetFromContract -ContractFile $contractFile
    $effectiveClasses = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $effectivePackages = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

    foreach ($c in $ForbiddenClasses) {
        if (-not [string]::IsNullOrWhiteSpace($c)) { [void]$effectiveClasses.Add($c.Trim()) }
    }
    foreach ($p in $ForbiddenPackages) {
        if (-not [string]::IsNullOrWhiteSpace($p)) { [void]$effectivePackages.Add($p.Trim()) }
    }
    if ($null -ne $mutTarget -and $null -ne $mutTarget.targetClasses) {
        foreach ($tc in $mutTarget.targetClasses) {
            $tcTrim = ([string]$tc).Trim()
            [void]$effectiveClasses.Add($tcTrim)
            $lastDot = $tcTrim.LastIndexOf('.')
            if ($lastDot -gt 0) {
                $pkg = $tcTrim.Substring(0, $lastDot)
                # 仅对具体业务子包自动纳入禁读包前缀，避免误把公共验收包整包屏蔽
                if ($pkg -notmatch '\.gm\.acceptance$') {
                    [void]$effectivePackages.Add($pkg)
                }
            }
        }
    }

    if ($effectiveClasses.Count -eq 0 -and $effectivePackages.Count -eq 0) {
        throw 'CLEAN_ROOM_NO_FORBIDDEN_BOUNDARY: Must specify -ForbiddenPackages/-ForbiddenClasses or declare <!-- mutation-target: {...} --> in 06_design_contract.md'
    }

    $pkgSlashes = @($effectivePackages | ForEach-Object { $_.Replace('.', '/') })
    $classRelPaths = @($effectiveClasses | ForEach-Object { $_.Replace('.', '/') + '.java' })

    if ([string]::IsNullOrWhiteSpace($SandboxPath)) {
        $SandboxPath = Join-Path ([IO.Path]::GetTempPath()) ("clean-room-$Feature-" + [guid]::NewGuid().ToString('N'))
    } else {
        $SandboxPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SandboxPath)
    }
    $sandboxFull = [IO.Path]::GetFullPath($SandboxPath)
    if (Test-IsUnsafeSandboxPath -CandidateFull $sandboxFull -HostRootPath $hostRoot) {
        throw "CLEAN_ROOM_INSIDE_WORKSPACE_FORBIDDEN: SandboxPath must reside outside host workspace root and cannot be host root or any ancestor directory: $sandboxFull"
    }
    if (Test-Path -LiteralPath $sandboxFull) {
        throw "CLEAN_ROOM_PATH_ALREADY_EXISTS: $sandboxFull"
    }
    New-Item -ItemType Directory -Path $sandboxFull -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $sandboxFull 'output') -Force | Out-Null

    $manifestFiles = [System.Collections.Generic.List[object]]::new()

    # 导出经过把关的规格契约真源
    foreach ($specName in @('01_server_rules.md', '06_design_contract.md', '05_test_plan.md')) {
        $srcSpec = Join-Path $specDir $specName
        if (Test-Path -LiteralPath $srcSpec -PathType Leaf) {
            Copy-WhitelistedFile -SrcFull $srcSpec -DestFull (Join-Path $sandboxFull "specs/$specName") -HostRoot $hostRoot -ManifestFiles $manifestFiles
        }
    }

    # 导出协议契约层（.proto 与公共协议号/错误码/资源枚举）
    $protoDir = Join-Path $hostRoot 'protocol/src/main/proto'
    if (Test-Path -LiteralPath $protoDir -PathType Container) {
        foreach ($pf in (Get-ChildItem -LiteralPath $protoDir -Filter '*.proto' -File)) {
            if ($ProtoFilter.Count -gt 0) {
                $matched = $false
                foreach ($pat in $ProtoFilter) {
                    if ($pf.Name -like $pat) { $matched = $true; break }
                }
                if (-not $matched) { continue }
            }
            Copy-WhitelistedFile -SrcFull $pf.FullName -DestFull (Join-Path $sandboxFull "protocol/proto/$($pf.Name)") -HostRoot $hostRoot -ManifestFiles $manifestFiles
        }
    }
    foreach ($pubProtoJava in @(
        'protocol/src/main/java/cn/game/protocol/protobuf/PbProtocol.java',
        'protocol/src/main/java/cn/game/protocol/manual/ErrorMsgEnum.java',
        'protocol/src/main/java/cn/game/protocol/manual/OpType.java',
        'protocol/src/main/java/cn/game/protocol/generated/enume/Asset.java'
    )) {
        $srcJava = Join-Path $hostRoot $pubProtoJava
        Copy-WhitelistedFile -SrcFull $srcJava -DestFull (Join-Path $sandboxFull $pubProtoJava) -HostRoot $hostRoot -ManifestFiles $manifestFiles
    }

    # 按过滤条件导出静态配表 Config / Manager（默认仅在传 ConfigFilter 时批量拷贝，防几百张表拖慢投影）
    if ($ConfigFilter.Count -gt 0) {
        foreach ($subDir in @('protocol/src/main/java/cn/game/protocol/generated/config', 'protocol/src/main/java/cn/game/protocol/generated/manager', 'game/src/main/resources/xml')) {
            $fullDir = Join-Path $hostRoot $subDir
            if (-not (Test-Path -LiteralPath $fullDir -PathType Container)) { continue }
            foreach ($cf in (Get-ChildItem -LiteralPath $fullDir -File)) {
                foreach ($pat in $ConfigFilter) {
                    if ($cf.Name -like $pat) {
                        Copy-WhitelistedFile -SrcFull $cf.FullName -DestFull (Join-Path $sandboxFull "$subDir/$($cf.Name)") -HostRoot $hostRoot -ManifestFiles $manifestFiles
                        break
                    }
                }
            }
        }
    }

    # 导出公共测试与双轨验收 SDK 签名（物理排除任何被测业务实现文件）
    $sdkRelList = @(
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/InProcessAcceptanceKit.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptanceSuite.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/AcceptanceContext.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/AcceptanceRunMode.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/ModuleAcceptanceReport.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/AcceptanceFixtureException.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/SandboxResetter.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/ConditionSatisfier.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/CostProvisioner.java',
        'game/src/main/java/cn/game/games/net/game/gm/acceptance/SandboxExecutionGuard.java',
        'util/src/main/java/cn/game/util/DateUtil.java',
        'util/src/main/java/cn/game/util/Rnd.java',
        'util/src/main/java/cn/game/util/CborSnappyUtil.java'
    )
    foreach ($sdkRel in $sdkRelList) {
        if (Test-IsForbiddenMainPath -NormalizedRelPath $sdkRel -PkgSlashes $pkgSlashes -ClassRelPaths $classRelPaths) {
            continue
        }
        $srcSdk = Join-Path $hostRoot $sdkRel
        Copy-WhitelistedFile -SrcFull $srcSdk -DestFull (Join-Path $sandboxFull "test-sdk/$(Split-Path -Leaf $sdkRel)") -HostRoot $hostRoot -ManifestFiles $manifestFiles
    }

    # 终极自检：确认导出清单中命中禁读业务实现源码的文件数严格为 0
    $leakedCount = 0
    foreach ($item in $manifestFiles) {
        if (Test-IsForbiddenMainPath -NormalizedRelPath $item.sourceRelativePath -PkgSlashes $pkgSlashes -ClassRelPaths $classRelPaths) {
            $leakedCount++
        }
    }
    if ($leakedCount -ne 0) {
        throw "CLEAN_ROOM_LEAK_DETECTED: $leakedCount forbidden implementation files leaked during Prepare"
    }
    Assert-NoReparsePointsInTree -RootDir $sandboxFull

    $manifest = [ordered]@{
        schemaVersion                   = '1.0'
        feature                         = $Feature
        sandboxRoot                     = $sandboxFull
        hostRoot                        = ([IO.Path]::GetFullPath($hostRoot))
        createdAtUtc                    = ([DateTime]::UtcNow.ToString('o'))
        forbiddenClasses                = @($effectiveClasses)
        forbiddenPackages               = @($effectivePackages)
        exportedFilesCount              = $manifestFiles.Count
        exportedForbiddenMainFilesCount = 0
        exportedFiles                   = @(
            $manifestFiles | ForEach-Object {
                [ordered]@{
                    sourceRelativePath = $_.sourceRelativePath
                    sandboxRelative    = [IO.Path]::GetRelativePath($sandboxFull, $_.sandboxPath).Replace('\', '/')
                    sha256             = $_.sha256
                }
            }
        )
    }
    $manifestPath = Join-Path $sandboxFull 'clean-room-manifest.json'
    ($manifest | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    $manifestSha = Get-Sha256Lower $manifestPath
    $sealPath = Get-HostSealPath -SandboxFullPath $sandboxFull
    $sealDir = Split-Path -Parent $sealPath
    if (-not (Test-Path -LiteralPath $sealDir -PathType Container)) { New-Item -ItemType Directory -Path $sealDir -Force | Out-Null }
    $sealObj = [ordered]@{ schemaVersion = '1.0'; feature = $Feature; sandboxRoot = $sandboxFull; manifestSha256 = $manifestSha; createdAtUtc = $manifest.createdAtUtc }
    ($sealObj | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $sealPath -Encoding UTF8
    Write-Output "CLEAN_ROOM_PREPARED: $sandboxFull"
    exit 0
}

if ([string]::IsNullOrWhiteSpace($SandboxPath)) {
    throw "CLEAN_ROOM_SANDBOX_PATH_REQUIRED: -SandboxPath is mandatory for Action=$Action"
}
$sandboxFull = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SandboxPath))
$manifestPath = Join-Path $sandboxFull 'clean-room-manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "CLEAN_ROOM_MANIFEST_MISSING: $manifestPath"
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop

if ($Action -eq 'Clean') {
    if ($manifest.schemaVersion -ne '1.0' -or [string]::IsNullOrWhiteSpace($manifest.feature)) {
        throw "CLEAN_ROOM_INVALID_MANIFEST_FOR_CLEAN: $manifestPath"
    }
    if (Test-IsUnsafeSandboxPath -CandidateFull $sandboxFull -HostRootPath $hostRoot) {
        throw "CLEAN_ROOM_REFUSE_CLEAN_INSIDE_HOST: Refusing to delete host root, descendant, ancestor, or filesystem root: $sandboxFull"
    }
    $rootItemForClean = Get-Item -LiteralPath $sandboxFull -Force
    if ($rootItemForClean.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "CLEAN_ROOM_SYMLINK_ESCAPE: Refusing to clean ReparsePoint sandbox root: $sandboxFull"
    }
    $declaredRoot = if ($null -ne $manifest.PSObject.Properties['sandboxRoot'] -and -not [string]::IsNullOrWhiteSpace([string]$manifest.sandboxRoot)) {
        [IO.Path]::GetFullPath([string]$manifest.sandboxRoot).TrimEnd('\', '/')
    } else { '' }
    if ([string]::IsNullOrWhiteSpace($declaredRoot) -or -not $declaredRoot.Equals($sandboxFull.TrimEnd('\', '/'), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "CLEAN_ROOM_INVALID_MANIFEST_FOR_CLEAN: manifest sandboxRoot ('$declaredRoot') does not match target path ('$sandboxFull')"
    }
    $sealPathForClean = Get-HostSealPath -SandboxFullPath $sandboxFull
    if (-not (Test-Path -LiteralPath $sealPathForClean -PathType Leaf)) {
        throw "CLEAN_ROOM_UNTRUSTED_MANIFEST: Refusing to clean sandbox without host-side trust seal: $sandboxFull"
    }
    $sealObjForClean = Get-Content -LiteralPath $sealPathForClean -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    $actualManifestShaForClean = Get-Sha256Lower $manifestPath
    if ($actualManifestShaForClean -cne ([string]$sealObjForClean.manifestSha256).ToLowerInvariant()) {
        throw "CLEAN_ROOM_MANIFEST_TAMPERED: Refusing to clean sandbox because manifest hash mismatches host trust seal: $sandboxFull"
    }
    Assert-NoReparsePointsInTree -RootDir $sandboxFull
    Remove-Item -LiteralPath $sandboxFull -Recurse -Force
    Remove-Item -LiteralPath $sealPathForClean -Force -ErrorAction SilentlyContinue
    Write-Output "CLEAN_ROOM_CLEANED: $sandboxFull"
    exit 0
}

function Invoke-VerifyCleanRoom([string]$RootDir, [object]$ManifestObj) {
    Assert-NoReparsePointsInTree -RootDir $RootDir
    if ([int]$ManifestObj.exportedForbiddenMainFilesCount -ne 0) {
        throw "CLEAN_ROOM_TAINTED_MANIFEST: exportedForbiddenMainFilesCount=$($ManifestObj.exportedForbiddenMainFilesCount)"
    }
    $sealPath = Get-HostSealPath -SandboxFullPath $RootDir
    if (-not (Test-Path -LiteralPath $sealPath -PathType Leaf)) {
        throw "CLEAN_ROOM_UNTRUSTED_MANIFEST: Missing host-side trust seal for sandbox '$RootDir' (must be created by Prepare)"
    }
    $sealObj = Get-Content -LiteralPath $sealPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    $actualManifestSha = Get-Sha256Lower (Join-Path $RootDir 'clean-room-manifest.json')
    if ($actualManifestSha -cne ([string]$sealObj.manifestSha256).ToLowerInvariant()) {
        throw "CLEAN_ROOM_MANIFEST_TAMPERED: Sandbox clean-room-manifest.json hash mismatch against host trust seal (expected=$($sealObj.manifestSha256) actual=$actualManifestSha)"
    }

    $allowedSandboxRelSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$allowedSandboxRelSet.Add('clean-room-manifest.json')
    foreach ($ef in $ManifestObj.exportedFiles) {
        $rel = ([string]$ef.sandboxRelative).Replace('\', '/')
        [void]$allowedSandboxRelSet.Add($rel)
        $expectedFile = Join-Path $RootDir $rel
        if (-not (Test-Path -LiteralPath $expectedFile -PathType Leaf)) {
            throw "CLEAN_ROOM_EXPORTED_FILE_MISSING: $rel"
        }
        $actualHash = Get-Sha256Lower $expectedFile
        if ($actualHash -cne ([string]$ef.sha256).ToLowerInvariant()) {
            $tamperCode = if ($rel.StartsWith('specs/', [System.StringComparison]::OrdinalIgnoreCase)) { 'CLEAN_ROOM_SPEC_TAMPERED' } else { 'CLEAN_ROOM_EXPORTED_FILE_TAMPERED' }
            throw "${tamperCode}: $rel expected=$($ef.sha256) actual=$actualHash"
        }
    }

    $forbiddenSimpleSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($fc in $ManifestObj.forbiddenClasses) {
        $s = ([string]$fc)
        $dot = $s.LastIndexOf('.')
        $simple = if ($dot -ge 0) { $s.Substring($dot + 1) } else { $s }
        [void]$forbiddenSimpleSet.Add($simple)
    }

    # 检查非 output/ 区域绝不允许被偷塞任何未登记源码文件（含隐藏/点文件，防止隐藏注入绕过）
    foreach ($f in (Get-ChildItem -LiteralPath $RootDir -Recurse -File -Force)) {
        $rel = [IO.Path]::GetRelativePath($RootDir, $f.FullName).Replace('\', '/')
        if ($rel.StartsWith('output/', [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        if (-not $allowedSandboxRelSet.Contains($rel)) {
            throw "CLEAN_ROOM_UNAUTHORIZED_FILE_INJECTED: $rel"
        }
    }

    # 对 output/ 下生成的测试文件做第一道脚本级快速静态红线核验（含隐藏/点文件，回填编译期再叠加 JavaParser CleanRoomIsolationVerifier 深度 AST 门禁）
    $outputDir = Join-Path $RootDir 'output'
    $generatedTests = @(Get-ChildItem -LiteralPath $outputDir -Recurse -File -Force -Filter '*.java' -ErrorAction SilentlyContinue)
    foreach ($gt in $generatedTests) {
        $baseName = [IO.Path]::GetFileNameWithoutExtension($gt.Name)
        if ($forbiddenSimpleSet.Contains($baseName)) {
            throw "CLEAN_ROOM_OUTPUT_OVERWRITES_FORBIDDEN_IMPL: $($gt.FullName)"
        }
        $code = [IO.File]::ReadAllText($gt.FullName, [Text.Encoding]::UTF8)
        $codeNoCommentsOrStrings = Strip-JavaCommentsAndStrings -Code $code
        if ($codeNoCommentsOrStrings -match '\b(?:getDeclaredField|getDeclaredFields|getDeclaredMethod|getDeclaredMethods|getDeclaredConstructor|setAccessible|trySetAccessible|privateLookupIn)\s*\(') {
            throw "CLEAN_ROOM_REFLECTION_BACKDOOR_DETECTED: $($gt.FullName)"
        }
        $hasAssertionCall = $false
        foreach ($am in [regex]::Matches($codeNoCommentsOrStrings, '\b(?:assert[A-Za-z0-9_]*|fail)\s*\(')) {
            $prefixLen = [Math]::Min(64, $am.Index)
            $prefix = $codeNoCommentsOrStrings.Substring($am.Index - $prefixLen, $prefixLen)
            if ($prefix -match '(?:^|[\r\n;{}])\s*(?:(?:public|private|protected|static|final|abstract|default|synchronized|native)\s+)*(?:<[^{;]+>\s+)?(?:void|boolean|byte|short|char|int|long|float|double|[A-Z][A-Za-z0-9_<>\[\],?]*)\s+$') {
                continue
            }
            $hasAssertionCall = $true
            break
        }
        if (-not $hasAssertionCall) {
            throw "CLEAN_ROOM_VACUOUS_TEST_NO_ASSERTION: $($gt.FullName)"
        }
        foreach ($fc in $ManifestObj.forbiddenClasses) {
            $fcStr = [string]$fc
            $dot = $fcStr.LastIndexOf('.')
            $simple = if ($dot -ge 0) { $fcStr.Substring($dot + 1) } else { $fcStr }
            if ($codeNoCommentsOrStrings -match "\bnew\s+$([regex]::Escape($simple))\s*\(") {
                throw "CLEAN_ROOM_DIRECT_IMPL_INSTANTIATION: new $simple(...) in $($gt.FullName)"
            }
            if ($codeNoCommentsOrStrings -match "\b$([regex]::Escape($simple))\s*\.\s*class\b") {
                throw "CLEAN_ROOM_DIRECT_IMPL_CLASS_LITERAL: $simple.class in $($gt.FullName)"
            }
        }
    }
    return $generatedTests
}

$verifiedTests = Invoke-VerifyCleanRoom -RootDir $sandboxFull -ManifestObj $manifest

if ($Action -eq 'Verify') {
    Write-Output "CLEAN_ROOM_VERIFY_PASS: sandbox=$sandboxFull generatedJavaFiles=$($verifiedTests.Count)"
    exit 0
}

if ($Action -eq 'Harvest') {
    if ($verifiedTests.Count -eq 0) {
        throw "CLEAN_ROOM_HARVEST_EMPTY: No generated *.java test files found under $sandboxFull/output"
    }
    $outputDir = Join-Path $sandboxFull 'output'
    $harvested = [System.Collections.Generic.List[string]]::new()

    foreach ($gt in $verifiedTests) {
        $relOut = [IO.Path]::GetRelativePath($outputDir, $gt.FullName).Replace('\', '/')
        $destRel = ''
        if ($relOut -match '^(?:game|core|login|util|simulationclient)/src/test/java/.+\.java$') {
            $destRel = $relOut
        } elseif ($AllowAcceptanceSuiteHarvest -and $relOut -match '^game/src/main/java/cn/game/games/net/game/gm/acceptance/suites/[A-Za-z0-9_]+AcceptanceSuite\.java$') {
            $destRel = $relOut
        } elseif ($relOut -match '/src/main/java/') {
            throw "CLEAN_ROOM_HARVEST_FORBIDDEN_MAIN_TARGET: Refusing to harvest into production src/main/java path: $relOut"
        } else {
            # 若净室 output 下直接按 cn/game/... 包结构输出，默认归入 game/src/test/java/
            $destRel = "game/src/test/java/$relOut"
        }

        $destFull = [IO.Path]::GetFullPath((Join-Path $hostRoot $destRel))
        $hostPrefix = ([IO.Path]::GetFullPath($hostRoot)).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if (-not $destFull.StartsWith($hostPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "CLEAN_ROOM_HARVEST_PATH_ESCAPE: $destFull"
        }
        $destParent = Split-Path -Parent $destFull
        if ((Test-Path -LiteralPath $destFull -PathType Leaf) -and (-not $AllowOverwriteExisting.IsPresent)) {
            throw "CLEAN_ROOM_HARVEST_OVERWRITE_REFUSED: Target test file already exists ($destRel); pass -AllowOverwriteExisting explicitly to overwrite"
        }
        if (-not (Test-Path -LiteralPath $destParent -PathType Container)) {
            New-Item -ItemType Directory -Path $destParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $gt.FullName -Destination $destFull -Force
        $harvested.Add($destRel)
    }
    Write-Output "CLEAN_ROOM_HARVEST_PASS: count=$($harvested.Count) files=$($harvested -join ',')"
    exit 0
}
