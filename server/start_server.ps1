param(
    [ValidateRange(1, 65535)]
    [int]$Port = 9905
)

$ErrorActionPreference = "Stop"
$ServerDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PythonExe = Join-Path $ServerDir "venv\Scripts\python.exe"

if (-not (Test-Path $PythonExe)) {
    Write-Error "未找到虚拟环境: $PythonExe"
    exit 1
}

# A shell opened before SDK installation can still have an empty SDK path.
if (-not $env:NVVFX_SDK_DIR) {
    $env:NVVFX_SDK_DIR = [Environment]::GetEnvironmentVariable("NVVFX_SDK_DIR", "User")
}
if (-not $env:NVVFX_SDK_DIR) {
    $env:NVVFX_SDK_DIR = [Environment]::GetEnvironmentVariable("NVVFX_SDK_DIR", "Machine")
}

$LanAddresses = Get-NetIPConfiguration | Where-Object {
    $_.NetAdapter.Status -eq "Up"
} | ForEach-Object { $_.IPv4Address.IPAddress } | Where-Object {
    $_ -match '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)'
} | Select-Object -Unique

Write-Host "========================================" -ForegroundColor Cyan
Write-Host " StashFlow NV 均衡补帧网关" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "本地地址:  http://127.0.0.1:$Port/test"
foreach ($LanIP in $LanAddresses) {
    Write-Host "局域网地址: http://${LanIP}:$Port/test"
}
Write-Host "提示: 若客户端无法访问，请在管理员 PowerShell 放行防火墙端口:" -ForegroundColor Yellow
Write-Host "  New-NetFirewallRule -DisplayName 'StashFlow Gateway $Port' -Direction Inbound -Protocol TCP -LocalPort $Port -Action Allow" -ForegroundColor DarkGray
Write-Host ""

Set-Location $ServerDir
& $PythonExe -m uvicorn main:app --host 0.0.0.0 --port $Port --workers 1
