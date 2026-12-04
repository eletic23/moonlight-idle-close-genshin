<#
测试：串流断开后自动关闭原神
接缝：Get-LastDisconnectTime / Test-ShouldCloseOnDisconnect / Get-TargetProcesses / Invoke-GameClose
运行：pwsh -NoProfile -File tests/stream-close.tests.ps1
退出码：0 = 全绿，1 = 有失败
#>
$ErrorActionPreference = 'Stop'
$script:failures = 0
$script:passes = 0

function Assert-Equal {
    param($Expected, $Actual, [string]$Name)
    if ($Expected -eq $Actual) {
        $script:passes++
        Write-Host "PASS  $Name"
    } else {
        $script:failures++
        Write-Host "FAIL  $Name | expected=<$Expected> actual=<$Actual>"
    }
}

$scriptFile = Join-Path $PSScriptRoot '..\stream-close-genshin.ps1'
if (-not (Test-Path $scriptFile)) {
    Write-Host "RED   script not found: $scriptFile"
    exit 1
}
. $scriptFile

# --- 接缝 1：解析 Sunshine 日志里的最后一次 CLIENT DISCONNECTED ---
$logPath = Join-Path $PSScriptRoot 'fixtures\sunshine-sample.log'
$fixtureDir = Split-Path -Parent $logPath
if (-not (Test-Path $fixtureDir)) { New-Item -ItemType Directory -Force -Path $fixtureDir | Out-Null }

@'
[2026-12-03 08:10:00.000]: Info: CLIENT CONNECTED
[2026-12-03 08:12:34.567]: Info: CLIENT DISCONNECTED
[2026-12-03 08:20:00.000]: Info: New streaming session started [active sessions: 1]
[2026-12-03 08:35:12.345]: Info: CLIENT DISCONNECTED
[2026-12-03 08:36:00.000]: Info: CLIENT CONNECTED
'@ | Out-File -FilePath $logPath -Encoding utf8

$last = Get-LastDisconnectTime -LogPath $logPath
Assert-Equal '2026-12-03 08:35:12' $last.ToString('yyyy-MM-dd HH:mm:ss') 'last CLIENT DISCONNECTED parsed'

$emptyLog = Join-Path $fixtureDir 'sunshine-empty.log'
'' | Out-File -FilePath $emptyLog -Encoding utf8
Assert-Equal $null (Get-LastDisconnectTime -LogPath $emptyLog) 'no disconnect in log -> null'

Assert-Equal $null (Get-LastDisconnectTime -LogPath (Join-Path $fixtureDir 'no-such.log')) 'missing log -> null'

# --- 接缝 2：断连后阈值判定（含等于）---
$now = [datetime]'2026-12-03 09:00:00'
$d10 = [datetime]'2026-12-03 08:50:00'
$d09 = [datetime]'2026-12-03 08:49:00'

Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $d10 -Now $now -ThresholdMinutes 10 -GameRunning $true)  'exactly 10min -> no close (strictly greater)'
Assert-Equal $true  (Test-ShouldCloseOnDisconnect -DisconnectTime $d09 -Now $now -ThresholdMinutes 10 -GameRunning $true)  '11min -> close'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $d09 -Now $now -ThresholdMinutes 10 -GameRunning $false) 'game absent -> no close'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $null -Now $now -ThresholdMinutes 10 -GameRunning $true) 'no disconnect -> no close'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime ([datetime]'2026-12-03 09:05:00') -Now $now -ThresholdMinutes 10 -GameRunning $true) 'future disconnect -> no close'

# --- 接缝 2b：启动基准——历史断连不得触发（防止脚本一启动就关游戏）---
$watchStart = [datetime]'2026-12-03 08:45:00'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime ([datetime]'2026-12-03 08:04:50') -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart) 'disconnect BEFORE watch start -> no close (stale log)'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime ([datetime]'2026-12-03 08:44:59') -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart) 'disconnect 1s before watch start -> no close'
Assert-Equal $true  (Test-ShouldCloseOnDisconnect -DisconnectTime ([datetime]'2026-12-03 08:49:00') -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart) 'disconnect after watch start -> close'
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $d10 -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart ([datetime]'2026-12-03 08:55:00')) 'disconnect after start but under threshold -> no close'

# --- 接缝 2c：重连后必须撤销断连倒计时（当前有活动串流就绝不关）---
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $d09 -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart -StreamActive $true) 'stream reconnected after disconnect -> no close even past threshold'

