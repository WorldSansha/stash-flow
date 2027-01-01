$ErrorActionPreference = "Stop"
$ServerDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PythonExe = Join-Path $ServerDir "venv\Scripts\python.exe"

if (-not (Test-Path $PythonExe)) {
    Write-Error "未找到虚拟环境: $PythonExe"
    exit 1
}

$LanIP = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object {
    $_.InterfaceAlias -notlike "*Loopback*" -and $_.IPAddress -like "192.168.*"
} | Select-Object -First 1 -ExpandProperty IPAddress)
if (-not $LanIP) { $LanIP = "127.0.0.1" }

Write-Host "========================================" -ForegroundColor Cyan
Write-Host " StashFlow RIFE CUDA FP16 补帧网关" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "本地地址:  http://127.0.0.1:9905/test"
Write-Host "局域网地址: http://${LanIP}:9905/test"
Write-Host "提示: 若 iPad 无法访问，请在管理员 PowerShell 放行防火墙端口:" -ForegroundColor Yellow
Write-Host "  New-NetFirewallRule -DisplayName 'StashFlow RIFE 9905' -Direction Inbound -Protocol TCP -LocalPort 9905 -Action Allow" -ForegroundColor DarkGray
Write-Host ""

Set-Location $ServerDir
& $PythonExe -m uvicorn main:app --host 0.0.0.0 --port 9905 --workers 1
