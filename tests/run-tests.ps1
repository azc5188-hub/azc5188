#Requires -Version 7.0

param(
    [switch]$KeepTemp,
    [string]$SkillRoot
)

$ErrorActionPreference = "Stop"

if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey("DateKind")) {
    $PSDefaultParameterValues['ConvertFrom-Json:DateKind'] = "String"
}

$workspaceRoot = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$tmpRoot = Join-Path $PSScriptRoot ".tmp"
$skillRoot = if ($SkillRoot) {
    [IO.Path]::GetFullPath($SkillRoot)
}
else {
    Join-Path $workspaceRoot "skills"
}
$topicScript = Join-Path $skillRoot "video-topic-radar\scripts\topic-store.ps1"
$stateScript = Join-Path $skillRoot "video-episode-production\scripts\episode-state.ps1"
$verifyScript = Join-Path $skillRoot "video-episode-production\scripts\tech-verify.ps1"
$checkScript = Join-Path $skillRoot "video-publish-check\scripts\check-publish.ps1"
$preflightScript = Join-Path $skillRoot "video-channel-publish\scripts\publish-preflight.ps1"
$receiptScript = Join-Path $skillRoot "video-channel-publish\scripts\platform-receipt.ps1"
$zeroDedupe = Join-Path $PSScriptRoot "fixtures\dedupe-zero.ps1"
$publishedDedupe = Join-Path $PSScriptRoot "fixtures\dedupe-published.ps1"
$pendingDedupe = Join-Path $PSScriptRoot "fixtures\dedupe-pending.ps1"
$probeJson = Join-Path $PSScriptRoot "fixtures\probe-valid.json"
$mockSubmit = Join-Path $PSScriptRoot "fixtures\mock-platform-submit.ps1"
$script:testCount = 0
$previousTestMode = $env:SHORT_VIDEO_TEST_MODE
$env:SHORT_VIDEO_TEST_MODE = "1"

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    $script:testCount++
    if (-not $Condition) {
        throw "断言失败: $Message"
    }
}

