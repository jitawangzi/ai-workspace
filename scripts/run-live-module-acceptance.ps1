#requires -Version 7.0
<#
.SYNOPSIS
    在真实服务器集群环境 (GameServer + CrossServer + LoginServer) 中运行一个或多个模块的双轨自动化验收套件。
    支持连接已运行的本地 GameServer/CrossServer，或加 -AutoStartServers 自动拉起所需服务节点（加 -AutoCompile 可先执行 Maven 编译），验收完成后仅停止本脚本新拉起的进程并清理过期运行日志目录。
#>
[CmdletBinding()]
param(
    [string[]]$ModuleId = @(),

    [ValidateSet('CONTRACT', 'MATRIX_SCAN', 'ALL')]
    [string]$Mode = 'ALL',

    [string]$CaseId = '',

    [int]$MaxMatrixRows = 2000,

    [uri]$GmConsoleUri = 'http://127.0.0.1:18080',

    [uri]$ApolloUri = 'http://127.0.0.1:9888',

    [string]$ApolloCluster = $(if (-not [string]::IsNullOrWhiteSpace($env:APOLLO_CLUSTER)) { $env:APOLLO_CLUSTER } else { 'SYQ' }),

    [string]$GmToken = '',

    [switch]$AutoStartServers,

    [switch]$ForceRestartServers,

    [switch]$AutoCompile,

    [switch]$IncludeLogin,

    [string[]]$ExpectedPanelFile = @(),

    [switch]$AllowPartial,

    [switch]$AllowWarnings,

    [string]$GameId = 'game_test',

    [string]$CrossId = 'cross_test',

    [string]$LoginId = 'login_test',

    [int]$StartupTimeoutSeconds = 120,

    [int]$RequestTimeoutSeconds = 300
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$hostRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $hostRoot '.ai-sop/scripts/hidden-process.ps1')

