#requires -Version 7.0
# 验证 run-stateful-pbt.ps1 参数校验、默认/靶向模式参数透传（含 -ExpectedTestsFile）及非零退出码传播。
$ErrorActionPreference = 'Stop'

$hostRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $hostRoot '.ai-sop/scripts/path-identity.ps1')

function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$fixture = Join-Path ([IO.Path]::GetTempPath()) ('stateful-pbt-tests-' + [guid]::NewGuid().ToString('N'))
$savedPath = $env:PATH
try {
    $fakeBin = Join-Path $fixture 'bin'
    $fakeHost = Join-Path $fixture 'host'
    $fakeAiScripts = Join-Path $fakeHost '.ai-workspace/scripts'
    $fakeStackScripts = Join-Path $fakeHost '.ai-stack/scripts'
    [IO.Directory]::CreateDirectory($fakeBin) | Out-Null
    [IO.Directory]::CreateDirectory($fakeAiScripts) | Out-Null
    [IO.Directory]::CreateDirectory($fakeStackScripts) | Out-Null

    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'run-stateful-pbt.ps1') -Destination (Join-Path $fakeAiScripts 'run-stateful-pbt.ps1')

    # 跨平台 Mock mvn，避免真实调用 Maven，同时兼容 Windows 与 Linux/macOS 的 PowerShell 7
    if ($IsWindows) {
        [IO.File]::WriteAllText((Join-Path $fakeBin 'mvn.cmd'), "@echo off`r`necho MOCK_MVN %*`r`nexit /b 0`r`n")
    } else {
        $mvnPath = Join-Path $fakeBin 'mvn'
        [IO.File]::WriteAllText($mvnPath, "#!/usr/bin/env sh`necho `"MOCK_MVN `$*`"`nexit 0`n")
        & chmod +x $mvnPath
    }
    $env:PATH = "$fakeBin$([IO.Path]::PathSeparator)$savedPath"

    $mockJvmRunner = @'
param(
    [string]$Project = '',
    [string]$Test = '',
    [string]$ExpectedTestsFile = '',
    [string[]]$ExtraArgs = @()
)
Write-Output ("MOCK_JVM_RUN: proj={0}|test={1}|exp={2}|extra={3}" -f $Project, $Test, $ExpectedTestsFile, ($ExtraArgs -join ','))
if ($Test -eq 'FailExitCodeTest') {
    exit 17
}
exit 0
'@
    [IO.File]::WriteAllText((Join-Path $fakeStackScripts 'run-jvm-tests.ps1'), $mockJvmRunner)
    $scriptUnderTest = Join-Path $fakeAiScripts 'run-stateful-pbt.ps1'

    # 1. 非法 -Seed 必须 fail-closed
    $badSeedOut = (& pwsh -NoProfile -File $scriptUnderTest -Seed 'not_a_seed' 2>&1) | Out-String
    Assert ($LASTEXITCODE -ne 0 -and $badSeedOut -match 'INVALID_STATEFUL_SEED') "Expected INVALID_STATEFUL_SEED, got: $badSeedOut"

    # 2. 负值 -Tries / -MaxSteps / 小于 -1 的 -MaxShrinkAttempts 必须 fail-closed
    $badTriesOut = (& pwsh -NoProfile -File $scriptUnderTest -Tries -1 2>&1) | Out-String
    Assert ($LASTEXITCODE -ne 0 -and $badTriesOut -match 'INVALID_STATEFUL_TRIES') "Expected INVALID_STATEFUL_TRIES, got: $badTriesOut"

    $badStepsOut = (& pwsh -NoProfile -File $scriptUnderTest -MaxSteps -5 2>&1) | Out-String
    Assert ($LASTEXITCODE -ne 0 -and $badStepsOut -match 'INVALID_STATEFUL_MAX_STEPS') "Expected INVALID_STATEFUL_MAX_STEPS, got: $badStepsOut"

    $badShrinkOut = (& pwsh -NoProfile -File $scriptUnderTest -MaxShrinkAttempts -2 2>&1) | Out-String
    Assert ($LASTEXITCODE -ne 0 -and $badShrinkOut -match 'INVALID_STATEFUL_MAX_SHRINK') "Expected INVALID_STATEFUL_MAX_SHRINK, got: $badShrinkOut"

    # 3. 无参默认模式：转发 StatefulPropertyPlatformTest,SwarmAndExhaustiveFaultTest 与 stateful-pbt.json
    $defaultOut = (& pwsh -NoProfile -File $scriptUnderTest 2>&1) | Out-String
    Assert ($LASTEXITCODE -eq 0 -and $defaultOut -match 'MOCK_JVM_RUN: proj=game\|test=StatefulPropertyPlatformTest,SwarmAndExhaustiveFaultTest\|exp=\./\.ai-workspace/context/test-suites/stateful-pbt\.json\|extra=(\r?\n|$)') "Default mode mismatch: $defaultOut"

    # 4. 靶向模式：完整转发 -TestClass、-ExpectedTestsFile 及全部 -Dstateful.pbt.* / -Dpbt.seed 参数
    $targetOut = (& pwsh -NoProfile -File $scriptUnderTest -TestClass 'ShopStatefulTest' -Tries 50 -MaxSteps 25 -Seed '-9876543210' -MaxShrinkAttempts 80 -ExpectedTestsFile 'custom-suite.json' 2>&1) | Out-String
    Assert ($LASTEXITCODE -eq 0 -and $targetOut -match 'MOCK_JVM_RUN: proj=game\|test=ShopStatefulTest\|exp=custom-suite\.json\|extra=-Dstateful\.pbt\.tries=50,-Dstateful\.pbt\.maxSteps=25,-Dstateful\.pbt\.seed=-9876543210,-Dpbt\.seed=-9876543210,-Dstateful\.pbt\.maxShrinkAttempts=80') "Targeted mode forwarding mismatch: $targetOut"

    # 5. 非零退出码必须原样向上传播
    $failOut = (& pwsh -NoProfile -File $scriptUnderTest -TestClass 'FailExitCodeTest' 2>&1) | Out-String
    Assert ($LASTEXITCODE -eq 17) "Expected exit code 17 propagation, got $LASTEXITCODE; output: $failOut"

    # 6. F-CTL-11 正例：在非 ASCII 负号区域设置（sv-SE）下 -Seed -42 必须按 InvariantCulture 正常解析
    $svScript = "[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('sv-SE'); & '$scriptUnderTest' -TestClass 'ShopStatefulTest' -Seed '-42'"
    $svOut = (& pwsh -NoProfile -Command $svScript 2>&1) | Out-String
    Assert ($LASTEXITCODE -eq 0 -and $svOut -match '-Dstateful\.pbt\.seed=-42,-Dpbt\.seed=-42') "Negative seed must parse under sv-SE culture: $svOut"

    Write-Output 'STATEFUL_PBT_SCRIPT_TESTS_PASS: checks=7'
} finally {
    $env:PATH = $savedPath
    $physical = Resolve-PhysicalPathIdentity $fixture
    $temp = (Resolve-PhysicalPathIdentity ([IO.Path]::GetTempPath())).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($physical.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $physical) -like 'stateful-pbt-tests-*') {
        Remove-Item -LiteralPath $physical -Recurse -Force
    }
}