function Reset-TempDirectory {
    $fullTmp = [IO.Path]::GetFullPath($tmpRoot)
    $workspacePrefix = $workspaceRoot.TrimEnd('\') + '\'
    if (-not $fullTmp.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "测试临时目录越界: $fullTmp"
    }
    if (Test-Path -LiteralPath $fullTmp) {
        Remove-Item -LiteralPath $fullTmp -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $fullTmp | Out-Null
}

function Write-Utf8 {
    param(
        [string]$Path,
        [string]$Text
    )
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Set-Content -LiteralPath $Path -Value $Text -Encoding utf8NoBOM
}

function Quote-YamlString {
    param([string]$Value)
    return ($Value | ConvertTo-Json -Compress)
}

function New-TestProject {
    $id = [guid]::NewGuid().ToString("N")
    $projectDir = Join-Path $tmpRoot "project-$id"
    $mediaRoot = Join-Path $tmpRoot "media-$id"
    New-Item -ItemType Directory -Force -Path $projectDir, $mediaRoot | Out-Null

    $targetAccount = "test-account@finder"
    $localDate = (Get-Date).Date.AddDays(2)
    $scheduled = [DateTimeOffset]::new(
        [datetime]::SpecifyKind($localDate.AddHours(19), [DateTimeKind]::Unspecified),
        [TimeSpan]::FromHours(8)
    )
    $date = $scheduled.ToString("yyyy-MM-dd")
    $episode = 1
    $episodeId = "${date}_第${episode}集"
    $title = "测试标题：权力开始审判"
    $hook = "最后一眼，王座已经换了主人。"
    $keyword = "测试系列_第1集"
    $outputDir = Join-Path $mediaRoot $episodeId
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

    $artifactPaths = [ordered]@{
        script = Join-Path $outputDir "脚本.txt"
        storyboard = Join-Path $outputDir "分镜.md"
        voiceover = Join-Path $outputDir "配音.txt"
        subtitles = Join-Path $outputDir "字幕.srt"
        video = Join-Path $outputDir "成片.fixture"
        cover = Join-Path $outputDir "封面.fixture"
        copyFile = Join-Path $projectDir "发布清单\${date}_第${episode}集_发布文案.txt"
    }
    foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover")) {
        Write-Utf8 -Path $artifactPaths[$name] -Text "fixture:$name"
    }
    Write-Utf8 -Path $artifactPaths.copyFile -Text "$title`n$hook`n$keyword`n#测试话题"

    $queuePath = Join-Path $projectDir "发布清单\${date}_第${episode}集.json"
    $queue = [ordered]@{
        schemaVersion = "1.0"
        episodeId = $episodeId
        platform = "wechat_channels"
        targetAccountId = $targetAccount
        scheduledAt = $scheduled.ToString("o")
        title = $title
        hook = $hook
        video = $artifactPaths.video
        cover = $artifactPaths.cover
        copyFile = $artifactPaths.copyFile
        status = "ready"
    }
    Write-Utf8 -Path $queuePath -Text ($queue | ConvertTo-Json -Depth 8)

    $taskCardPath = Join-Path $projectDir "任务卡_${date}_第${episode}集.md"
    $taskCard = @"
---
schemaVersion: "1.0"
episodeId: $(Quote-YamlString $episodeId)
series: "测试系列"
episode: $episode
date: "$date"
platform: "wechat_channels"
targetAccountId: $(Quote-YamlString $targetAccount)
scheduledAt: $(Quote-YamlString $scheduled.ToString("o"))
title: $(Quote-YamlString $title)
hook: $(Quote-YamlString $hook)
dedupeQuery: "$keyword"
sourceVideo: $(Quote-YamlString $artifactPaths.video)
outputDir: $(Quote-YamlString $outputDir)
copyFile: $(Quote-YamlString $artifactPaths.copyFile)
queueFile: $(Quote-YamlString $queuePath)
durationMinSec: 45
durationMaxSec: 50
width: 1080
height: 1920
fpsMin: 29
fpsMax: 31
pendingMatchAccepted: false
pendingMatchNote: ""
checkKeywords: ["测试系列", "第1集"]
---

# 测试任务卡
"@
    Write-Utf8 -Path $taskCardPath -Text $taskCard

    $localDedupeScript = Join-Path $projectDir "scripts\dedupe.ps1"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $localDedupeScript) | Out-Null
    Copy-Item -LiteralPath $zeroDedupe -Destination $localDedupeScript -Force
    Write-Utf8 -Path (Join-Path $projectDir "scripts\视频号助手平台定时发布.js") -Text "// test fixture; tests do not execute this file"
    $configPath = Join-Path $projectDir "短视频流程配置.json"
    $config = [ordered]@{
        schemaVersion = "1.0"
        projectDir = $projectDir
        managementRoot = $projectDir
        allowedMediaRoots = @($mediaRoot)
        platform = "wechat_channels"
        targetAccountId = $targetAccount
        platformScript = Join-Path $projectDir "scripts\视频号助手平台定时发布.js"
        dedupeScript = $localDedupeScript
        dedupeScriptSha256 = (Get-FileHash -LiteralPath $localDedupeScript -Algorithm SHA256).Hash.ToLowerInvariant()
        defaultScheduleTime = "19:00"
        forbiddenScheduledTaskNames = @("视频号每日19点发布")
        forbiddenFileNames = @("发布.js", "自动发布当天清单.ps1", "视频号每日发布执行器.ps1")
    }
    Write-Utf8 -Path $configPath -Text ($config | ConvertTo-Json -Depth 8)

    return [pscustomobject]@{
        ProjectDir = $projectDir
        MediaRoot = $mediaRoot
        TaskCard = $taskCardPath
        Config = $configPath
        Queue = $queuePath
        OutputDir = $outputDir
        Artifacts = $artifactPaths
        Date = $date
        Episode = $episode
        EpisodeId = $episodeId
        TargetAccount = $targetAccount
        ScheduledAt = $scheduled
        Title = $title
        Hook = $hook
        State = Join-Path $projectDir "任务状态\${date}_第${episode}集.json"
        ReceiptDir = Join-Path $projectDir "验收记录"
    }
}

