---
schemaVersion: "1.0"
episodeId: "YYYY-MM-DD_第N集"
series: "系列名"
episode: 1
date: "YYYY-MM-DD"
platform: "wechat_channels"
targetAccountId: "demo-account@finder"
scheduledAt: "YYYY-MM-DDTHH:mm:ss+08:00"
title: "发布标题"
hook: "结尾或开头钩子"
dedupeQuery: "系列名_第N集"
sourceVideo: "C:\\short-video-workflow\\source\\原片.mp4"
outputDir: "C:\\short-video-workflow\\media\\YYYY-MM-DD_系列_第N集"
copyFile: "发布清单\\YYYY-MM-DD_第N集_发布文案_发布器兼容.txt"
queueFile: "发布清单\\YYYY-MM-DD_第N集.json"
durationMinSec: 45
durationMaxSec: 50
width: 1080
height: 1920
fpsMin: 29
fpsMax: 31
pendingMatchAccepted: false
pendingMatchNote: ""
checkKeywords: ["系列名", "第N集"]
---

# 第N集任务卡

- 目标：按系列定稿规格完成制作并进入技术验收。
- 禁止：调整原片剧情、跳过字幕/封面、直接发布。
- 文案：标题和钩子必须同时出现在发布文案中。
