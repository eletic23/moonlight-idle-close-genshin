<#
.SYNOPSIS
    串流断开后自动关闭国服原神：Sunshine 日志出现 CLIENT DISCONNECTED 起算，
    满阈值且原神在跑，先优雅退出，超时强杀，然后主动唤醒物理屏。
    V+ 后台划掉 App 时 Sunshine 不会自动恢复物理屏，必须脚本自己发 SC_MONITORPOWER。
.DESCRIPTION
    常驻脚本，每 PollSeconds 轮询一次。判定依据是 Sunshine 日志里的断连事件，
    不使用 GetLastInputInfo——串流环境的虚拟鼠标/手柄会持续注入输入，键鼠闲置判定不可用。
.PARAMETER DisconnectMinutes
    断连后等待分钟数，默认 10；范围 1-1440。
.PARAMETER PollSeconds
    轮询间隔秒数，默认 30；范围 1-3600。
.PARAMETER GraceSeconds
    优雅退出等待秒数，默认 15；范围 1-300。
.PARAMETER LogPath
    Sunshine 日志路径，默认 C:\Program Files\Sunshine\config\sunshine.log。
.PARAMETER WatcherLogPath
    本脚本的运行日志路径，默认脚本同目录的 stream-close-watcher.log。
    隐藏窗口运行时 stdout 不可见，关键动作必须落盘才能查证。
.PARAMETER ProcessName
    要关闭的进程名，默认 YuanShen（国服原神）。国际服写 GenshinImpact。
    支持逗号分隔多个（如 GenshinImpact,YuanShen），.exe 后缀会自动去掉。
.EXAMPLE
    pwsh -NoProfile -File stream-close-genshin.ps1
.EXAMPLE
    pwsh -NoProfile -File stream-close-genshin.ps1 -DisconnectMinutes 5 -PollSeconds 10
.EXAMPLE
    pwsh -NoProfile -File stream-close-genshin.ps1 -ProcessName GenshinImpact
#>
param(
    [ValidateRange(1, 1440)]
    [int]$DisconnectMinutes = 10,
    [ValidateRange(1, 3600)]
    [int]$PollSeconds = 30,
    [ValidateRange(1, 300)]
    [int]$GraceSeconds = 15,
    [string]$LogPath = 'C:\Program Files\Sunshine\config\sunshine.log',
    [string]$WatcherLogPath = (Join-Path $PSScriptRoot 'stream-close-watcher.log'),
    [string[]]$ProcessName = @('YuanShen')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-WatcherLog {
    <#
    .SYNOPSIS 追加一行带时间戳的运行日志到 WatcherLogPath。
    .NOTES 隐藏窗口下 stdout 不可见，关键动作靠这个文件查证。
    #>
    param([string]$Message, [string]$LogPath)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    try {
        Add-Content -LiteralPath $LogPath -Value $line -Encoding utf8 -ErrorAction Stop
    } catch {
        Write-Warning "watch log write failed: $($_.Exception.Message)"
    }
}

function Get-LastDisconnectTime {
    <#
    .SYNOPSIS 解析 Sunshine 日志，返回最后一次 CLIENT DISCONNECTED 的时间；无记录/文件不存在返回 $null。
    #>
    param([string]$LogPath)
    if (-not (Test-Path $LogPath -PathType Leaf)) { return $null }

    $last = $null
    $pattern = '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\.\d+\]: Info: CLIENT DISCONNECTED'
    foreach ($line in (Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue)) {
        if ($line -match $pattern) {
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss',
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                $last = $parsed
            }
        }
    }
    return $last
}

