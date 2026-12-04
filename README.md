# Moonlight 闲置时关闭原神

> 手机锁屏、划掉 Moonlight 就去忙别的了，忘了主机还在跑——脚本会自动退出原神，并把停在黑屏的物理显示器点亮。
> Windows 10/11 · PowerShell 7 · Sunshine（V+ / Foundation Sunshine fork）
>
> 注意：判定依据是 **Moonlight 串流断开**，不是电脑键鼠空闲——原因见[为什么不用键鼠闲置](#为什么不用键鼠闲置)。

## 它解决什么问题

真实场景大概是这样：

你在手机上用 Moonlight 串流玩原神，玩到一半有事要走——接个电话、下楼拿快递、被叫去干别的。顺手锁了手机屏，或者把 App 从后台划掉，然后就走了。

**麻烦在于你忘了电脑那头还在跑。**

手机这边看着「已经关了」：没画面、没声音。但主机上原神照样全速运行，显卡持续满载、风扇一直转，物理显示器还停在「息屏串流」的黑屏状态。等你回来，面对的是一台黑屏却在呼呼吹风的机器——得先按键盘把屏幕点亮，再自己去找窗口关游戏。

放着不管的代价：一整晚的空转电费、无谓的硬件磨损，以及系统更新重启时的那次强制退出。

**如果开了 V+ 的「保持连接并播放声音」，还多一层别扭**：手机划掉 App 后 Sunshine 确实记了 `CLIENT DISCONNECTED`，但它不走显示恢复流程——物理屏保持黑屏，只有回客户端手动点「断开连接」才会亮。

这个脚本负责这件事：监听 Sunshine 的断连事件，断连满 10 分钟后——优雅退出原神 → 超时强杀 → 主动唤醒物理屏。全程无窗口，开机自启。你不需要记得关，它替你记着。

## 效果

```
2026-12-03 18:17:15 disconnected 10.4min ago, closing Genshin (1 closable / 1 running)
2026-12-03 18:17:16 Genshin closed, waking physical display
2026-12-03 18:17:16 physical display wake signal sent
```

从断连到关游戏 + 亮屏，实测 10.4 分钟（30 秒轮询的正常余量），原神优雅退出在 1 秒内完成，没走到强杀。

```mermaid
sequenceDiagram
    participant P as 手机 Moonlight
    participant S as Sunshine
    participant W as watcher (pwsh)
    participant G as 原神
    participant D as 物理显示器
    P->>S: 锁屏 / 划掉 App 走开
    S->>S: 写 CLIENT DISCONNECTED
    W->>S: 每 30s 读日志
    Note over W: 断连 > 10 分钟<br/>无新连接 且 有断连前已启动的原神
    W->>G: CloseMainWindow() → 等 15s → Kill()
    W->>D: WM_SYSCOMMAND / SC_MONITORPOWER -1
```

## 前置要求

- Windows 10 / 11
- **PowerShell 7**（`pwsh`，不是系统自带的 5.1）
- **Sunshine**，建议 Foundation Sunshine（AlkaidLab fork）——V+ 的虚拟显示器 / 虚拟鼠标来自这个 fork
- 一个游戏，默认是原神国服（`YuanShen`）；国际服 `GenshinImpact`，其他游戏用 `-ProcessName` 改，见[配置](#配置)
- 脚本以**登录用户**身份运行，不是服务（唤醒显示器需要交互桌面）

## 快速开始

1. 下载仓库，解压到任意固定目录（路径别带空格更省事）：

```powershell
# 从 GitHub 下载的 zip 会被打上「来自网络」标记，先解锁
Get-ChildItem -Recurse | Unblock-File
```

2. 先手动跑一次，确认能读到 Sunshine 日志。阈值先设成 1 天，保证绝不会误关游戏：

```powershell
pwsh -NoProfile -File .\stream-close-genshin.ps1 -DisconnectMinutes 1440
```

能正常输出 `watcher started ...` 且不报错即可 `Ctrl+C` 停掉。确认没问题再把阈值调回 10 分钟。

3. 注册开机自启：

```powershell
pwsh -NoProfile -File .\install-stream-close.ps1 -Action install
```

查看状态 / 卸载：

```powershell
pwsh -NoProfile -File .\install-stream-close.ps1 -Action status
pwsh -NoProfile -File .\install-stream-close.ps1 -Action uninstall
```

**改了脚本要重载时，一律用 `-Action install` 重装，不要手动 `Stop-ScheduledTask` + `Start-ScheduledTask`**：

```powershell
pwsh -NoProfile -File .\install-stream-close.ps1 -Action install
Start-ScheduledTask -TaskName StreamCloseGenshin
```

原因：`Stop-ScheduledTask` 不保证杀掉 `conhost --headless` 包装的 pwsh（实测两次都残留）。残留进程会占着单实例锁，新实例一启动就退出，任务显示 Running 但实际没人在轮询。`-Action install` 会显式清理这些残留。

> 不用管理员权限。任务注册在当前用户下（Interactive / Limited），登录时触发。

## 配置

参数在**注册任务时**指定，会写进计划任务命令行，登录自启后仍然生效；临时试跑则直接传给脚本。

注册时用 `-ProcessName` 指定目标，它会写进计划任务命令行，登录自启后仍然生效：

```powershell
# 国际服
pwsh -NoProfile -File .\install-stream-close.ps1 -ProcessName GenshinImpact

# 同时盯两个（多开 / 国服国际服都装了）
pwsh -NoProfile -File .\install-stream-close.ps1 -ProcessName GenshinImpact,YuanShen

# 换成别的游戏，比如戴森球计划
pwsh -NoProfile -File .\install-stream-close.ps1 -ProcessName DSPGameSteam
```

进程名就是任务管理器「详细信息」里那一列，不用加 `.exe`（加了也会自动去掉）。不知道叫什么就开游戏后跑一次：

```powershell
Get-Process | Where-Object { $_.MainWindowTitle } | Select-Object Name, MainWindowTitle
```

| 参数 | 默认 | 说明 |
|---|---|---|
| `-DisconnectMinutes` | 10 | 断连满多少分钟才动手，1–1440 |
| `-PollSeconds` | 30 | 轮询间隔，1–3600 |
| `-GraceSeconds` | 15 | `CloseMainWindow()` 后等多久再强杀，1–300 |
| `-LogPath` | `C:\Program Files\Sunshine\config\sunshine.log` | Sunshine 日志路径 |
| `-WatcherLogPath` | 脚本同目录 `stream-close-watcher.log` | 本脚本运行日志 |
| `-ProcessName` | `YuanShen` | 目标进程名，支持逗号分隔多个、自动去 `.exe` |

想少等一会，把 `-DisconnectMinutes` 调到 3–5，别低于 2：手机切后台、网络抖动导致的短断连会误伤。

## 工作原理

判定信号只有一个：**Sunshine 日志里最后一次 `CLIENT DISCONNECTED`**。

```log
[2026-12-03 08:35:12.345]: Info: CLIENT DISCONNECTED
[2026-12-03 08:35:12.345]: Info: Stopping streaming session 1 [reason=control_disconnect]
```

每轮判定要同时满足五个条件才动手：

1. **断连发生在 watcher 启动之后** —— 否则脚本一启动就会拿日志里的旧断连算阈值，立刻关掉正在玩的游戏
2. **当前没有活动串流** —— 比较最后一次 `CLIENT CONNECTED` 与 `CLIENT DISCONNECTED` 谁更晚。短暂断连后重连（实测断 4 秒重连）会撤销倒计时
3. **存在断连前就已经在跑的原神进程** —— 进程启动时间必须早于断连时刻
4. **断连时长严格大于阈值**
5. **这次断连不是客户端主动结束的** —— 手动点「断开连接」时客户端会追发 cancel 请求、V+ 随后恢复物理屏设置，任一在断连后 60 秒内出现就不动手

第 3 条同时解决了一个隐蔽的重复触发问题：关掉原神之后重新手动打开它，新进程的启动时间晚于断连时刻，所以不会被再关一次。判断依据是进程启动时间而不是「已处理」状态文件——重启电脑后天然有效，也不怕状态文件丢失。

第 5 条是后补的，起因是一次真实误伤：手动断开 Moonlight 切到物理屏继续玩，脚本分不清「用户主动断开」和「手机划掉走人」，10 分钟后照样关。

区分办法只能靠日志。`CLIENT DISCONNECTED` 这一行本身不带信息——手动断开和手机划掉的 `reason` 都是 `control_disconnect`，完全一样。能区分的是紧随其后的两条：

- `Cancel request from IP: ...`（客户端主动追发的取消请求）
- `显示设备配置已恢复`（V+ 随后把显示设置还原，物理屏被点亮）

判据把它们限制在**断连后 60 秒内**。这个窗口不是凭感觉定的。本机 12 次断连、5 次 cancel 的实际分布是：

| 距最近一次断连 | 次数 | 场景 |
|---|---|---|
| 2 秒 / 5 秒 | 2 | 客户端点「退出串流」，紧贴断连 |
| 3.6 分钟后 | 1 | 重连前清场（7 秒后就建立了新会话） |
| 6 分钟后 | 1 | 另一台设备（不同 IP）发来的取消 |
| 16 小时后 | 1 | 客户端启动时的残留请求，当时根本没有活动会话 |

**只有前两次是真正的「退出串流」**，其余三次都发生在会话早已结束之后，属于客户端自身行为。如果判据写成「出现过 cancel 就算」，后面三次会造成误判；限定 60 秒后，噪音全部被排除，而真实的手动退出（秒级到达）一次不漏。

失败方向也是安全的：万一某次掉线时客户端恰好发来 cancel 且落在窗口内，结果是不关游戏（漏关），而不是关掉正在玩的游戏。

比读显示器电源状态靠谱得多：`WmiMonitorBasicDisplayParams.Active` 在熄屏时仍然是 `True`（实测三个阶段都是 `True`），它只反映 EDID 连接，跟 DPMS 电源无关。

端到端验证过一次真实场景：手动断开 → 切到本地物理屏继续玩 → 10 分钟阈值到点时判定为「不关」，运行日志写下 `client ended session 10min ago, keeping Genshin running`，游戏进程未受影响。那次断连晚于 watcher 启动、进程早于断连、可关进程数为 1，五个前置条件都成立，没有一条是靠「恰好没东西可关」蒙过去的。

代价写在[已知限制](#已知限制)里：手动断开后直接走人，这次不会被关。

有一次关闭动作发生过、但原神进程仍然存在（多开或强杀失败），下一轮会继续处理，不会漏关。

关闭顺序：`CloseMainWindow()` 优雅退出 → 等 `GraceSeconds` → 还在就 `Kill()`。唤醒用广播消息：

```csharp
SendMessage(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, -1)
```

### 单实例

脚本用命名 Mutex（`Local\StreamCloseGenshin`）保证同时只有一个 watcher 在跑。拿不到锁的实例写一行 `another watcher instance is running, exiting` 后退出。

这不是洁癖：重载任务时旧的 `conhost --headless` 包装进程实测会残留，两个实例并存等于两套判定逻辑同时工作，旧的那套可能按过时规则把游戏关掉。

### 为什么不用"键鼠闲置"

`GetLastInputInfo` 在这套环境里**永远返回 idle = 0**。原因是串流本身的虚拟设备：

- Foundation Sunshine 的 Zako Virtual Mouse + 虚拟 DS5 手柄持续注入输入
- 日志实测 `Native DS5 session summary: input reports/s 249-250`，手柄以 250Hz 上报
- 这是低延迟串流的设计，关掉就等于放弃低延迟

连带排除的信号：

| 信号 | 为什么不可用 |
|---|---|
| 键鼠 idle | 虚拟设备持续注入，永远归零 |
| 电脑锁屏 | 用户锁的是手机屏，电脑不锁 |
| 串流连接状态（实时） | 「保持连接并播放声音」让锁屏后仍保持连接 |
| 原神 CPU 占用 | 挂机时也满载（实测约 1.6 核） |
| `schtasks /SC ONIDLE` | 逻辑死结：游戏在跑时 CPU 高，系统永不判空闲 |

## 与现有方案的关系

这个需求不是没人碰过，机制层面已有先例。区别主要在触发策略和收尾动作，先列清楚，免得重复造轮子。

| 项目 | 触发 | 动作 | 平台 | 与本项目的差异 |
|---|---|---|---|---|
| [Nonary/PlayNiteWatcher](https://github.com/Nonary/PlayNiteWatcher)（182★） | 游戏进程退出 | 结束串流会话 | Windows / PowerShell | **方向相反**：它是「游戏关 → 断串流」，本项目是「断串流 → 关游戏」。它解决的是 detached command 无法被 Sunshine 监控的问题，不处理客户端异常掉线 |
| [Nonary/vibeshine](https://github.com/Nonary/vibeshine)（623★） | 同上 | 同上 | Sunshine 分支（C++） | 把上面那套做进 Web UI，不需要外部脚本。同样没覆盖「客户端掉线后主机怎么办」 |
| [SunshineAutomationSuite](https://github.com/patrick-theprogrammer/SunshineAutomationSuite)（5★，2023 后停更） | 串流开始 / 结束 | 切换分辨率、音频设备、显示器 | Windows / PowerShell | 思路最接近「串流状态机」，但动作是改系统设置（prep / undo），不关游戏、不唤醒物理屏 |
| [KaiStarkk/sunshine-watchdog.sh](https://gist.github.com/KaiStarkk/d6a6cb2b1b45bf18ab626c5be2ac60d6)（gist） | `tail -F` 监听 `CLIENT DISCONNECTED` | `POST /api/apps/close` | Linux / bash | **触发机制与本项目相同**，但断连即关，没有延迟、没有重连撤销；目标是触发 undo prep-cmd，不处理物理屏 |
| [ps-sunshine-terminate-idle](https://github.com/yasuoiwakura/ps-sunshine-terminate-idle)（0★） | RAM 占用推断是否在串流 | 杀 `sunshine.exe` | Windows / PowerShell | 关的是串流服务不是游戏；靠内存占用猜状态比较脆；作者自述是实验品 |
| [LizardByte discussion #893](https://github.com/orgs/LizardByte/discussions/893) | — | — | — | 官方功能请求（`session_disconnect_timeout` / `terminate_on_disconnect`），尚未实现。请求者把「监听日志里的 `CLIENT DISCONNECTED`」列为可行的 workaround |

所以本项目**不是全新的机制**，价值在下面这几个别处没有的组合：

1. **断连后延迟判定，且重连可撤销**。现存方案都是断连立即动手。手机切后台、Wi-Fi 抖一下、V+ 短暂重连，都会瞬间触发——对一个「要关掉正在跑的游戏」的动作来说太激进。
2. **只关断连前已启动的进程**。没找到先例。它顺便解决了「关掉后本地重开又被关」这个缺陷，而且不需要落盘状态。
3. **结束后唤醒物理屏**。没找到任何方案做这件事——它们大多面向虚拟显示器（`ensure_secondary`），主机本来就没有物理屏要救。
4. **面向 Windows 的完整闭环**：检测、延迟、优雅关闭、唤醒、单实例、运行日志、81 项测试，是一个装完就能用的计划任务，而不是一段示例。

如果只需要「结束会话让 undo 命令生效」，[那个 gist](https://gist.github.com/KaiStarkk/d6a6cb2b1b45bf18ab626c5be2ac60d6) 更直接。它用 Sunshine 官方的 `/api/apps/close` 而不是杀进程，好处是不必知道游戏进程名。代价是要在本地存 Web UI 凭据，而且只能关「由 Sunshine 启动的 app」——本项目对本地直接启动的游戏同样有效。

## 验证与排障

运行日志默认在脚本同目录的 `stream-close-watcher.log`，只有 7 种行：

```
watcher started at ...                         启动（含当前参数）
disconnected 10.4min ago, closing Genshin      触发关闭
client ended session 10min ago, keeping Genshin running  客户端主动结束会话，保留游戏
Genshin closed, waking physical display        已关完，开始唤醒
physical display wake signal sent              唤醒信号已发出
another watcher instance is running, exiting   另一个实例占着单实例锁，本实例退出
poll failed: ...                               轮询异常（前面会跟一条 Write-Warning）
```

```powershell
Get-Content .\stream-close-watcher.log -Tail 30
```

任务状态：

```powershell
Get-ScheduledTask -TaskName StreamCloseGenshin | Select-Object State
Get-ScheduledTaskInfo -TaskName StreamCloseGenshin | Select-Object LastRunTime, LastTaskResult
```

`LastTaskResult` 常见值：`267009` = 正在运行，`267011` = 从未运行。

**没有任何日志**：先确认 `-LogPath` 指向的 Sunshine 日志真实存在且包含 `CLIENT DISCONNECTED` 字样；Sunshine 装在别处时路径要跟着改。

**日志有 `closing` 但屏幕没亮**：唤醒是广播消息，部分驱动 / HDMI 采集卡 / 多屏组合不响应。脚本只能发信号，无法确认屏幕真的亮了。

## 已知限制

- **只支持 Windows + 已登录的交互会话**。注册成服务或 S4U（不管用户是否登录）会跑进 session 0，没有桌面，关窗口和点亮屏幕全部失效。
- **依赖 Sunshine 日志格式**。上游改了措辞（`CLIENT DISCONNECTED`）脚本就失效，需要同步改正则。
- **每轮轮询读整个 Sunshine 日志**。本机 2.5 MB / 1.3 万行时单次约几十毫秒，可忽略；但 `sunshine.log` 不会自动轮转，长期运行会长到几十 MB，建议偶尔清理（Sunshine 重启时会重建）。
- **唤醒不保证成功**。`SC_MONITORPOWER` 是广播，无法拿到结果。
- **不保存游戏进度**。原神自动存档，但正在过场动画 / 联机时被关可能丢一点进度。阈值别设太短。
- **手动点「断开连接」不会触发关闭**（这是第 5 条判据的效果）。但代价是：手动断开后直接走人，这一轮不会被关，要等下一次真实断连。
- **非主动断开后自己唤醒屏幕接着玩，仍会被关**。比如网络抖动导致断连（客户端没发 cancel、V+ 也没恢复显示），手动点亮屏幕继续玩，10 分钟后照样关。要避免就把阈值调大，或先 `Stop-ScheduledTask`。
- **Sunshine 崩溃不写日志 → 不触发**。
- **`-ProcessName` 只按名字匹配，不看安装路径**。两个同名进程会被一起关。名字写错（不存在）是安全的——永远不会关任何东西，启动日志里的 `target=` 可以核对。
- **重载必须走 `-Action install`**。手动 `Stop-ScheduledTask` 可能残留旧进程，它占住单实例锁会让新实例直接退出，任务看着是 Running 但没人轮询。

## 测试

脚本自带 81 项测试（自写断言，无 Pester 依赖），退出码 0 = 全绿：

```powershell
pwsh -NoProfile -File .\tests\stream-close.tests.ps1          # 60 项
pwsh -NoProfile -File .\tests\install-stream-close.tests.ps1  # 21 项
```

覆盖：日志解析、阈值边界、重连保护、启动基准、客户端主动结束判定、关闭顺序、唤醒调用、日志落盘、任务动作构造（`conhost --headless`）。

## 为什么用 `conhost --headless` 而不是 `-WindowStyle Hidden`

Windows 11 默认终端是 Windows Terminal 时，计划任务里 `pwsh -WindowStyle Hidden` **管不住窗口**——控制台归 Terminal 托管，桌面上照样弹一个终端。唯一可靠的写法是显式绑定老 conhost：

```
conhost.exe --headless "pwsh.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "...\stream-close-genshin.ps1"
```

`--headless` 让 conhost 不创建可见控制台并绕开 Terminal 托管。别改回去，也别用 S4U。

## 文件

| 文件 | 作用 |
|---|---|
| `stream-close-genshin.ps1` | 常驻监听：断连满阈值 → 关原神 → 唤醒物理屏 |
| `install-stream-close.ps1` | 计划任务注册 / 卸载 / 状态查询 |
| `tests/stream-close.tests.ps1` | 31 项：核心判定逻辑 |
| `tests/install-stream-close.tests.ps1` | 14 项：AST 静态检查 + 启动命令构造 |
| `tests/fixtures/` | Sunshine 日志样本（断连 / 重连 / 空文件） |
| `docs/开发笔记.md` | 设计取舍、诊断全过程、逐次实测时间线（踩过的坑都在里面） |

## License

[MIT](LICENSE) © 2026 eletic23
