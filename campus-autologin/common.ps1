# UPC 校园网自动登录 - 公共函数库
# 由 setup.ps1 / upc-login.ps1 / uninstall.ps1 共用
# 纯 PowerShell 实现，无第三方依赖

# ---------- 凭据管理器 P/Invoke（advapi32） ----------
if (-not ('CredMan' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

public static class CredMan
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL
    {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredWrite(ref CREDENTIAL credential, uint flags);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredRead(string targetName, uint type, uint flags, out IntPtr credential);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredDelete(string targetName, uint type, uint flags);

    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern void CredFree(IntPtr buffer);
}
'@
}

# 保存凭据（Type=1 GENERIC，Persist=2 LOCAL_MACHINE，密码以 UTF-8 字节存入）
function Save-Credential {
    param(
        [Parameter(Mandatory = $true)][string]$Target,
        [Parameter(Mandatory = $true)][string]$Username,
        [Parameter(Mandatory = $true)][string]$Password
    )
    $blob = [System.Text.Encoding]::UTF8.GetBytes($Password)
    $hBlob = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($blob.Length)
    try {
        [System.Runtime.InteropServices.Marshal]::Copy($blob, 0, $hBlob, $blob.Length)
        $cred = [CredMan+CREDENTIAL]::new()
        $cred.Type = 1
        $cred.TargetName = $Target
        $cred.UserName = $Username
        $cred.CredentialBlobSize = $blob.Length
        $cred.CredentialBlob = $hBlob
        $cred.Persist = 2
        if (-not [CredMan]::CredWrite([ref]$cred, 0)) {
            $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
            throw "写入凭据管理器失败（Win32 错误 $err）"
        }
    }
    finally {
        [System.Runtime.InteropServices.Marshal]::FreeHGlobal($hBlob)
    }
}

# 读取凭据，返回 @{ Username; Password }；不存在返回 $null
function Read-Credential {
    param([Parameter(Mandatory = $true)][string]$Target)
    $ptr = [IntPtr]::Zero
    if (-not [CredMan]::CredRead($Target, 1, 0, [ref]$ptr)) {
        return $null
    }
    try {
        $cred = [System.Runtime.InteropServices.Marshal]::PtrToStructure($ptr, [type][CredMan+CREDENTIAL])
        $blob = New-Object byte[] $cred.CredentialBlobSize
        [System.Runtime.InteropServices.Marshal]::Copy($cred.CredentialBlob, $blob, 0, $cred.CredentialBlobSize)
        return [pscustomobject]@{
            Username = $cred.UserName
            Password = [System.Text.Encoding]::UTF8.GetString($blob)
        }
    }
    finally {
        [CredMan]::CredFree($ptr)
    }
}

# 删除凭据；返回是否成功（不存在也视为成功）
function Remove-Credential {
    param([Parameter(Mandatory = $true)][string]$Target)
    if ([CredMan]::CredDelete($Target, 1, 0)) { return $true }
    $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
    if ($err -eq 1168) { return $true }  # ERROR_NOT_FOUND
    return $false
}

# ---------- 日志 ----------
function Write-AppLog {
    param([Parameter(Mandatory = $true)][string]$Message)
    $dir = Join-Path $PSScriptRoot 'logs'
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -Path (Join-Path $dir 'autologin.log') -Value $line -Encoding UTF8
    Write-Host $line
}

# ---------- 配置 ----------
function Get-AppConfig {
    $path = Join-Path $PSScriptRoot 'config.json'
    if (-not (Test-Path $path)) {
        throw "未找到配置文件 config.json，请先运行 setup.ps1"
    }
    return (Get-Content -Path $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

# ---------- 网络底层 ----------
$script:UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'

# 原始 HTTP 请求（禁止自动重定向，以便拿到 302 的 Location）
# 返回 @{ Status; Location; Body }
function Invoke-RawHttp {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Method = 'GET',
        [string]$Body,
        [int]$TimeoutSec = 8
    )
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = $Method
    $req.AllowAutoRedirect = $false
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.UserAgent = $script:UA
    $req.Accept = '*/*'
    $req.KeepAlive = $false
    # 校园网认证必须直连：绕过系统代理/环境变量代理/TUN，避免门户流量被送去公网代理
    $req.Proxy = $null

    if ($PSBoundParameters.ContainsKey('Body')) {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $req.ContentType = 'application/x-www-form-urlencoded; charset=UTF-8'
        $req.ContentLength = $bytes.Length
        $stream = $req.GetRequestStream()
        try { $stream.Write($bytes, 0, $bytes.Length) }
        finally { $stream.Close() }
    }

    $resp = $null
    try {
        $resp = $req.GetResponse()
    }
    catch [System.Net.WebException] {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { throw }
    }

    try {
        $status = [int]$resp.StatusCode
        $location = $resp.Headers['Location']
        $text = ''
        $respStream = $resp.GetResponseStream()
        if ($null -ne $respStream) {
            $reader = New-Object System.IO.StreamReader($respStream, [System.Text.Encoding]::UTF8)
            try { $text = $reader.ReadToEnd() }
            finally { $reader.Close() }
        }
        return [pscustomobject]@{ Status = $status; Location = $location; Body = $text }
    }
    finally {
        $resp.Close()
    }
}

# ---------- 编码 ----------
# 标准表单编码：A-Za-z0-9-_.~ 保留，其余按 UTF-8 字节转 %XX（大写）
function ConvertTo-FormEncode {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in [System.Text.Encoding]::UTF8.GetBytes($Value)) {
        $ch = [char]$b
        if (($ch -ge 'A' -and $ch -le 'Z') -or ($ch -ge 'a' -and $ch -le 'z') -or
            ($ch -ge '0' -and $ch -le '9') -or $ch -eq '-' -or $ch -eq '_' -or
            $ch -eq '.' -or $ch -eq '~') {
            [void]$sb.Append($ch)
        }
        else {
            [void]$sb.Append(('%{0:X2}' -f $b))
        }
    }
    return $sb.ToString()
}

# 锐捷 ePortal 要求的双层 URL 编码（queryString 专用）
function ConvertTo-DoubleEncode {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    $map = @{
        '!'  = '%2521'; '"' = '%2522'; '#' = '%2523'; '$' = '%2524'; '%' = '%2525';
        '&'  = '%2526'; "'" = '%2527'; '(' = '%2528'; ')' = '%2529'; '*' = '%252A';
        '+'  = '%252B'; ',' = '%252C'; '/' = '%252F'; ':' = '%253A'; ';' = '%253B';
        '<'  = '%253C'; '=' = '%253D'; '>' = '%253E'; '?' = '%253F'; '@' = '%2540';
        '['  = '%255B'; '\' = '%255C'; ']' = '%255D'; '^' = '%255E'; '_' = '%255F';
        '`'  = '%2560'
    }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Value.ToCharArray()) {
        $s = [string]$ch
        if ($map.ContainsKey($s)) { [void]$sb.Append($map[$s]) }
        else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

# ---------- SSID ----------
# 返回当前连接的 SSID；未连接无线返回 $null
function Get-CurrentSsid {
    $lines = & netsh wlan show interfaces 2>$null
    foreach ($line in $lines) {
        if ($line -match '^\s*SSID\s*:\s*(.+?)\s*$') {
            return $Matches[1]
        }
    }
    return $null
}

# ---------- 门户探测与登录 ----------
# 返回 @{ NeedLogin; BaseUrl; QueryString }
function Get-PortalInfo {
    param(
        # 探针之间的间隔秒数。开机初期 TUN 抢路由时，探针瞬间连发容易被 RST，
        # 主脚本在预热阶段会传入较小值让探针错开发送。
        [int]$ProbeGapSec = 0
    )
    $probes = @(
        'http://connect.rom.miui.com/generate_204',
        'http://www.baidu.com/',
        'http://lan.upc.edu.cn/'
    )
    $lastErr = $null
    $probeIdx = 0
    foreach ($p in $probes) {
        $probeIdx++
        if ($ProbeGapSec -gt 0 -and $probeIdx -gt 1) {
            Start-Sleep -Milliseconds ($ProbeGapSec * 1000)
        }
        try {
            $r = Invoke-RawHttp -Url $p
            if ($r.Status -ge 400) {
                $lastErr = "探针 $p 返回 HTTP $($r.Status)"
                continue
            }
            if ($r.Location) {
                $query = $null
                if ($r.Location -match '\?(.+)$') { $query = $Matches[1] }
                if ($query -and ($query -match 'userip' -or $query -match 'userIndex')) {
                    $base = ($r.Location -split '\?')[0]
                    if ($base -match '^(https?://[^/]+)') { $base = $Matches[1] }
                    return [pscustomobject]@{
                        NeedLogin   = $true
                        BaseUrl     = $base
                        QueryString = $query
                    }
                }
            }
            # 无重定向到门户 => 已在线
            return [pscustomobject]@{ NeedLogin = $false; BaseUrl = $null; QueryString = $null }
        }
        catch {
            $lastErr = $_.Exception.Message
        }
    }
    throw "无法探测网络状态：$lastErr"
}

# 提交锐捷 ePortal 登录
# 返回 @{ Success; Message; Raw }
function Submit-PortalLogin {
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$QueryString,
        [Parameter(Mandatory = $true)][string]$Username,
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][string]$Service
    )
    $encodedQuery = ConvertTo-DoubleEncode $QueryString
    $body = 'userId=' + (ConvertTo-FormEncode $Username) +
            '&password=' + (ConvertTo-FormEncode $Password) +
            '&service=' + (ConvertTo-FormEncode $Service) +
            '&queryString=' + $encodedQuery +
            '&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=false'

    $url = $BaseUrl + '/eportal/InterFace.do?method=login'
    $r = Invoke-RawHttp -Url $url -Method POST -Body $body
    try {
        $json = $r.Body | ConvertFrom-Json
    }
    catch {
        $preview = $r.Body.Substring(0, [Math]::Min(200, $r.Body.Length))
        throw "登录响应不是合法 JSON：$preview"
    }
    return [pscustomobject]@{
        Success = ($json.result -eq 'success')
        Message = [string]$json.message
        Raw     = $r.Body
    }
}