function Resolve-AcceptanceTargetFromSpec {
    <#
    .SYNOPSIS
        未显式传入 -ModuleId 时，从 $env:AI_SOP_SPEC_DIR/06_design_contract.md 解析结构化 acceptance-target 注释块。
    #>
    $specDir = [string]$env:AI_SOP_SPEC_DIR
    if ([string]::IsNullOrWhiteSpace($specDir) -or -not (Test-Path -LiteralPath $specDir -PathType Container)) {
        throw "LIVE_ACCEPTANCE_TARGET_SPEC_DIR_MISSING: 未显式传入 -ModuleId 且环境变量 AI_SOP_SPEC_DIR 未设置或目录不存在（'$specDir'）。请显式传入 -ModuleId，或通过 SOP Task Run -Profile live-acceptance 在含 06_design_contract.md 的功能任务中运行。"
    }
    $contractPath = Join-Path $specDir '06_design_contract.md'
    if (-not (Test-Path -LiteralPath $contractPath -PathType Leaf)) {
        throw "LIVE_ACCEPTANCE_CONTRACT_MISSING: 未找到设计契约文件 '$contractPath'，无法解析 acceptance-target。"
    }
    $rawLines = [System.IO.File]::ReadLines($contractPath)
    $cleanLines = [System.Collections.Generic.List[string]]::new()
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    foreach ($line in $rawLines) {
        if (-not $inFence) {
            if ($line -match '^\s{0,3}(`{3,}|~{3,})(.*)$') {
                $marker = $Matches[1]
                $info = $Matches[2]
                if ($marker[0] -eq '`' -and $info.Contains('`')) {
                    $cleanLines.Add($line)
                    continue
                }
                $inFence = $true
                $fenceChar = [string]$marker[0]
                $fenceLen = $marker.Length
                continue
            }
            $cleanLines.Add($line)
        } else {
            if ($line -match ('^\s{0,3}' + [regex]::Escape($fenceChar) + '{' + $fenceLen + ',}\s*$')) {
                $inFence = $false
                $fenceChar = ''
                $fenceLen = 0
            }
        }
    }
    if ($inFence) {
        throw "LIVE_ACCEPTANCE_UNCLOSED_MARKDOWN_FENCE: '$contractPath' 存在未闭合的 Markdown 代码围栏。"
    }
    $content = $cleanLines -join "`n"
    $content = [regex]::Replace($content, '(?<!`)(`+)(?!`)(?:[^`\r\n]+|(?!\1(?!`))(?>`+))*?(?<!`)\1(?!`)', '')
    $allMatches = [regex]::Matches($content, '(?s)<!--\s*acceptance-target:(.*?)-->')
    if ($allMatches.Count -gt 1) {
        throw "LIVE_ACCEPTANCE_TARGET_DUPLICATE: '$contractPath' 中存在 $($allMatches.Count) 个 acceptance-target 注释块，仅允许声明 1 个。"
    }
    $match = [regex]::Match($content, '<!--\s*acceptance-target:\s*(\{[^\r\n]*?\})\s*-->')
    if (-not $match.Success) {
        throw "LIVE_ACCEPTANCE_TARGET_BLOCK_MISSING: '$contractPath' 中未声明单行 <!-- acceptance-target: {`"moduleIds`":[...],`"expectedPanelFiles`":[...],`"includeLogin`":false} --> 块。"
    }
    $jsonText = $match.Groups[1].Value
    try {
        $parsed = ConvertFrom-Json -InputObject $jsonText -ErrorAction Stop
    } catch {
        throw "LIVE_ACCEPTANCE_TARGET_JSON_INVALID: '$contractPath' 中的 acceptance-target JSON 解析失败: $($_.Exception.Message)"
    }
    if ($null -eq $parsed -or $null -eq $parsed.PSObject.Properties['moduleIds'] -or $parsed.moduleIds -isnot [array]) {
        throw "LIVE_ACCEPTANCE_TARGET_MODULES_EMPTY: '$contractPath' 中的 acceptance-target 缺少必填数组字段 moduleIds。"
    }
    $modList = [System.Collections.Generic.List[string]]::new()
    foreach ($m in @($parsed.moduleIds)) {
        if ($m -isnot [string] -or [string]::IsNullOrWhiteSpace($m)) {
            throw "LIVE_ACCEPTANCE_TARGET_MODULES_INVALID: '$contractPath' 中的 moduleIds 必须为非空字符串数组。"
        }
        $modList.Add($m.Trim())
    }
    if ($modList.Count -eq 0) {
        throw "LIVE_ACCEPTANCE_TARGET_MODULES_EMPTY: '$contractPath' 中的 moduleIds 不能为空数组。"
    }

    if ($null -eq $parsed.PSObject.Properties['expectedPanelFiles'] -or $parsed.expectedPanelFiles -isnot [array]) {
        throw "LIVE_ACCEPTANCE_TARGET_PANELS_INVALID: '$contractPath' 中的 acceptance-target 缺少必填数组字段 expectedPanelFiles（无面板时显式声明 []）。"
    }
    $panelList = [System.Collections.Generic.List[string]]::new()
    foreach ($pf in @($parsed.expectedPanelFiles)) {
        if ($pf -isnot [string] -or [string]::IsNullOrWhiteSpace($pf)) {
            throw "LIVE_ACCEPTANCE_TARGET_PANELS_INVALID: '$contractPath' 中的 expectedPanelFiles 必须为非空字符串数组。"
        }
        $panelList.Add($pf.Trim())
    }

    if ($null -eq $parsed.PSObject.Properties['includeLogin'] -or $parsed.includeLogin -isnot [bool]) {
        throw "LIVE_ACCEPTANCE_TARGET_INCLUDE_LOGIN_INVALID: '$contractPath' 中的 acceptance-target 缺少必填布尔字段 includeLogin。"
    }
    $incLogin = [bool]$parsed.includeLogin

    return [pscustomobject]@{
        ContractPath       = $contractPath
        ModuleIds          = $modList.ToArray()
        ExpectedPanelFiles = $panelList.ToArray()
        IncludeLogin       = $incLogin
    }
}

