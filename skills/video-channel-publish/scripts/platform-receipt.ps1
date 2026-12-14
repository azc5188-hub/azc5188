#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Begin", "Confirm", "Block", "Fail")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$StatePath,

    [string]$CheckReceiptPath,
    [string]$ConfigPath,
    [string]$QueuePath,
    [string]$VerificationFile,
    [string]$Note,
    [switch]$UserConfirmed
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

function Save-Json {
    param(
        [string]$Path,
        [object]$Data
    )
    $tempPath = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    try {
        $Data | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $tempPath -Encoding utf8NoBOM
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}

function Set-StateStatus {
    param(
        [object]$State,
        [string]$Status,
        [string]$HistoryNote
    )
    $State.status = $Status
    $State.history += [pscustomobject][ordered]@{
        status = $Status
        at = (Get-Date).ToString("o")
        actor = "channel-publish"
        note = $HistoryNote
    }
    $State.updatedAt = (Get-Date).ToString("o")
}

function Save-StateJson {
    param(
        [string]$Path,
        [object]$State
    )
    $json = $State | ConvertTo-Json -Depth 12
    Assert-JsonDocument -Json $json -SchemaName "episode-state.schema.json"
    Save-Json -Path $Path -Data $State
}

$resolvedStatePath = [IO.Path]::GetFullPath($StatePath)
if (-not (Test-Path -LiteralPath $resolvedStatePath)) {
    throw "状态文件不存在: $resolvedStatePath"
}
$stateJson = Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
Assert-JsonDocument -Json $stateJson -SchemaName "episode-state.schema.json"
$state = $stateJson | ConvertFrom-Json

if ($Action -eq "Begin") {
    if (-not $UserConfirmed) {
        throw "提交真实平台操作前必须有本次用户明确确认"
    }
    foreach ($required in @($CheckReceiptPath, $ConfigPath)) {
        if ([string]::IsNullOrWhiteSpace($required)) {
            throw "Begin 需要 -CheckReceiptPath 和 -ConfigPath"
        }
    }
    $preflightScript = Join-Path $PSScriptRoot "publish-preflight.ps1"
    $preflight = @(& pwsh -NoProfile -File $preflightScript -StatePath $resolvedStatePath -CheckReceiptPath $CheckReceiptPath -ConfigPath $ConfigPath 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw ($preflight -join "`n")
    }
    $preflightData = ($preflight -join "`n") | ConvertFrom-Json
    if ($preflightData.decision -ne "PASS") {
        throw "发布预检未通过"
    }

    Set-StateStatus -State $state -Status "scheduling" -HistoryNote "用户确认后开始平台定时提交"
    $state.schedule.status = "scheduling"
    $state.schedule.checkId = [string]$preflightData.checkId
    $state.schedule.queueFile = [IO.Path]::GetFullPath([string]$preflightData.queueFile)
    $state.schedule.queueSha256 = [string]$preflightData.queueSha256
    $state.schedule.lockedFiles = @($preflightData.lockedFiles | ForEach-Object {
        [ordered]@{
            path = [IO.Path]::GetFullPath([string]$_.path)
            sha256 = [string]$_.sha256
            sizeBytes = [long]$_.sizeBytes
        }
    })
    $state.schedule.lastError = $null
    Save-StateJson -Path $resolvedStatePath -State $state
    $preflightData | ConvertTo-Json -Depth 8
    exit 0
}

if ($Action -in @("Block", "Fail")) {
    $targetStatus = if ($Action -eq "Block") { "blocked" } else { "failed" }
    Set-StateStatus -State $state -Status $targetStatus -HistoryNote ($Note ?? "平台操作未完成")
    $state.schedule.status = if ($Action -eq "Block") { "blocked" } else { "failed" }
    $state.schedule.lastError = $Note ?? "平台操作未完成"
    Save-StateJson -Path $resolvedStatePath -State $state
    Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
    exit 0
}

if (-not $QueuePath -or -not $VerificationFile) {
    throw "Confirm 需要 -QueuePath 和 -VerificationFile"
}
if ([string]$state.status -ne "scheduling") {
    throw "Confirm 要求状态为 scheduling，当前为 $($state.status)"
}

$resolvedQueuePath = [IO.Path]::GetFullPath($QueuePath)
$resolvedVerificationPath = [IO.Path]::GetFullPath($VerificationFile)
foreach ($path in @($resolvedQueuePath, $resolvedVerificationPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "缺少文件: $path"
    }
}

$queueJson = Get-Content -LiteralPath $resolvedQueuePath -Raw -Encoding UTF8
$verificationJson = Get-Content -LiteralPath $resolvedVerificationPath -Raw -Encoding UTF8
Assert-JsonDocument -Json $queueJson -SchemaName "publish-manifest.schema.json"
Assert-JsonDocument -Json $verificationJson -SchemaName "schedule-receipt.schema.json"
$queue = $queueJson | ConvertFrom-Json
$verification = $verificationJson | ConvertFrom-Json
try {
    foreach ($locked in @($state.schedule.lockedFiles)) {
        $lockedPath = [IO.Path]::GetFullPath([string]$locked.path)
        if (-not (Test-Path -LiteralPath $lockedPath -PathType Leaf)) {
            throw "预检后锁定文件缺失: $lockedPath"
        }
        $lockedHash = (Get-FileHash -LiteralPath $lockedPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $lockedSize = (Get-Item -LiteralPath $lockedPath).Length
        if ($lockedHash -ne [string]$locked.sha256 -or [long]$lockedSize -ne [long]$locked.sizeBytes) {
            throw "预检后锁定文件发生变化: $lockedPath"
        }
    }
    if ($resolvedQueuePath -ne [IO.Path]::GetFullPath([string]$state.schedule.queueFile)) {
        throw "发布清单与 Begin 时锁定的路径不一致"
    }
    $currentQueueHash = (Get-FileHash -LiteralPath $resolvedQueuePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($currentQueueHash -ne [string]$state.schedule.queueSha256) {
        throw "发布清单在预检后发生变化"
    }
    if ([string]$verification.schemaVersion -ne "1.0") { throw "核验文件版本错误" }
    if ([string]$verification.episodeId -ne [string]$state.episodeId) { throw "作品集数不一致" }
    if ([string]$verification.targetAccountId -ne [string]$queue.targetAccountId) { throw "作品账号不一致" }
    if (-not ([string]$verification.description).Contains([string]$queue.title, [StringComparison]::OrdinalIgnoreCase)) { throw "后台说明不包含目标标题" }
    if ([string]::IsNullOrWhiteSpace([string]$verification.objectId)) { throw "后台未返回 objectId" }
    $rawEvidencePath = [string]$verification.rawEvidence
    if (-not [IO.Path]::IsPathRooted($rawEvidencePath)) {
        $rawEvidencePath = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $resolvedVerificationPath) $rawEvidencePath))
    }
    if (-not (Test-Path -LiteralPath $rawEvidencePath -PathType Leaf)) { throw "后台原始证据不存在" }
    $rawEvidenceHash = (Get-FileHash -LiteralPath $rawEvidencePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($rawEvidenceHash -ne [string]$verification.rawEvidenceSha256) {
        throw "后台原始证据哈希不一致"
    }
    $evidenceJson = Get-Content -LiteralPath $rawEvidencePath -Raw -Encoding UTF8
    Assert-JsonDocument -Json $evidenceJson -SchemaName "platform-evidence.schema.json"
    $evidence = $evidenceJson | ConvertFrom-Json
    if (
        [string]$evidence.source -ne "post_list" -or
        [string]$evidence.targetAccountId -ne [string]$queue.targetAccountId
    ) {
        throw "后台原始证据来源或账号不一致"
    }

    $expectedTime = ([DateTimeOffset]::Parse([string]$queue.scheduledAt, [Globalization.CultureInfo]::InvariantCulture)).ToString("yyyy-MM-dd HH:mm:ss")
    if ([string]$verification.effectiveTime -ne $expectedTime) {
        throw "effectiveTime 不一致，期望 $expectedTime，实际 $($verification.effectiveTime)"
    }
    $matchingItems = @($evidence.items | Where-Object {
        [string]$_.objectId -eq [string]$verification.objectId -and
        [string]$_.effectiveTime -eq $expectedTime -and
        ([string]$_.description).Contains([string]$queue.title, [StringComparison]::OrdinalIgnoreCase) -and
        [int]$_.status -eq 1 -and
        [int]$_.handleStatus -eq 2
    })
    if ($matchingItems.Count -ne 1) {
        throw "后台证据中没有唯一的已定时作品"
    }

    $queue | Add-Member -NotePropertyName platformStatus -NotePropertyValue "scheduled" -Force
    $queue | Add-Member -NotePropertyName platformEffectiveTime -NotePropertyValue ([string]$verification.effectiveTime) -Force
    $queue | Add-Member -NotePropertyName platformObjectId -NotePropertyValue ([string]$verification.objectId) -Force
    $queue | Add-Member -NotePropertyName platformSubmittedAt -NotePropertyValue (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Force
    $queue | Add-Member -NotePropertyName checkId -NotePropertyValue ([string]$state.schedule.checkId) -Force
    $queue.status = "scheduled"
    $queueUpdatedJson = $queue | ConvertTo-Json -Depth 12
    Assert-JsonDocument -Json $queueUpdatedJson -SchemaName "publish-manifest.schema.json"
    Save-Json -Path $resolvedQueuePath -Data $queue

    Set-StateStatus -State $state -Status "scheduled" -HistoryNote "平台后台核对通过"
    $state.schedule.status = "scheduled"
    $state.schedule.effectiveTime = [string]$verification.effectiveTime
    $state.schedule.objectId = [string]$verification.objectId
    $state.schedule.submittedAt = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
    $state.schedule.evidenceFile = $resolvedVerificationPath
    $state.schedule.lastError = $null
    Save-StateJson -Path $resolvedStatePath -State $state
    Get-Content -LiteralPath $resolvedStatePath -Raw -Encoding UTF8
}
catch {
    Set-StateStatus -State $state -Status "blocked" -HistoryNote "平台回执核对失败: $($_.Exception.Message)"
    $state.schedule.status = "blocked"
    $state.schedule.lastError = $_.Exception.Message
    Save-StateJson -Path $resolvedStatePath -State $state
    throw
}
