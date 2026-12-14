#Requires -Version 7.0

param(
    [switch]$RunTests,
    [string]$QuickValidatorPath
)

$ErrorActionPreference = "Stop"

$root = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$skillsRoot = Join-Path $root "skills"
$contractDir = Join-Path $root "contracts\v1"
$requiredSkills = @(
    "video-topic-radar",
    "video-episode-production",
    "video-publish-check",
    "video-channel-publish"
)
$failures = [Collections.Generic.List[string]]::new()

function Add-Failure {
    param([string]$Message)
    $failures.Add($Message)
}

foreach ($name in $requiredSkills) {
    $skillDir = Join-Path $skillsRoot $name
    foreach ($relative in @("SKILL.md", "agents\openai.yaml")) {
        if (-not (Test-Path -LiteralPath (Join-Path $skillDir $relative) -PathType Leaf)) {
            Add-Failure "$name 缺少 $relative"
        }
    }
    $skillFile = Join-Path $skillDir "SKILL.md"
    if (Test-Path -LiteralPath $skillFile -PathType Leaf) {
        $skillText = Get-Content -LiteralPath $skillFile -Raw -Encoding UTF8
        if ($skillText -notmatch "(?s)\A---\r?\n.*?\r?\n---") {
            Add-Failure "$name 的 SKILL.md 缺少 YAML frontmatter"
        }
        if ($skillText -notmatch "(?m)^name:\s*$([regex]::Escape($name))\s*$") {
            Add-Failure "$name 的 SKILL.md name 与目录名不一致"
        }
        if ($skillText -notmatch "(?m)^description:\s*\S") {
            Add-Failure "$name 的 SKILL.md 缺少 description"
        }
    }
}

$extraSkills = @(Get-ChildItem -LiteralPath $skillsRoot -Directory | Where-Object { $requiredSkills -notcontains $_.Name })
foreach ($extra in $extraSkills) {
    Add-Failure "发现未列入计划的技能目录: $($extra.Name)"
}

if ($QuickValidatorPath) {
    $quickValidator = [IO.Path]::GetFullPath($QuickValidatorPath)
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) {
        Add-Failure "指定了 QuickValidatorPath，但未找到 Python"
    }
    elseif (-not (Test-Path -LiteralPath $quickValidator -PathType Leaf)) {
        Add-Failure "QuickValidatorPath 不存在: $quickValidator"
    }
    else {
        foreach ($name in $requiredSkills) {
            $skillDir = Join-Path $skillsRoot $name
            $output = @(& $python.Source -X utf8 $quickValidator $skillDir 2>&1)
            if ($LASTEXITCODE -ne 0) {
                Add-Failure "$name quick_validate 失败: $($output -join '; ')"
            }
        }
    }
}

foreach ($schema in Get-ChildItem -LiteralPath $contractDir -Filter "*.schema.json" -File) {
    try {
        Get-Content -LiteralPath $schema.FullName -Raw -Encoding UTF8 | ConvertFrom-Json | Out-Null
    }
    catch {
        Add-Failure "JSON 契约语法错误 $($schema.Name): $($_.Exception.Message)"
    }
}

$exampleContracts = @(
    @{ Json = "templates\短视频流程配置.example.json"; Schema = "workflow-config.schema.json" },
    @{ Json = "templates\publish-manifest.example.json"; Schema = "publish-manifest.schema.json" },
    @{ Json = "templates\platform-evidence.example.json"; Schema = "platform-evidence.schema.json" },
    @{ Json = "templates\schedule-receipt.example.json"; Schema = "schedule-receipt.schema.json" }
)
foreach ($item in $exampleContracts) {
    $jsonPath = Join-Path $root $item.Json
    $schemaPath = Join-Path $contractDir $item.Schema
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {
        Add-Failure "缺少示例文件: $($item.Json)"
        continue
    }
    $json = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8
    try {
        if (-not (Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction Stop)) {
            Add-Failure "示例不符合契约: $($item.Json)"
        }
    }
    catch {
        Add-Failure "示例契约校验失败 $($item.Json): $($_.Exception.Message)"
    }
}

$lockPath = Join-Path $contractDir "contract-lock.json"
if (-not (Test-Path -LiteralPath $lockPath -PathType Leaf)) {
    Add-Failure "缺少 contract-lock.json"
}
else {
    $lock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $actualFiles = @(Get-ChildItem -LiteralPath $contractDir -Filter "*.schema.json" -File | Sort-Object Name)
    if (@($lock.files).Count -ne $actualFiles.Count) {
        Add-Failure "契约锁文件数量不一致"
    }
    foreach ($file in $actualFiles) {
        $locked = @($lock.files) | Where-Object { $_.path -eq $file.Name } | Select-Object -First 1
        if (-not $locked) {
            Add-Failure "契约锁缺少文件: $($file.Name)"
            continue
        }
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne [string]$locked.sha256) {
            Add-Failure "契约哈希不一致: $($file.Name)"
        }
    }
}

foreach ($script in Get-ChildItem -LiteralPath $root -Recurse -Filter *.ps1 -File) {
    $tokens = $null
    $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        Add-Failure "PowerShell 语法错误 $($script.FullName): $($parseErrors.Message -join '; ')"
    }

    if ($script.FullName.Contains("$([IO.Path]::DirectorySeparatorChar)skills$([IO.Path]::DirectorySeparatorChar)")) {
        $text = Get-Content -LiteralPath $script.FullName -Raw -Encoding UTF8
        if ($text -match "\bschtasks(\.exe)?\b|Start-ScheduledTask|Register-ScheduledTask|Set-ScheduledTask") {
            Add-Failure "技能脚本包含计划任务操作: $($script.FullName)"
        }
        if ($text -match "[\\/]发布\.js|自动发布当天清单\.ps1|视频号每日发布执行器\.ps1") {
            Add-Failure "技能脚本包含旧发布器: $($script.FullName)"
        }
    }
}

foreach ($doc in Get-ChildItem -LiteralPath $skillsRoot -Recurse -Filter *.md -File) {
    $text = Get-Content -LiteralPath $doc.FullName -Raw -Encoding UTF8
    if ($text -match "\bTODO\b|\bFIXME\b|\[TODO\]") {
        Add-Failure "文档包含未完成标记: $($doc.FullName)"
    }
}

if ($RunTests) {
    $testRunner = Join-Path $root "tests\run-tests.ps1"
    $testOutput = @(& pwsh -NoProfile -File $testRunner 2>&1)
    if ($LASTEXITCODE -ne 0) {
        Add-Failure "测试失败: $($testOutput -join '; ')"
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Output "FAIL: $_" }
    exit 1
}

Write-Output "VALIDATION PASSED: skills=$($requiredSkills.Count); contracts=$(@(Get-ChildItem -LiteralPath $contractDir -Filter '*.schema.json' -File).Count)"
