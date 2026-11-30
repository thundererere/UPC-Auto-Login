# UPC 校园网自动登录 - 首次配置向导
# 作用：交互式收集账号/密码/运营商 → 写入凭据管理器与 config.json → 连通测试 → 注册开机计划任务

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$configPath = Join-Path $PSScriptRoot 'config.json'
$taskName   = 'UPC-CampusNet-AutoLogin'
$credTarget = 'upc-campus-login'

# 互斥锁：若已有登录/配置实例在运行，提示并退出，避免改密码时与自动登录并发。
$global:__upcLock = Acquire-InstanceLock
if ($null -eq $global:__upcLock) {
    Write-Host ''
    Write-Host '检测到另一个脚本实例正在运行（可能是自动登录或另一个配置窗口）。' -ForegroundColor Yellow
    Write-Host '请先关闭那个窗口/等待它结束，再运行本向导，避免相互干扰。' -ForegroundColor Yellow
    Write-Host ''
    Read-Host '按回车退出'
    exit 0
}

function Write-Section([string]$title) {
    Write-Host ''
    Write-Host ('=' * 56) -ForegroundColor Cyan
    Write-Host "  $title" -ForegroundColor Cyan
    Write-Host ('=' * 56) -ForegroundColor Cyan
}

Write-Section 'UPC 校园网开机自动登录 · 配置向导'

# ---------- 1. 连接环境检查 ----------
Write-Section '1/5 网络环境检查'
$ssid = Get-CurrentSsid
if ([string]::IsNullOrWhiteSpace($ssid)) {
    Write-Host '⚠ 当前未检测到无线连接。请先连接校园网 Wi-Fi 再运行本向导。' -ForegroundColor Yellow
}
elseif ($ssid -ne 'UPC') {
    Write-Host "⚠ 当前 Wi-Fi 是「$ssid」，不是「UPC」。" -ForegroundColor Yellow
    Write-Host '  自动登录只会在 UPC 下工作。请先连接 UPC，或稍后在 config.json 中修改 wifi_ssid。' -ForegroundColor Yellow
}
else {
    Write-Host "✓ 当前已连接校园网「UPC」" -ForegroundColor Green
}

# ---------- 2. 账号信息 ----------
Write-Section '2/5 账号信息'
$username = Read-Host '请输入上网账号（学号）'
while ([string]::IsNullOrWhiteSpace($username)) {
    $username = Read-Host '账号不能为空，请重新输入学号'
}
$securePwd = Read-Host '请输入密码（输入时不显示）' -AsSecureString
$password = [System.Net.NetworkCredential]::new('', $securePwd).Password
while ([string]::IsNullOrWhiteSpace($password)) {
    Write-Host '密码不能为空。' -ForegroundColor Yellow
    $securePwd = Read-Host '请重新输入密码' -AsSecureString
    $password = [System.Net.NetworkCredential]::new('', $securePwd).Password
}

Write-Host ''
Write-Host '请选择登录页的「运营商/服务」（连的是 UPC 这个 Wi-Fi，服务在登录页里选）：' -ForegroundColor Cyan
Write-Host '  1) 中国移动  (cmcc)'
Write-Host '  2) 中国联通  (unicom)'
Write-Host '  3) 中国电信  (ctcc)'
Write-Host '  4) 校园网    (default)'
Write-Host '  5) 本地      (local)'
$choice = Read-Host '请输入序号 [1-5，默认 1]'
$serviceMap = @{ '1' = 'cmcc'; '2' = 'unicom'; '3' = 'ctcc'; '4' = 'default'; '5' = 'local' }
if (-not $serviceMap.ContainsKey($choice)) { $choice = '1' }
$service = $serviceMap[$choice]
Write-Host "✓ 运营商=$service" -ForegroundColor Green

# ---------- 3. 保存凭据与配置 ----------
Write-Section '3/5 保存凭据与配置'
try {
    Save-Credential -Target $credTarget -Username $username -Password $password
    Write-Host '✓ 密码已加密存入 Windows 凭据管理器（不落明文文件）' -ForegroundColor Green
}
catch {
    Write-Host "✗ 凭据保存失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

$cfg = [ordered]@{
    username    = $username
    service     = $service
    wifi_ssid   = 'UPC'
    cred_target = $credTarget
}
try {
    $cfg | ConvertTo-Json | Set-Content -Path $configPath -Encoding UTF8
    Write-Host '✓ 配置文件已保存（不含密码）' -ForegroundColor Green
}
catch {
    Write-Host "✗ 配置保存失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ---------- 4. 连通测试 ----------
Write-Section '4/5 登录连通测试'
$ssidNow = Get-CurrentSsid
if ($ssidNow -ne 'UPC') {
    Write-Host '⚠ 当前不在 UPC 下，跳过连通测试。请在校园网下手动运行 upc-login.ps1 验证。' -ForegroundColor Yellow
}
else {
    try {
        $portal = Get-PortalInfo
        if (-not $portal.NeedLogin) {
            Write-Host '✓ 当前已联网，登录通道正常（无需重复登录）' -ForegroundColor Green
        }
        else {
            Write-Host '  检测到门户拦截，正在试登录一次…' -ForegroundColor Cyan
            $result = Submit-PortalLogin `
                -BaseUrl     $portal.BaseUrl `
                -QueryString $portal.QueryString `
                -Username    $username `
                -Password    $password `
                -Service     $service
            if ($result.Success) {
                Write-Host "✓ 测试登录成功：$($result.Message)" -ForegroundColor Green
            }
            else {
                Write-Host "✗ 测试登录失败：$($result.Message)" -ForegroundColor Red
                Write-Host '  常见原因：运营商选错、密码错误、已被其他设备顶号。可重新运行本向导调整。' -ForegroundColor Yellow
            }
        }
    }
    catch {
        Write-Host "⚠ 连通测试异常：$($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# ---------- 5. 注册计划任务（开机 + 睡眠唤醒） ----------
Write-Section '5/5 注册自动登录任务（开机 + 睡眠唤醒）'
try {
    & (Join-Path $PSScriptRoot 'register-task.ps1')
}
catch {
    Write-Host "✗ 计划任务注册失败：$($_.Exception.Message)" -ForegroundColor Red
    Write-Host '  可尝试手动以管理员身份运行本向导，或检查安全软件是否拦截。' -ForegroundColor Yellow
}

Write-Section '完成'
Write-Host '下次开机登录、或从睡眠唤醒后，脚本会自动在 UPC 网络下完成登录，无需再打开 Edge。' -ForegroundColor Green
Write-Host '可用命令：' -ForegroundColor Cyan
Write-Host '  · 手动测试： powershell -ExecutionPolicy Bypass -File "E:\Core\Bin\campus-autologin\upc-login.ps1"'
Write-Host '  · 手动测试(绕过去抖)： powershell -ExecutionPolicy Bypass -File "E:\Core\Bin\campus-autologin\upc-login.ps1" -NoDebounce'
Write-Host '  · 升级任务触发器： powershell -ExecutionPolicy Bypass -File "E:\Core\Bin\campus-autologin\register-task.ps1"'
Write-Host '  · 查看日志： Get-Content "E:\Core\Bin\campus-autologin\logs\autologin.log" -Tail 30'
Write-Host '  · 彻底卸载： powershell -ExecutionPolicy Bypass -File "E:\Core\Bin\campus-autologin\uninstall.ps1"'
Write-Host ''