function Invoke-External {
    param(
        [string]$Script,
        [hashtable]$Parameters,
        [string[]]$PowerShellArgs = @()
    )
    $argsList = @("-NoProfile", "-File", $Script) + $PowerShellArgs
    foreach ($entry in $Parameters.GetEnumerator()) {
        $argsList += "-$($entry.Key)"
        if ($null -ne $entry.Value -and -not ($entry.Value -is [switch])) {
            $argsList += [string]$entry.Value
        }
    }
    $output = @(& pwsh @argsList 2>&1)
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Text = $output -join "`n"
        Lines = $output
    }
}

function Initialize-ProducedState {
    param(
        [object]$Project,
        [switch]$SkipVerification
    )

    $init = Invoke-External -Script $stateScript -Parameters @{
        Action = "Init"
        ProjectDir = $Project.ProjectDir
        TaskCard = $Project.TaskCard
    }
    Assert-True ($init.ExitCode -eq 0) "初始化状态失败: $($init.Text)"

    $producing = Invoke-External -Script $stateScript -Parameters @{
        Action = "SetStatus"
        ProjectDir = $Project.ProjectDir
        StatePath = $Project.State
        Status = "producing"
    }
    Assert-True ($producing.ExitCode -eq 0) "状态进入 producing 失败"

    foreach ($name in @("script", "storyboard", "voiceover", "subtitles", "video", "cover", "copyFile")) {
        $set = Invoke-External -Script $stateScript -Parameters @{
            Action = "SetArtifact"
            ProjectDir = $Project.ProjectDir
            StatePath = $Project.State
            ArtifactName = $name
            ArtifactPath = $Project.Artifacts[$name]
        }
        Assert-True ($set.ExitCode -eq 0) "登记交付物 $name 失败: $($set.Text)"
    }

    $produced = Invoke-External -Script $stateScript -Parameters @{
        Action = "SetStatus"
        ProjectDir = $Project.ProjectDir
        StatePath = $Project.State
        Status = "produced"
    }
    Assert-True ($produced.ExitCode -eq 0) "状态进入 produced 失败"

    if ($SkipVerification) {
        return
    }

    $verify = Invoke-External -Script $verifyScript -Parameters @{
        StatePath = $Project.State
        TaskCardPath = $Project.TaskCard
        ProbeJson = $probeJson
        VisualReviewPassed = [switch]$true
    }
    Assert-True ($verify.ExitCode -eq 0) "技术验收失败: $($verify.Text)"
    $state = Get-Content -LiteralPath $Project.State -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($state.status -eq "verified") "技术验收后状态必须为 verified"
}

function Run-PublishCheck {
    param(
        [object]$Project,
        [string]$DedupeScript = $zeroDedupe
    )
    $localDedupeScript = Join-Path $Project.ProjectDir "scripts\dedupe.ps1"
    Copy-Item -LiteralPath $DedupeScript -Destination $localDedupeScript -Force
    $config = Get-Content -LiteralPath $Project.Config -Raw -Encoding UTF8 | ConvertFrom-Json
    $config.dedupeScript = $localDedupeScript
    $config.dedupeScriptSha256 = (Get-FileHash -LiteralPath $localDedupeScript -Algorithm SHA256).Hash.ToLowerInvariant()
    $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Project.Config -Encoding utf8NoBOM
    return Invoke-External -Script $checkScript -Parameters @{
        StatePath = $Project.State
        ConfigPath = $Project.Config
        ReceiptDir = $Project.ReceiptDir
    }
}

Reset-TempDirectory

