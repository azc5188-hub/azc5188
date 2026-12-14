# 选题记录契约

根契约位于包内 `references/contracts/v1/topic-record.schema.json`；开发源位于项目的 `contracts/v1/`。脚本写入前会补齐并校验以下字段：

- `topicId`：由标准化的平台、来源地址和标题计算 SHA256。
- `title`、`platform`、`sourceUrl`、`collectedAt`。
- `metrics`：浏览、点赞、评论、转发；缺失字段按 0 处理。
- `commentEvidence`：最多保留最能证明需求的公开评论，必须带原文。
- `angle`、`audience`、`hookCandidates`。
- `score`：0 到 100，综合需求强度、表现、适配度和重复风险。
- `status`：`candidate`、`selected`、`used` 或 `rejected`。
- `firstSeen`、`lastSeen`。

同一 `topicId` 再次采集时更新指标、证据、评分和 `lastSeen`，不重复追加。
