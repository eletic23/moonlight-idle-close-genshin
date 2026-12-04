<#
.SYNOPSIS
    诊断探针：显示器熄屏时，WMI 能否读出「已关闭」。

.DESCRIPTION
    背景：本项目无法从 Sunshine 日志区分「手动断开切物理屏」和「手机划掉走人」——
    两者的 reason 都是 control_disconnect，11 次实测无例外。本地键鼠 idle 也不可用
    （Zako 虚拟鼠标断开后仍以约 250Hz 注入，采样恒为 0）。

    剩下的候选判据是物理屏的电源状态：手动断开时 V+ 会点亮物理屏，人走开时屏是黑的。
    本探针验证 WmiMonitorBasicDisplayParams.Active 能否反映熄屏：
    先记亮屏基准，发 SC_MONITORPOWER 2 关屏等 3 秒再记，最后在 finally 里唤醒。

    判读方式：
      - 熄屏时 Active 变 False 或 Params 数减少 → 可用作判据
      - 熄屏时 Active 仍是 True 且数量不变 → 该属性只看 EDID 连接，不反映电源，判据不可用

.NOTES
    运行环境：Windows + pwsh 7，无需管理员
    用法：pwsh -NoProfile -File tests\probe-display-power.ps1
    注意：执行期间屏幕会黑约 3 秒，动鼠标也会提前点亮。finally 保证一定唤醒。
    性质：一次性诊断，不进产品代码
#>

if (-not ([System.Management.Automation.PSTypeName]'DisplayPowerNative').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class DisplayPowerNative
{
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    // state: 2 = 关闭, 1 = 低功耗, -1 = 打开
    public static void Set(int state)
    {
        SendMessage(new IntPtr(0xffff), 0x0112, new IntPtr(0xf170), new IntPtr(state));
    }
}
'@
}

function Get-DisplaySnapshot {
    param([string]$Label)

    $params = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBasicDisplayParams -ErrorAction SilentlyContinue)
    $ids = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction SilentlyContinue)
    $names = @($ids | ForEach-Object {
        (($_.UserFriendlyName | Where-Object { $_ -ne 0 } | ForEach-Object { [char]$_ }) -join '')
    })

    [pscustomobject]@{
        阶段     = $Label
        Params数 = $params.Count
        Ids数    = $ids.Count
        Active值 = (($params | ForEach-Object { $_.Active }) -join ',')
        显示器   = ($names -join ' | ')
    }
}

try {
    Get-DisplaySnapshot -Label '1-亮屏基准' | Format-List

    Write-Host '>>> 关闭显示器（SC_MONITORPOWER 2），等待 3 秒'
    [DisplayPowerNative]::Set(2)
    Start-Sleep -Seconds 3
    Get-DisplaySnapshot -Label '2-熄屏中' | Format-List
}
finally {
    Write-Host '>>> 唤醒（SC_MONITORPOWER -1），等待 2 秒'
    [DisplayPowerNative]::Set(-1)
    Start-Sleep -Seconds 2
    Get-DisplaySnapshot -Label '3-已恢复' | Format-List
}
