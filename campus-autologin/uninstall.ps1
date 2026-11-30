# UPC 校园网自动登录 - 卸载脚本
# 作用：删除开机计划任务、凭据管理器条目、配置文件与日志目录，恢复系统原状。

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$taskName   = 'UPC-CampusNet-AutoLogin'
$credTarget = 'upc-campus-login'
$configPath = Join-Path $PSScriptRoot 'config.json'
$logDir     = Join-Path $PSScriptRoot 'logs'

Write-Host ''
Write-Host ('=' * 56) -ForegroundColor Cyan
Write-Host '  UPC 校园网自动登录 · 卸载' -ForegroundColor Cyan
Write-Host ('=' * 56) -ForegroundColor Cyan
$confirm = Read-Host '确定要删除计划任务、已保存的密码和配置吗？[y/N]'
if ($confirm -notin @('y', 'Y', 'yes', 'YES')) {
    Write-Host '已取消，未做任何更改。'
    exit 0
}

# 1. 删除计划任务
try {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Host "✓ 已删除计划任务「$taskName」" -ForegroundColor Green
    }
    else {
        Write-Host '· 计划任务不存在，跳过' -ForegroundColor Gray
    }
}
catch {
    Write-Host "✗ 删除计划任务失败：$($_.Exception.Message)" -ForegroundColor Red
}

# 2. 删除凭据
try {
    if (Remove-Credential -Target $credTarget) {
        Write-Host '✓ 已删除凭据管理器中的密码' -ForegroundColor Green
    }
    else {
        Write-Host '✗ 删除凭据失败，可到「凭据管理器 → Windows 凭据」手动删除' -ForegroundColor Red
    }
}
catch {
    Write-Host "✗ 删除凭据异常：$($_.Exception.Message)" -ForegroundColor Red
}

# 3. 删除配置与日志
if (Test-Path $configPath) {
    Remove-Item -Path $configPath -Force
    Write-Host '✓ 已删除 config.json' -ForegroundColor Green
}
if (Test-Path $logDir) {
    Remove-Item -Path $logDir -Recurse -Force
    Write-Host '✓ 已删除日志目录' -ForegroundColor Green
}

Write-Host ''
Write-Host '卸载完成。脚本文件本身保留在目录内，如需彻底清理可手动删除整个 campus-autologin 文件夹。' -ForegroundColor Green
Write-Host ''
