#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,

    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

    [string]$ReceiptDir,
    [string]$DedupeScriptPath,
    [datetimeoffset]$Now = [DateTimeOffset]::Now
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
    if ([IO.Path]::IsPathRooted($Path)) {
        return [IO.Path]::GetFullPath($Path)
    }
    return [IO.Path]::GetFullPath((Join-Path $BaseDir $Path))
}

function Test-UnderRoot {
    param(
        [string]$Path,
        [string]$Root
    )
    $fullPath = [IO.Path]::GetFullPath($Path)
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $prefix = $fullRoot + [IO.Path]::DirectorySeparatorChar
    if (-not $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $current = $fullPath
    while ($current -and $current.Length -ge $fullRoot.Length) {
        $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
        if ($item -and (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
            return $false
        }
        $parent = Split-Path -Parent $current
        if (-not $parent -or $parent -eq $current) {
            break
        }
        $current = $parent
    }
    return $true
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

function New-FileSnapshot {
    param(
        [string]$Role,
        [string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "缺少文件[$Role]: $Path"
    }
    $file = Get-Item -LiteralPath $Path
    return [pscustomobject][ordered]@{
        role = $Role
        path = $file.FullName
        sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        sizeBytes = [long]$file.Length
    }
}

function Assert-ReadOnlyDedupeScript {
    param([string]$Path)

    $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    $mutatingPatterns = @(
        "\bSet-Content\b", "\bAdd-Content\b", "\bOut-File\b", "\bRemove-Item\b",
        "\bMove-Item\b", "\bCopy-Item\b", "\bRename-Item\b", "\bNew-Item\b",
        "\bSet-Item\b", "\bClear-Content\b", "\bStart-Process\b", "\bStop-Process\b",
        "\bInvoke-WebRequest\b", "\bInvoke-RestMethod\b", "\bInvoke-Expression\b",
        ("\b" + "sch" + "tasks(\.exe)?\b"),
        ("Start-" + "ScheduledTask"),
        ("Register-" + "ScheduledTask"),
        ("Set-" + "ScheduledTask")
    )
    foreach ($pattern in $mutatingPatterns) {
        if ($text -match $pattern) {
            throw "查重脚本包含非只读操作: $pattern"
        }
    }
}

function Get-Sha256Text {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Get-SnapshotCheckId {
    param(
        [string]$EpisodeId,
        [object]$Target,
        [object[]]$Files,
        [string]$ValidUntil,
        [string]$StatePath,
        [string]$QueuePath,
        [object[]]$Checks
    )
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("short-video-check-v1")
    $lines.Add("episodeId=$EpisodeId")
    foreach ($name in @("platform", "accountId", "scheduledAt", "title", "hook")) {
        $value = if ($name -eq "scheduledAt") {
            [DateTimeOffset]::Parse([string]$Target.$name, [Globalization.CultureInfo]::InvariantCulture).ToString("o")
        }
        else {
            [string]$Target.$name
        }
        $lines.Add("target.$name=$value")
    }
    $lines.Add("validUntil=$([DateTimeOffset]::Parse($ValidUntil, [Globalization.CultureInfo]::InvariantCulture).ToString('o'))")
    $lines.Add("statePath=$([IO.Path]::GetFullPath($StatePath))")
    $lines.Add("queuePath=$([IO.Path]::GetFullPath($QueuePath))")
    foreach ($file in @($Files | Sort-Object role)) {
        $lines.Add("file=$($file.role)|$($file.path)|$($file.sha256)|$($file.sizeBytes)")
    }
    foreach ($check in @($Checks)) {
        $lines.Add("check=$($check.code)|$($check.result)|$($check.detail)")
    }
    return Get-Sha256Text ($lines -join "`n")
}

$checks = [Collections.Generic.List[object]]::new()
function Add-Check {
    param(
        [string]$Code,
        [bool]$Passed,
        [string]$Detail
    )
    $checks.Add([pscustomobject][ordered]@{
        code = $Code
        result = if ($Passed) { "PASS" } else { "FAIL" }
        detail = $Detail
    })
}

$state = $null
$card = $null
$config = $null
$queue = $null
$snapshotFiles = @()
$resolvedStatePath = $null
$queuePath = $null
$resolvedReceiptDir = $null
$receiptPathAllowed = $false
$target = [ordered]@{
    platform = "wechat_channels"
    accountId = "(unavailable)"
    scheduledAt = $Now.ToString("o")
    title = "(unavailable)"
    hook = "(unavailable)"
}

try {
    $resolvedStatePath = [IO.Path]::GetFullPath($StatePath)
    $resolvedConfigPath = [IO.Path]::GetFullPath($ConfigPath)

    if (-not (Test-Path -LiteralPath $resolvedStatePath)) {
        throw "状态文件不存在"
    }
    if (-not (Test-Path -LiteralPath $resolvedConfigPath)) {
        throw "流程配置不存在"
    }

    $configJson = Get-Content -LiteralPath $resolvedConfigPath -Raw -Encoding UTF8
    $stateJson = Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
    Assert-JsonDocument -Json $configJson -SchemaName "workflow-config.schema.json"
    Assert-JsonDocument -Json $stateJson -SchemaName "episode-state.schema.json"
    $config = $configJson | ConvertFrom-Json
    $state = $stateJson | ConvertFrom-Json
    $managementRoot = [IO.Path]::GetFullPath([string]$config.managementRoot)
    $projectDir = [IO.Path]::GetFullPath([string]$config.projectDir)
    $cardPath = [IO.Path]::GetFullPath([string]$state.taskCard)
    $card = Read-TaskCard -Path $cardPath
    Assert-JsonDocument -Json ($card | ConvertTo-Json -Depth 12) -SchemaName "task-card.schema.json"
    $resolvedReceiptDir = if ($ReceiptDir) {
        [IO.Path]::GetFullPath($ReceiptDir)
    }
    else {
        Join-Path $managementRoot "验收记录"
    }
    $receiptPathAllowed = Test-UnderRoot -Path $resolvedReceiptDir -Root $managementRoot

    $target.accountId = [string]$card.targetAccountId
    $target.scheduledAt = ([DateTimeOffset]::Parse([string]$card.scheduledAt, [Globalization.CultureInfo]::InvariantCulture)).ToString("o")
    $target.title = [string]$card.title
    $target.hook = [string]$card.hook

    Add-Check "EPISODE_ID" ([string]$state.episodeId -match "^[0-9]{4}-[0-9]{2}-[0-9]{2}_第[1-9][0-9]*集$") "episodeId 格式必须安全"
    Add-Check "STATE_STATUS" ([string]$state.status -eq "verified") "状态必须为 verified，当前 $($state.status)"
    Add-Check "TASK_CARD" ($state.episodeId -eq $card.episodeId -and $state.date -eq $card.date -and [int]$state.episode -eq [int]$card.episode) "任务卡与状态必须属于同一集"
    Add-Check "ACCOUNT" ([string]$config.targetAccountId -eq [string]$card.targetAccountId) "配置与任务卡账号必须一致"
    Add-Check "DATE_TIME" ($state.date -eq $card.date -and [DateTimeOffset]::Parse([string]$card.scheduledAt).Date -eq [datetime]::ParseExact([string]$card.date, "yyyy-MM-dd", [Globalization.CultureInfo]::InvariantCulture).Date) "日期与计划时间必须一致"
    Add-Check "TITLE" (-not [string]::IsNullOrWhiteSpace([string]$card.title)) "标题不能为空"
    Add-Check "HOOK" (-not [string]::IsNullOrWhiteSpace([string]$card.hook)) "钩子不能为空"
    Add-Check "DEDUPE_UNAVAILABLE" (-not [string]::IsNullOrWhiteSpace([string]$card.dedupeQuery)) "查重关键词不能为空"
    Add-Check "RECEIPT_PATH" $receiptPathAllowed "验收记录必须写入管理目录"

    if (-not (Test-UnderRoot -Path $resolvedStatePath -Root $managementRoot)) {
        Add-Check "MANAGEMENT_PATH" $false "状态文件不在管理目录"
    }
    if (-not (Test-UnderRoot -Path $cardPath -Root $managementRoot)) {
        Add-Check "MANAGEMENT_PATH" $false "任务卡不在管理目录"
    }

    $artifactPaths = [ordered]@{}
    foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
        $artifact = $state.artifacts.$name
        if ($null -eq $artifact -or [string]::IsNullOrWhiteSpace([string]$artifact.path)) {
            Add-Check "ARTIFACT_MISSING" $false "缺少交付物 $name"
            continue
        }
        $fullPath = [IO.Path]::GetFullPath([string]$artifact.path)
        $artifactPaths[$name] = $fullPath
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            Add-Check "ARTIFACT_MISSING" $false "交付物不存在 $name"
            continue
        }
        $hash = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $size = (Get-Item -LiteralPath $fullPath).Length
        Add-Check "HASH_MISMATCH" ($hash -eq [string]$artifact.sha256 -and [long]$size -eq [long]$artifact.sizeBytes) "交付物哈希 $name"
        $snapshotFiles += New-FileSnapshot -Role $name -Path $fullPath
    }

    if ($artifactPaths.video) {
        $videoAllowed = $false
        foreach ($root in @($config.allowedMediaRoots)) {
            if (Test-UnderRoot -Path $artifactPaths.video -Root ([string]$root)) {
                $videoAllowed = $true
                break
            }
        }
        Add-Check "MEDIA_PATH" $videoAllowed "视频必须位于允许的媒体目录"
    }
    if ($artifactPaths.cover) {
        $coverAllowed = $false
        foreach ($root in @($config.allowedMediaRoots)) {
            if (Test-UnderRoot -Path $artifactPaths.cover -Root ([string]$root)) {
                $coverAllowed = $true
                break
            }
        }
        Add-Check "MEDIA_PATH" $coverAllowed "封面必须位于允许的媒体目录"
    }

    $verificationPath = if ($state.verificationFile) { [IO.Path]::GetFullPath([string]$state.verificationFile) } else { $null }
    $technicalVerificationOk = $false
    if (-not $verificationPath -or -not (Test-Path -LiteralPath $verificationPath -PathType Leaf)) {
        Add-Check "TECHNICAL_VERIFICATION" $false "缺少技术验收文件"
    }
    else {
        Add-Check "MANAGEMENT_PATH" (Test-UnderRoot -Path $verificationPath -Root $managementRoot) "技术验收文件必须在管理目录"
        $verificationJson = Get-Content -LiteralPath $verificationPath -Raw -Encoding UTF8
        Assert-JsonDocument -Json $verificationJson -SchemaName "technical-verification.schema.json"
        $technical = $verificationJson | ConvertFrom-Json
        $taskCardHash = (Get-FileHash -LiteralPath $cardPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $technicalVerificationOk = (
            [string]$technical.generator -eq "video-episode-production/tech-verify@1.0" -and
            [string]$technical.verdict -eq "PASS" -and
            [string]$technical.episodeId -eq [string]$state.episodeId -and
            [string]$technical.taskCard.path -eq $cardPath -and
            [string]$technical.taskCard.sha256 -eq $taskCardHash
        )
        foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
            $verified = $technical.artifacts.$name
            $actual = $state.artifacts.$name
            if (
                $null -eq $verified -or $null -eq $actual -or
                [string]$verified.path -ne [string]$actual.path -or
                [string]$verified.sha256 -ne [string]$actual.sha256 -or
                [long]$verified.sizeBytes -ne [long]$actual.sizeBytes
            ) {
                $technicalVerificationOk = $false
            }
        }
        Add-Check "TECHNICAL_VERIFICATION" $technicalVerificationOk "技术验收必须绑定当前任务卡和全部交付物"
        $snapshotFiles += New-FileSnapshot -Role "verificationFile" -Path $verificationPath
    }

    $copyPath = Resolve-FullPath -Path ([string]$card.copyFile) -BaseDir $projectDir
    $queuePath = Resolve-FullPath -Path ([string]$card.queueFile) -BaseDir $projectDir
    $managementPathsOk = (Test-UnderRoot -Path $copyPath -Root $managementRoot) -and (Test-UnderRoot -Path $queuePath -Root $managementRoot)
    Add-Check "MANAGEMENT_PATH" $managementPathsOk "文案和清单必须在管理目录"

    if ($artifactPaths.copyFile -and [IO.Path]::GetFullPath($artifactPaths.copyFile) -ne [IO.Path]::GetFullPath($copyPath)) {
        Add-Check "COPY" $false "状态文案路径与任务卡不一致"
    }
    if (-not (Test-Path -LiteralPath $copyPath -PathType Leaf)) {
        Add-Check "COPY" $false "发布文案不存在"
    }
    else {
        $copyText = Get-Content -LiteralPath $copyPath -Raw -Encoding UTF8
        $hasTitle = -not [string]::IsNullOrWhiteSpace([string]$card.title) -and $copyText.Contains([string]$card.title, [StringComparison]::OrdinalIgnoreCase)
        $hasHook = -not [string]::IsNullOrWhiteSpace([string]$card.hook) -and $copyText.Contains([string]$card.hook, [StringComparison]::OrdinalIgnoreCase)
        Add-Check "TITLE" $hasTitle "发布文案必须包含标题"
        Add-Check "HOOK" $hasHook "发布文案必须包含钩子"
        foreach ($keyword in @($card.checkKeywords)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$keyword)) {
                Add-Check "COPY" ($copyText.Contains([string]$keyword, [StringComparison]::OrdinalIgnoreCase)) "发布文案缺少关键词 $keyword"
            }
        }
    }

    if (-not (Test-Path -LiteralPath $queuePath -PathType Leaf)) {
        Add-Check "QUEUE_MISSING" $false "发布清单不存在"
    }
    else {
        $queueJson = Get-Content -LiteralPath $queuePath -Raw -Encoding UTF8
        Assert-JsonDocument -Json $queueJson -SchemaName "publish-manifest.schema.json"
        $queue = $queueJson | ConvertFrom-Json
        $queueTimeOk = $false
        try {
            $queueTimeOk = [DateTimeOffset]::Parse([string]$queue.scheduledAt).ToUniversalTime() -eq [DateTimeOffset]::Parse([string]$card.scheduledAt).ToUniversalTime()
        }
        catch {
            $queueTimeOk = $false
        }
        $queueOk = (
            [string]$queue.schemaVersion -eq "1.0" -and
            [string]$queue.episodeId -eq [string]$card.episodeId -and
            [string]$queue.platform -eq "wechat_channels" -and
            [string]$queue.targetAccountId -eq [string]$card.targetAccountId -and
            [string]$queue.title -eq [string]$card.title -and
            [string]$queue.hook -eq [string]$card.hook -and
            [string]$queue.status -eq "ready" -and
            $queueTimeOk
        )
        Add-Check "QUEUE_MISMATCH" $queueOk "发布清单字段必须与任务卡一致且状态为 ready"

        if ($artifactPaths.video -and [IO.Path]::GetFullPath([string]$queue.video) -ne [IO.Path]::GetFullPath($artifactPaths.video)) {
            Add-Check "QUEUE_MISMATCH" $false "发布清单视频路径不一致"
        }
        if ($artifactPaths.cover -and [IO.Path]::GetFullPath([string]$queue.cover) -ne [IO.Path]::GetFullPath($artifactPaths.cover)) {
            Add-Check "QUEUE_MISMATCH" $false "发布清单封面路径不一致"
        }
        if ([IO.Path]::GetFullPath([string]$queue.copyFile) -ne [IO.Path]::GetFullPath($copyPath)) {
            Add-Check "QUEUE_MISMATCH" $false "发布清单文案路径不一致"
        }
        $snapshotFiles += New-FileSnapshot -Role "queue" -Path $queuePath
    }

    $scheduleAt = [DateTimeOffset]::Parse([string]$card.scheduledAt, [Globalization.CultureInfo]::InvariantCulture)
    Add-Check "DATE_TIME" ($Now -lt $scheduleAt) "计划时间必须晚于检查时间"

    $dedupeScript = if ($DedupeScriptPath) { [IO.Path]::GetFullPath($DedupeScriptPath) } else { [IO.Path]::GetFullPath([string]$config.dedupeScript) }
    $dedupeInProject = Test-UnderRoot -Path $dedupeScript -Root $projectDir
    Add-Check "DEDUPE_UNAVAILABLE" $dedupeInProject "查重脚本必须位于目标项目目录"
    if (-not (Test-Path -LiteralPath $dedupeScript -PathType Leaf)) {
        Add-Check "DEDUPE_UNAVAILABLE" $false "查重脚本不存在"
    }
    else {
        $dedupeHash = (Get-FileHash -LiteralPath $dedupeScript -Algorithm SHA256).Hash.ToLowerInvariant()
        $dedupeHashOk = $dedupeHash -eq [string]$config.dedupeScriptSha256
        Add-Check "DEDUPE_UNAVAILABLE" $dedupeHashOk "查重脚本哈希必须与配置一致"
        if ($dedupeHashOk -and $dedupeInProject) {
            $dedupeReadOnlyOk = $true
            try {
                Assert-ReadOnlyDedupeScript -Path $dedupeScript
            }
            catch {
                $dedupeReadOnlyOk = $false
                Add-Check "DEDUPE_UNAVAILABLE" $false $_.Exception.Message
            }
            if ($dedupeReadOnlyOk) {
                $dedupeOutput = @(& pwsh -NoProfile -File $dedupeScript -Query ([string]$card.dedupeQuery) 2>&1)
                $dedupeExit = $LASTEXITCODE
                $dedupeText = $dedupeOutput -join "`n"
                $publishedMatch = [regex]::Match($dedupeText, "后台发布记录命中[：:]\s*(\d+)")
                $pendingMatch = [regex]::Match($dedupeText, "待发布库命中[：:]\s*(\d+)")
                $outputMatch = [regex]::Match($dedupeText, "F 盘成片命中[：:]\s*(\d+)")
                if ($dedupeExit -ne 0 -or -not $publishedMatch.Success -or -not $pendingMatch.Success -or -not $outputMatch.Success) {
                    Add-Check "DEDUPE_UNAVAILABLE" $false "查重结果无法解析"
                }
                else {
                    $publishedCount = [int]$publishedMatch.Groups[1].Value
                    Add-Check "DEDUPE_PUBLISHED" ($publishedCount -eq 0) "后台发布记录命中数必须为 0"
                    if ([int]$pendingMatch.Groups[1].Value -gt 0) {
                        $accepted = [bool]$card.pendingMatchAccepted -and -not [string]::IsNullOrWhiteSpace([string]$card.pendingMatchNote)
                        Add-Check "DEDUPE_PENDING_UNAPPROVED" $accepted "待发布候选命中必须由任务卡人工说明"
                    }
                }
            }
        }
        $snapshotFiles += New-FileSnapshot -Role "dedupeScript" -Path $dedupeScript
    }

    $snapshotFiles += New-FileSnapshot -Role "taskCard" -Path $cardPath
    $snapshotFiles += New-FileSnapshot -Role "state" -Path $resolvedStatePath
    $snapshotFiles += New-FileSnapshot -Role "config" -Path $resolvedConfigPath
    $platformScriptPath = [IO.Path]::GetFullPath([string]$config.platformScript)
    if (-not (Test-Path -LiteralPath $platformScriptPath -PathType Leaf) -or (Split-Path -Leaf $platformScriptPath) -ne "视频号助手平台定时发布.js") {
        Add-Check "PLATFORM_SCRIPT" $false "平台脚本缺失或不是允许的固定脚本"
    }
    else {
        Add-Check "PLATFORM_SCRIPT" $true "平台脚本名称固定"
        $snapshotFiles += New-FileSnapshot -Role "platformScript" -Path $platformScriptPath
    }
}
catch {
    Add-Check "FATAL" $false $_.Exception.Message
    if ($resolvedStatePath -and (Test-Path -LiteralPath $resolvedStatePath -PathType Leaf) -and $snapshotFiles.Count -eq 0) {
        try {
            $snapshotFiles += New-FileSnapshot -Role "state" -Path $resolvedStatePath
        }
        catch {
        }
    }
}

$requiredSnapshotRoles = @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile", "taskCard", "state", "queue", "config", "dedupeScript", "verificationFile", "platformScript")
$presentRoles = @($snapshotFiles | ForEach-Object { [string]$_.role })
foreach ($role in $requiredSnapshotRoles) {
    Add-Check "SNAPSHOT_ROLES" ($presentRoles -contains $role) "验收快照缺少角色 $role"
}

$verdict = if (@($checks | Where-Object { $_.result -eq "FAIL" }).Count -eq 0) { "PASS" } else { "FAIL" }
$sortedFiles = @($snapshotFiles | Sort-Object role)
if ($sortedFiles.Count -eq 0 -and $resolvedStatePath -and (Test-Path -LiteralPath $resolvedStatePath -PathType Leaf)) {
    $sortedFiles += New-FileSnapshot -Role "state" -Path $resolvedStatePath
}
if (-not $queuePath -and $config -and $card) {
    try {
        $queuePath = Resolve-FullPath -Path ([string]$card.queueFile) -BaseDir ([string]$config.projectDir)
    }
    catch {
        $queuePath = "(unavailable)"
    }
}
if (-not $queuePath) {
    $queuePath = "(unavailable)"
}
$statePathForSignature = if ($resolvedStatePath) { [IO.Path]::GetFullPath($resolvedStatePath) } else { [IO.Path]::GetFullPath("(unavailable)") }
$queuePathForSignature = if ([IO.Path]::IsPathRooted($queuePath)) { [IO.Path]::GetFullPath($queuePath) } else { [IO.Path]::GetFullPath("(unavailable)") }
$checkId = Get-SnapshotCheckId `
    -EpisodeId $(if ($state) { [string]$state.episodeId } else { "(unavailable)" }) `
    -Target ([pscustomobject]$target) `
    -Files $sortedFiles `
    -ValidUntil ([string]$target.scheduledAt) `
    -StatePath $statePathForSignature `
    -QueuePath $queuePathForSignature `
    -Checks @($checks)

if ($state -and $config -and $sortedFiles.Count -gt 0 -and $receiptPathAllowed) {
    if (-not $resolvedReceiptDir) {
        $resolvedReceiptDir = Join-Path ([string]$config.managementRoot) "验收记录"
    }
    $receiptEpisodeName = if ([string]$state.episodeId -match "^[0-9]{4}-[0-9]{2}-[0-9]{2}_第[1-9][0-9]*集$") {
        [string]$state.episodeId
    }
    else {
        "invalid-episode"
    }
    $receiptPath = Join-Path $resolvedReceiptDir ("{0}__{1}.json" -f $receiptEpisodeName, $checkId)
    $receipt = [ordered]@{
        schemaVersion = "1.0"
        checkId = $checkId
        episodeId = [string]$state.episodeId
        verdict = $verdict
        checkedAt = $Now.ToString("o")
        validUntil = $target.scheduledAt
        target = [pscustomobject]$target
        snapshot = [ordered]@{
            statePath = $resolvedStatePath
            queuePath = $queuePath
            files = $sortedFiles
        }
        checks = @($checks)
    }
    $receiptJson = $receipt | ConvertTo-Json -Depth 12
    Assert-JsonDocument -Json $receiptJson -SchemaName "publish-check.schema.json"
    New-Item -ItemType Directory -Force -Path $resolvedReceiptDir | Out-Null
    $receiptJson | Set-Content -LiteralPath $receiptPath -Encoding utf8NoBOM
}

Write-Output $verdict
if ($verdict -ne "PASS") {
    exit 1
}
