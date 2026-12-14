#Requires -Version 7.0

param(
    [string]$OutputRoot
)

$ErrorActionPreference = "Stop"

$root = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
if (-not $OutputRoot) {
    $OutputRoot = Join-Path $root "dist"
}
$outputPath = [IO.Path]::GetFullPath($OutputRoot)
$workspacePrefix = $root.TrimEnd('\') + '\'
if (-not $outputPath.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "打包输出必须位于开发项目内: $outputPath"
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

$validation = @(& pwsh -NoProfile -File (Join-Path $PSScriptRoot "validate-all.ps1") 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw "打包前校验失败: $($validation -join '; ')"
}

if (Test-Path -LiteralPath $outputPath) {
    Remove-Item -LiteralPath $outputPath -Recurse -Force
}
$distSkills = Join-Path $outputPath "skills"
New-Item -ItemType Directory -Force -Path $distSkills | Out-Null

$requiredSkills = @(
    "video-topic-radar",
    "video-episode-production",
    "video-publish-check",
    "video-channel-publish"
)
$contractDir = Join-Path $root "contracts\v1"
foreach ($name in $requiredSkills) {
    $source = Join-Path $root "skills\$name"
    $target = Join-Path $distSkills $name
    Copy-Item -LiteralPath $source -Destination $target -Recurse -Force
    $contractTarget = Join-Path $target "references\contracts\v1"
    New-Item -ItemType Directory -Force -Path $contractTarget | Out-Null
    foreach ($contractFile in Get-ChildItem -LiteralPath $contractDir -Filter "*.json" -File) {
        Copy-Item -LiteralPath $contractFile.FullName -Destination $contractTarget -Force
    }
}

$taskTemplate = Join-Path $root "templates\task-card-template.md"
$taskAssetDir = Join-Path $distSkills "video-episode-production\assets"
New-Item -ItemType Directory -Force -Path $taskAssetDir | Out-Null
Copy-Item -LiteralPath $taskTemplate -Destination (Join-Path $taskAssetDir "task-card-template.md") -Force

$files = @(
    Get-ChildItem -LiteralPath $distSkills -Recurse -File |
        Sort-Object FullName |
        ForEach-Object {
            [ordered]@{
                path = [IO.Path]::GetRelativePath($distSkills, $_.FullName)
                sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            }
        }
)
$manifest = [ordered]@{
    schemaVersion = "1.0"
    packagedAt = (Get-Date).ToString("o")
    sourceFingerprint = Get-SourceFingerprint -Root $root
    skills = $requiredSkills
    files = $files
}
$manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $outputPath "package-manifest.json") -Encoding utf8NoBOM
Write-Output "PACKAGED: $outputPath ($($files.Count) files)"
