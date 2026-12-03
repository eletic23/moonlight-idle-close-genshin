# Moonlight 闲置时关闭原神

> 手机锁屏、划掉 Moonlight 之后，电脑自动退出原神，并把停在黑屏的物理显示器点亮。
> Windows 10/11 · PowerShell 7 · Sunshine（V+ / Foundation Sunshine fork）
>
> 注意：判定依据是 **Moonlight 串流断开**，不是电脑键鼠空闲——原因见[为什么不用键鼠闲置](#为什么不用键鼠闲置)。

## 它解决什么问题

用 Moonlight 串流玩原神，人走开时的典型状态是：手机锁屏或后台划掉 App → 串流断开 → 电脑没人操作，原神继续挂在后台烧显卡，物理显示器还停在"息屏串流"的黑屏状态，得自己走回来按一下键盘。

**如果你开了 V+ 的「保持连接并播放声音」，问题更别扭**：手机划掉 App 后 Sunshine 确实记录了 `CLIENT DISCONNECTED`，但它不会走显示恢复流程——物理屏保持黑屏，只有回到客户端手动点「断开连接」才会亮。

这个脚本监听 Sunshine 的断连事件，断连满 10 分钟后：优雅退出原神 → 超时强杀 → 主动唤醒物理屏。全程无窗口，开机自启。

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
    P->>S: 锁屏 / 划掉 App
    S->>S: 写 CLIENT DISCONNECTED
    W->>S: 每 30s 读日志
    Note over W: 断连 > 10 分钟<br/>无新连接 且 原神在跑
    W->>G: CloseMainWindow() → 等 15s → Kill()
    W->>D: WM_SYSCOMMAND / SC_MONITORPOWER -1
```

## 前置要求

- Windows 10 / 11
- **PowerShell 7**（`pwsh`，不是系统自带的 5.1）
- **Sunshine**，建议 Foundation Sunshine（AlkaidLab fork）——V+ 的虚拟显示器 / 虚拟鼠标来自这个 fork
- 原神国服（进程名 `YuanShen.exe`；国际服是 `GenshinImpact.exe`，见[已知限制](#已知限制)）
- 脚本以**登录用户**身份运行，不是服务（唤醒显示器需要交互桌面）

## 快速开始

1. 下载仓库，解压到任意固定目录（路径别带空格更省事）：

```powershell
# 从 GitHub 下载的 zip 会被打上"来自网络"标记，先解锁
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

直接改 `stream-close-genshin.ps1` 的参数默认值，或注册任务时在 `Get-LaunchSpec` 里追加参数。

| 参数 | 默认 | 说明 |
|---|---|---|
| `-DisconnectMinutes` | 10 | 断连满多少分钟才动手，1–1440 |
| `-PollSeconds` | 30 | 轮询间隔，1–3600 |
| `-GraceSeconds` | 15 | `CloseMainWindow()` 后等多久再强杀，1–300 |
| `-LogPath` | `C:\Program Files\Sunshine\config\sunshine.log` | Sunshine 日志路径 |
| `-WatcherLogPath` | 脚本同目录 `stream-close-watcher.log` | 本脚本运行日志 |

想少等一会，把 `-DisconnectMinutes` 调到 3–5，别低于 2：手机切后台、网络抖动导致的短断连会误伤。

## 工作原理

判定信号只有一个：**Sunshine 日志里最后一次 `CLIENT DISCONNECTED`**。

```log
[2026-12-03 08:35:12.345]: Info: CLIENT DISCONNECTED
[2026-12-03 08:35:12.345]: Info: Stopping streaming session 1 [reason=control_disconnect]
```

每轮判定要同时满足四个条件才动手：

1. **断连发生在 watcher 启动之后** —— 否则脚本一启动就会拿日志里的旧断连算阈值，立刻关掉你正在玩的游戏
2. **当前没有活动串流** —— 比较最后一次 `CLIENT CONNECTED` 与 `CLIENT DISCONNECTED` 谁更晚。短暂断连后重连（实测断 4 秒重连）会撤销倒计时
3. **存在断连前就已经在跑的原神进程** —— 进程启动时间必须早于断连时刻
4. **断连时长严格大于阈值**

第 3 条同时解决了一个隐蔽的重复触发问题：关掉原神之后你又手动打开它，这个新进程的启动时间晚于断连时刻，所以不会被再关一次。判断依据是进程启动时间而不是"已处理"状态文件——重启电脑后天然有效，也不怕状态文件丢失。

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

## 验证与排障

运行日志默认在脚本同目录的 `stream-close-watcher.log`，只有 6 种行：

```
watcher started at ...                         启动（含当前参数）
disconnected 10.4min ago, closing Genshin      触发关闭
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

**日志有"closing"但屏幕没亮**：唤醒是广播消息，部分驱动 / HDMI 采集卡 / 多屏组合不响应。脚本只能发信号，无法确认屏幕真的亮了。

## 已知限制

- **只支持 Windows + 已登录的交互会话**。注册成服务或 S4U（不管用户是否登录）会跑进 session 0，没有桌面，关窗口和点亮屏幕全部失效。
- **依赖 Sunshine 日志格式**。上游改了措辞（`CLIENT DISCONNECTED`）脚本就失效，需要同步改正则。
- **只认 `YuanShen`**（国服）。国际服改成 `GenshinImpact`，见 `Get-GenshinProcessNames`。
- **唤醒不保证成功**。`SC_MONITORPOWER` 是广播，无法拿到结果。
- **不保存游戏进度**。原神自动存档，但正在过场动画 / 联机时被关可能丢一点进度。阈值别设太短。
- **手动点「断开连接」也会触发**。脚本不区分"手机划掉"和"主动断开"，两者都算断连。
- **Sunshine 崩溃不写日志 → 不触发**。
- **重载必须走 `-Action install`**。手动 `Stop-ScheduledTask` 可能残留旧进程，它占住单实例锁会让新实例直接退出，任务看着是 Running 但没人轮询。

## 测试

脚本自带 45 项测试（自写断言，无 Pester 依赖），退出码 0 = 全绿：

```powershell
pwsh -NoProfile -File .\tests\stream-close.tests.ps1          # 31 项
pwsh -NoProfile -File .\tests\install-stream-close.tests.ps1  # 14 项
```

覆盖：日志解析、阈值边界、重连保护、启动基准、关闭顺序、唤醒调用、日志落盘、任务动作构造（`conhost --headless`）。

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