function Test-IsStreamActive {
    <#
    .SYNOPSIS 比较日志里最后一次 CONNECTED 与 DISCONNECTED 谁更晚，判断当前是否有活动串流。
    .NOTES 短暂断连后 3 秒重连的场景下，只看最后一次 DISCONNECTED 会误关游戏。
    #>
    param([string]$LogPath)
    if (-not (Test-Path $LogPath -PathType Leaf)) { return $false }

    $lastConnect = [datetime]::MinValue
    $lastDisconnect = [datetime]::MinValue
    $pattern = '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\.\d+\]: Info: (CLIENT CONNECTED|CLIENT DISCONNECTED)'
    foreach ($line in (Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue)) {
        if ($line -match $pattern) {
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss',
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                if ($Matches[2] -eq 'CLIENT CONNECTED') { $lastConnect = $parsed }
                else { $lastDisconnect = $parsed }
            }
        }
    }
    return ($lastConnect -gt $lastDisconnect)
}

function Test-ClientEndedStream {
    <#
    .SYNOPSIS 判断断连是不是用户主动结束会话（在客户端点了「断开连接」）。
    .NOTES
        手机划掉 App 或网络掉线时，Sunshine 只写一行 CLIENT DISCONNECTED 就没了；
        手动断开时客户端会追发 cancel 请求，V+ 随后销毁虚拟显示器并恢复物理屏设置。
        两类事件任一在断连后的窗口内出现，即视为用户主动交还机器——多半是回到
        物理屏继续玩，此时不能关游戏。
    #>
    param(
        [string]$LogPath,
        [AllowNull()][object]$DisconnectTime,
        [int]$WindowSeconds = 60
    )
    if ($null -eq $DisconnectTime) { return $false }
    if (-not (Test-Path $LogPath -PathType Leaf)) { return $false }

    $disconnect = [datetime]$DisconnectTime
    $deadline = $disconnect.AddSeconds($WindowSeconds)
    $pattern = '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\.\d+\]: Info: (Cancel request from IP|显示设备配置已恢复)'
    foreach ($line in (Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue)) {
        if ($line -match $pattern) {
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss',
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                if ($parsed -ge $disconnect -and $parsed -le $deadline) { return $true }
            }
        }
    }
    return $false
}

function Test-ShouldCloseOnDisconnect {
    <#
    .SYNOPSIS 断连满阈值、游戏在跑、无活动串流、且断连发生在 watcher 启动之后才返回 true。
    .NOTES WatchStart 挡掉历史断连；StreamActive 挡掉短暂断连后重连的场景；
           ClientEndedStream 挡掉用户手动断开、回到物理屏继续玩的情况。
    #>
    param(
        [AllowNull()][object]$DisconnectTime,
        [datetime]$Now,
        [int]$ThresholdMinutes,
        [bool]$GameRunning,
        [datetime]$WatchStart,
        [bool]$StreamActive = $false,
        [bool]$ClientEndedStream = $false
    )
    if ($StreamActive) { return $false }
    if ($ClientEndedStream) { return $false }
    if ($null -eq $DisconnectTime) { return $false }
    if (-not $GameRunning) { return $false }
    $disconnect = [datetime]$DisconnectTime
    if ($disconnect -gt $Now) { return $false }
    if ($disconnect -le $WatchStart) { return $false }
    return (($Now - $disconnect).TotalMinutes -gt $ThresholdMinutes)
}

function Get-TargetProcessNames {
    <#
    .SYNOPSIS 把 -ProcessName 规整成可直接喂给 Get-Process 的名字集合。
    .NOTES 三种写法都接受：显式数组、逗号或分号分隔的字符串、带 .exe 后缀的名字。
           去空、去重、去 .exe 后缀——把空字符串传给 Get-Process 会直接抛错，必须在这里挡掉。
           去重用 Sort-Object -Unique：它大小写不敏感，与 Get-Process -Name 的匹配行为一致
           （Select-Object -Unique 是大小写敏感的，会把 YuanShen 和 yuanshen 当成两个）。
           可能返回 0 个，所以不用 unary comma；调用方必须用 @() 收集。
    #>
    param([string[]]$ProcessName = @('YuanShen'))
    $collected = foreach ($raw in $ProcessName) {
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        foreach ($part in ($raw -split '[,;]')) {
            $name = $part.Trim() -replace '\.exe$', ''
            if ($name) { $name }
        }
    }
    return @($collected | Sort-Object -Unique)
}

