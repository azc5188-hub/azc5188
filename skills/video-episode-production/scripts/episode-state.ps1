#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Init", "Get", "SetArtifact", "SetStatus")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$ProjectDir,

    [string]$TaskCard,
    [string]$StatePath,

    [ValidateSet("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")]
    [string]$ArtifactName,

    [string]$ArtifactPath,

    [ValidateSet("planned", "producing", "produced", "verified", "paused", "failed")]
    [string]$Status,

    [string]$Note,
    [string]$VerificationFile,
    [switch]$Force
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

function Assert-JsonDocument {
    param(
        [string]$Json,
        [string]$SchemaName
    )
    $schemaPath = Get-ContractSchemaPath -Name $SchemaName
    if (-not (Test-Json -Json $Json -SchemaFile $schemaPath -ErrorAction Stop)) {
        throw "JSON 契约校验失败: $SchemaName"
    }
}

function Resolve-FullPath {
    param(
        [string]$Path,
        [string]$BaseDir
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath((Join-Path $BaseDir $Path))
}

function Read-TaskCard {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "任务卡不存在: $Path"
    }
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    if ($lines.Count -lt 3 -or $lines[0].Trim() -ne "---") {
        throw "任务卡必须包含 YAML frontmatter: $Path"
    }

    $endIndex = -1
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq "---") {
            $endIndex = $i
            break
        }
    }
    if ($endIndex -lt 0) {
        throw "任务卡 frontmatter 未闭合: $Path"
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

function Save-State {
    param(
        [string]$Path,
        [object]$State
    )

    $State.updatedAt = (Get-Date).ToString("o")
    Assert-JsonDocument -Json ($State | ConvertTo-Json -Depth 12) -SchemaName "episode-state.schema.json"
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $tempPath = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    try {
        $State | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $tempPath -Encoding utf8NoBOM
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}

function Get-ArtifactInfo {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "交付物不存在: $Path"
    }
    $file = Get-Item -LiteralPath $Path
    return [ordered]@{
        path = $file.FullName
        sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        sizeBytes = [long]$file.Length
    }
}

function Assert-AllArtifacts {
    param([object]$State)

    foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
        $artifact = $State.artifacts.$name
        if ($null -eq $artifact -or -not (Test-Path -LiteralPath ([string]$artifact.path) -PathType Leaf)) {
            throw "缺少有效交付物: $name"
        }
        $currentHash = (Get-FileHash -LiteralPath ([string]$artifact.path) -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($currentHash -ne [string]$artifact.sha256) {
            throw "交付物哈希已变化: $name"
        }
    }
}

function Assert-VerificationReport {
    param(
        [object]$State,
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "技术验收文件不存在: $Path"
    }
    $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    Assert-JsonDocument -Json $json -SchemaName "technical-verification.schema.json"
    $report = $json | ConvertFrom-Json
    if ([string]$report.generator -ne "video-episode-production/tech-verify@1.0") {
        throw "技术验收文件来源无效"
    }
    if ([string]$report.verdict -ne "PASS" -or [string]$report.episodeId -ne [string]$State.episodeId) {
        throw "技术验收文件与当前集不一致"
    }
    if ([string]$report.probe.source -eq "ProbeJson" -and $env:SHORT_VIDEO_TEST_MODE -ne "1") {
        throw "正式验收不能使用 ProbeJson"
    }
    $taskCardPath = [IO.Path]::GetFullPath([string]$State.taskCard)
    if (
        [string]$report.taskCard.path -ne $taskCardPath -or
        [string]$report.taskCard.sha256 -ne (Get-FileHash -LiteralPath $taskCardPath -Algorithm SHA256).Hash.ToLowerInvariant() -or
        [long]$report.taskCard.sizeBytes -ne [long](Get-Item -LiteralPath $taskCardPath).Length
    ) {
        throw "技术验收文件没有绑定当前任务卡"
    }
    foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
        $actual = $State.artifacts.$name
        $verified = $report.artifacts.$name
        if (
            $null -eq $actual -or $null -eq $verified -or
            [string]$actual.path -ne [string]$verified.path -or
            [string]$actual.sha256 -ne [string]$verified.sha256 -or
            [long]$actual.sizeBytes -ne [long]$verified.sizeBytes
        ) {
            throw "技术验收文件中的交付物不一致: $name"
        }
    }
}

