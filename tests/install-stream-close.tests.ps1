<#
测试：install-stream-close.ps1 静态检查
接缝：脚本 AST（参数变量不得被重新赋值、关键调用存在）
运行：pwsh -NoProfile -File tests/install-stream-close.tests.ps1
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

$scriptFile = Join-Path $PSScriptRoot '..\install-stream-close.ps1'
$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($scriptFile, [ref]$tokens, [ref]$parseErrors)
Assert-Equal 0 $parseErrors.Count 'install script parses without errors'

$ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptFile, [ref]$tokens, [ref]$parseErrors)
$assignments = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)
$actionAssignments = @($assignments | Where-Object { $_.Left.ToString() -match '^\$Action$' })
Assert-Equal 0 $actionAssignments.Count 'parameter $Action is never reassigned (ValidateSet conflict guard)'

$allText = Get-Content -LiteralPath $scriptFile -Raw
Assert-Equal $true ($allText -match 'New-ScheduledTaskAction') 'creates scheduled task action'
Assert-Equal $true ($allText -match 'Interactive -RunLevel Limited') 'runs as current interactive user'
Assert-Equal $true ($allText -match 'stream-close-genshin\.ps1') 'points to stream-close watcher'

# --- 接缝：计划任务不弹窗 ---
# 背景：Windows 11 默认终端是 Windows Terminal 时，控制台由 Terminal 托管，
#       pwsh 的 -WindowStyle Hidden 只管自己的窗口，管不到 Terminal 的窗口，任务会弹窗。
#       唯一实测有效的写法是经 conhost --headless 启动。
Assert-Equal $true ($allText -match 'function\s+Get-LaunchSpec') 'defines Get-LaunchSpec (launch command builder)'
Assert-Equal $true ($allText -match 'conhost') 'launches through conhost.exe'
Assert-Equal $true ($allText -match '--headless') 'uses conhost --headless (no window under Windows Terminal host)'
Assert-Equal $true ($allText -match "InvocationName\s+-ne\s+'\.'") 'has dot-source guard (tests can load functions without registering)'

# --- 行为断言：直接看 Get-LaunchSpec 返回的命令 ---
. $scriptFile
$spec = Get-LaunchSpec -PwshPath 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -ScriptPath 'C:\Users\X\WorkDir\stream-close-genshin.ps1' `
    -ConhostPath 'C:\Windows\System32\conhost.exe'
Assert-Equal $true ($spec.Execute -like '*conhost.exe') 'spec executes conhost'
Assert-Equal $true ($spec.Arguments.StartsWith('--headless "')) 'spec args start with --headless then quoted pwsh'
Assert-Equal $true $spec.Arguments.Contains('"C:\Program Files\PowerShell\7\pwsh.exe"') 'quotes pwsh path (space safe)'
Assert-Equal $true $spec.Arguments.Contains('-File "C:\Users\X\WorkDir\stream-close-genshin.ps1"') 'quotes script path (space safe)'
Assert-Equal $false $spec.Arguments.Contains('-WindowStyle') 'launch line does not rely on -WindowStyle Hidden'

# --- 接缝：目标进程名写进任务命令行 ---
# 背景：主脚本支持 -ProcessName，但安装器若不把它写进任务动作，
#       重装/重启后任务仍按 YuanShen 启动，国际服用户改了等于没改。
Assert-Equal $true $spec.Arguments.Contains('-ProcessName "YuanShen"') 'default target is pinned explicitly in the task action'

$cnSpec = Get-LaunchSpec -PwshPath 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -ScriptPath 'C:\Users\X\WorkDir\stream-close-genshin.ps1' `
    -ConhostPath 'C:\Windows\System32\conhost.exe' -ProcessName 'GenshinImpact'
Assert-Equal $true $cnSpec.Arguments.Contains('-ProcessName "GenshinImpact"') 'custom target is forwarded to the task action'

$multiSpec = Get-LaunchSpec -PwshPath 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -ScriptPath 'C:\Users\X\WorkDir\stream-close-genshin.ps1' `
    -ConhostPath 'C:\Windows\System32\conhost.exe' -ProcessName 'GenshinImpact', 'YuanShen'
Assert-Equal $true $multiSpec.Arguments.Contains('-ProcessName "GenshinImpact,YuanShen"') 'multiple targets join with comma'

# 安装器自身必须暴露这个参数，并把它传进 Get-LaunchSpec
Assert-Equal $true ($allText -match '\[string\[\]\]\$ProcessName') 'installer exposes -ProcessName parameter'
Assert-Equal $true ($allText -match '-ProcessName\s+\$ProcessName') 'installer passes -ProcessName into Get-LaunchSpec'

# --- 接缝：重装时清理残留 watcher ---
# 背景：Stop-ScheduledTask 不保证杀掉 conhost --headless 包装的 pwsh（实测两次都残留），
#       残留实例会占着单实例锁，新实例直接退出 → 任务显示 Running 但实际没人轮询。
Assert-Equal $true ($allText -match 'Get-CimInstance\s+Win32_Process') 'install cleans up stale watcher processes'
Assert-Equal $true ($allText -match 'Stop-Process') 'stale instances are stopped instead of left holding the lock'

Write-Host ''
Write-Host "RESULT  passes=$($script:passes) failures=$($script:failures)"
if ($script:failures -gt 0) { exit 1 }
exit 0
