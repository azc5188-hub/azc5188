# 单集状态与发布清单契约

根契约位于包内 `references/contracts/v1/episode-state.schema.json`；开发源位于项目的 `contracts/v1/`。

## 状态权限

- 本技能只允许写 `planned`、`producing`、`produced`、`verified`、`paused`、`failed`。
- `verified` 必须同时具备脚本、分镜、配音、字幕、视频、封面和发布文案。
- `verified` 必须附带 `tech-verify.ps1` 生成的技术验收 JSON；直接调用状态脚本不能跳过该文件。
- `scheduling`、`scheduled`、`blocked` 和 `published` 只能由发布技能更新。

## 发布清单

`发布清单\YYYY-MM-DD_第N集.json` 在制作阶段只表示候选：

```json
{
  "schemaVersion": "1.0",
  "episodeId": "YYYY-MM-DD_第N集",
  "platform": "wechat_channels",
  "targetAccountId": "demo-account@finder",
  "scheduledAt": "YYYY-MM-DDTHH:mm:ss+08:00",
  "title": "标题",
  "hook": "钩子",
  "video": "C:\\...\\成片.mp4",
  "cover": "C:\\...\\封面.jpg",
  "copyFile": "C:\\...\\发布文案.txt",
  "status": "ready"
}
```

制作技能不得填写 `platformStatus`、`effectiveTime` 或 `objectId`。

发布技能进入 `scheduling` 时会在状态中记录 `queueFile`、`queueSha256` 和 `checkId`，
确认回执时必须使用同一路径和哈希。
