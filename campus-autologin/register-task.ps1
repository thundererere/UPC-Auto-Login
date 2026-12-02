# UPC 校园网自动登录 - 计划任务注册/升级
# 触发：① 开机登录（AtLogOn） ② 睡眠唤醒（System 日志 Kernel-Power 事件 107）
# 用 XML 定义任务，因为 New-ScheduledTaskTrigger 不支持事件触发器。
# 可安全地重复运行：以 -Force 覆盖同名任务。

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$taskName   = 'UPC-CampusNet-AutoLogin'
$scriptPath = Join-Path $PSScriptRoot 'upc-login.ps1'
$userId     = "$env:USERDOMAIN\$env:USERNAME"

# 订阅：System 日志中 Microsoft-Windows-Kernel-Power 的事件 107（系统从睡眠恢复）
$subscription = "<QueryList><Query Id=`"0`" Path=`"System`"><Select Path=`"System`">*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=107]]</Select></Query></QueryList>"
$subscriptionEsc = [System.Security.SecurityElement]::Escape($subscription)
$arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $scriptPath

$xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>UPC 校园网开机/睡眠唤醒自动登录</Description>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <UserId>$userId</UserId>
    </LogonTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$subscriptionEsc</Subscription>
      <ExecutionTimeLimit>PT10M</ExecutionTimeLimit>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>$userId</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <Hidden>true</Hidden>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT10M</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>powershell.exe</Command>
      <Arguments>$arguments</Arguments>
    </Exec>
  </Actions>
</Task>
"@

try {
    Register-ScheduledTask -TaskName $taskName -Xml $xml -Force | Out-Null
    $t = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
    $kinds = ($t.Triggers | ForEach-Object { $_.CimClass.CimClassName }) -join ', '
    Write-AppLog "计划任务已注册：触发器=[$kinds] 用户=$userId 动作=$arguments"
    Write-Host "✓ 已注册任务「$taskName」" -ForegroundColor Green
    Write-Host "  触发器：$kinds" -ForegroundColor Green
}
catch {
    Write-Host "✗ 任务注册失败：$($_.Exception.Message)" -ForegroundColor Red
    Write-AppLog "计划任务注册失败：$($_.Exception.Message)"
    exit 1
}
