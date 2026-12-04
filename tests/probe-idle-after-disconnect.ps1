<#
.SYNOPSIS
    诊断探针：串流断开后，本地键鼠闲置时间是否恢复可用。

.DESCRIPTION
    背景：本项目最初想用 GetLastInputInfo 判定「人走开了」，但串流期间
    Foundation Sunshine 的 Zako 虚拟鼠标 + 虚拟 DS5 手柄以约 250Hz 持续
    注入输入，导致 idle 恒为 0，方案废弃（见 docs/开发笔记.md）。

    但那个结论只在「串流进行中」验证过。串流断开后虚拟设备是否被卸载、
    idle 是否恢复真实值，此前没测。如果恢复，就可以加一条保护：
    断连满阈值后，若本地键鼠最近有过输入（人切到物理屏在玩），不关游戏。

    本探针采样 6 次 idle（间隔 2 秒），并列出当前存在的虚拟输入设备。
    判读方式：
      - idle 随采样递增（0 → 2 → 4 ...）→ 无注入，本地输入检测可用
      - idle 恒为 0 且设备列表里有 vigem/zako → 仍在注入，不可用

.NOTES
    运行环境：Windows + pwsh 7，无需管理员
    用法：pwsh -NoProfile -File tests\probe-idle-after-disconnect.ps1
    性质：一次性诊断，不进产品代码，可随时删除
#>

if (-not ([System.Management.Automation.PSTypeName]'IdleProbeNative').Type) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public class IdleProbeNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    [DllImport("kernel32.dll")]
    public static extern uint GetTickCount();

    // uint 相减在 C# 的 unchecked 里才会正确回绕（49.7 天）。放到 PowerShell 里
    // 会被提升成 Int64 得到负数，这个坑此前踩过。
    public static uint IdleMs() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref lii)) { return 0; }
        uint now = GetTickCount();
        return unchecked(now - lii.dwTime);
    }
}
'@
}

Write-Host "=== idle 采样（间隔 2 秒 x 6 次）==="
$samples = @()
foreach ($n in 1..6) {
    $ms = [IdleProbeNative]::IdleMs()
    $sec = [math]::Round($ms / 1000, 1)
    $samples += $sec
    Write-Host ("第 {0} 次 : {1} 秒" -f $n, $sec)
    if ($n -lt 6) { Start-Sleep -Seconds 2 }
}

Write-Host ""
Write-Host "=== 判读 ==="
$allZero = ($samples | Where-Object { $_ -gt 0.5 }).Count -eq 0
$growing = ($samples[-1] -gt $samples[0])
Write-Host ("最小值 {0}s / 最大值 {1}s / 是否递增 {2}" -f ($samples | Measure-Object -Minimum).Minimum, ($samples | Measure-Object -Maximum).Maximum, $growing)
if ($allZero) {
    Write-Host "结论：idle 恒为 0，疑似仍有输入注入"
} elseif ($growing) {
    Write-Host "结论：idle 正常递增，本地输入检测可用"
} else {
    Write-Host "结论：idle 有数值但未递增，可能有周期输入干扰"
}

Write-Host ""
Write-Host "=== 当前存在的虚拟输入设备 ==="
$devs = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
    Where-Object { $_.FriendlyName -match 'vigem|zako|virtual|DS5|DualSense|ViGEm|Sunshine' })
if ($devs.Count -eq 0) {
    Write-Host "(无匹配设备)"
} else {
    $devs | Select-Object Status, Class, FriendlyName | Format-Table -AutoSize | Out-String -Width 140
}
