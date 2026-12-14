#Requires -Version 7.0

param(
    [string]$PackageRoot,
    [string]$StagingRoot,
    [string]$GlobalSkillsRoot = (Join-Path $HOME ".codex\skills")
)

$ErrorActionPreference = "Stop"

$root = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
if (-not $PackageRoot) {
    $PackageRoot = Join-Path $root "dist"
}
if (-not $StagingRoot) {
    $StagingRoot = Join-Path $root "staging\global-skills"
}
$packagePath = [IO.Path]::GetFullPath($PackageRoot)
$stagingPath = [IO.Path]::GetFullPath($StagingRoot)
$globalSkillsPath = [IO.Path]::GetFullPath($GlobalSkillsRoot)
$workspacePrefix = $root.TrimEnd('\') + '\'
if (-not $stagingPath.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "安装预览目录必须位于开发项目内: $stagingPath"
}
if (-not (Test-Path -LiteralPath (Join-Path $packagePath "package-manifest.json") -PathType Leaf)) {
    throw "缺少打包清单，请先运行 package-skills.ps1"
}

function Get-SourceFingerprint {
    param([string]$Root)

    $sourceRoots = @(
        (Join-Path $Root "skills"),
        (Join-Path $Root "contracts\v1"),
        (Join-Path $Root "templates")
    )
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($sourceRoot in $sourceRoots) {
        foreach ($file in Get-ChildItem -LiteralPath $sourceRoot -Recurse -File | Sort-Object FullName) {
            $relative = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
            $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            $lines.Add("$relative|$hash")
        }
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes($lines -join "`n")
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

$manifest = Get-Content -LiteralPath (Join-Path $packagePath "package-manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
$currentSourceFingerprint = Get-SourceFingerprint -Root $root
if ([string]$manifest.sourceFingerprint -ne $currentSourceFingerprint) {
    throw "打包版本落后于当前源码，请重新运行 package-skills.ps1"
}

if (Test-Path -LiteralPath $stagingPath) {
    Remove-Item -LiteralPath $stagingPath -Recurse -Force
}

$packageSkills = Join-Path $packagePath "skills"
$stagedSkills = Join-Path $stagingPath "skills"
New-Item -ItemType Directory -Force -Path $stagingPath | Out-Null
Copy-Item -LiteralPath $packageSkills -Destination $stagingPath -Recurse -Force

function Get-RelativeHashMap {
    param(
        [string]$BasePath
    )
    $map = @{}
    $files = @(Get-ChildItem -LiteralPath $BasePath -Recurse -File)
    foreach ($file in $files) {
        $relative = [IO.Path]::GetRelativePath($BasePath, $file.FullName)
        $map[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return $map
}

$summary = foreach ($skill in Get-ChildItem -LiteralPath $stagedSkills -Directory) {
    $source = Join-Path $packageSkills $skill.Name
    $files = @(Get-ChildItem -LiteralPath $skill.FullName -Recurse -File)
    $sourceFiles = @(Get-ChildItem -LiteralPath $source -Recurse -File)
    $sourceHashes = Get-RelativeHashMap -BasePath $source
    $stagedHashes = Get-RelativeHashMap -BasePath $skill.FullName
    $hashMatching = $sourceHashes.Count -eq $stagedHashes.Count
    if ($hashMatching) {
        foreach ($key in $sourceHashes.Keys) {
            if (-not $stagedHashes.ContainsKey($key) -or $stagedHashes[$key] -ne $sourceHashes[$key]) {
                $hashMatching = $false
                break
            }
        }
    }
    if (-not $hashMatching) {
        throw "暂存文件哈希与打包版本不一致: $($skill.Name)"
    }
    [ordered]@{
        name = $skill.Name
        stagedFiles = $files.Count
        sourceFiles = $sourceFiles.Count
        matching = $files.Count -eq $sourceFiles.Count
        hashMatching = $hashMatching
        globalSkillAlreadyExists = Test-Path -LiteralPath (Join-Path $globalSkillsPath $skill.Name)
        stagedPath = $skill.FullName
    }
}

$result = [ordered]@{
    schemaVersion = "1.0"
    generatedAt = (Get-Date).ToString("o")
    globalWritePerformed = $false
    note = "仅生成安装预览；实际安装需要另行确认。"
    skills = @($summary)
}
$resultPath = Join-Path $stagingPath "install-preview.json"
$result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding utf8NoBOM
$result | ConvertTo-Json -Depth 8