$explicitModules = @($ModuleId | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($explicitModules.Count -eq 0) {
    $specTarget = Resolve-AcceptanceTargetFromSpec
    $ModuleId = $specTarget.ModuleIds
    if (-not $PSBoundParameters.ContainsKey('ExpectedPanelFile') -and $specTarget.ExpectedPanelFiles.Count -gt 0) {
        $ExpectedPanelFile = $specTarget.ExpectedPanelFiles
    }
    if (-not $PSBoundParameters.ContainsKey('IncludeLogin') -and $specTarget.IncludeLogin) {
        $IncludeLogin = $true
    }
    Write-Host ">>> 已从设计契约解析验收靶点 ($($specTarget.ContractPath)): moduleIds=[$($ModuleId -join ', ')], expectedPanelFiles=[$($ExpectedPanelFile -join ', ')], includeLogin=$IncludeLogin" -ForegroundColor Cyan
}

function Resolve-ModuleIdInt([string]$Raw) {
    $trimmed = $Raw.Trim()
    if ($trimmed.StartsWith('0x') -or $trimmed.StartsWith('0X')) {
        return [Convert]::ToInt32($trimmed.Substring(2), 16)
    }
    return [int]$trimmed
}

function Resolve-TargetModules([string[]]$RawModules) {
    $seen = [System.Collections.Generic.HashSet[int]]::new()
    $list = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($entry in $RawModules) {
        if ([string]::IsNullOrWhiteSpace($entry)) { continue }
        foreach ($token in ($entry -split ',')) {
            $trimmed = $token.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
            $idInt = Resolve-ModuleIdInt $trimmed
            if ($seen.Add($idInt)) {
                $list.Add(@{ Raw = $trimmed; Int = $idInt })
            }
        }
    }
    if ($list.Count -eq 0) {
        throw 'LIVE_ACCEPTANCE_MODULE_ID_EMPTY: 请至少传入一个有效的 -ModuleId（如 0x15 或 0x15,0x16）'
    }
    return ,$list
}

if (-not $AllowPartial) {
    if ($Mode -ne 'ALL') {
        throw "LIVE_ACCEPTANCE_PARTIAL_FORBIDDEN: 默认严格模式要求 -Mode ALL（当前为 $Mode），禁止半套跑绿 live-acceptance；如仅为临时排查单轨，请显式传入 -AllowPartial。"
    }
    if (-not [string]::IsNullOrWhiteSpace($CaseId)) {
        throw "LIVE_ACCEPTANCE_PARTIAL_FORBIDDEN: 默认严格模式禁止传入非空 -CaseId（'$CaseId'），防止单条用例跑绿全量门禁；如仅为临时重试单条，请显式传入 -AllowPartial。"
    }
}
if ($ForceRestartServers -and -not $AutoStartServers) {
    throw 'LIVE_ACCEPTANCE_INVALID_FLAGS: -ForceRestartServers 必须与 -AutoStartServers 一起传入，以防单独传入时跳过旧服重启。'
}

$targetModules = Resolve-TargetModules $ModuleId
$baseUri = $GmConsoleUri.AbsoluteUri.TrimEnd('/')
$suitesEndpoint = "$baseUri/gm-console/api/workbench/acceptance/suites"
$runEndpoint = "$baseUri/gm-console/api/workbench/acceptance/run"
$effectiveToken = if (-not [string]::IsNullOrWhiteSpace($GmToken)) {
    $GmToken.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($env:GM_OPS_TOKEN)) {
    $env:GM_OPS_TOKEN.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($env:GM_HTTP_OPS_TOKEN)) {
    $env:GM_HTTP_OPS_TOKEN.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($env:GM_HTTP_TOKEN)) {
    $env:GM_HTTP_TOKEN.Trim()
} else {
    ''
}
$requestHeaders = @{}
if ($effectiveToken) {
    $requestHeaders['X-GM-Token'] = $effectiveToken
}

function Get-LiveSuitesState {
    try {
        $resp = Invoke-RestMethod -Uri $suitesEndpoint -Method Get -Headers $requestHeaders -TimeoutSec 10
        if (-not $resp -or -not $resp.ok -or -not $resp.data -or $null -eq $resp.data.suites) {
            return @{ Reachable = $false; Suites = @() }
        }
        return @{ Reachable = $true; Suites = @($resp.data.suites) }
    } catch {
        return @{ Reachable = $false; Suites = @() }
    }
}

function Resolve-TargetSuiteMap([object[]]$Suites, [System.Collections.Generic.List[hashtable]]$Targets) {
    $map = @{}
    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($t in $Targets) {
        $found = $null
        foreach ($s in $Suites) {
            if ([int]$s.moduleId -eq $t.Int) {
                $found = $s
                break
            }
        }
        if ($found) {
            $map[$t.Int] = $found
        } else {
            $missing.Add($t.Raw)
        }
    }
    return @{ Map = $map; Missing = $missing }
}

function Get-AggregatedMissingServerTypes([hashtable]$SuiteMap) {
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($s in $SuiteMap.Values) {
        foreach ($mt in @($s.clusterTopology.missingServerTypes | Where-Object { $_ })) {
            [void]$set.Add([string]$mt)
        }
    }
    return @($set)
}

function Stop-ExistingTestNodes([string[]]$NodeIds) {
    $procs = Get-CimInstance Win32_Process -Filter "Name = 'java.exe'" -ErrorAction SilentlyContinue
    foreach ($p in $procs) {
        if (-not $p.CommandLine) { continue }
        foreach ($nid in $NodeIds) {
            if ($nid -and $p.CommandLine -match ("\b" + [regex]::Escape($nid) + "\b")) {
                Write-Host ">>> [-ForceRestartServers] 停止已有节点进程 [$nid] (PID=$($p.ProcessId))..." -ForegroundColor Yellow
                $procObj = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
                try {
                    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
                    if ($procObj) {
                        $null = $procObj.WaitForExit(15000)
                    }
                } finally {
                    if ($procObj) { $procObj.Dispose() }
                }
                break
            }
        }
    }
}

function Start-ClusterProcess([string]$App, [string]$NodeId, [string]$LogDir) {
    $libDir = if ($App -in @('game', 'cross')) {
        Join-Path $hostRoot 'game/target/lib'
    } else {
        Join-Path $hostRoot 'login/target/lib'
    }
    $libJars = if (Test-Path -LiteralPath $libDir -PathType Container) { @(Get-ChildItem -LiteralPath $libDir -Filter '*.jar' -File -ErrorAction SilentlyContinue) } else { @() }
    if ($libJars.Count -eq 0) {
        throw "LIVE_ACCEPTANCE_LIB_MISSING: 缺少运行时依赖目录或 JAR 为空 ($libDir)。请带 -AutoCompile 重新运行，或先执行 'mvn -B -DskipTests -pl game,login -am dependency:copy-dependencies'。"
    }
    $classpath = if ($App -in @('game', 'cross')) {
        "$hostRoot\game\target\classes;$hostRoot\util\target\classes;$hostRoot\core\target\classes;$hostRoot\protocol\target\classes;$hostRoot\game\target\lib\*"
    } else {
        "$hostRoot\login\target\classes;$hostRoot\util\target\classes;$hostRoot\core\target\classes;$hostRoot\protocol\target\classes;$hostRoot\game\target\classes;$hostRoot\login\target\lib\*"
    }
    $appId = $App
    $mainClass = switch ($App) {
        'game'  { 'cn.game.games.net.game.GameServer' }
        'cross' { 'cn.game.games.net.cross.CrossServer' }
        'login' { 'cn.game.login.LoginServer' }
    }
    $workDir = Join-Path $LogDir "work-$App"
    [IO.Directory]::CreateDirectory($workDir) | Out-Null
    $outLog = Join-Path $LogDir "$App.stdout.log"
    $errLog = Join-Path $LogDir "$App.stderr.log"
    $metaFolder = Join-Path (Split-Path -Parent $hostRoot) 'configs/Server'
    $apolloMeta = $ApolloUri.AbsoluteUri.TrimEnd('/')
    $javaArgs = @(
        "-Dapp.id=$appId",
        '-Denv=dev',
        "-Dapollo.cluster=$ApolloCluster",
        "-Dapollo.configService=$apolloMeta",
        "-Ddev_meta=$apolloMeta",
        "-DSEVER_PATH=$workDir",
        '-DdefaultNetworkIp=127.0.0.1',
        '-Dserver.run.mode=test',
        "-Dworkspace=$hostRoot",
        "-Dmetafolder=$metaFolder",
        '-Dfile.encoding=UTF-8',
        '--add-opens=java.base/java.lang=ALL-UNNAMED',
        '--add-opens=java.base/java.util=ALL-UNNAMED',
        '-Dio.netty.tryReflectionSetAccessible=true',
        '-Dzookeeper.clientCnxnSocket=org.apache.zookeeper.ClientCnxnSocketNetty'
    )
    if ($App -eq 'game') {
        $panelsDir = Join-Path $hostRoot 'gm-console/panels'
        $javaArgs += "-Dgm.http.panelsDir=$panelsDir"
    }
    $javaArgs += @(
        '-cp', $classpath,
        $mainClass,
        $NodeId
    )
    Write-Host ">>> 启动真实服务节点 [$App : $NodeId] (日志: $outLog)..." -ForegroundColor Cyan
    return Start-AiSopHiddenProcess -FilePath 'java' -ArgumentList $javaArgs -WorkingDirectory $workDir -RedirectStandardOutput $outLog -RedirectStandardError $errLog -CloseStandardInput -Label "live-acceptance-$App" -PassThru
}

function Assert-PortAvailable([int]$Port) {
    $listeners = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) {
        return
    }
    $owningPids = @($listeners | Select-Object -ExpandProperty OwningProcess -Unique)
    $details = foreach ($pidVal in $owningPids) {
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId = $pidVal" -ErrorAction SilentlyContinue
        if ($proc) {
            "PID=$pidVal ($($proc.Name): $($proc.CommandLine))"
        } else {
            "PID=$pidVal"
        }
    }
    throw "LIVE_ACCEPTANCE_PORT_CONFLICT: 端口 $Port 仍被非受管进程占用 [$($details -join '; ')]，已阻断启动以防命中旧进程代码。请先停止该进程或传入匹配的服务节点 ID。"
}