# ---------- 可中断的分段等待 ----------
# 把长等待拆成 1 秒小步，并在每步后检查截止时刻。
# 这样若电脑在等待中再次睡去，醒来后最多 1 秒就能继续执行，不会因一次长 Sleep 卡死到超时。
function Wait-Until {
    param(
        [Parameter(Mandatory = $true)][datetime]$Deadline,
        [int]$Seconds
    )
    $target = (Get-Date).AddSeconds($Seconds)
    if ($target -gt $Deadline) { $target = $Deadline }
    while ((Get-Date) -lt $target) {
        Start-Sleep -Milliseconds 1000
    }
}

# ---------- 进程互斥锁：确保同一时刻只有一个脚本实例在动作 ----------
# 用文件独占方式实现，基于文件系统的原子抢锁，跨进程可靠（计划任务触发 vs 手动双击都管得住）。
# 返回锁对象（含 Stream），调用方必须在 finally 里调用 Release-InstanceLock。
# 抢不到锁返回 $null，表示已有另一个实例在运行。
function Acquire-InstanceLock {
    $lockPath = Join-Path $PSScriptRoot 'logs\.instance.lock'
    $dir = Split-Path $lockPath -Parent
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    try {
        # FileShare.None：独占打开，第二个进程会立即抛 IOException
        $stream = [System.IO.File]::Open($lockPath,
            [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None)
        return [pscustomobject]@{ Stream = $stream; Path = $lockPath }
    }
    catch {
        return $null
    }
}

function Release-InstanceLock {
    param($Lock)
    if ($null -eq $Lock) { return }
    try { $Lock.Stream.Flush() } catch { }
    try { $Lock.Stream.Dispose() } catch { }
}

# ---------- 去抖：防止唤醒事件连发导致重复触发 ----------
# 返回 @{ ShouldRun; ElapsedSec }。ShouldRun=$false 表示距上次运行不足 DebounceSec，应跳过。
# 每次实际运行时会刷新时间戳；-NoDebounce 用于手动调试绕过。
function Test-RecentRunAndMark {
    param(
        [int]$DebounceSec = 60,
        [switch]$NoDebounce
    )
    $stampPath = Join-Path $PSScriptRoot 'logs\.last-run'
    $dir = Split-Path $stampPath -Parent
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $now = Get-Date
    if (-not $NoDebounce -and (Test-Path $stampPath)) {
        try {
            $raw = (Get-Content -Path $stampPath -Raw -Encoding UTF8).Trim()
            $last = [datetime]::Parse($raw, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind)
            $elapsed = ($now - $last).TotalSeconds
            if ($elapsed -ge 0 -and $elapsed -lt $DebounceSec) {
                return [pscustomobject]@{ ShouldRun = $false; ElapsedSec = $elapsed }
            }
        }
        catch {
            # 时间戳损坏则忽略，按首次运行处理
        }
    }
    $now.ToString('o') | Set-Content -Path $stampPath -Encoding UTF8
    return [pscustomobject]@{ ShouldRun = $true; ElapsedSec = 0 }
}
