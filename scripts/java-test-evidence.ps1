#requires -Version 7.0
# 兼容薄包装：保留 Read-ExpectedJavaTests / Assert-JavaTestEvidence 函数名，
# 统一委托第 2 层 .ai-stack/scripts/jvm-test-evidence.ps1 执行防假绿报告核验。

$_hostRootForEvidence = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$_stackEvidenceScript = Join-Path $_hostRootForEvidence '.ai-stack/scripts/jvm-test-evidence.ps1'
if (-not (Test-Path -LiteralPath $_stackEvidenceScript -PathType Leaf)) {
    throw "STACK_JVM_EVIDENCE_MISSING: 未找到第 2 层 JVM 测试报告核验库: $_stackEvidenceScript"
}
. $_stackEvidenceScript

function Read-ExpectedJavaTests {
    <#
    .SYNOPSIS
        兼容转发入口：调用 L2 Read-ExpectedJvmTests 读取并校验预期测试清单。
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Path = ''
    )
    return (Read-ExpectedJvmTests -Path $Path)
}

function Assert-JavaTestEvidence {
    <#
    .SYNOPSIS
        兼容转发入口：调用 L2 Assert-JvmTestEvidence 核对本轮新生成的 JUnit XML 报告。
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]
        [System.IO.FileInfo[]]$ReportFiles = @(),
        [System.Collections.IDictionary]$Before = @{},
        [AllowEmptyCollection()]
        [string[]]$ExpectedTests = @(),
        [AllowEmptyString()]
        [string]$RequestedTestSelector = ''
    )
    return (Assert-JvmTestEvidence -ReportFiles $ReportFiles -Before $Before -ExpectedTests $ExpectedTests -RequestedTestSelector $RequestedTestSelector)
}