function Get-TargetProcesses {
    <#
    .SYNOPSIS 返回目标进程数组，恒为 array 类型（0/1/N 个元素）。
    .NOTES 有进程时用 unary comma 阻止 PowerShell 展开，调用方 .Count 才可靠；
           但一个都没有时直接 return 不输出——`return ,$empty` 会让调用方
           @() 收集出「1 个元素（空数组）」，Count 假性为 1。
    #>
    param([string[]]$ProcessName = @('YuanShen'))
    $names = @(Get-TargetProcessNames -ProcessName $ProcessName)
    if ($names.Count -eq 0) { return }
    $procs = @(Get-Process -Name $names -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }
    return ,$procs
}

function Get-ClosableProcesses {
    <#
    .SYNOPSIS 筛出「断连时就已经在跑」的进程：启动时间早于断连时刻才关。
    .NOTES 断连之后才启动的进程说明人回来了（重开了游戏），不能再关；
           这也是同一断连事件不会重复触发的根本原因，无需额外的"已处理"状态。
           返回值是普通数组或多个输出，调用方必须用 @() 收集：空结果时一个都不输出，
           用 `return ,@()` 反而会让空集合的 Count 假性变成 1。
    #>
    param(
        [object[]]$Processes,
        [object]$DisconnectTime
    )
    if ($null -eq $DisconnectTime) { return }
    $disconnect = [datetime]$DisconnectTime
    $result = @()
    foreach ($proc in $Processes) {
        if ($null -eq $proc) { continue }
        # StartTime 读不到（进程已退出 / 权限不足）时跳过：宁可不关，也不瞎关。
        $started = $null
        try { $started = [datetime]$proc.StartTime } catch { continue }
        if ($started -lt $disconnect) { $result += $proc }
    }
    return $result
}

function Invoke-GameClose {
    <# .SYNOPSIS 对每个进程先 CloseMainWindow()，等待 GraceSeconds，仍在才 Kill()。 #>
    param([object[]]$Processes, [int]$GraceSeconds = 15)
    $waitMs = $GraceSeconds * 1000
    foreach ($proc in $Processes) {
        if ($proc.HasExited) { continue }
        $null = $proc.CloseMainWindow()
        $exited = $proc.WaitForExit($waitMs)
        if (-not $exited) { $proc.Kill() }
    }
}

