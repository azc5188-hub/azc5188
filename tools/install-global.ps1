#Requires -Version 7.0

param(
    [string]$StageRoot,
    [string]$TargetRoot = (Join-Path $HOME ".codex\skills"),
    [string]$BackupRoot,
    [switch]$Apply
)

$ErrorActionPreference = "Stop"

$workspaceRoot = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
if (-not $StageRoot) {
    $StageRoot = Join-Path $workspaceRoot "staging\global-skills\skills"
}
$stagePath = [IO.Path]::GetFullPath($StageRoot)
$targetPath = [IO.Path]::GetFullPath($TargetRoot)
$names = @(
    "video-topic-radar",
    "video-episode-production",
    "video-publish-check",
    "video-channel-publish"
)

function Assert-ChildPath {
    param(
        [string]$Path,
        [string]$Root
    )
    $fullPath = [IO.Path]::GetFullPath($Path)
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    if (-not $fullPath.StartsWith($fullRoot + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "路径越界: $fullPath"
    }
    return $fullPath
}

function Get-HashMap {
    param([string]$Root)
    $map = @{}
    $files = @(Get-ChildItem -LiteralPath $Root -Recurse -File)
    foreach ($file in $files) {
        $relative = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
        $map[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return $map
}

function Assert-HashMatch {
    param(
        [string]$Source,
        [string]$Target
    )
    $sourceMap = Get-HashMap -Root $Source
    $targetMap = Get-HashMap -Root $Target
    if ($sourceMap.Count -ne $targetMap.Count) {
        throw "文件数量不一致: $Source -> $Target"
    }
    foreach ($key in $sourceMap.Keys) {
        if (-not $targetMap.ContainsKey($key) -or $targetMap[$key] -ne $sourceMap[$key]) {
            throw "文件哈希不一致: $key"
        }
    }
}

if (-not $BackupRoot) {
    $BackupRoot = Join-Path $workspaceRoot ("backups\global-skills\install-" + (Get-Date -Format "yyyyMMdd_HHmmss"))
}
$backupPath = [IO.Path]::GetFullPath($BackupRoot)
if (-not $backupPath.StartsWith($workspaceRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw "备份目录必须位于开发项目内"
}

if (-not (Test-Path -LiteralPath $stagePath -PathType Container)) {
    throw "暂存目录不存在: $stagePath"
}
if (-not (Test-Path -LiteralPath $targetPath -PathType Container)) {
    throw "全局技能目录不存在: $targetPath"
}

$preview = @()
foreach ($name in $names) {
    $source = Assert-ChildPath -Path (Join-Path $stagePath $name) -Root $stagePath
    $target = Assert-ChildPath -Path (Join-Path $targetPath $name) -Root $targetPath
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        throw "暂存技能不存在: $source"
    }
    $preview += [ordered]@{
        name = $name
        source = $source
        target = $target
        sourceFiles = @(Get-ChildItem -LiteralPath $source -Recurse -File).Count
        replacesExisting = Test-Path -LiteralPath $target
    }
}

if (-not $Apply) {
    [ordered]@{
        apply = $false
        targetRoot = $targetPath
        backupRoot = $backupPath
        skills = @($preview)
    } | ConvertTo-Json -Depth 8
    exit 0
}

New-Item -ItemType Directory -Force -Path $backupPath | Out-Null
$results = @()
foreach ($item in $preview) {
    $name = $item.name
    $source = $item.source
    $target = $item.target
    $temp = Assert-ChildPath -Path (Join-Path $targetPath (".install-$name-" + [guid]::NewGuid().ToString('N'))) -Root $targetPath
    $old = Assert-ChildPath -Path (Join-Path $targetPath (".old-$name-" + [guid]::NewGuid().ToString('N'))) -Root $targetPath
    $backup = Join-Path $backupPath $name

    if (Test-Path -LiteralPath $target) {
        Copy-Item -LiteralPath $target -Destination $backup -Recurse -Force
        Assert-HashMatch -Source $target -Target $backup
    }

    Copy-Item -LiteralPath $source -Destination $temp -Recurse -Force
    Assert-HashMatch -Source $source -Target $temp

    $targetMoved = $false
    $installed = $false
    try {
        if (Test-Path -LiteralPath $target) {
            Rename-Item -LiteralPath $target -NewName (Split-Path -Leaf $old)
            $targetMoved = $true
        }
        Rename-Item -LiteralPath $temp -NewName $name
        $installed = $true
        Assert-HashMatch -Source $source -Target $target
        if ($targetMoved -and (Test-Path -LiteralPath $old)) {
            Remove-Item -LiteralPath (Assert-ChildPath -Path $old -Root $targetPath) -Recurse -Force
        }
        $results += [ordered]@{
            name = $name
            installed = $true
            files = @(Get-ChildItem -LiteralPath $target -Recurse -File).Count
            replacedExisting = $targetMoved
            backup = if (Test-Path -LiteralPath $backup) { $backup } else { $null }
        }
    }
    catch {
        if ($installed -and (Test-Path -LiteralPath $target)) {
            $failed = Assert-ChildPath -Path (Join-Path $targetPath (".failed-$name-" + [guid]::NewGuid().ToString('N'))) -Root $targetPath
            Rename-Item -LiteralPath $target -NewName (Split-Path -Leaf $failed)
        }
        if ($targetMoved -and (Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath $target)) {
            Rename-Item -LiteralPath $old -NewName $name
        }
        throw
    }
    finally {
        if (Test-Path -LiteralPath $temp) {
            Remove-Item -LiteralPath (Assert-ChildPath -Path $temp -Root $targetPath) -Recurse -Force
        }
    }
}

[ordered]@{
    apply = $true
    targetRoot = $targetPath
    backupRoot = $backupPath
    skills = @($results)
} | ConvertTo-Json -Depth 8