try {
    # 选题库在同一来源重复采集时只保留一条。
    $topicInput = Join-Path $tmpRoot "topics.json"
    $topicLibrary = Join-Path $tmpRoot "选题库\选题库.jsonl"
    $topicTime = (Get-Date).ToString("o")
    $topic = [ordered]@{
        title = "荷鲁斯为何失去王座"
        platform = "youtube"
        sourceUrl = "https://example.test/video/1"
        collectedAt = $topicTime
        metrics = @{ views = 1000; likes = 100; comments = 20; shares = 5 }
        commentEvidence = @(@{ text = "这个反转没看懂，求解释"; likes = 12 })
        angle = "用继位冲突解释神话关系"
        audience = "神话故事短视频观众"
        hookCandidates = @("王座不是被抢走的，而是被规则判走的。")
        score = 82
        status = "candidate"
    }
    Write-Utf8 -Path $topicInput -Text (@($topic) | ConvertTo-Json -Depth 8)
    $upsert1 = Invoke-External -Script $topicScript -Parameters @{ Action = "Upsert"; LibraryPath = $topicLibrary; InputFile = $topicInput }
    Assert-True ($upsert1.ExitCode -eq 0) "首次写入选题失败"
    $topic.metrics.views = 1500
    $topic.score = 88
    $topic.collectedAt = (Get-Date).AddMinutes(1).ToString("o")
    Write-Utf8 -Path $topicInput -Text (@($topic) | ConvertTo-Json -Depth 8)
    $upsert2 = Invoke-External -Script $topicScript -Parameters @{ Action = "Upsert"; LibraryPath = $topicLibrary; InputFile = $topicInput }
    Assert-True ($upsert2.ExitCode -eq 0) "第二次写入选题失败"
    $topicLines = @(Get-Content -LiteralPath $topicLibrary -Encoding UTF8 | Where-Object { $_.Trim() })
    Assert-True ($topicLines.Count -eq 1) "选题重复来源必须合并为一条"
    Assert-True (([double](($topicLines[0] | ConvertFrom-Json).score)) -eq 88) "选题评分必须刷新"

    # 生产状态不得从 planned 直接跳到 verified。
    $illegalProject = New-TestProject
    $illegalInit = Invoke-External -Script $stateScript -Parameters @{ Action = "Init"; ProjectDir = $illegalProject.ProjectDir; TaskCard = $illegalProject.TaskCard }
    Assert-True ($illegalInit.ExitCode -eq 0) "非法转换测试初始化失败"
    $illegal = Invoke-External -Script $stateScript -Parameters @{ Action = "SetStatus"; ProjectDir = $illegalProject.ProjectDir; StatePath = $illegalProject.State; Status = "verified" }
    Assert-True ($illegal.ExitCode -ne 0) "planned 不得直接进入 verified"
    $forcedStatus = Invoke-External -Script $stateScript -Parameters @{
        Action = "SetStatus"
        ProjectDir = $illegalProject.ProjectDir
        StatePath = $illegalProject.State
        Status = "paused"
        Force = [switch]$true
    }
    Assert-True ($forcedStatus.ExitCode -ne 0) "SetStatus -Force 必须被拒绝"

    # 制作技能不能绕过技术验收直接写 verified。
    $directVerifyProject = New-TestProject
    Initialize-ProducedState -Project $directVerifyProject -SkipVerification
    $directVerify = Invoke-External -Script $stateScript -Parameters @{
        Action = "SetStatus"
        ProjectDir = $directVerifyProject.ProjectDir
        StatePath = $directVerifyProject.State
        Status = "verified"
    }
    Assert-True ($directVerify.ExitCode -ne 0) "没有技术验收文件不得进入 verified"

    # 完整正向链路：verified -> PASS -> preflight -> scheduling -> scheduled。
    $project = New-TestProject
    Initialize-ProducedState -Project $project
    $check = Run-PublishCheck -Project $project
    Assert-True ($check.ExitCode -eq 0 -and $check.Text.Trim() -eq "PASS") "发布检查必须返回 PASS"
    $receipt = Get-ChildItem -LiteralPath $project.ReceiptDir -Filter "*.json" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    Assert-True ($null -ne $receipt) "PASS 后必须生成验收回执"
    $preflight = Invoke-External -Script $preflightScript -Parameters @{
        StatePath = $project.State
        CheckReceiptPath = $receipt.FullName
        ConfigPath = $project.Config
    }
    Assert-True ($preflight.ExitCode -eq 0 -and $preflight.Text.Contains('"decision": "PASS"')) "发布预检必须通过"

    $minimalReceipt = Get-Content -LiteralPath $receipt.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $minimalReceipt.snapshot.files = @($minimalReceipt.snapshot.files | Where-Object { $_.role -ne "copyFile" })
    $minimalReceiptPath = Join-Path $project.ProjectDir "最小伪造回执.json"
    Write-Utf8 -Path $minimalReceiptPath -Text ($minimalReceipt | ConvertTo-Json -Depth 12)
    $minimalPreflight = Invoke-External -Script $preflightScript -Parameters @{
        StatePath = $project.State
        CheckReceiptPath = $minimalReceiptPath
        ConfigPath = $project.Config
    }
    Assert-True ($minimalPreflight.ExitCode -ne 0) "裁剪文件角色的 PASS 回执必须被拒绝"

    $extendedReceipt = Get-Content -LiteralPath $receipt.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $extendedReceipt.validUntil = $project.ScheduledAt.AddDays(1).ToString("o")
    $extendedReceiptPath = Join-Path $project.ProjectDir "篡改有效期回执.json"
    Write-Utf8 -Path $extendedReceiptPath -Text ($extendedReceipt | ConvertTo-Json -Depth 12)
    $extendedPreflight = Invoke-External -Script $preflightScript -Parameters @{
        StatePath = $project.State
        CheckReceiptPath = $extendedReceiptPath
        ConfigPath = $project.Config
    }
    Assert-True ($extendedPreflight.ExitCode -ne 0) "篡改有效期的 PASS 回执必须被拒绝"

    $beginNoConfirm = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Begin"
        StatePath = $project.State
        CheckReceiptPath = $receipt.FullName
        ConfigPath = $project.Config
    }
    Assert-True ($beginNoConfirm.ExitCode -ne 0) "没有用户确认不得进入 scheduling"

    $submitScript = Join-Path $skillRoot "video-channel-publish\scripts\submit-platform.ps1"
    $begin = Invoke-External -Script $submitScript -Parameters @{
        StatePath = $project.State
        CheckReceiptPath = $receipt.FullName
        ConfigPath = $project.Config
        UserConfirmed = [switch]$true
        AdapterScript = $mockSubmit
    }
    Assert-True ($begin.ExitCode -eq 0) "用户确认后模拟提交应成功: $($begin.Text)"

    $rawEvidence = Join-Path $project.ProjectDir "平台证据.json"
    $evidence = [ordered]@{
        source = "post_list"
        queriedAt = (Get-Date).ToString("o")
        targetAccountId = $project.TargetAccount
        items = @(
            [ordered]@{
                description = $project.Title
                effectiveTime = $project.ScheduledAt.ToString("yyyy-MM-dd HH:mm:ss")
                objectId = "export/test-object-id"
                status = 1
                handleStatus = 2
            }
        )
    }
    Write-Utf8 -Path $rawEvidence -Text ($evidence | ConvertTo-Json -Depth 8)
    $verificationPath = Join-Path $project.ProjectDir "平台核验.json"
    $verification = [ordered]@{
        schemaVersion = "1.0"
        episodeId = $project.EpisodeId
        targetAccountId = $project.TargetAccount
        description = $project.Title
        effectiveTime = $project.ScheduledAt.ToString("yyyy-MM-dd HH:mm:ss")
        objectId = "export/test-object-id"
        verifiedAt = (Get-Date).ToString("o")
        rawEvidence = $rawEvidence
        rawEvidenceSha256 = (Get-FileHash -LiteralPath $rawEvidence -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    Write-Utf8 -Path $verificationPath -Text ($verification | ConvertTo-Json -Depth 8)
    $confirm = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Confirm"
        StatePath = $project.State
        QueuePath = $project.Queue
        VerificationFile = $verificationPath
    }
    Assert-True ($confirm.ExitCode -eq 0) "平台回执核对失败: $($confirm.Text)"
    $scheduledState = Get-Content -LiteralPath $project.State -Raw -Encoding UTF8 | ConvertFrom-Json
    $scheduledQueue = Get-Content -LiteralPath $project.Queue -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($scheduledState.status -eq "scheduled") "平台核对成功后状态必须为 scheduled"
    Assert-True ($scheduledQueue.platformObjectId -eq "export/test-object-id") "发布清单必须记录 objectId"
    $forceReset = Invoke-External -Script $stateScript -Parameters @{
        Action = "Init"
        ProjectDir = $project.ProjectDir
        TaskCard = $project.TaskCard
        Force = [switch]$true
    }
    Assert-True ($forceReset.ExitCode -ne 0) "Init -Force 不得覆盖已排期状态"

    # PASS 后任意文件变化必须让预检失败。
    $staleProject = New-TestProject
    Initialize-ProducedState -Project $staleProject
    $staleCheck = Run-PublishCheck -Project $staleProject
    Assert-True ($staleCheck.ExitCode -eq 0) "过期测试首次检查应为 PASS"
    $staleReceipt = Get-ChildItem -LiteralPath $staleProject.ReceiptDir -Filter "*.json" | Select-Object -First 1
    Add-Content -LiteralPath $staleProject.Artifacts.copyFile -Value "changed-after-pass" -Encoding utf8NoBOM
    $stalePreflight = Invoke-External -Script $preflightScript -Parameters @{
        StatePath = $staleProject.State
        CheckReceiptPath = $staleReceipt.FullName
        ConfigPath = $staleProject.Config
    }
    Assert-True ($stalePreflight.ExitCode -ne 0) "PASS 后文件变化必须阻断发布"

    # 后台查重命中必须 FAIL。
    $duplicateProject = New-TestProject
    Initialize-ProducedState -Project $duplicateProject
    $duplicateCheck = Run-PublishCheck -Project $duplicateProject -DedupeScript $publishedDedupe
    Assert-True ($duplicateCheck.ExitCode -ne 0 -and $duplicateCheck.Text.Trim() -eq "FAIL") "后台查重命中必须 FAIL"

    # 待发布候选未人工确认时必须 FAIL。
    $pendingProject = New-TestProject
    Initialize-ProducedState -Project $pendingProject
    $pendingCheck = Run-PublishCheck -Project $pendingProject -DedupeScript $pendingDedupe
    Assert-True ($pendingCheck.ExitCode -ne 0 -and $pendingCheck.Text.Trim() -eq "FAIL") "未确认的待发布候选必须 FAIL"

    # 空钩子不能被字符串匹配误判为通过。
    $emptyHookProject = New-TestProject
    Initialize-ProducedState -Project $emptyHookProject
    $taskCardText = Get-Content -LiteralPath $emptyHookProject.TaskCard -Raw -Encoding UTF8
    $taskCardText = $taskCardText -replace '(?m)^hook:.*$', 'hook: ""'
    Set-Content -LiteralPath $emptyHookProject.TaskCard -Value $taskCardText -Encoding utf8NoBOM
    $emptyHookCheck = Run-PublishCheck -Project $emptyHookProject
    Assert-True ($emptyHookCheck.ExitCode -ne 0 -and $emptyHookCheck.Text.Trim() -eq "FAIL") "空钩子必须 FAIL"

    # 验收回执不得写到项目管理目录之外。
    $outsideReceiptProject = New-TestProject
    Initialize-ProducedState -Project $outsideReceiptProject
    $outsideReceiptDir = Join-Path $tmpRoot "outside-receipts"
    $outsideCheck = Invoke-External -Script $checkScript -Parameters @{
        StatePath = $outsideReceiptProject.State
        ConfigPath = $outsideReceiptProject.Config
        ReceiptDir = $outsideReceiptDir
    }
    Assert-True ($outsideCheck.ExitCode -ne 0 -and $outsideCheck.Text.Trim() -eq "FAIL") "项目外回执目录必须 FAIL"
    Assert-True (-not (Test-Path -LiteralPath $outsideReceiptDir)) "项目外回执目录不得被创建"

    # 平台 effectiveTime 不一致时必须进入 blocked。
    $blockedProject = New-TestProject
    Initialize-ProducedState -Project $blockedProject
    $blockedCheck = Run-PublishCheck -Project $blockedProject
    Assert-True ($blockedCheck.ExitCode -eq 0) "blocked 用例首次检查应为 PASS"
    $blockedReceipt = Get-ChildItem -LiteralPath $blockedProject.ReceiptDir -Filter "*.json" | Select-Object -First 1
    $blockedBegin = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Begin"
        StatePath = $blockedProject.State
        CheckReceiptPath = $blockedReceipt.FullName
        ConfigPath = $blockedProject.Config
        UserConfirmed = [switch]$true
    }
    Assert-True ($blockedBegin.ExitCode -eq 0) "blocked 用例 Begin 应成功"
    $blockedEvidence = Join-Path $blockedProject.ProjectDir "平台证据.json"
    $blockedEvidenceData = [ordered]@{
        source = "post_list"
        queriedAt = (Get-Date).ToString("o")
        targetAccountId = $blockedProject.TargetAccount
        items = @(
            [ordered]@{
                description = $blockedProject.Title
                effectiveTime = $blockedProject.ScheduledAt.AddMinutes(-1).ToString("yyyy-MM-dd HH:mm:ss")
                objectId = "export/wrong-time"
                status = 1
                handleStatus = 2
            }
        )
    }
    Write-Utf8 -Path $blockedEvidence -Text ($blockedEvidenceData | ConvertTo-Json -Depth 8)
    $blockedVerificationPath = Join-Path $blockedProject.ProjectDir "平台核验错误.json"
    $blockedVerification = [ordered]@{
        schemaVersion = "1.0"
        episodeId = $blockedProject.EpisodeId
        targetAccountId = $blockedProject.TargetAccount
        description = $blockedProject.Title
        effectiveTime = $blockedProject.ScheduledAt.AddMinutes(-1).ToString("yyyy-MM-dd HH:mm:ss")
        objectId = "export/wrong-time"
        verifiedAt = (Get-Date).ToString("o")
        rawEvidence = $blockedEvidence
        rawEvidenceSha256 = (Get-FileHash -LiteralPath $blockedEvidence -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    Write-Utf8 -Path $blockedVerificationPath -Text ($blockedVerification | ConvertTo-Json -Depth 8)
    $blockedConfirm = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Confirm"
        StatePath = $blockedProject.State
        QueuePath = $blockedProject.Queue
        VerificationFile = $blockedVerificationPath
    }
    Assert-True ($blockedConfirm.ExitCode -ne 0) "effectiveTime 不一致时 Confirm 必须失败"
    $blockedState = Get-Content -LiteralPath $blockedProject.State -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($blockedState.status -eq "blocked") "平台回执不一致后状态必须为 blocked"

    # 预检后替换发布清单路径必须被拒绝。
    $swapProject = New-TestProject
    Initialize-ProducedState -Project $swapProject
    $swapCheck = Run-PublishCheck -Project $swapProject
    Assert-True ($swapCheck.ExitCode -eq 0) "清单替换用例首次检查应为 PASS"
    $swapReceipt = Get-ChildItem -LiteralPath $swapProject.ReceiptDir -Filter "*.json" | Select-Object -First 1
    $swapBegin = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Begin"
        StatePath = $swapProject.State
        CheckReceiptPath = $swapReceipt.FullName
        ConfigPath = $swapProject.Config
        UserConfirmed = [switch]$true
    }
    Assert-True ($swapBegin.ExitCode -eq 0) "清单替换用例 Begin 应成功"
    $swappedQueuePath = Join-Path $swapProject.ProjectDir "发布清单\替换清单.json"
    Copy-Item -LiteralPath $swapProject.Queue -Destination $swappedQueuePath -Force
    $swapConfirm = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Confirm"
        StatePath = $swapProject.State
        QueuePath = $swappedQueuePath
        VerificationFile = $verificationPath
    }
    Assert-True ($swapConfirm.ExitCode -ne 0) "预检后替换发布清单必须被拒绝"

    # Begin 后替换成片必须让 Confirm 进入 blocked。
    $lockedProject = New-TestProject
    Initialize-ProducedState -Project $lockedProject
    $lockedCheck = Run-PublishCheck -Project $lockedProject
    Assert-True ($lockedCheck.ExitCode -eq 0) "锁定文件用例首次检查应为 PASS"
    $lockedReceipt = Get-ChildItem -LiteralPath $lockedProject.ReceiptDir -Filter "*.json" | Select-Object -First 1
    $lockedSubmit = Invoke-External -Script (Join-Path $skillRoot "video-channel-publish\scripts\submit-platform.ps1") -Parameters @{
        StatePath = $lockedProject.State
        CheckReceiptPath = $lockedReceipt.FullName
        ConfigPath = $lockedProject.Config
        UserConfirmed = [switch]$true
        AdapterScript = $mockSubmit
    }
    Assert-True ($lockedSubmit.ExitCode -eq 0) "锁定文件用例模拟提交应成功"
    Add-Content -LiteralPath $lockedProject.Artifacts.video -Value "changed-after-lock" -Encoding utf8NoBOM
    $lockedConfirm = Invoke-External -Script $receiptScript -Parameters @{
        Action = "Confirm"
        StatePath = $lockedProject.State
        QueuePath = $lockedProject.Queue
        VerificationFile = $verificationPath
    }
    Assert-True ($lockedConfirm.ExitCode -ne 0) "Begin 后成片变化必须阻断 Confirm"

    # 允许出现在可执行脚本中的旧发布路径必须完全不使用。
    $scriptFiles = @(Get-ChildItem -LiteralPath $skillRoot -Recurse -Filter *.ps1)
    foreach ($file in $scriptFiles) {
        $text = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
        Assert-True ($text -notmatch "\bschtasks(\.exe)?\b") "禁止 schtasks: $($file.Name)"
        Assert-True ($text -notmatch "Start-ScheduledTask|Register-ScheduledTask|Set-ScheduledTask") "禁止修改计划任务: $($file.Name)"
        Assert-True ($text -notmatch "[\\/]发布\.js") "禁止旧发布.js: $($file.Name)"
        Assert-True ($text -notmatch "自动发布当天清单\.ps1|视频号每日发布执行器\.ps1") "禁止旧每日执行器: $($file.Name)"
    }

    Write-Output "ALL TESTS PASSED ($script:testCount assertions)"
}
finally {
    $env:SHORT_VIDEO_TEST_MODE = $previousTestMode
    if (-not $KeepTemp) {
        $fullTmp = [IO.Path]::GetFullPath($tmpRoot)
        $workspacePrefix = $workspaceRoot.TrimEnd('\') + '\'
        if ($fullTmp.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $fullTmp)) {
            Remove-Item -LiteralPath $fullTmp -Recurse -Force
        }
    }
}

# 负向用例会故意启动返回非零的脚本；全部断言通过后显式以成功状态结束。
exit 0
