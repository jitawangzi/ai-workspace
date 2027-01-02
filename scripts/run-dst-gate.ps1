#requires -Version 7.0
<#
.SYNOPSIS
    SOP 第四阶段单 JVM 确定性仿真平台（DST）、并发模型检查与跨服 Quint 形式化协议门禁统一入口。
.DESCRIPTION
    1. 无参默认模式（SOP Profile `dst-gate`）：先全量编译生产代码，再通过 `.ai-stack/scripts/run-jvm-tests.ps1`
       运行 `DeterministicSimulationPlatformTest`、`SwarmAndExhaustiveFaultTest`、`ActorEvictionAndSnapshotCompatTest` 与 `ZeroBugBatchDDstAndCompatRegressionTest` 并逐方法核对 `test-suites/dst-gate.json`，随后校验平台
       `06_design_contract.md` 的 `dst-target`/`quint-spec` 与跨服形式化规约 `.qnt`；
    2. 一键单种子精确重放：传入 `-Seed <64位整型>` 时自动透传 `-Ddst.replay.seed=<Seed>`（或目标契约声明的 `replayProperty`）；
    3. 业务特性模式：传入 `-Feature <FeatureName>` 时解析 `.ai-specs/features/<FeatureName>/06_design_contract.md` 中的
       `<!-- dst-target: {...} -->` 与可选 `<!-- quint-spec: {...} -->` 并驱动对应 DST 测试套件。
.PARAMETER Seed
    可选 64 位整数种子；用于一键精确重放历史失败种子。
.PARAMETER Feature
    可选功能目录名；留空或传 DeterministicSimulationPlatform 时执行平台标杆全集。
.PARAMETER RequireCli
    强制要求本机安装可执行 `quint` CLI，缺失时按 Fail-Closed 非零失败退出。
.PARAMETER SkipCompile
    跳过前置 `mvn -B '-DskipTests' compile`（仅用于已刚刚完成生产编译的快速本地重放）。
.PARAMETER SkipQuint
    跳过末尾 `check-quint-spec.ps1` 校验（默认 `$false` 保证单跑不漏检；供 `run-t4-zero-bug-gate.ps1` 已有独立 Quint 门禁步骤时传入以避免重复执行）。
#>
[CmdletBinding()]
param(
    [string]$Seed = '',
    [string]$Feature = '',
    [string]$ContractPath = '',
    [switch]$RequireCli,
    [switch]$SkipCompile,
    [switch]$SkipQuint
)

$ErrorActionPreference = 'Stop'
$aiRoot = Split-Path -Parent $PSScriptRoot
$hostRoot = Split-Path -Parent $aiRoot

function Strip-MarkdownCodeBlocks([string]$Text) {
    $lines = $Text -split "`r?`n"
    $clean = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $lines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})(.*)$') {
                $marker = $Matches[1]
                $info = $Matches[2]
                if ($marker[0] -eq '`' -and $info.Contains('`')) {
                    $clean.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = [string]$marker[0]
                $fenceLen = $marker.Length
                continue
            }
            $clean.Add($line)
        } else {
            $closePattern = '^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$'
            if ($line -match $closePattern) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) { throw "DST_UNCLOSED_MARKDOWN_FENCE: Unclosed Markdown code fence detected in design contract" }
    $joined = $clean -join "`n"
    return [regex]::Replace($joined, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
}

$parsedSeed = [long]0
$hasSeed = $false
if (-not [string]::IsNullOrWhiteSpace($Seed)) {
    if (-not [long]::TryParse($Seed.Trim(), [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSeed)) {
        throw "INVALID_DST_SEED: -Seed '$Seed' must be a valid signed 64-bit integer"
    }
    $hasSeed = $true
}

if (-not [string]::IsNullOrWhiteSpace($Feature) -and ($Feature -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$')) {
    throw "INVALID_DST_FEATURE_NAME: -Feature '$Feature' must be a single alphanumeric feature directory name without path separators"
}

# 在 Push-Location $hostRoot 之前按调用方工作目录解析相对 -ContractPath，避免非仓库根调用时路径错位
$preResolvedContractPath = ''
if (-not [string]::IsNullOrWhiteSpace($ContractPath)) {
    $preResolvedContractPath = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ContractPath))
}