if (-not ('DisplayWakeNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class DisplayWakeNative
{
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
}
'@
}

function Invoke-PhysicalDisplayWake {
    <#
    .SYNOPSIS 唤醒物理屏：SendMessage(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, -1)。
    .NOTES V+ 后台划掉 App 时 Sunshine 不恢复物理屏，实测此调用可唤醒。
    #>
    $hwndBroadcast = [IntPtr]0xffff
    $wmSysCommand = [uint32]0x0112
    $scMonitorPower = [IntPtr]0xf170
    $monitorOn = [IntPtr](-1)
    [void][DisplayWakeNative]::SendMessage($hwndBroadcast, $wmSysCommand, $scMonitorPower, $monitorOn)
}

function Start-StreamCloseWatcher {
    # 先校验目标进程名，再拿锁：配置错要立刻暴露，不能因为锁被占而安静退出，
    # 也不能拿着一份空名单跑一整晚（那样等于什么都没保护，用户还以为它在工作）。
    $resolvedTargets = @(Get-TargetProcessNames -ProcessName $ProcessName)
    if ($resolvedTargets.Count -eq 0) {
        $badMsg = "没有有效的目标进程名（-ProcessName 为空或只有空白），退出"
        Write-Host $badMsg
        Write-WatcherLog -Message $badMsg -LogPath $WatcherLogPath
        throw $badMsg
    }
    $resolvedTargets = $resolvedTargets -join ','

    # 单实例锁：任务 Stop/Start 时旧的 conhost --headless 包装进程不保证被杀干净，
    # 两个实例并存会让旧代码继续按老规则关游戏（实测踩过）。拿不到锁就直接退出。
    $instanceLock = $null
    try {
        $instanceLock = [System.Threading.Mutex]::new($false, 'Local\StreamCloseGenshin')
        if (-not $instanceLock.WaitOne(0)) {
            Write-WatcherLog -Message 'another watcher instance is running, exiting' -LogPath $WatcherLogPath
            return
        }
    } catch {
        # 锁对象创建失败时照常运行：宁可多一个实例，也不要整个功能不工作。
    }

    $watchStart = Get-Date
    $lastSkipReported = $null
    $startMsg = "watcher started at $($watchStart.ToString('yyyy-MM-dd HH:mm:ss')): disconnect>${DisconnectMinutes}min poll=${PollSeconds}s grace=${GraceSeconds}s target=$resolvedTargets"
    Write-Host $startMsg
    Write-WatcherLog -Message $startMsg -LogPath $WatcherLogPath

    while ($true) {
        try {
            $disconnect = Get-LastDisconnectTime -LogPath $LogPath
            $streamActive = Test-IsStreamActive -LogPath $LogPath
            # 手动点「断开连接」时 V+ 会恢复物理屏，人多半回到本地接着玩，不能关。
            $clientEnded = Test-ClientEndedStream -LogPath $LogPath -DisconnectTime $disconnect
            $procs = @(Get-TargetProcesses -ProcessName $ProcessName)
            # 只处理断连前就在跑的进程：断连后重开的游戏说明人回来了，不关。
            $closable = @(Get-ClosableProcesses -Processes $procs -DisconnectTime $disconnect)
            $now = Get-Date
            $shouldClose = Test-ShouldCloseOnDisconnect -DisconnectTime $disconnect -Now $now `
                -ThresholdMinutes $DisconnectMinutes -GameRunning ($closable.Count -gt 0) `
                -WatchStart $watchStart -StreamActive $streamActive -ClientEndedStream $clientEnded
            if ($shouldClose) {
                $mins = [math]::Round(($now - $disconnect).TotalMinutes, 1)
                $closeMsg = "disconnected ${mins}min ago, closing Genshin ($($closable.Count) closable / $($procs.Count) running)"
                Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $closeMsg"
                Write-WatcherLog -Message $closeMsg -LogPath $WatcherLogPath
                Invoke-GameClose -Processes $closable -GraceSeconds $GraceSeconds
                $wakeMsg = "Genshin closed, waking physical display"
                Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $wakeMsg"
                Write-WatcherLog -Message $wakeMsg -LogPath $WatcherLogPath
                Invoke-PhysicalDisplayWake
                Write-WatcherLog -Message "physical display wake signal sent" -LogPath $WatcherLogPath
            } elseif ($clientEnded -and $lastSkipReported -ne $disconnect) {
                # 客户端主动结束会话是唯一阻止关闭的原因时，补一条日志说明为什么没关，
                # 同一断连只记一次。复核走同一个判定函数，避免把阈值规则写第二遍。
                $wouldCloseWithoutClientEnd = Test-ShouldCloseOnDisconnect -DisconnectTime $disconnect -Now $now `
                    -ThresholdMinutes $DisconnectMinutes -GameRunning ($closable.Count -gt 0) `
                    -WatchStart $watchStart -StreamActive $streamActive -ClientEndedStream $false
                if ($wouldCloseWithoutClientEnd) {
                    $lastSkipReported = $disconnect
                    $mins = [math]::Round(($now - $disconnect).TotalMinutes, 1)
                    $skipMsg = "client ended session ${mins}min ago, keeping Genshin running"
                    Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $skipMsg"
                    Write-WatcherLog -Message $skipMsg -LogPath $WatcherLogPath
                }
            }
        } catch {
            $errMsg = "poll failed: $($_.Exception.Message)"
            Write-Warning $errMsg
            Write-WatcherLog -Message $errMsg -LogPath $WatcherLogPath
        }
        Start-Sleep -Seconds $PollSeconds
    }
}

# dot-source（测试）时不启动主循环；直接运行时启动。
if ($MyInvocation.InvocationName -ne '.') {
    Start-StreamCloseWatcher
}
