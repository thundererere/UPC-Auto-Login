# UPC 校园网自动登录 - 主脚本
# 触发场景：开机登录（AtLogOn）或 睡眠唤醒（Kernel-Power 107 事件）
# 行为：仅当连接到指定校园网 SSID 才动作；已在线则跳过；否则自动登录，成功即止。
# 健壮性：进程互斥锁（防并发）+ 失败重试 + 有限等待窗口 + 去抖（防唤醒连发）。

param(
    [int]$MaxWaitSec   = 300,   # 总等待/重试窗口（秒）；放宽给 Clash TUN 充分就绪时间
    [int]$IntervalSec  = 15,    # 稳定期的每轮间隔（秒）
    [int]$DebounceSec  = 60,    # 去抖：距上次运行不足该秒数则跳过
    [int]$WarmupSec    = 90,    # 开机预热期：这段时间内失败用更密集的重试
    [switch]$NoDebounce        # 手动调试时绕过去抖
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$taskName = 'UPC 校园网自动登录'

# ===== 进程互斥锁：抢不到说明已有实例在跑，直接退出，杜绝并发 =====
$lock = Acquire-InstanceLock
if ($null -eq $lock) {
    Write-AppLog "[$taskName] 已有另一个登录实例正在运行，本实例退出（防并发）。"
    exit 0
}

try {
    # ===== 主体逻辑（exit 会触发 finally，锁一定会被释放）=====
    try {
        $cfg = Get-AppConfig
    }
    catch {
        Write-AppLog "[$taskName] 配置读取失败：$($_.Exception.Message)"
        exit 1
    }

    $expectedSsid = [string]$cfg.wifi_ssid
    $credTarget   = [string]$cfg.cred_target
    $username     = [string]$cfg.username
    $service      = [string]$cfg.service

    if ([string]::IsNullOrWhiteSpace($expectedSsid) -or
        [string]::IsNullOrWhiteSpace($credTarget) -or
        [string]::IsNullOrWhiteSpace($username) -or
        [string]::IsNullOrWhiteSpace($service)) {
        Write-AppLog "[$taskName] 配置不完整，请重新运行 setup.ps1"
        exit 1
    }

    # 去抖：唤醒事件（Kernel-Power 107）常成对出现，且开机 AtLogOn 与唤醒可能同时到达。
    $gate = Test-RecentRunAndMark -DebounceSec $DebounceSec -NoDebounce:$NoDebounce
    if (-not $gate.ShouldRun) {
        Write-AppLog "[$taskName] 距上次运行仅 $([math]::Round($gate.ElapsedSec))s（<$DebounceSec s），判定为重复触发，跳过。"
        exit 0
    }

    $cred = Read-Credential -Target $credTarget
    if ($null -eq $cred) {
        Write-AppLog "[$taskName] 未能从凭据管理器读取密码，请重新运行 setup.ps1 配置"
        exit 1
    }
    # 账号始终以 config.json 里的学号为准；凭据里只取密码。
    if ([string]::IsNullOrWhiteSpace($cred.Password)) {
        Write-AppLog "[$taskName] 凭据中的密码为空，请重新运行 setup.ps1 配置"
        exit 1
    }

    Write-AppLog "[$taskName] 启动（开机/唤醒）：SSID=$expectedSsid 账号=$username 运营商=$service 窗口=${MaxWaitSec}s 去抖=${DebounceSec}s"

    $startedAt = Get-Date
    $deadline = $startedAt.AddSeconds($MaxWaitSec)
    $attempt = 0
    $done = $false
    $lastTick = Get-Date

    while ((Get-Date) -lt $deadline) {
        $now = Get-Date
        # 预热期：开机/唤醒后的头 WarmupSec 秒，Clash TUN 可能正在抢默认路由，
        # 探针会被瞬时 RST。这段时间内缩短等待、密集重试，错过这段不稳定窗口。
        $inWarmup = ($now - $startedAt).TotalSeconds -lt $WarmupSec
        $retryGap = if ($inWarmup) { 3 } else { $IntervalSec }

        # 检测"运行中再次睡眠"：间隔远超预期则按新唤醒重置窗口。
        $gapSec = ($now - $lastTick).TotalSeconds
        if ($gapSec -gt 60) {
            Write-AppLog "[$taskName] 检测到运行中曾被挂起（间隔 $([math]::Round($gapSec))s），按新唤醒处理，重置窗口。"
            $deadline = $now.AddSeconds($MaxWaitSec)
        }
        $lastTick = $now
        $attempt++

        # 1) 守门：只认校园网 SSID。唤醒后 Wi-Fi 可能尚未重连，在窗口内等待。
        $ssid = Get-CurrentSsid
        if ([string]::IsNullOrWhiteSpace($ssid)) {
            Write-AppLog "[$taskName] 第 $attempt 轮：未连接任何 Wi-Fi，等待网络就绪…"
            Wait-Until -Deadline $deadline -Seconds $retryGap
            continue
        }
        if ($ssid -ne $expectedSsid) {
            Write-AppLog "[$taskName] 第 $attempt 轮：当前网络为「$ssid」，非目标校园网「$expectedSsid」。"
            exit 0
        }

        # 2) 探测是否已被网关拦截。预热期给探针之间加小间隔，避免瞬间连发被 RST。
        $probeGap = if ($inWarmup) { 1 } else { 0 }
        $portal = $null
        try {
            $portal = Get-PortalInfo -ProbeGapSec $probeGap
        }
        catch {
            $phase = if ($inWarmup) { '预热期' } else { '稳定期' }
            Write-AppLog "[$taskName] 第 $attempt 轮（$phase）：网络探测失败：$($_.Exception.Message)；${retryGap}s 后重试…"
            Wait-Until -Deadline $deadline -Seconds $retryGap
            try { $portal = Get-PortalInfo -ProbeGapSec $probeGap }
            catch { Write-AppLog "[$taskName] 第 $attempt 轮：重试探测仍失败：$($_.Exception.Message)" }
        }
        if ($null -eq $portal) {
            Wait-Until -Deadline $deadline -Seconds $retryGap
            continue
        }

        if (-not $portal.NeedLogin) {
            Write-AppLog "[$taskName] 第 $attempt 轮：检测到已联网，无需重复登录，退出。"
            $done = $true
            break
        }

        # 3) 提交登录
        Write-AppLog "[$taskName] 第 $attempt 轮：检测到门户拦截（$($portal.BaseUrl)），提交登录…"
        try {
            $result = Submit-PortalLogin `
                -BaseUrl     $portal.BaseUrl `
                -QueryString $portal.QueryString `
                -Username    $username `
                -Password    $cred.Password `
                -Service     $service
        }
        catch {
            Write-AppLog "[$taskName] 第 $attempt 轮：登录请求异常：$($_.Exception.Message)"
            Wait-Until -Deadline $deadline -Seconds $retryGap
            continue
        }

        if ($result.Success) {
            Write-AppLog "[$taskName] 登录成功：$($result.Message)。任务完成。"
            $done = $true
            break
        }

        $msg = $result.Message
        if ($msg -match '密码|账号|用户名|用户不存在|password|user.?name|认证失败') {
            Write-AppLog "[$taskName] 登录失败（账号/密码/运营商相关）：$msg。请双击 修改账号密码.bat 重新配置，停止重试。"
            exit 1
        }
        Write-AppLog "[$taskName] 第 $attempt 轮：登录未成功：$msg。稍后重试…"
        Wait-Until -Deadline $deadline -Seconds $retryGap
    }

    if (-not $done) {
        Write-AppLog "[$taskName] 在 ${MaxWaitSec}s 内未能完成登录（可能 Wi-Fi 未就绪或门户异常），退出。"
        exit 2
    }

    exit 0
}
finally {
    # 无论正常结束、exit 还是异常，都释放互斥锁
    Release-InstanceLock -Lock $lock
}
