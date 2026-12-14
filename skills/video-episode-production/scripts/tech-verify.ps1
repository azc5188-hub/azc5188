#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,

    [Parameter(Mandatory = $true)]
    [string]$TaskCardPath,

    [string]$ProbeJson,

    [string]$OutputFile,

    [switch]$VisualReviewPassed
)

$ErrorActionPreference = "Stop"

# PowerShell 7.5+ 默认把 ISO 日期转成本机 DateTime；保留契约原文，避免跨时区改写。
if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey("DateKind")) {
    $PSDefaultParameterValues['ConvertFrom-Json:DateKind'] = "String"
}

function Get-ContractSchemaPath {
    param([string]$Name)

    $local = Join-Path $PSScriptRoot "..\references\contracts\v1\$Name"
    if (Test-Path -LiteralPath $local -PathType Leaf) {
        return [IO.Path]::GetFullPath($local)
    }
    $development = Join-Path $PSScriptRoot "..\..\..\contracts\v1\$Name"
    if (Test-Path -LiteralPath $development -PathType Leaf) {
        return [IO.Path]::GetFullPath($development)
    }
    throw "未找到契约文件: $Name"
}

function Resolve-FullPath {
    param(
        [string]$Path,
        [string]$BaseDir
    )
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath((Join-Path $BaseDir $Path))
}

function Read-TaskCard {
    param([string]$Path)

    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    if ($lines.Count -lt 3 -or $lines[0].Trim() -ne "---") {
        throw "任务卡必须包含 YAML frontmatter"
    }
    $endIndex = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq "---") {
            $endIndex = $i
            break
        }
    }
    if ($endIndex -lt 0) {
        throw "任务卡 frontmatter 未闭合"
    }

    $data = [ordered]@{}
    for ($i = 1; $i -lt $endIndex; $i++) {
        $line = $lines[$i].Trim()
        if (-not $line -or $line.StartsWith("#")) {
            continue
        }
        $colon = $line.IndexOf(":")
        if ($colon -le 0) {
            throw "任务卡字段格式错误: $line"
        }
        $key = $line.Substring(0, $colon).Trim()
        $raw = $line.Substring($colon + 1).Trim()
        if ($raw.StartsWith("[")) {
            $value = $raw | ConvertFrom-Json
        }
        elseif ($raw -eq "true") {
            $value = $true
        }
        elseif ($raw -eq "false") {
            $value = $false
        }
        elseif ($raw -match "^-?[0-9]+(\.[0-9]+)?$") {
            $value = if ($raw.Contains(".")) { [double]$raw } else { [int]$raw }
        }
        elseif ($raw.StartsWith('"') -and $raw.EndsWith('"')) {
            $value = $raw | ConvertFrom-Json
        }
        else {
            $value = $raw
        }
        $data[$key] = $value
    }
    return [pscustomobject]$data
}

function Get-CurrentProbe {
    param([string]$VideoPath)

    if ($ProbeJson) {
        if ($env:SHORT_VIDEO_TEST_MODE -ne "1") {
            throw "ProbeJson 仅允许自动化测试使用"
        }
        $source = if (Test-Path -LiteralPath $ProbeJson) {
            Get-Content -LiteralPath $ProbeJson -Raw -Encoding UTF8
        }
        else {
            $ProbeJson
        }
        $probe = $source | ConvertFrom-Json
        return [pscustomobject]@{
            duration = [double]$probe.duration
            width = [int]$probe.width
            height = [int]$probe.height
            fps = [double]$probe.fps
            source = "ProbeJson"
        }
    }

    if (-not (Get-Command ffprobe -ErrorAction SilentlyContinue)) {
        throw "未找到 ffprobe；正式验收必须提供真实探测结果"
    }
    $raw = & ffprobe -v error -select_streams v:0 -show_entries "stream=width,height,r_frame_rate:format=duration" -of json $VideoPath
    if ($LASTEXITCODE -ne 0) {
        throw "ffprobe 读取失败: $VideoPath"
    }
    $data = ($raw -join "`n") | ConvertFrom-Json
    $stream = @($data.streams)[0]
    $rateParts = ([string]$stream.r_frame_rate).Split("/")
    $fps = if ($rateParts.Count -eq 2) { [double]$rateParts[0] / [double]$rateParts[1] } else { [double]$stream.r_frame_rate }
    return [pscustomobject]@{
        duration = [double]$data.format.duration
        width = [int]$stream.width
        height = [int]$stream.height
        fps = $fps
        source = "ffprobe"
    }
}

