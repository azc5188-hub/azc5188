#Requires -Version 7.0

param()

$ErrorActionPreference = "Stop"

$root = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$contractDir = Join-Path $root "contracts\v1"
$lockPath = Join-Path $contractDir "contract-lock.json"
$files = @(
    Get-ChildItem -LiteralPath $contractDir -Filter "*.schema.json" -File |
        Sort-Object Name |
        ForEach-Object {
            [ordered]@{
                path = $_.Name
                sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            }
        }
)

$lock = [ordered]@{
    schemaVersion = "1.0"
    updatedAt = (Get-Date).ToString("o")
    files = $files
}
$lock | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $lockPath -Encoding utf8NoBOM
Write-Output "Contract lock updated: $lockPath"
