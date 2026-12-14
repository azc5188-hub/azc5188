#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,

    [Parameter(Mandatory = $true)]
    [string]$CheckReceiptPath,

    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

    [string]$AdapterScript,

    [switch]$UserConfirmed
)

$ErrorActionPreference = "Stop"

# PowerShell 7.5+ 默认把 ISO 日期转成本机 DateTime；保留契约原文，避免跨时区改写。
if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey("DateKind")) {
    $PSDefaultParameterValues['ConvertFrom-Json:DateKind'] = "String"
}

function Assert-LockedFiles {
    param([object]$State)

    if (@($State.schedule.lockedFiles).Count -eq 0) {
        throw "状态中没有锁定文件"
    }
    foreach ($locked in @($State.schedule.lockedFiles)) {
        $path = [IO.Path]::GetFullPath([string]$locked.path)
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "锁定文件缺失: $path"
        }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        $size = (Get-Item -LiteralPath $path).Length
        if ($hash -ne [string]$locked.sha256 -or [long]$size -ne [long]$locked.sizeBytes) {
            throw "锁定文件发生变化: $path"
        }
    }
}

if (-not $UserConfirmed) {
    throw "提交真实平台操作前必须有本次用户明确确认"
}

$resolvedStatePath = [IO.Path]::GetFullPath($StatePath)
$receiptScript = Join-Path $PSScriptRoot "platform-receipt.ps1"
$beginOutput = @(& pwsh -NoProfile -File $receiptScript `
    -Action Begin `
    -StatePath $resolvedStatePath `
    -CheckReceiptPath $CheckReceiptPath `
    -ConfigPath $ConfigPath `
    -UserConfirmed 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw ($beginOutput -join "`n")
}

$state = Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$config = Get-Content -LiteralPath ([IO.Path]::GetFullPath($ConfigPath)) -Raw -Encoding UTF8 | ConvertFrom-Json
$queue = Get-Content -LiteralPath ([IO.Path]::GetFullPath([string]$state.schedule.queueFile)) -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-LockedFiles -State $state

$scheduled = [DateTimeOffset]::Parse([string]$queue.scheduledAt, [Globalization.CultureInfo]::InvariantCulture)
$arguments = @(
    [string]$queue.video,
    [string]$queue.copyFile,
    $scheduled.ToString("yyyy-MM-dd"),
    $scheduled.ToString("HH:mm")
)

try {
    if ($AdapterScript) {
        if ($env:SHORT_VIDEO_TEST_MODE -ne "1") {
            throw "AdapterScript 仅允许自动化测试使用"
        }
        $adapterOutput = @(& pwsh -NoProfile -File ([IO.Path]::GetFullPath($AdapterScript)) @arguments 2>&1)
    }
    else {
        $platformScriptPath = [IO.Path]::GetFullPath([string]$config.platformScript)
        if (-not (Test-Path -LiteralPath $platformScriptPath -PathType Leaf)) {
            throw "平台脚本不存在"
        }
        if ((Split-Path -Leaf $platformScriptPath) -ne "视频号助手平台定时发布.js") {
            throw "平台脚本名称不符合固定规则"
        }
        $node = Get-Command node -ErrorAction Stop
        $adapterOutput = @(& $node.Source $platformScriptPath `
            --video ([string]$queue.video) `
            --copy ([string]$queue.copyFile) `
            --date $scheduled.ToString("yyyy-MM-dd") `
            --time $scheduled.ToString("HH:mm") `
            --auto-submit `
            --fresh-profile 2>&1)
    }
    $submitExit = $LASTEXITCODE
    if ($submitExit -ne 0) {
        throw "平台提交命令失败: $($adapterOutput -join ' ')"
    }
    Assert-LockedFiles -State $state

    [ordered]@{
        decision = "SUBMITTED_PENDING_VERIFICATION"
        episodeId = [string]$state.episodeId
        submittedAt = (Get-Date).ToString("o")
        queueSha256 = (Get-FileHash -LiteralPath ([string]$state.schedule.queueFile) -Algorithm SHA256).Hash.ToLowerInvariant()
    } | ConvertTo-Json -Depth 8
}
catch {
    $blockScript = Join-Path $PSScriptRoot "platform-receipt.ps1"
    & $blockScript `
        -Action Block `
        -StatePath $resolvedStatePath `
        -Note $_.Exception.Message | Out-Null
    throw
}