Push-Location $hostRoot
try {
    if (-not $SkipCompile.IsPresent) {
        Write-Host '[dst-gate] 执行全工程生产代码编译...'
        & mvn -B '-DskipTests' compile
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    $isDefaultPlatform = [string]::IsNullOrWhiteSpace($ContractPath) -and ([string]::IsNullOrWhiteSpace($Feature) -or ($Feature -ieq 'DeterministicSimulationPlatform'))
    if ($isDefaultPlatform) {
        $contractPath = Join-Path $hostRoot '.ai-specs/features/DeterministicSimulationPlatform/06_design_contract.md'
        Write-Host '[dst-gate] 校验平台设计契约与 dst-target / quint-spec 元数据...'
        & pwsh -NoProfile -File './.ai-workspace/scripts/check-design-contract.ps1' `
            -ContractPath $contractPath `
            -StrictStructuredTables
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }

        $defaultDstSuiteJson = Join-Path $aiRoot 'context/test-suites/dst-gate.json'
        if (-not (Test-Path -LiteralPath $defaultDstSuiteJson -PathType Leaf)) {
            throw "DST_GATE_EXPECTED_SUITE_MISSING: Missing required platform suite manifest: $defaultDstSuiteJson"
        }
        $jvmParams = @{
            Project           = 'game'
            Test              = 'DeterministicSimulationPlatformTest,SwarmAndExhaustiveFaultTest,ActorEvictionAndSnapshotCompatTest,ZeroBugBatchDDstAndCompatRegressionTest,ZeroBugR2BatchDDstAndCompatRegressionTest,ZeroBugR3DstAndCompatRegressionTest,ZeroBugR4DstAndCompatRegressionTest'
            ExpectedTestsFile = './.ai-workspace/context/test-suites/dst-gate.json'
        }
        if ($hasSeed) {
            Write-Host "[dst-gate] 启用单种子精确重放: -Ddst.replay.seed=$parsedSeed -Ddst.seed=$parsedSeed"
            $jvmParams['ExtraArgs'] = @("-Ddst.replay.seed=$parsedSeed", "-Ddst.seed=$parsedSeed")
        }
        $global:LASTEXITCODE = 0
        & './.ai-stack/scripts/run-jvm-tests.ps1' @jvmParams
        if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }

        if (-not $SkipQuint.IsPresent) {
            $quintArgs = @(
                '-NoProfile',
                '-File', './.ai-workspace/scripts/check-quint-spec.ps1',
                '-ContractPath', $contractPath
            )
            if ($RequireCli.IsPresent) {
                $quintArgs += '-RequireCli'
            }
            & pwsh @quintArgs
            if ($LASTEXITCODE -ne 0) {
                exit $LASTEXITCODE
            }
        }

        Write-Output "DST_GATE_PASS: mode=platform seed=$(if ($hasSeed) { $parsedSeed } else { 'ALL' })"
        exit 0
    }

    if (-not [string]::IsNullOrWhiteSpace($preResolvedContractPath)) {
        $featureContract = $preResolvedContractPath
        if (-not (Test-Path -LiteralPath $featureContract -PathType Leaf)) {
            throw "DST_CONTRACT_NOT_FOUND: Specified contract path does not exist: '$featureContract'"
        }
    } else {
        $featuresRoot = [IO.Path]::GetFullPath((Join-Path $hostRoot '.ai-specs/features')).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        $featureContract = [IO.Path]::GetFullPath((Join-Path $hostRoot ".ai-specs/features/$Feature/06_design_contract.md"))
        if (-not $featureContract.StartsWith($featuresRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw "INVALID_DST_FEATURE_PATH: resolved contract '$featureContract' escapes .ai-specs/features"
        }
    }
    & pwsh -NoProfile -File './.ai-workspace/scripts/check-design-contract.ps1' `
        -ContractPath $featureContract `
        -StrictStructuredTables
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }

    $stripped = Strip-MarkdownCodeBlocks -Text ([IO.File]::ReadAllText($featureContract, [Text.Encoding]::UTF8))
    $dstMatch = [regex]::Match($stripped, '(?s)<!--\s*dst-target:(.*?)-->')
    if (-not $dstMatch.Success) {
        throw "DST_TARGET_MISSING: No <!-- dst-target: {...} --> declared in $featureContract"
    }
    $dstMeta = ConvertFrom-Json -InputObject ($dstMatch.Groups[1].Value.Trim()) -ErrorAction Stop
    $suiteClass = [string]$dstMeta.suiteClass
    $replayProp = [string]$dstMeta.replayProperty

    $featureJvmParams = @{
        Project = 'game'
        Test    = $suiteClass
    }
    $extraProps = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $dstMeta.PSObject.Properties['defaultSeeds'] -and [int]$dstMeta.defaultSeeds -gt 0) {
        $extraProps.Add("-Ddst.defaultSeeds=$([int]$dstMeta.defaultSeeds)")
    }
    if ($null -ne $dstMeta.PSObject.Properties['crossRpcSeeds'] -and [int]$dstMeta.crossRpcSeeds -gt 0) {
        $extraProps.Add("-Ddst.crossRpcSeeds=$([int]$dstMeta.crossRpcSeeds)")
    }
    if ($null -ne $dstMeta.PSObject.Properties['lincheckTargetClasses'] -and $null -ne $dstMeta.lincheckTargetClasses -and $dstMeta.lincheckTargetClasses.Count -gt 0) {
        $extraProps.Add("-Ddst.lincheckTargetClasses=$($dstMeta.lincheckTargetClasses -join ',')")
    }
    if ($hasSeed) {
        $extraProps.Add("-D${replayProp}=$parsedSeed")
        if ($replayProp -ne 'dst.seed') { $extraProps.Add("-Ddst.seed=$parsedSeed") }
        Write-Host "[dst-gate] 启用单种子精确重放: $($extraProps -join ' ')"
    }
    if ($extraProps.Count -gt 0) { $featureJvmParams['ExtraArgs'] = $extraProps.ToArray() }
    $global:LASTEXITCODE = 0
    & './.ai-stack/scripts/run-jvm-tests.ps1' @featureJvmParams
    if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }

    $quintMatch = [regex]::Match($stripped, '(?s)<!--\s*quint-spec:(.*?)-->')
    if ($quintMatch.Success -and -not $SkipQuint.IsPresent) {
        $quintArgs = @(
            '-NoProfile',
            '-File', './.ai-workspace/scripts/check-quint-spec.ps1',
            '-ContractPath', $featureContract
        )
        if ($RequireCli.IsPresent) {
            $quintArgs += '-RequireCli'
        }
        & pwsh @quintArgs
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }

    Write-Output "DST_GATE_PASS: mode=feature feature=$Feature suite=$suiteClass seed=$(if ($hasSeed) { $parsedSeed } else { 'ALL' })"
    exit 0
} finally {
    Pop-Location
}
