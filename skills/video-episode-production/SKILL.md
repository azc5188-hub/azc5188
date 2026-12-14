---
name: video-episode-production
description: 为单集视频完成脚本、分镜、配音、字幕、封面、文案、成片和技术验收；只推进到 verified，不提交平台定时或发布。
---

# 短视频单集制作

一次只处理一集。所有恢复信息来自短任务卡和本集状态 JSON，不依赖历史聊天。

## 输入

- 目标项目中的 `短视频流程配置.json`。
- `任务卡_YYYY-MM-DD_第N集.md`。
- 任务卡指定的原片路径。
- 本集状态 `任务状态\YYYY-MM-DD_第N集.json`，存在时先读取。

任务卡缺失、日期或集数不明确、原片缺失时停止。不要自行猜测或扫描 F、G 盘寻找替代素材。

## 制作流程

1. 初始化或读取状态：

```powershell
pwsh -NoProfile -File scripts/episode-state.ps1 `
  -Action Init `
  -ProjectDir "<projectDir>" `
  -TaskCard "<taskCard>"
```

2. 把状态推进到 `producing`，按任务卡完成脚本、分镜、配音、字幕、封面、发布文案和成片。
3. 成片、封面和中间文件只写入任务卡指定的 `outputDir` 或允许的媒体目录。管理目录只保存文字、JSON 和清单。
4. 每写完一个交付物，用 `-Action SetArtifact` 登记绝对路径；脚本会记录 SHA256 和大小。
5. 生成 `发布清单\YYYY-MM-DD_第N集.json`，字段必须符合 `references/state-contract.md`，状态为 `ready`，不填写平台成功字段。
6. 所有交付物登记后把状态推进到 `produced`。
7. 先检查画面、字幕、音频和封面，再执行：

```powershell
pwsh -NoProfile -File scripts/tech-verify.ps1 `
  -StatePath "<statePath>" `
  -TaskCardPath "<taskCard>" `
  -VisualReviewPassed
```

技术核验只接受真实探测数据。测试可以使用预生成的 `-ProbeJson`，不得伪造正式验收。
正式环境未设置 `SHORT_VIDEO_TEST_MODE=1` 时会拒绝 `ProbeJson`。`verified` 必须带
`tech-verify.ps1` 生成的 `generator=video-episode-production/tech-verify@1.0` 验收文件。

## 输出

- 脚本、分镜、配音、字幕、封面、发布文案和成片。
- 完整 `任务状态\YYYY-MM-DD_第N集.json`，状态最多到 `verified`。
- `发布清单\YYYY-MM-DD_第N集.json`，状态 `ready`。
- `制作验收\<episodeId>__technical.json`。

## 禁止

- 不运行 `$video-publish-check` 之外的发布前替代检查，不把制作通过等同于发布 PASS。
- 不连接任何发布账号，不提交微信平台，不立即发表。
- 不修改旧 `发布.js`、每日执行器或 Windows 计划任务。
- 不写入 `scheduling`、`scheduled`、`published`。
- 不使用 `Init -Force` 覆盖已排期、已发布或结果不明的状态。
- 不直接复制成品到未经配置允许的 F、G 盘目录。
