param(
    [Parameter(Mandatory = $true)]
    [string]$Video,

    [Parameter(Mandatory = $true)]
    [string]$Copy,

    [Parameter(Mandatory = $true)]
    [string]$Date,

    [Parameter(Mandatory = $true)]
    [string]$Time
)

if (-not (Test-Path -LiteralPath $Video) -or -not (Test-Path -LiteralPath $Copy)) {
    throw "模拟提交参数中的文件不存在"
}

Write-Output "MOCK_SUBMITTED $Date $Time"