$statePath = [IO.Path]::GetFullPath($StatePath)
$cardPath = [IO.Path]::GetFullPath($TaskCardPath)
if (-not (Test-Path -LiteralPath $statePath)) {
    throw "状态文件不存在: $statePath"
}
if (-not (Test-Path -LiteralPath $cardPath)) {
    throw "任务卡不存在: $cardPath"
}

$state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
$card = Read-TaskCard -Path $cardPath
if ([IO.Path]::GetFullPath([string]$state.taskCard) -ne $cardPath) {
    throw "任务卡路径与状态不一致"
}
if ($state.status -ne "produced") {
    throw "技术验收要求状态为 produced，当前为 $($state.status)"
}
if (-not $VisualReviewPassed) {
    throw "必须先完成画面、字幕、音画和封面人工检查"
}

foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
    $artifact = $state.artifacts.$name
    if ($null -eq $artifact -or -not (Test-Path -LiteralPath ([string]$artifact.path) -PathType Leaf)) {
        throw "缺少交付物: $name"
    }
    $hash = (Get-FileHash -LiteralPath ([string]$artifact.path) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne [string]$artifact.sha256) {
        throw "交付物哈希不一致: $name"
    }
}

$copyText = Get-Content -LiteralPath ([string]$state.artifacts.copyFile.path) -Raw -Encoding UTF8
foreach ($required in @([string]$card.title, [string]$card.hook)) {
    if ([string]::IsNullOrWhiteSpace($required) -or -not $copyText.Contains($required, [StringComparison]::OrdinalIgnoreCase)) {
        throw "发布文案缺少标题或钩子: $required"
    }
}

$probe = Get-CurrentProbe -VideoPath ([string]$state.artifacts.video.path)
if ($probe.duration -lt [double]$card.durationMinSec -or $probe.duration -gt [double]$card.durationMaxSec) {
    throw "时长 $($probe.duration) 秒不在 $($card.durationMinSec)-$($card.durationMaxSec) 秒范围"
}
if ($probe.width -ne [int]$card.width -or $probe.height -ne [int]$card.height) {
    throw "分辨率 $($probe.width)x$($probe.height) 不符合任务卡"
}
if ($probe.fps -lt [double]$card.fpsMin -or $probe.fps -gt [double]$card.fpsMax) {
    throw "帧率 $($probe.fps) 不符合任务卡"
}

$report = [ordered]@{
    schemaVersion = "1.0"
    generator = "video-episode-production/tech-verify@1.0"
    episodeId = [string]$state.episodeId
    verdict = "PASS"
    checkedAt = (Get-Date).ToString("o")
    probe = [ordered]@{
        source = $probe.source
        duration = $probe.duration
        width = $probe.width
        height = $probe.height
        fps = [Math]::Round($probe.fps, 3)
    }
    taskCard = [ordered]@{
        path = $cardPath
        sha256 = (Get-FileHash -LiteralPath $cardPath -Algorithm SHA256).Hash.ToLowerInvariant()
        sizeBytes = [long](Get-Item -LiteralPath $cardPath).Length
    }
    artifacts = [ordered]@{}
}
foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
    $report.artifacts[$name] = $state.artifacts.$name
}

$projectRoot = Split-Path -Parent (Split-Path -Parent $statePath)
if (-not $OutputFile) {
    $OutputFile = Join-Path $projectRoot ("制作验收\{0}__technical.json" -f $state.episodeId)
}
$outputPath = Resolve-FullPath -Path $OutputFile -BaseDir $projectRoot
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outputPath) | Out-Null
$reportJson = $report | ConvertTo-Json -Depth 12
$schemaPath = Get-ContractSchemaPath -Name "technical-verification.schema.json"
if (-not (Test-Json -Json $reportJson -SchemaFile $schemaPath -ErrorAction Stop)) {
    throw "技术验收报告不符合契约"
}
$reportJson | Set-Content -LiteralPath $outputPath -Encoding utf8NoBOM

$stateScript = Join-Path $PSScriptRoot "episode-state.ps1"
& $stateScript `
    -Action SetStatus `
    -ProjectDir $projectRoot `
    -StatePath $statePath `
    -Status verified `
    -VerificationFile $outputPath `
    -Note "技术验收通过" | Out-Null

Write-Output ($report | ConvertTo-Json -Depth 12)