function Resolve-ExpectedPanelFiles([string[]]$RawPanels) {
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $RawPanels) {
        if ([string]::IsNullOrWhiteSpace($entry)) { continue }
        foreach ($token in ($entry -split ',')) {
            $trimmed = $token.Trim()
            if (-not [string]::IsNullOrWhiteSpace($trimmed) -and $seen.Add($trimmed)) {
                $list.Add($trimmed)
            }
        }
    }
    return @($list)
}

function Test-ExpectedPanelVisible([string]$BaseUri, [hashtable]$Headers, [string[]]$PanelFileNames) {
    if (-not $PanelFileNames -or $PanelFileNames.Count -eq 0) { return }
    $panelsEndpoint = "$BaseUri/gm-console/api/panels"
    $resp = Invoke-RestMethod -Uri $panelsEndpoint -Method Get -Headers $Headers -TimeoutSec 15
    if (-not $resp -or -not $resp.ok -or $null -eq $resp.data) {
        throw "LIVE_ACCEPTANCE_PANEL_API_FAILED: 查询 $panelsEndpoint 失败"
    }
    $missingPanels = [System.Collections.Generic.List[string]]::new()
    $unreadablePanels = [System.Collections.Generic.List[string]]::new()
    $foundSummaries = [System.Collections.Generic.List[string]]::new()
    foreach ($panelFileName in $PanelFileNames) {
        $matched = @($resp.data | Where-Object { $_.file -eq $panelFileName -and $_.hasMetadata -eq $true })
        if ($matched.Count -eq 0) {
            $missingPanels.Add($panelFileName)
            continue
        }
        $panelHtmlUri = "$BaseUri/gm-console/panels/$([Uri]::EscapeDataString($panelFileName))"
        try {
            $htmlResp = Invoke-WebRequest -Uri $panelHtmlUri -Method Get -Headers $Headers -TimeoutSec 15 -UseBasicParsing
            if ([int]$htmlResp.StatusCode -ne 200 -or [string]::IsNullOrWhiteSpace([string]$htmlResp.Content) -or ([string]$htmlResp.Content -notmatch '@gm-panel')) {
                $unreadablePanels.Add("$panelFileName (HTTP $([int]$htmlResp.StatusCode), 内容异常)")
                continue
            }
        } catch {
            $unreadablePanels.Add("$panelFileName ($($_.Exception.Message))")
            continue
        }
        $foundSummaries.Add("$panelFileName ($($matched[0].title))")
    }
    if ($missingPanels.Count -gt 0) {
        throw "LIVE_ACCEPTANCE_PANEL_NOT_VISIBLE: 真实服已就绪但未扫描到业务测试页 [$($missingPanels -join ', ')]（请确认文件位于 gm-console/panels/ 且顶部包含合法 @gm-panel 元数据）。"
    }
    if ($unreadablePanels.Count -gt 0) {
        throw "LIVE_ACCEPTANCE_PANEL_CONTENT_UNREADABLE: 业务测试页目录可见但 GET /gm-console/panels/<file> 加载失败 [$($unreadablePanels -join '; ')]。"
    }
    Write-Host ">>> 业务测试页热加载可见性与 HTML 渲染接口核验通过: $($foundSummaries -join '; ')" -ForegroundColor Green
}

