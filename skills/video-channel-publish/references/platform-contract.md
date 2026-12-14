# 平台发布契约

平台核验 JSON 必须符合包内 `references/contracts/v1/schedule-receipt.schema.json`；开发源位于项目的 `contracts/v1/`：

- `episodeId` 必须与当前状态一致。
- `targetAccountId` 必须是配置中的目标账号。
- `description` 必须包含任务卡标题。
- `effectiveTime` 必须使用 `yyyy-MM-dd HH:mm:ss`，并与计划时间完全一致。
- `objectId` 必须来自后台 `post_list`，不能由上传参数生成。
- `rawEvidence` 必须指向标准化后台证据 JSON，且哈希等于 `rawEvidenceSha256`。
- 后台证据必须符合 `platform-evidence.schema.json`，并包含唯一匹配作品：
  `description` 含标题、时间一致、`objectId` 一致、`status=1`、`handleStatus=2`。

如果提交命令失败但无法确认平台是否已接收，状态必须进入 `blocked`。确认没有生成作品后才能回到检查阶段重新操作。

`submit-platform.ps1` 在 Begin 时锁定验收快照中的全部输入哈希，在平台脚本执行前后各核验一次。
视频、封面、文案、任务卡、技术验收文件、发布清单、配置、查重脚本或平台脚本任一变化，
都不得进入 `scheduled`。
