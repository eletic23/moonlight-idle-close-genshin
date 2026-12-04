<#
.SYNOPSIS
    注册/卸载「串流断开后自动关原神」登录自启计划任务。
.PARAMETER Action
    install 注册；uninstall 卸载；status 查看状态。默认 install。
.PARAMETER TaskName
    计划任务名，默认 StreamCloseGenshin。
.PARAMETER ProcessName
    要关闭的进程名，默认 YuanShen（国服原神）。国际服写 GenshinImpact。
    支持逗号分隔多个；会被写进任务命令行，登录自启时仍然生效。
.EXAMPLE
    pwsh -NoProfile -File install-stream-close.ps1 -Action install
.EXAMPLE
    pwsh -NoProfile -File install-stream-close.ps1 -ProcessName GenshinImpact
.EXAMPLE
    pwsh -NoProfile -File install-stream-close.ps1 -Action status
.NOTES
    任务经 conhost.exe --headless 启动，而不是 pwsh -WindowStyle Hidden。
    Windows 11 默认终端是 Windows Terminal 时，控制台窗口归 Terminal 托管，
    pwsh 的 -WindowStyle Hidden 管不到它，任务会在桌面弹出终端窗口。
#>
param(
    [ValidateSet('install', 'uninstall', 'status')]
    [string]$Action = 'install',
    [string]$TaskName = 'StreamCloseGenshin',
    [string[]]$ProcessName = @('YuanShen')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptPath = Join-Path $scriptDir 'stream-close-genshin.ps1'
$pwshPath = (Get-Command pwsh -ErrorAction Stop).Source
$conhostPath = Join-Path $env:SystemRoot 'System32\conhost.exe'

if (-not (Test-Path $scriptPath -PathType Leaf)) {
    throw "主脚本不存在：$scriptPath"
}
if (-not (Test-Path $conhostPath -PathType Leaf)) {
    throw "conhost.exe 不存在：$conhostPath"
}

function Get-TaskState {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) { return 'NotFound' }
    return $task.State.ToString()
}

function Get-LaunchSpec {
    <#
    .SYNOPSIS 构造计划任务的执行命令：经 conhost --headless 启动 pwsh。
    .NOTES --headless 让 conhost 不创建可见控制台窗口，并绕开 Windows Terminal 托管，
           这是在 Windows 11 默认终端为 Windows Terminal 时唯一不弹窗的写法。
           目标进程名始终显式写进命令行：不写的话任务会用主脚本的默认值，
           用户装了国际服版本、重启后又悄悄关错游戏。
    #>
    param(
        [Parameter(Mandatory)][string]$PwshPath,
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$ConhostPath,
        [string[]]$ProcessName = @('YuanShen')
    )
    $target = (@($ProcessName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join ',')
    if (-not $target) { $target = 'YuanShen' }
    return [pscustomobject]@{
        Execute   = $ConhostPath
        Arguments = "--headless `"$PwshPath`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`" -ProcessName `"$target`""
    }
}

function Clear-StaleWatcher {
    <#
    .SYNOPSIS 杀掉与主脚本同路径的残留 pwsh 进程，返回清掉的数量。
    .NOTES Stop-ScheduledTask 不保证杀掉 conhost --headless 包装的 pwsh（实测两次都残留）；
           残留实例会占着单实例锁，导致新实例一启动就退出、任务显示 Running 但没人轮询。
    #>
    $stale = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*stream-close-genshin.ps1*' -and $_.ProcessId -ne $PID })
    foreach ($s in $stale) {
        Stop-Process -Id $s.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($stale.Count -gt 0) { Start-Sleep -Milliseconds 500 }
    return $stale.Count
}

function Invoke-Installer {
    param([Parameter(Mandatory)][string]$Mode)

    switch ($Mode) {
        'install' {
            $state = Get-TaskState
            if ($state -ne 'NotFound') {
                Write-Host "任务已存在（$state），先卸载再重装：$TaskName"
                Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
            }

            $cleared = Clear-StaleWatcher
            if ($cleared -gt 0) { Write-Host "已清理 $cleared 个残留 watcher 进程" }

            $spec = Get-LaunchSpec -PwshPath $pwshPath -ScriptPath $scriptPath -ConhostPath $conhostPath -ProcessName $ProcessName
            $taskAction = New-ScheduledTaskAction -Execute $spec.Execute -Argument $spec.Arguments

            $trigger = New-ScheduledTaskTrigger -AtLogOn
            $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" `
                -LogonType Interactive -RunLevel Limited
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
                -DontStopIfGoingOnBatteries -StartWhenAvailable `
                -ExecutionTimeLimit (New-TimeSpan -Days 3650)

            $targets = @($ProcessName | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join ','
            Register-ScheduledTask -TaskName $TaskName -Action $taskAction `
                -Trigger $trigger -Principal $principal -Settings $settings `
                -Description "串流断开满 10 分钟自动关闭 $targets（先优雅退出，超时强杀）" | Out-Null

            Write-Host "已注册：$TaskName"
            Write-Host "  触发：登录时"
            Write-Host "  目标：$targets"
            Write-Host "  运行：当前交互用户（Interactive / Limited）"
            Write-Host "  启动：$($spec.Execute) $($spec.Arguments)"
            Write-Host "  立即启动一次：Start-ScheduledTask -TaskName $TaskName"
        }
        'uninstall' {
            $state = Get-TaskState
            if ($state -eq 'NotFound') {
                Write-Host "任务不存在：$TaskName"
            } else {
                Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
                $cleared = Clear-StaleWatcher
                if ($cleared -gt 0) { Write-Host "已清理 $cleared 个残留 watcher 进程" }
                Write-Host "已卸载：$TaskName"
            }
        }
        'status' {
            $state = Get-TaskState
            if ($state -eq 'NotFound') {
                Write-Host "任务不存在：$TaskName"
            } else {
                $task = Get-ScheduledTask -TaskName $TaskName
                $info = Get-ScheduledTaskInfo -TaskName $TaskName
                Write-Host "任务：$TaskName"
                Write-Host "  状态：$state"
                Write-Host "  上次运行：$($info.LastRunTime)"
                Write-Host "  结果：$($info.LastTaskResult)"
                Write-Host "  下次运行：$($info.NextRunTime)"
                Write-Host "  执行：$($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
            }
        }
    }
}

# 执行守卫：被 dot-source 时（测试加载函数）不注册任何任务。
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-Installer -Mode $Action
}