$activeLog = Join-Path $fixtureDir 'sunshine-reconnected.log'
@'
[2026-12-03 12:10:02.008]: Info: CLIENT CONNECTED
[2026-12-03 12:12:29.399]: Info: CLIENT DISCONNECTED
[2026-12-03 12:12:33.008]: Info: CLIENT CONNECTED
'@ | Out-File -FilePath $activeLog -Encoding utf8
Assert-Equal $true (Test-IsStreamActive -LogPath $activeLog) 'last event is CONNECTED -> stream active'

$idleLog = Join-Path $fixtureDir 'sunshine-idle.log'
@'
[2026-12-03 12:10:02.008]: Info: CLIENT CONNECTED
[2026-12-03 12:12:29.399]: Info: CLIENT DISCONNECTED
'@ | Out-File -FilePath $idleLog -Encoding utf8
Assert-Equal $false (Test-IsStreamActive -LogPath $idleLog) 'last event is DISCONNECTED -> stream not active'
Assert-Equal $false (Test-IsStreamActive -LogPath (Join-Path $fixtureDir 'no-such.log')) 'missing log -> stream not active'

# --- 接缝 2e：手动断开切物理屏不得关游戏（客户端主动结束会话）---
$ceLog = Join-Path $fixtureDir 'sunshine-client-ended.log'
@'
[2026-12-04 14:34:44.303]: Info: CLIENT DISCONNECTED
[2026-12-04 14:34:44.304]: Info: Stopping streaming session 15 [client_uuid=5AC5, reason=control_disconnect]
[2026-12-04 14:34:49.114]: Info: Cancel request from IP: 192.168.1.100, Port: 36638
[2026-12-04 14:34:49.115]: Info: Global app cancel accepted; stopping all streaming sessions asynchronously
[2026-12-04 14:34:50.886]: Info: 显示设备配置已恢复
'@ | Out-File -FilePath $ceLog -Encoding utf8
$dcManual = [datetime]'2026-12-04 14:34:44'

Assert-Equal $true  (Test-ClientEndedStream -LogPath $ceLog -DisconnectTime $dcManual -WindowSeconds 60) 'cancel request right after disconnect -> client ended stream'
Assert-Equal $false (Test-ClientEndedStream -LogPath $ceLog -DisconnectTime ([datetime]'2026-12-04 14:40:00') -WindowSeconds 60) 'cancel request BEFORE the window -> not client ended'

# 只有显示恢复、没有 cancel 请求，同样算主动结束
$ceLog2 = Join-Path $fixtureDir 'sunshine-display-restored.log'
@'
[2026-12-04 15:00:00.000]: Info: CLIENT DISCONNECTED
[2026-12-04 15:00:06.000]: Info: 显示设备配置已恢复
'@ | Out-File -FilePath $ceLog2 -Encoding utf8
Assert-Equal $true (Test-ClientEndedStream -LogPath $ceLog2 -DisconnectTime ([datetime]'2026-12-04 15:00:00') -WindowSeconds 60) 'display restored right after disconnect -> client ended stream'

# 手机划掉 App：两条日志都没有
$ceLog3 = Join-Path $fixtureDir 'sunshine-swiped.log'
@'
[2026-12-04 16:00:00.000]: Info: CLIENT DISCONNECTED
[2026-12-04 16:00:30.000]: Warning: No active session found for client: "Xiaomi 14 Pro-v+"
'@ | Out-File -FilePath $ceLog3 -Encoding utf8
Assert-Equal $false (Test-ClientEndedStream -LogPath $ceLog3 -DisconnectTime ([datetime]'2026-12-04 16:00:00') -WindowSeconds 60) 'app swiped away -> not client ended'

# 显示恢复发生在窗口之外（6 分钟后），不算
$ceLog4 = Join-Path $fixtureDir 'sunshine-late-restore.log'
@'
[2026-12-04 17:00:00.000]: Info: CLIENT DISCONNECTED
[2026-12-04 17:06:20.000]: Info: 显示设备配置已恢复
'@ | Out-File -FilePath $ceLog4 -Encoding utf8
Assert-Equal $false (Test-ClientEndedStream -LogPath $ceLog4 -DisconnectTime ([datetime]'2026-12-04 17:00:00') -WindowSeconds 60) 'display restored 6min later -> outside window, not client ended'

Assert-Equal $false (Test-ClientEndedStream -LogPath $ceLog3 -DisconnectTime $null -WindowSeconds 60) 'no disconnect time -> not client ended'
Assert-Equal $false (Test-ClientEndedStream -LogPath (Join-Path $fixtureDir 'no-such.log') -DisconnectTime $dcManual -WindowSeconds 60) 'missing log -> not client ended'

