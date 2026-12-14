#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [string]$StatePath,

    [Parameter(Mandatory = $true)]
    [string]$CheckReceiptPath,

    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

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

try {
    $resolvedStatePath = [IO.Path]::GetFullPath($StatePath)
    $resolvedReceiptPath = [IO.Path]::GetFullPath($CheckReceiptPath)
    $resolvedConfigPath = [IO.Path]::GetFullPath($ConfigPath)
    foreach ($path in @($resolvedStatePath, $resolvedReceiptPath, $resolvedConfigPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "缺少文件: $path"
        }
    }

    $stateJson = Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
    $receiptJson = Get-Content -LiteralPath $resolvedReceiptPath -Raw -Encoding UTF8
    $configJson = Get-Content -LiteralPath $resolvedConfigPath -Raw -Encoding UTF8
    Assert-JsonDocument -Json $stateJson -SchemaName "episode-state.schema.json"
    Assert-JsonDocument -Json $receiptJson -SchemaName "publish-check.schema.json"
    Assert-JsonDocument -Json $configJson -SchemaName "workflow-config.schema.json"
    $state = $stateJson | ConvertFrom-Json
    $receipt = $receiptJson | ConvertFrom-Json
    $config = $configJson | ConvertFrom-Json
    $managementRoot = [IO.Path]::GetFullPath([string]$config.managementRoot)
    $projectDir = [IO.Path]::GetFullPath([string]$config.projectDir)
    $platformScriptPath = [IO.Path]::GetFullPath([string]$config.platformScript)
    if (
        -not (Test-UnderRoot -Path $platformScriptPath -Root $projectDir) -or
        -not (Test-Path -LiteralPath $platformScriptPath -PathType Leaf)
    ) {
        throw "平台脚本必须位于目标项目内且存在"
    }
    $platformScriptName = Split-Path -Leaf $platformScriptPath
    if ($platformScriptName -ne "视频号助手平台定时发布.js") {
        throw "只允许使用视频号助手平台定时发布.js"
    }
    foreach ($forbiddenName in @($config.forbiddenFileNames)) {
        if ($platformScriptName -eq [string]$forbiddenName) {
            throw "配置指向了停用发布器: $forbiddenName"
        }
    }
    $card = Read-TaskCard -Path ([string]$state.taskCard)
    Assert-JsonDocument -Json ($card | ConvertTo-Json -Depth 12) -SchemaName "task-card.schema.json"
    $queuePath = [IO.Path]::GetFullPath([string]$receipt.snapshot.queuePath)
    if (-not (Test-Path -LiteralPath $queuePath -PathType Leaf)) {
        throw "发布清单不存在: $queuePath"
    }
    $queueJson = Get-Content -LiteralPath $queuePath -Raw -Encoding UTF8
    Assert-JsonDocument -Json $queueJson -SchemaName "publish-manifest.schema.json"
    $queue = $queueJson | ConvertFrom-Json

    if ([string]$receipt.verdict -ne "PASS") {
        throw "验收回执不是 PASS"
    }
    if ([string]$receipt.schemaVersion -ne "1.0") {
        throw "验收回执版本无效"
    }
    if ([string]$receipt.episodeId -ne [string]$state.episodeId) {
        throw "验收回执与状态集数不一致"
    }
    if ([string]$receipt.episodeId -notmatch "^[0-9]{4}-[0-9]{2}-[0-9]{2}_第[1-9][0-9]*集$") {
        throw "episodeId 格式不安全"
    }
    if (
        -not (Test-UnderRoot -Path $resolvedStatePath -Root $managementRoot) -or
        -not (Test-UnderRoot -Path $resolvedReceiptPath -Root $managementRoot) -or
        -not (Test-UnderRoot -Path $resolvedConfigPath -Root $managementRoot) -or
        -not (Test-UnderRoot -Path ([string]$state.taskCard) -Root $managementRoot) -or
        -not (Test-UnderRoot -Path $queuePath -Root $managementRoot)
    ) {
        throw "状态、回执、配置、任务卡或清单不在管理目录"
    }
    if ([IO.Path]::GetFullPath([string]$receipt.snapshot.statePath) -ne $resolvedStatePath) {
        throw "回执状态路径不一致"
    }
    $cardQueuePath = Resolve-FullPath -Path ([string]$card.queueFile) -BaseDir $projectDir
    if ($queuePath -ne $cardQueuePath) {
        throw "回执清单路径与任务卡不一致"
    }
    $requiredRoles = @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile", "taskCard", "state", "queue", "config", "dedupeScript", "verificationFile", "platformScript")
    $receiptRoles = @($receipt.snapshot.files | ForEach-Object { [string]$_.role })
    foreach ($role in $requiredRoles) {
        if ($receiptRoles -notcontains $role) {
            throw "验收回执缺少文件角色 $role"
        }
    }
    $receiptChecks = @($receipt.checks)
    if ($receiptChecks.Count -eq 0 -or @($receiptChecks | Where-Object { [string]$_.result -ne "PASS" }).Count -gt 0) {
        throw "验收回执存在未通过检查项"
    }
    $requiredCheckCodes = @(
        "EPISODE_ID", "STATE_STATUS", "TASK_CARD", "ACCOUNT", "DATE_TIME",
        "TITLE", "HOOK", "RECEIPT_PATH", "HASH_MISMATCH", "MEDIA_PATH",
        "MANAGEMENT_PATH", "COPY", "QUEUE_MISMATCH", "DEDUPE_PUBLISHED", "SNAPSHOT_ROLES",
        "TECHNICAL_VERIFICATION", "PLATFORM_SCRIPT"
    )
    foreach ($code in $requiredCheckCodes) {
        if (@($receiptChecks | Where-Object { [string]$_.code -eq $code }).Count -eq 0) {
            throw "验收回执缺少检查项 $code"
        }
    }
    if ([string]$state.status -ne "verified" -or [string]$state.schedule.status -ne "unsubmitted") {
        throw "当前状态不允许提交: $($state.status)/$($state.schedule.status)"
    }
    if ([string]::IsNullOrWhiteSpace([string]$card.title) -or [string]::IsNullOrWhiteSpace([string]$card.hook)) {
        throw "任务卡标题或钩子为空"
    }
    $validUntil = [DateTimeOffset]::Parse([string]$receipt.validUntil, [Globalization.CultureInfo]::InvariantCulture)
    if ($Now -ge $validUntil) {
        throw "PASS 已超过计划时间或已过期"
    }
    if ($validUntil.ToUniversalTime() -ne [DateTimeOffset]::Parse([string]$card.scheduledAt).ToUniversalTime()) {
        throw "PASS 有效期与任务卡计划时间不一致"
    }
    if ([DateTimeOffset]::Parse([string]$receipt.checkedAt).ToUniversalTime() -gt $Now.AddMinutes(5).ToUniversalTime()) {
        throw "验收回执时间晚于当前时间"
    }
    if ([string]$receipt.target.accountId -ne [string]$config.targetAccountId -or [string]$card.targetAccountId -ne [string]$config.targetAccountId) {
        throw "目标账号不一致"
    }
    if (
        [string]$receipt.target.title -ne [string]$card.title -or
        [string]$receipt.target.hook -ne [string]$card.hook -or
        [DateTimeOffset]::Parse([string]$receipt.target.scheduledAt).ToUniversalTime() -ne [DateTimeOffset]::Parse([string]$card.scheduledAt).ToUniversalTime()
    ) {
        throw "PASS 目标与任务卡不一致"
    }
    if (
        [string]$queue.status -ne "ready" -or
        [string]$queue.episodeId -ne [string]$state.episodeId -or
        [string]$queue.targetAccountId -ne [string]$config.targetAccountId
    ) {
        throw "发布清单状态或账号不一致"
    }

    foreach ($snapshotFile in @($receipt.snapshot.files)) {
        $path = [IO.Path]::GetFullPath([string]$snapshotFile.path)
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "验收后文件缺失: $path"
        }
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        $size = (Get-Item -LiteralPath $path).Length
        if ($hash -ne [string]$snapshotFile.sha256 -or [long]$size -ne [long]$snapshotFile.sizeBytes) {
            throw "验收后文件发生变化: $path"
        }
    }

    $snapshotByRole = @{}
    foreach ($file in @($receipt.snapshot.files)) {
        $snapshotByRole[[string]$file.role] = $file
    }
    if ([IO.Path]::GetFullPath([string]$snapshotByRole.taskCard.path) -ne [IO.Path]::GetFullPath([string]$state.taskCard)) {
        throw "验收快照任务卡与状态不一致"
    }
    if ([IO.Path]::GetFullPath([string]$snapshotByRole.verificationFile.path) -ne [IO.Path]::GetFullPath([string]$state.verificationFile)) {
        throw "验收快照技术报告与状态不一致"
    }
    if (-not (Test-UnderRoot -Path ([string]$snapshotByRole.verificationFile.path) -Root $managementRoot)) {
        throw "技术验收文件不在管理目录"
    }
    $technicalJson = Get-Content -LiteralPath ([string]$snapshotByRole.verificationFile.path) -Raw -Encoding UTF8
    Assert-JsonDocument -Json $technicalJson -SchemaName "technical-verification.schema.json"
    $technical = $technicalJson | ConvertFrom-Json
    if (
        [string]$technical.generator -ne "video-episode-production/tech-verify@1.0" -or
        [string]$technical.verdict -ne "PASS" -or
        [string]$technical.episodeId -ne [string]$state.episodeId -or
        [string]$technical.taskCard.path -ne [IO.Path]::GetFullPath([string]$state.taskCard) -or
        [string]$technical.taskCard.sha256 -ne [string]$snapshotByRole.taskCard.sha256
    ) {
        throw "技术验收未绑定当前任务卡"
    }
    if ([IO.Path]::GetFullPath([string]$snapshotByRole.config.path) -ne $resolvedConfigPath) {
        throw "验收回执配置路径不一致"
    }
    $configuredDedupe = [IO.Path]::GetFullPath([string]$config.dedupeScript)
    if (
        [IO.Path]::GetFullPath([string]$snapshotByRole.dedupeScript.path) -ne $configuredDedupe -or
        (Get-FileHash -LiteralPath $configuredDedupe -Algorithm SHA256).Hash.ToLowerInvariant() -ne [string]$config.dedupeScriptSha256
    ) {
        throw "查重脚本与配置或验收快照不一致"
    }
    $configuredPlatformScript = [IO.Path]::GetFullPath([string]$config.platformScript)
    if ([IO.Path]::GetFullPath([string]$snapshotByRole.platformScript.path) -ne $configuredPlatformScript) {
        throw "平台脚本与配置或验收快照不一致"
    }
    $mediaRoles = @("video", "cover")
    foreach ($role in $mediaRoles) {
        $allowed = $false
        foreach ($root in @($config.allowedMediaRoots)) {
            if (Test-UnderRoot -Path ([string]$snapshotByRole[$role].path) -Root ([string]$root)) {
                $allowed = $true
                break
            }
        }
        if (-not $allowed) {
            throw "$role 不在允许的媒体目录"
        }
    }

    $computedCheckId = Get-SnapshotCheckId `
        -EpisodeId ([string]$receipt.episodeId) `
        -Target $receipt.target `
        -Files @($receipt.snapshot.files) `
        -ValidUntil ([string]$receipt.validUntil) `
        -StatePath ([string]$receipt.snapshot.statePath) `
        -QueuePath ([string]$receipt.snapshot.queuePath) `
        -Checks @($receipt.checks)
    if ($computedCheckId -ne [string]$receipt.checkId) {
        throw "PASS 校验码不匹配"
    }

    [ordered]@{
        decision = "PASS"
        episodeId = [string]$state.episodeId
        targetAccountId = [string]$config.targetAccountId
        scheduledAt = [string]$card.scheduledAt
        video = [string]$queue.video
        cover = [string]$queue.cover
        copyFile = [string]$queue.copyFile
        queueFile = $queuePath
        queueSha256 = (Get-FileHash -LiteralPath $queuePath -Algorithm SHA256).Hash.ToLowerInvariant()
        lockedFiles = @($receipt.snapshot.files | Where-Object { $_.role -ne "state" } | Sort-Object role)
        checkReceipt = $resolvedReceiptPath
        checkId = [string]$receipt.checkId
    } | ConvertTo-Json -Depth 8
}
catch {
    Write-Output "FAIL: $($_.Exception.Message)"
    exit 1
}
