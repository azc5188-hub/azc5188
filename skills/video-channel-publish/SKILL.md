---
name: video-channel-publish
description: 只接收仍有效的发布检查 PASS，提交微信视频号平台“定时发表”，并核对 effectiveTime 和 objectId；不制作或修改成片。
---

# 视频号平台定时发表

本技能只处理用户明确指定的一集，且只有在发布检查 PASS 回执仍有效时工作。本机 Windows 任务和其他本地发布器永久停用。

## 前置条件

- 用户已经明确要求并确认提交真实平台定时。
- 本集状态为 `verified`。
- `验收记录` 中存在 PASS 回执，文件哈希未变化，计划时间尚未过去。
- 配置中的目标账号、任务卡账号和发布清单账号完全一致。

## 工作流程

1. 运行只读预检：

```powershell
pwsh -NoProfile -File scripts/publish-preflight.ps1 `
  -StatePath "<statePath>" `
  -CheckReceiptPath "<checkReceipt>" `
  -ConfigPath "<configPath>"
```

2. 预检失败就停止。不得重新制作、修改检查回执或把 FAIL 改写成 PASS。
3. 获得用户本次明确确认后，先通过 `/auth/auth_finder_list`、`/auth/login_finder` 和 `/auth/auth_data`
   确认当前账号等于配置中的 `targetAccountId`；无法切换时停止。
4. 不使用原始 `node` 手工拼接命令，统一调用提交包装脚本：

```powershell
pwsh -NoProfile -File scripts/submit-platform.ps1 `
  -StatePath "<statePath>" `
  -CheckReceiptPath "<checkReceipt>" `
  -ConfigPath "<configPath>" `
  -UserConfirmed
```

提交包装脚本会先调用 `platform-receipt.ps1 -Action Begin` 锁定全部输入，再在调用
平台脚本前后重复核对哈希，只允许配置指定的 `视频号助手平台定时发布.js`。
提交命令返回后仍需查询平台 `/post/post_list`。

5. 只接受后台实际返回的说明、`effectiveTime`
   和 `objectId`，不接受上传参数或本地 JSON 推断。
6. 把后台核对结果写成 `schedule-receipt.schema.json` 对应的 JSON，并提供哈希锁定的
   `platform-evidence.schema.json` 原始证据：

```powershell
pwsh -NoProfile -File scripts/platform-receipt.ps1 `
  -Action Confirm `
  -StatePath "<statePath>" `
  -QueuePath "<queueFile>" `
  -VerificationFile "<platformVerificationJson>"
```

7. 只有发布清单路径和 SHA256 仍与 `Begin` 时一致，证据中的唯一作品同时满足标题、
   `effectiveTime`、`objectId`、`status=1` 和 `handleStatus=2` 时，才允许进入 `scheduled`。

## 输出

- 更新后的发布清单和本集状态。
- `schedule.status`、`effectiveTime`、`objectId`、`submittedAt` 和原始证据路径。
- 对话中给出成片、封面、检查回执和发布清单的可点击文件。

## 禁止

- 不接收 FAIL、过期 PASS 或哈希不一致的 PASS。
- 不制作、剪辑、转码、复制或替换视频。
- 不查询、创建、修改、启用或恢复任何 Windows 计划任务。
- 不使用 `发布.js`、`自动发布当天清单.ps1` 或 `视频号每日发布执行器.ps1`。
- 不在结果不明时自动重试；必须进入 `blocked` 并等待后台核对。
- 不在同一条回复中等待未来发布时间。