# 判定开关：客户端主动结束会话时，即使超阈值也不关
Assert-Equal $false (Test-ShouldCloseOnDisconnect -DisconnectTime $d09 -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart -ClientEndedStream $true) 'client ended stream -> never close even past threshold'
Assert-Equal $true  (Test-ShouldCloseOnDisconnect -DisconnectTime $d09 -Now $now -ThresholdMinutes 10 -GameRunning $true -WatchStart $watchStart -ClientEndedStream $false) 'client did not end stream -> still closes'

# --- 接缝 2d：断连后重新打开的游戏不得再被关（按进程启动时间筛选）---
function New-FakeGameProcess {
    param([int]$Id, [object]$StartTime)
    $props = [ordered]@{ Id = $Id; HasExited = $false }
    if ($null -ne $StartTime) { $props['StartTime'] = $StartTime }
    return [pscustomobject]$props
}

$dcTime = [datetime]'2026-12-03 18:06:49'
$beforeDc = New-FakeGameProcess -Id 1001 -StartTime ([datetime]'2026-12-03 18:00:00')
$afterDc = New-FakeGameProcess -Id 1002 -StartTime ([datetime]'2026-12-03 18:20:00')
$closable = @(Get-ClosableProcesses -Processes @($beforeDc, $afterDc) -DisconnectTime $dcTime)
Assert-Equal 1 $closable.Count 'process restarted AFTER disconnect is excluded'
Assert-Equal 1001 $closable[0].Id 'process already running BEFORE disconnect stays closable'

$noStart = New-FakeGameProcess -Id 1003 -StartTime $null
$guarded = @(Get-ClosableProcesses -Processes @($noStart) -DisconnectTime $dcTime)
Assert-Equal 0 $guarded.Count 'unreadable StartTime -> skipped, never closed blindly'

$noDc = @(Get-ClosableProcesses -Processes @($beforeDc) -DisconnectTime $null)
Assert-Equal 0 $noDc.Count 'no disconnect time -> nothing closable'

# --- 接缝 3：进程名与关闭顺序（复用已验证逻辑）---
$names = @(Get-TargetProcessNames)
Assert-Equal 'YuanShen' $names[0] 'target is YuanShen (CN server)'
Assert-Equal 1 @($names).Count 'exactly one target'

$script:log = @()
function New-FakeProcess {
    param([bool]$CloseWorks)
    $p = [pscustomobject]@{ HasExited = $false; KillCalled = $false; CloseWorks = $CloseWorks }
    $p | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value {
        $script:log += 'CloseMainWindow'; return $this.CloseWorks
    }
    $p | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
        param([int]$Ms); $script:log += "WaitForExit:$Ms"; return $this.CloseWorks
    }
    $p | Add-Member -MemberType ScriptMethod -Name Kill -Value {
        $script:log += 'Kill'; $this.KillCalled = $true
    }
    return $p
}
$script:log = @()
$gp = New-FakeProcess -CloseWorks $true
Invoke-GameClose -Processes @($gp) -GraceSeconds 15
Assert-Equal 'CloseMainWindow,WaitForExit:15000' ($script:log -join ',') 'graceful close first'

$script:log = @()
$sp = New-FakeProcess -CloseWorks $false
Invoke-GameClose -Processes @($sp) -GraceSeconds 15
Assert-Equal 'CloseMainWindow,WaitForExit:15000,Kill' ($script:log -join ',') 'kill after timeout'

# --- 接缝 4：关原神后必须唤醒物理屏（Sunshine V+ 后台划掉不会自动恢复）---
$src = Get-Content -LiteralPath $scriptFile -Raw
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$tokens, [ref]$parseErrors)
Assert-Equal 0 $parseErrors.Count 'stream-close script parses without errors'

$calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
$names = @($calls | ForEach-Object { $_.GetCommandName() })
$closeIdx = [array]::IndexOf($names, 'Invoke-GameClose')
$wakeIdx  = [array]::IndexOf($names, 'Invoke-PhysicalDisplayWake')
Assert-Equal $true ($wakeIdx -ge 0) 'wake function is called in watcher'
Assert-Equal $true ($closeIdx -ge 0 -and $wakeIdx -gt $closeIdx) 'wake is called AFTER closing Genshin'
Assert-Equal $true ($src -match 'SC_MONITORPOWER') 'uses SC_MONITORPOWER to wake display'
Assert-Equal $true ($src -match '0xf170|0xF170') 'SC_MONITORPOWER constant is 0xF170'
Assert-Equal $true ($src -match 'MONITOR_ON|-\s*1') 'sends monitor-on signal (-1)'

