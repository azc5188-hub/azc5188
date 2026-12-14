# Short Video Workflow Skills

[![Validate](https://github.com/azc5188-hub/azc5188/actions/workflows/validate.yml/badge.svg)](https://github.com/azc5188-hub/azc5188/actions/workflows/validate.yml)

一个面向 Codex 的短视频工作流工具包：把选题、单集制作、发布检查和平台交接拆成四个可组合的技能，用 JSON Schema 和 SHA256 回执约束每一步。项目以 Windows PowerShell 7 为主要运行环境，文档与示例使用中文。

> 这是实际工作流工具，不是微信、视频号或抖音的官方 SDK。仓库不包含账号凭据、登录态、发布数据或平台自动化脚本。

## 解决什么问题

自动化发布最常见的事故不是脚本不会运行，而是运行了错误版本的文件、重复提交或把未验收的成片送进平台。本项目把关键边界写成可执行规则：

- **基于内容的回执**：文件路径、SHA256、大小和检查结论绑定。成片、封面、文案或清单变化后，旧检查结果自动失效。
- **职责分离**：制作只到 `verified`；只读检查输出 `PASS` 或 `FAIL`；平台交接只接受仍有效的 `PASS`。
- **提交前锁定**：提交适配器运行前后都重新核验文件，平台返回后必须用后台证据确认实际生效时间和作品 ID。
- **失败时停止**：回执不一致、结果不明或缺少证据时进入 `blocked`，不自动循环重试。
- **时区一致**：JSON 中的 ISO 时间保留原始偏移量，北京时间与 UTC 运行环境得到相同的计划时间。
- **无真实账号也能验证逻辑**：测试使用临时目录、模拟查重输出、模拟探测数据和模拟提交适配器。

## 四个技能

| 技能 | 职责 | 停止位置 |
| --- | --- | --- |
| `video-topic-radar` | 把公开来源整理成去重、可追溯的选题记录 | 写入 `选题库.jsonl` |
| `video-episode-production` | 管理单集任务状态、交付物和媒体技术验收 | `verified` |
| `video-publish-check` | 只读检查日期、账号、文案、路径、状态和查重结果 | 生成哈希锁定的 `PASS` 回执 |
| `video-channel-publish` | 核验仍有效的 `PASS`，调用提交边界并校对后台证据 | `scheduled` 或 `blocked` |

`contracts/v1/` 定义 9 份 JSON Schema，`templates/` 提供配置、任务卡和回执样例。`tools/` 负责校验、打包、暂存预览和安装。

## 快速开始

需要 Windows、PowerShell 7；正式媒体验收还需要 `ffprobe` 在 `PATH` 中可用。

```powershell
git clone https://github.com/azc5188-hub/azc5188.git
Set-Location azc5188

# 校验技能结构、JSON 契约、示例、锁文件和脚本语法
pwsh -NoProfile -File .\tools\validate-all.ps1

# 运行完整的模拟流程与哈希锁定测试
pwsh -NoProfile -File .\tests\run-tests.ps1
```

当前测试套件覆盖选题持久化、状态机、制作验收、只读发布检查、查重分支、提交回执、后台证据校对，以及多个篡改和路径越界场景。

## 打包与安装

```powershell
# 生成 dist/ 和带源码指纹的 package-manifest.json
pwsh -NoProfile -File .\tools\package-skills.ps1

# 生成 staging/ 下的安装预览，不写入 Codex 技能目录
pwsh -NoProfile -File .\tools\install-staging.ps1

# 默认只输出安装计划；加 -Apply 才会安装到 $HOME\.codex\skills
pwsh -NoProfile -File .\tools\install-global.ps1
```

安装工具默认使用当前用户的 `.codex\skills`，也可以通过 `-TargetRoot` 和 `-GlobalSkillsRoot` 指定位置。`-Apply` 会先备份被替换的技能并逐文件比较哈希；不需要安装时只运行预览。

## 接入自己的项目

1. 复制 `templates/短视频流程配置.example.json` 为项目内的 `短视频流程配置.json`。
2. 把示例目录、`demo-account@finder`、查重脚本路径和全零 SHA256 替换成你自己的真实值。
3. 按 `templates/task-card-template.md` 创建单集任务卡，再按各技能的 `SKILL.md` 调用脚本。

`platformScript` 指向的提交适配器和 `dedupeScript` 指向的查重适配器不在本仓库内。它们必须位于你的目标项目内；提交适配器只在用户明确确认本次操作后调用。自动化测试里的模拟适配器不能用于真实发布。

## 安全边界

- 正式流程禁止把 `ProbeJson` 当作媒体探测结果；它只在显式设置 `SHORT_VIDEO_TEST_MODE=1` 的测试中使用。
- 真实媒体尺寸、时长和帧率由 `ffprobe` 读取，画面、字幕、音频和封面仍需要人工或独立审片。
- 平台提交成功不是完成标志，必须有后台 `post_list` 证据；缺少一致证据时结果为 `blocked`。
- 不要把账号密码、Cookie、Token、AppSecret、私人发布清单或未获授权的媒体放进仓库。

## 参与贡献

请先读 [CONTRIBUTING.md](CONTRIBUTING.md)。提交改动前运行校验和完整测试；涉及新平台时优先新增独立适配器和契约测试，不要把真实登录态带进测试。

## 许可证

[MIT](LICENSE)