function Remove-OldRuntimeDirs([string]$RuntimeRoot, [string]$KeepPath, [int]$KeepCount = 5) {
    if (-not (Test-Path -LiteralPath $RuntimeRoot -PathType Container)) { return }
    try {
        $dirs = @(Get-ChildItem -LiteralPath $RuntimeRoot -Filter 'run-*' -Directory | Sort-Object CreationTimeUtc -Descending)
        $kept = 0
        foreach ($d in $dirs) {
            if ($d.FullName -eq $KeepPath -or $kept -lt $KeepCount) {
                $kept++
                continue
            }
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}

$expectedPanelList = Resolve-ExpectedPanelFiles $ExpectedPanelFile
$spawnedProcesses = [System.Collections.Generic.List[object]]::new()
$pGame = $null
$pLogin = $null
$runtimeRoot = Join-Path $hostRoot '.ai-workspace/.runtime/live-acceptance'
$runtimeLogDir = Join-Path $runtimeRoot ("run-" + [guid]::NewGuid().ToString('N').Substring(0, 8))

try {
    if ($AutoCompile) {
        Write-Host ">>> [-AutoCompile] 编译最新服务端代码 (protocol, util, core, game, login)..." -ForegroundColor Cyan
        Push-Location $hostRoot
        try {
            & mvn -B '-DskipTests' -pl protocol,util,core,game,login -am compile
            if ($LASTEXITCODE -ne 0) {
                throw "LIVE_ACCEPTANCE_COMPILE_FAILED: mvn compile exited with code $LASTEXITCODE"
            }
            $needLibModules = [System.Collections.Generic.List[string]]::new()
            $libCheckModules = if ($IncludeLogin) { @('game', 'login') } else { @('game') }
            foreach ($lm in $libCheckModules) {
                $lmLib = Join-Path $hostRoot "$lm/target/lib"
                $lmJars = if (Test-Path -LiteralPath $lmLib -PathType Container) { @(Get-ChildItem -LiteralPath $lmLib -Filter '*.jar' -File -ErrorAction SilentlyContinue) } else { @() }
                if ($lmJars.Count -eq 0) {
                    $needLibModules.Add($lm)
                }
            }
            if ($needLibModules.Count -gt 0) {
                $plArg = $needLibModules -join ','
                Write-Host ">>> [-AutoCompile] 检测到运行时依赖目录缺失/为空 ($plArg)，补齐 dependency:copy-dependencies..." -ForegroundColor Cyan
                & mvn -B '-DskipTests' -pl $plArg -am dependency:copy-dependencies
                if ($LASTEXITCODE -ne 0) {
                    throw "LIVE_ACCEPTANCE_COPY_DEPS_FAILED: mvn dependency:copy-dependencies exited with code $LASTEXITCODE"
                }
            }
        } finally {
            Pop-Location
        }
    }
    if ($AutoStartServers -and $ForceRestartServers) {
        Stop-ExistingTestNodes @($GameId, $CrossId, $LoginId)
        Start-Sleep -Seconds 2
        Assert-PortAvailable -Port $GmConsoleUri.Port
    }

    $suitesState = Get-LiveSuitesState
    if ($suitesState.Reachable) {
        if ($AutoCompile -and -not $ForceRestartServers) {
            throw "LIVE_ACCEPTANCE_STALE_SERVER_RUNNING: 指定了 -AutoCompile 且本机 $($GmConsoleUri.Authority) 已有服务运行，但未传 -ForceRestartServers；已阻断执行以防连到旧字节码进程。"
        }
        $resolved = Resolve-TargetSuiteMap $suitesState.Suites $targetModules
        if ($resolved.Missing.Count -gt 0) {
            throw "LIVE_ACCEPTANCE_SUITE_NOT_REGISTERED: GameServer 已在线 ($suitesEndpoint)，但以下模块未在 ModuleAcceptanceEngine 注册: [$($resolved.Missing -join ', ')]"
        }
        $suiteMap = $resolved.Map
    } elseif ($AutoStartServers) {
        [IO.Directory]::CreateDirectory($runtimeLogDir) | Out-Null
        $pGame = Start-ClusterProcess -App 'game' -NodeId $GameId -LogDir $runtimeLogDir
        $spawnedProcesses.Add($pGame)
        if ($IncludeLogin) {
            $pLogin = Start-ClusterProcess -App 'login' -NodeId $LoginId -LogDir $runtimeLogDir
            $spawnedProcesses.Add($pLogin)
        }

        $suiteMap = $null
        $deadline = [DateTimeOffset]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        while ([DateTimeOffset]::UtcNow -lt $deadline) {
            if ($pGame.HasExited) {
                throw "LIVE_ACCEPTANCE_GAME_EARLY_EXIT: GameServer 进程异常退出 (exitCode=$($pGame.ExitCode))，请检查 $runtimeLogDir\game.stderr.log"
            }
            $suitesState = Get-LiveSuitesState
            if ($suitesState.Reachable) {
                $resolved = Resolve-TargetSuiteMap $suitesState.Suites $targetModules
                if ($resolved.Missing.Count -gt 0) {
                    throw "LIVE_ACCEPTANCE_SUITE_NOT_REGISTERED: GameServer 启动就绪，但以下模块未在 ModuleAcceptanceEngine 注册: [$($resolved.Missing -join ', ')]"
                }
                $suiteMap = $resolved.Map
                break
            }
            Start-Sleep -Seconds 1
        }
        if (-not $suiteMap) {
            throw "LIVE_ACCEPTANCE_SERVER_UNREACHABLE: 等待 ${StartupTimeoutSeconds}s 后仍无法连接 $suitesEndpoint（GameServer 未就绪，请检查 $runtimeLogDir\game.stderr.log）。"
        }
    } else {
        throw "LIVE_ACCEPTANCE_SERVER_UNREACHABLE: 无法连接 $suitesEndpoint。请确认 GameServer 已启动且包含最新编译的套件代码（或传入 -AutoStartServers）。"
    }

    $missingTypes = Get-AggregatedMissingServerTypes $suiteMap
    if (($missingTypes -contains 'Cross') -and $AutoStartServers) {
        [IO.Directory]::CreateDirectory($runtimeLogDir) | Out-Null
        $pCross = Start-ClusterProcess -App 'cross' -NodeId $CrossId -LogDir $runtimeLogDir
        $spawnedProcesses.Add($pCross)

        $crossOutLog = Join-Path $runtimeLogDir 'cross.stdout.log'
        $crossErrLog = Join-Path $runtimeLogDir 'cross.stderr.log'
        $crossDeadline = [DateTimeOffset]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        while ([DateTimeOffset]::UtcNow -lt $crossDeadline) {
            if ($pGame -and $pGame.HasExited) {
                throw "LIVE_ACCEPTANCE_GAME_EARLY_EXIT: 等待 CrossServer 期间 GameServer 异常退出 (exitCode=$($pGame.ExitCode))，请检查 $runtimeLogDir\game.stderr.log"
            }
            if ($pCross.HasExited) {
                throw "LIVE_ACCEPTANCE_CROSS_EARLY_EXIT: CrossServer 进程异常退出 (exitCode=$($pCross.ExitCode))，请检查 $crossErrLog"
            }
            $crossBootDone = ((Test-Path -LiteralPath $crossErrLog) -and ((Get-Content -LiteralPath $crossErrLog -Raw -ErrorAction SilentlyContinue) -match 'Cross Server startup complete')) -or
                             ((Test-Path -LiteralPath $crossOutLog) -and ((Get-Content -LiteralPath $crossOutLog -Raw -ErrorAction SilentlyContinue) -match '跨服\[.+\]启动成功'))
            if ($crossBootDone) {
                $suitesState = Get-LiveSuitesState
                if ($suitesState.Reachable) {
                    $suiteMap = (Resolve-TargetSuiteMap $suitesState.Suites $targetModules).Map
                    $missingTypes = Get-AggregatedMissingServerTypes $suiteMap
                    if ($missingTypes -notcontains 'Cross') {
                        break
                    }
                }
            }
            Start-Sleep -Seconds 1
        }
    }

    if (($missingTypes -contains 'Login') -and $AutoStartServers) {
        if ($null -eq $pLogin -or $pLogin.HasExited) {
            [IO.Directory]::CreateDirectory($runtimeLogDir) | Out-Null
            $pLogin = Start-ClusterProcess -App 'login' -NodeId $LoginId -LogDir $runtimeLogDir
            $spawnedProcesses.Add($pLogin)
        } else {
            Write-Host ">>> 复用已由 -IncludeLogin 拉起的 LoginServer (PID=$($pLogin.Id))，等待注册就绪..." -ForegroundColor Cyan
        }

        $loginDeadline = [DateTimeOffset]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        while ([DateTimeOffset]::UtcNow -lt $loginDeadline) {
            if ($pGame -and $pGame.HasExited) {
                throw "LIVE_ACCEPTANCE_GAME_EARLY_EXIT: 等待 LoginServer 期间 GameServer 异常退出 (exitCode=$($pGame.ExitCode))，请检查 $runtimeLogDir\game.stderr.log"
            }
            if ($pLogin.HasExited) {
                throw "LIVE_ACCEPTANCE_LOGIN_EARLY_EXIT: LoginServer 进程异常退出 (exitCode=$($pLogin.ExitCode))，请检查 $runtimeLogDir\login.stderr.log"
            }
            $suitesState = Get-LiveSuitesState
            if ($suitesState.Reachable) {
                $suiteMap = (Resolve-TargetSuiteMap $suitesState.Suites $targetModules).Map
                $missingTypes = Get-AggregatedMissingServerTypes $suiteMap
                if ($missingTypes -notcontains 'Login') {
                    break
                }
            }
            Start-Sleep -Seconds 1
        }
    }

    if ($missingTypes.Count -gt 0) {
        throw "LIVE_ACCEPTANCE_CLUSTER_NOT_READY: 真实集群缺少活跃服务节点 [$($missingTypes -join ', ')]。请先启动对应服务（如 CrossServer）或传入 -AutoStartServers。"
    }

    if ($expectedPanelList.Count -gt 0) {
        Test-ExpectedPanelVisible -BaseUri $baseUri -Headers $requestHeaders -PanelFileNames $expectedPanelList
    }

    $overallFailures = [System.Collections.Generic.List[string]]::new()
    $blockingWarningPattern = '^(?:UNCOVERED_BRANCH:|CLUSTER_TOPOLOGY_MISSING:|MATRIX_TRUNCATED:|MATRIX_EMPTY:)|抛出异常|熔断器'

    foreach ($t in $targetModules) {
        $suiteSummary = $suiteMap[$t.Int]
        Write-Host ">>> 集群拓扑核验通过 [$($t.Raw) - $($suiteSummary.title)]: $($suiteSummary.clusterTopology | ConvertTo-Json -Compress)" -ForegroundColor Green

        $reqBody = @{
            moduleId           = $t.Int
            mode               = $Mode
            caseId             = $CaseId
            maxMatrixRows      = $MaxMatrixRows
            requireLiveCluster = $true
        } | ConvertTo-Json -Compress

        Write-Host ">>> 触发真实服务器进程内双轨验收: moduleId=$($t.Raw) ($($suiteSummary.title)), mode=$Mode ..." -ForegroundColor Cyan
        $runResp = Invoke-RestMethod -Uri $runEndpoint -Method Post -Headers $requestHeaders -ContentType 'application/json; charset=utf-8' -Body $reqBody -TimeoutSec $RequestTimeoutSeconds

        if (-not $runResp -or -not $runResp.ok -or -not $runResp.data) {
            $errMsg = if ($runResp) { ($runResp | ConvertTo-Json -Compress) } else { 'EMPTY_RESPONSE' }
            throw "LIVE_ACCEPTANCE_RUN_FAILED [$($t.Raw)]: $errMsg"
        }

        $report = if ($runResp.data.report) { $runResp.data.report } else { $runResp.data }
        Write-Output ("LIVE_ACCEPTANCE_REPORT: " + ($report | ConvertTo-Json -Depth 10 -Compress))

        $moduleIssues = [System.Collections.Generic.List[string]]::new()
        if (-not $report.success -or [int]$report.failedCases -gt 0) {
            $moduleIssues.Add("success=$($report.success), failedCases=$($report.failedCases)")
        }
        if ($report.statusCounts) {
            foreach ($k in @('provisionFailed', 'fixtureDefect', 'sutFailure', 'assertionFailed')) {
                if ([int]$report.statusCounts.$k -gt 0) {
                    $moduleIssues.Add("statusCounts.$k=$($report.statusCounts.$k)")
                }
            }
        }
        if (-not $report.clusterTopology -or -not $report.clusterTopology.liveServerRuntime -or -not $report.clusterTopology.ready) {
            $moduleIssues.Add("clusterTopology.liveServerRuntime=$($report.clusterTopology.liveServerRuntime), ready=$($report.clusterTopology.ready)")
        }
        if ($report.PSObject.Properties.Name -contains 'hasUncoveredBranches' -and [bool]$report.hasUncoveredBranches) {
            $moduleIssues.Add("hasUncoveredBranches=true")
        }
        if ($report.PSObject.Properties.Name -contains 'matrixEmpty' -and [bool]$report.matrixEmpty -and $Mode -ne 'CONTRACT') {
            $moduleIssues.Add("matrixEmpty=true")
        }
        if (-not $AllowWarnings -and $report.PSObject.Properties.Name -contains 'strictSuccess' -and -not [bool]$report.strictSuccess) {
            $moduleIssues.Add("strictSuccess=$($report.strictSuccess)")
        }
        if (-not $AllowWarnings -and $report.warnings) {
            $blockingWarnings = @($report.warnings | Where-Object { [string]$_ -match $blockingWarningPattern })
            if ($blockingWarnings.Count -gt 0) {
                $moduleIssues.Add("blockingWarnings=[$($blockingWarnings -join '; ')]")
            }
        }

        if ($moduleIssues.Count -gt 0) {
            $msg = "模块 $($t.Raw) [$($report.title)] 真实服验收未达标: total=$($report.totalCases), passed=$($report.passedCases), $($moduleIssues -join '; ')"
            Write-Host ">>> [FAILED] $msg" -ForegroundColor Red
            $overallFailures.Add($msg)
        } else {
            Write-Host ">>> [PASSED] 模块 $($t.Raw) [$($report.title)] 真实服双轨验收全部通过: total=$($report.totalCases), passed=$($report.passedCases), elapsed=$($report.elapsedMs)ms" -ForegroundColor Green
        }
    }

    if ($overallFailures.Count -gt 0) {
        Write-Host ">>> [SUMMARY FAILED] 共 $($overallFailures.Count)/$($targetModules.Count) 个模块验收失败" -ForegroundColor Red
        exit 1
    }

    Write-Host ">>> [SUMMARY PASSED] 全部 $($targetModules.Count) 个模块真实服双轨验收均已严格通过" -ForegroundColor Green
    exit 0
} finally {
    foreach ($proc in $spawnedProcesses) {
        if ($null -ne $proc) {
            try {
                if (-not $proc.HasExited) {
                    Write-Host ">>> 停止本轮自动拉起的服务进程 PID=$($proc.Id)..." -ForegroundColor DarkGray
                }
                $proc.Dispose()
            } catch {}
        }
    }
    Remove-OldRuntimeDirs -RuntimeRoot $runtimeRoot -KeepPath $runtimeLogDir -KeepCount 5
}