# --- 接缝 5：运行日志落盘（隐藏窗口 stdout 不可见，必须写文件才能查证）---
$watchLog = Join-Path $fixtureDir 'watcher-test.log'
if (Test-Path $watchLog) { Remove-Item -LiteralPath $watchLog -Force }
Write-WatcherLog -Message 'watcher started' -LogPath $watchLog
Write-WatcherLog -Message 'closing Genshin' -LogPath $watchLog
$lines = @(Get-Content -LiteralPath $watchLog)
Assert-Equal 2 $lines.Count 'two log lines appended'
Assert-Equal $true ($lines[0] -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} watcher started$') 'log line has timestamp prefix'
Assert-Equal $true ($lines[1] -match 'closing Genshin') 'second message preserved'

# 关键节点必须写日志：启动、关闭、唤醒
$logCalls = @($names | Where-Object { $_ -eq 'Write-WatcherLog' })
Assert-Equal $true ($logCalls.Count -ge 4) 'watcher logs at key points (start/close/wake/error)'
Assert-Equal $true ($src -match '\-LogPath\s+\$WatcherLogPath') 'log file path is configurable via param'

# --- 接缝 6：单实例锁（Stop/Start 任务时旧进程可能残留，两个实例并存会用老规则误关）---
$watcherFns = @($ast.FindAll({
    param($n)
    $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-StreamCloseWatcher'
}, $true))
Assert-Equal 1 $watcherFns.Count 'Start-StreamCloseWatcher is defined once'
Assert-Equal $true ($watcherFns[0].Body.Extent.Text -match 'Mutex') 'watcher takes a single-instance lock before polling'
Assert-Equal $true ($watcherFns[0].Body.Extent.Text -match 'WaitOne\(0\)') 'lock is non-blocking: duplicate instance exits instead of queueing'

# --- 接缝 7：目标进程名可配置 ---
# 背景：原来硬编码 YuanShen，国际服（GenshinImpact）和其他游戏用户完全用不了。
$defaultNames = @(Get-TargetProcessNames)
Assert-Equal 1 $defaultNames.Count 'default target is a single process'
Assert-Equal 'YuanShen' $defaultNames[0] 'default target is YuanShen (CN client)'

$exeNames = @(Get-TargetProcessNames -ProcessName 'GenshinImpact.exe')
Assert-Equal 1 $exeNames.Count 'single custom target accepted'
Assert-Equal 'GenshinImpact' $exeNames[0] 'trailing .exe is stripped (Get-Process expects bare name)'

$multiNames = @(Get-TargetProcessNames -ProcessName 'GenshinImpact,YuanShen')
Assert-Equal 2 $multiNames.Count 'comma separated list splits into 2 targets'
Assert-Equal $true ($multiNames -contains 'GenshinImpact' -and $multiNames -contains 'YuanShen') 'both targets kept'

$dedupNames = @(Get-TargetProcessNames -ProcessName 'YuanShen', 'YuanShen.exe', ' yuanshen ')
Assert-Equal 1 $dedupNames.Count 'duplicates and whitespace collapse into one target'

$emptyNames = @(Get-TargetProcessNames -ProcessName 'YuanShen', '', '   ')
Assert-Equal 1 $emptyNames.Count 'blank entries are dropped instead of passed to Get-Process'

# 无匹配进程时必须真的返回 0 个：Get-Process 拿不到结果时若用 unary comma 包装，
# 调用方的 Count 会假性变成 1，导致"明明没开游戏却判定为在跑"。
$none = @(Get-TargetProcesses -ProcessName 'NoSuchProcessXyz123')
Assert-Equal 0 $none.Count 'missing target returns zero processes, not a wrapped empty array'

# 当前测试进程本身一定存在，用来验证参数真的传到了 Get-Process
$self = @(Get-TargetProcesses -ProcessName 'pwsh')
Assert-Equal $true ($self.Count -ge 1) 'custom target resolves to a real running process'

# 两处调用必须把用户给的名字传下去，否则改了名字也不生效
$forwardCount = ([regex]::Matches($src, '-ProcessName\s+\$ProcessName')).Count
Assert-Equal $true ($forwardCount -ge 2) 'poll loop and startup log both forward -ProcessName'

# 空的目标列表必须当场失败：否则脚本会安静地跑一整晚，什么都不关，用户还以为在保护。
$watcherBody = $watcherFns[0].Body.Extent.Text
Assert-Equal $true ($watcherBody -match '没有有效') 'blank target list aborts instead of silently watching nothing'
Assert-Equal $true ($watcherBody.IndexOf('没有有效') -lt $watcherBody.IndexOf('Mutex')) 'target check runs BEFORE taking the lock (misconfig surfaces immediately)'

Write-Host ''
Write-Host "RESULT  passes=$($script:passes) failures=$($script:failures)"
if ($script:failures -gt 0) { exit 1 }
exit 0
