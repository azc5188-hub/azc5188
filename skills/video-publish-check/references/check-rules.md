# 发布检查规则

回执契约位于包内 `references/contracts/v1/publish-check.schema.json`；开发源位于项目的 `contracts/v1/`。

## FAIL 代码

- `STATE_MISSING`、`STATE_STATUS`
- `TASK_CARD`、`ACCOUNT`、`DATE_TIME`
- `ARTIFACT_MISSING`、`HASH_MISMATCH`
- `MEDIA_PATH`、`MANAGEMENT_PATH`
- `TITLE`、`HOOK`、`COPY`
- `QUEUE_MISSING`、`QUEUE_MISMATCH`
- `DEDUPE_UNAVAILABLE`、`DEDUPE_PUBLISHED`、`DEDUPE_PENDING_UNAPPROVED`

PASS 的 `checkId` 由本集标识、目标账号、计划时间和所有输入文件哈希共同计算。`validUntil` 等于计划发布时间；超过该时间不得再用作发布凭证。

`F 盘成片命中` 只用于定位已有文件，不直接判重复，因为当前待发布成片也会被查询命中。
后台发布记录命中数必须为 0；待发布库命中必须有任务卡人工说明。