if ($Action -eq "Init") {
    if (-not $TaskCard) {
        throw "Init 需要 -TaskCard"
    }
    $cardPath = Resolve-FullPath -Path $TaskCard -BaseDir $ProjectDir
    $card = Read-TaskCard -Path $cardPath
    Assert-JsonDocument -Json ($card | ConvertTo-Json -Depth 12) -SchemaName "task-card.schema.json"
    foreach ($field in @("episodeId", "series", "episode", "date", "outputDir", "sourceVideo")) {
        if ($null -eq $card.$field -or [string]::IsNullOrWhiteSpace([string]$card.$field)) {
            throw "任务卡缺少字段: $field"
        }
    }
    if ([string]$card.date -notmatch "^[0-9]{4}-[0-9]{2}-[0-9]{2}$") {
        throw "任务卡日期格式错误"
    }
    try {
        $null = [datetime]::ParseExact([string]$card.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        throw "任务卡日期无效: $($card.date)"
    }
    $expectedEpisodeId = "{0}_第{1}集" -f $card.date, [int]$card.episode
    if ([string]$card.episodeId -ne $expectedEpisodeId) {
        throw "episodeId 与日期或集数不一致"
    }

    $targetPath = Join-Path $ProjectDir ("任务状态\{0}_第{1}集.json" -f $card.date, $card.episode)
    if ((Test-Path -LiteralPath $targetPath) -and -not $Force) {
        throw "本集状态已存在。需要重建时加 -Force: $targetPath"
    }
    if ((Test-Path -LiteralPath $targetPath) -and $Force) {
        $existingState = Get-Content -LiteralPath $targetPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (@("scheduling", "scheduled", "published", "blocked") -contains [string]$existingState.status -or [string]$existingState.schedule.status -ne "unsubmitted") {
            throw "已进入排期或发布阶段的状态不能被重建"
        }
    }

    $now = (Get-Date).ToString("o")
    $state = [ordered]@{
        schemaVersion = "1.0"
        episodeId = [string]$card.episodeId
        date = [string]$card.date
        episode = [int]$card.episode
        series = [string]$card.series
        status = "planned"
        taskCard = $cardPath
        sourceVideo = Resolve-FullPath -Path ([string]$card.sourceVideo) -BaseDir $ProjectDir
        outputDir = Resolve-FullPath -Path ([string]$card.outputDir) -BaseDir $ProjectDir
        artifacts = [ordered]@{
            script = $null
            storyboard = $null
            voiceover = $null
            subtitles = $null
            video = $null
            cover = $null
            copyFile = $null
        }
        history = @(
            [ordered]@{
                status = "planned"
                at = $now
                actor = "episode-production"
                note = "任务已初始化"
            }
        )
        schedule = [ordered]@{
            status = "unsubmitted"
            checkId = $null
            queueFile = $null
            queueSha256 = $null
            lockedFiles = @()
            effectiveTime = $null
            objectId = $null
            submittedAt = $null
            evidenceFile = $null
            lastError = $null
        }
        verificationFile = $null
        createdAt = $now
        updatedAt = $now
    }
    Save-State -Path $targetPath -State ([pscustomobject]$state)
    Get-Content -LiteralPath $targetPath -Raw -Encoding UTF8
    exit 0
}

if (-not $StatePath) {
    throw "操作需要 -StatePath"
}
$resolvedStatePath = Resolve-FullPath -Path $StatePath -BaseDir $ProjectDir
if (-not (Test-Path -LiteralPath $resolvedStatePath)) {
    throw "本集状态不存在: $resolvedStatePath"
}
$state = Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8 | ConvertFrom-Json

if ($Action -eq "Get") {
    Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
    exit 0
}

if ($Action -eq "SetArtifact") {
    if (-not $ArtifactName -or -not $ArtifactPath) {
        throw "SetArtifact 需要 -ArtifactName 和 -ArtifactPath"
    }
    if (@("planned", "producing", "produced") -notcontains [string]$state.status) {
        throw "当前状态 $($state.status) 不允许登记交付物"
    }
    $fullPath = Resolve-FullPath -Path $ArtifactPath -BaseDir $ProjectDir
    $state.artifacts.$ArtifactName = [pscustomobject](Get-ArtifactInfo -Path $fullPath)
    Save-State -Path $resolvedStatePath -State $state
    Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
    exit 0
}

if (-not $Status) {
    throw "SetStatus 需要 -Status"
}
if ($Force) {
    throw "SetStatus 不允许使用 -Force"
}
if (@("scheduling", "scheduled", "published", "blocked") -contains [string]$state.status -or [string]$state.schedule.status -ne "unsubmitted") {
    throw "已进入排期、发布或结果不明的状态不允许由制作技能修改"
}

$allowed = @{
    planned   = @("producing", "paused", "failed")
    producing = @("produced", "paused", "failed")
    produced  = @("verified", "paused", "failed")
    verified  = @("paused", "failed")
    paused    = @("planned", "producing", "produced", "verified")
    failed    = @("planned", "producing")
}

if ($state.status -ne $Status) {
    if ($allowed[[string]$state.status] -notcontains $Status) {
        throw "不允许从 $($state.status) 直接变更为 $Status"
    }
}

if ($Status -in @("produced", "verified")) {
    Assert-AllArtifacts -State $state
}

if ($Status -eq "verified") {
    $reportPath = if ($VerificationFile) {
        Resolve-FullPath -Path $VerificationFile -BaseDir $ProjectDir
    }
    else {
        [string]$state.verificationFile
    }
    if ([string]::IsNullOrWhiteSpace($reportPath)) {
        throw "verified 状态必须提供技术验收文件"
    }
    Assert-VerificationReport -State $state -Path $reportPath
}

$state.status = $Status
if ($VerificationFile) {
    $state.verificationFile = Resolve-FullPath -Path $VerificationFile -BaseDir $ProjectDir
}
$state.history += [pscustomobject][ordered]@{
    status = $Status
    at = (Get-Date).ToString("o")
    actor = "episode-production"
    note = if ($Note) { $Note } else { "" }
}
Save-State -Path $resolvedStatePath -State $state
Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
