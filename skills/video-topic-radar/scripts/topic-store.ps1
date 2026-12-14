#Requires -Version 7.0

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("Upsert", "List", "SetStatus")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$LibraryPath,

    [string]$InputFile,
    [string]$TopicId,

    [ValidateSet("candidate", "selected", "used", "rejected")]
    [string]$Status,

    [double]$MinScore = 0,
    [int]$Top = 50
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

function ConvertTo-NormalizedText {
    param([string]$Text)
    if (-not $Text) {
        return ""
    }
    return ($Text.Normalize([Text.NormalizationForm]::FormKC).ToLowerInvariant() -replace "[\s_\-—–·：:，,。.!！?？（）()【】\[\]]", "")
}

function Get-TopicId {
    param(
        [string]$Platform,
        [string]$SourceUrl,
        [string]$Title
    )

    $raw = "{0}|{1}|{2}" -f $Platform, $SourceUrl.Trim(), (ConvertTo-NormalizedText $Title)
    $bytes = [Text.Encoding]::UTF8.GetBytes($raw)
    $hash = [Security.Cryptography.SHA256]::HashData($bytes)
    return [Convert]::ToHexString($hash).ToLowerInvariant()
}

function ConvertTo-DateTimeOffset {
    param(
        [object]$Value,
        [string]$FieldName
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        throw "字段 $FieldName 不能为空"
    }
    try {
        return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    catch {
        throw "字段 $FieldName 不是有效时间: $Value"
    }
}

function Read-Library {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }

    $records = [Collections.Generic.List[object]]::new()
    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }
        $records.Add(($line | ConvertFrom-Json))
    }
    return $records.ToArray()
}

function Save-Library {
    param(
        [string]$Path,
        [object[]]$Records
    )

    $parent = Split-Path -Parent $Path
    if ($parent) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }

    $tempPath = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    try {
        $lines = foreach ($record in $Records) {
            $record | ConvertTo-Json -Depth 10 -Compress
        }
        [IO.File]::WriteAllLines($tempPath, [string[]]$lines, [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}

$records = @(Read-Library -Path $LibraryPath)

if ($Action -eq "List") {
    @($records |
        Where-Object { [double]$_.score -ge $MinScore } |
        Sort-Object @{ Expression = { [double]$_.score }; Descending = $true }, lastSeen -Descending |
        Select-Object -First $Top) | ConvertTo-Json -Depth 10
    exit 0
}

if ($Action -eq "SetStatus") {
    if (-not $TopicId -or -not $Status) {
        throw "SetStatus 需要 -TopicId 和 -Status"
    }
    $record = $records | Where-Object { $_.topicId -eq $TopicId } | Select-Object -First 1
    if (-not $record) {
        throw "未找到选题: $TopicId"
    }
    $record.status = $Status
    $record.lastSeen = (Get-Date).ToString("o")
    Save-Library -Path $LibraryPath -Records $records
    $record | ConvertTo-Json -Depth 10
    exit 0
}

if (-not $InputFile -or -not (Test-Path -LiteralPath $InputFile)) {
    throw "Upsert 需要有效 -InputFile"
}

$incoming = Get-Content -LiteralPath $InputFile -Raw -Encoding UTF8 | ConvertFrom-Json
$incoming = @($incoming)
$byId = @{}
foreach ($record in $records) {
    $byId[[string]$record.topicId] = $record
}

$now = (Get-Date).ToString("o")
foreach ($item in $incoming) {
    foreach ($field in @("title", "platform", "sourceUrl", "angle", "audience", "hookCandidates", "score", "status")) {
        if ($null -eq $item.$field -or [string]::IsNullOrWhiteSpace([string]$item.$field)) {
            throw "选题缺少字段: $field"
        }
    }
    if ([double]$item.score -lt 0 -or [double]$item.score -gt 100) {
        throw "选题 score 必须在 0 到 100 之间"
    }
    if (@($item.hookCandidates).Count -eq 0) {
        throw "选题至少需要一个 hookCandidates"
    }
    if (@("candidate", "selected", "used", "rejected") -notcontains [string]$item.status) {
        throw "无效选题状态: $($item.status)"
    }

    $id = Get-TopicId -Platform ([string]$item.platform) -SourceUrl ([string]$item.sourceUrl) -Title ([string]$item.title)
    $existing = $byId[$id]
    $firstSeen = if ($existing) { [string]$existing.firstSeen } else { $now }
    $effectiveStatus = [string]$item.status
    if ($existing -and @("selected", "used", "rejected") -contains [string]$existing.status -and $item.status -eq "candidate") {
        $effectiveStatus = [string]$existing.status
    }

    $metrics = [ordered]@{ views = 0; likes = 0; comments = 0; shares = 0 }
    if ($item.metrics) {
        foreach ($name in @("views", "likes", "comments", "shares")) {
            if ($null -ne $item.metrics.$name) {
                $metrics[$name] = [int]$item.metrics.$name
            }
        }
    }

    $evidence = @()
    if ($item.commentEvidence) {
        $evidence = @($item.commentEvidence | ForEach-Object {
            if ([string]::IsNullOrWhiteSpace([string]$_.text)) {
                throw "commentEvidence.text 不能为空"
            }
            [ordered]@{
                text = [string]$_.text
                likes = if ($null -ne $_.likes) { [int]$_.likes } else { 0 }
            }
        })
    }

    $record = [ordered]@{
        schemaVersion = "1.0"
        topicId = $id
        title = [string]$item.title
        platform = [string]$item.platform
        sourceUrl = [string]$item.sourceUrl
        collectedAt = (ConvertTo-DateTimeOffset $item.collectedAt "collectedAt").ToString("o")
        publishedAt = if ($item.publishedAt) { (ConvertTo-DateTimeOffset $item.publishedAt "publishedAt").ToString("o") } else { $null }
        metrics = $metrics
        commentEvidence = $evidence
        angle = [string]$item.angle
        audience = [string]$item.audience
        hookCandidates = @($item.hookCandidates | ForEach-Object { [string]$_ })
        score = [double]$item.score
        status = $effectiveStatus
        firstSeen = $firstSeen
        lastSeen = $now
    }

    Assert-JsonDocument -Json ($record | ConvertTo-Json -Depth 10) -SchemaName "topic-record.schema.json"
    $byId[$id] = [pscustomobject]$record
}

$allRecords = @($byId.Values | Sort-Object lastSeen -Descending)
Save-Library -Path $LibraryPath -Records $allRecords
Write-Output "Upserted=$($incoming.Count); Total=$($allRecords.Count)"
