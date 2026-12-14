# Contributing

感谢你愿意改进这个项目。请保持改动小而明确，并优先补充能复现问题的测试。

## 开发要求

- Windows 与 PowerShell 7。
- 不提交真实账号、Cookie、Token、私人文案、未授权媒体或平台后台截图。
- 新行为先写清输入、输出、失败条件和安全边界，再修改脚本或 JSON Schema。
- 变更契约时运行 `tools/update-contract-lock.ps1`，并检查生成的哈希差异。
- 不绕过发布前确认、文件锁定或后台证据校验来让测试通过。

## 提交前检查

```powershell
pwsh -NoProfile -File .\tools\validate-all.ps1
pwsh -NoProfile -File .\tests\run-tests.ps1
git diff --check
```

提交说明请写明问题、改动点和验证结果。涉及界面或输出的改动，请附上不含隐私的复现步骤。
