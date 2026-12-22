# FrameHUD · wingames 1.3.1 性能监控

先完成[主机部署](#主机部署与恢复)并确认 Windows 交互式桌面已登录。浮层显示 Windows 主机的游戏提交与硬件数据。要查看客户端实际渲染情况，请在 Mac 打开 wingames 的「诊断」。

## 在 Mac 配置

「每次连接串流时自动开启全局浮层」默认开启，可在 Mac 的「性能监控」中关闭，选择立即保存。桌面和 Steam 视频连接成功后，wingames 通过独立 SSH 检查一次浮层状态，沿用 Windows 保存的指标和布局。手动暂停后，本次串流不会自动重开。

1. 在 wingames 的主窗口或菜单栏点「性能监控…」，或在 wingames 前台按 ⌘F。
2. 打开「全局浮层」。在「监控指标」中从 15 项里勾选至少一项。帧率会自动跟随前台应用。
3. 在「布局与采样」选择分组、纵向或紧凑布局。默认右上角，背景全透明。标签和读数使用同一字号，按固定列左对齐，读数位数变化时不会重排。分组布局按帧率、GPU、CPU 与内存分别换行，每行最多三组。可调整字号、位置、边距、文字不透明度、强调色、滚动窗口和刷新间隔。
4. 点「应用到 Windows」，无需重连 Moonlight。关闭面板保留已应用的设置。要暂停，关闭「全局浮层」并再次应用。

Mac 面板每 3 秒同步一次。Windows 浮层默认每 250 毫秒更新，滚动窗口默认为 10 秒。全局硬件数据每秒采样一次。Windows 托盘保留本地设置入口，若已打开本地设置窗口，请先保存或关闭，再从 Mac 应用更改。

## 15 项指标

| 范围 | 可选指标 |
|---|---|
| 前台应用 | 平均 FPS、1% Low、平均帧时间 |
| 全局 NVIDIA GPU | 占用、温度、功耗、核心频率、显存占用、显存频率、风扇转速、编码器占用、解码器占用 |
| 全局 CPU 与内存 | CPU 占用、CPU 频率估算、内存占用 |

- 帧数据只来自当前前台应用可读的 Present 事件，按同一主交换链统计。窗口切换或缺少有效事件时，帧读数可能暂缺。桌面上仍会采集全局 CPU、GPU 和内存。硬件没有上报的指标显示横线。浮层未提供 CPU 温度指标。
- AVG 用有效帧间隔数除以总时长。1% Low 取最慢 1% 帧间隔的平均值再求倒数，间隔数量向上取整，满 100 个间隔后显示。统计窗口未满时只用已有样本。
- 主机提交速率可能包含帧生成。查看 Mac 端串流帧率和解码情况，请在 Moonlight 中按 Control + Option + Shift + S。

## 帧率采集自动恢复

浮层每约 125 毫秒检查一次前台应用的 PresentMon 进程和采集线程。前台应用不变时，采集器意外结束（含退出码 0）、启动失败或采集线程退出，浮层会清空旧样本，关闭本次采集专属的 ETW 会话并自动重试。首次等待 0.5 秒，连续失败时逐次翻倍，最长等待 30 秒。切换前台应用会重新选择目标，暂停浮层会取消重试。

恢复后先显示 AVG。1% Low 需要在所选统计窗口内重新积累至少 100 个有效帧间隔。桌面、静态菜单或不产生 Present 事件的应用可能持续显示横线。单纯缺少帧事件不会触发重启。

Windows 诊断日志位于 `%LOCALAPPDATA%\WinBridge\FrameHUD\collector.jsonl`。每行一条 JSON 记录，文件达到 512 KiB 后轮换，保留一份 `collector.jsonl.1`。普通运行不写逐帧数据。

- `failure` 记录时间、目标与采集 PID、会话名、失败环节、运行时长、退出码、错误信息、标准错误末尾最多 2048 个字符及重试等待时间。若发现故障时进程仍存活，`exit_code` 为空，`final_exit_code` 是清理后的结果。
- `recovered` 表示同一目标的新采集器已同时算出 AVG 和 1% Low，记录新 PID、样本数与读数。
- `cleanup_error` 表示清理采集进程或会话时遇到错误。

在 Windows PowerShell 查看最近的事件可运行下列命令。

```powershell
Get-Content "$env:LOCALAPPDATA\WinBridge\FrameHUD\collector.jsonl" -Encoding UTF8 -Tail 20 | ForEach-Object { $_ | ConvertFrom-Json }
```

## 刷新率与串流

在 wingames 主窗口选择分辨率和帧率。「无上限（480 FPS）」向 Moonlight 请求 480 FPS，Windows 桌面和 Mac 主屏分别取各自的最高档。「自动匹配刷新率」选择最高共同档，向 Moonlight 请求对应的帧率。固定档如 240、400 FPS 只请求所选帧率，不调整显示器。

前两项需要已部署的 `modes.py` 和独立 SSH。连接前点「检测最高档」可预览结果。连接时按需临时调整 Mac 主屏和 Windows 唯一的 MTT 虚拟屏，保持桌面分辨率和缩放，断开后恢复。Windows 在 50 秒未收到续期时会核对屏幕与模式，再尝试恢复。

可先选「画质优先」，再设 HEVC、500 Mbps。当请求帧率高于 Mac 屏幕刷新率且差值大于 5 时，Moonlight 6.2.0 会关闭垂直同步和帧步调。480 FPS 仅为请求值。用浮层查看游戏提交帧率，用 Moonlight 统计核对实际接收和渲染帧率。

## 主机部署与恢复

- Windows 端需登录并在同一账户的 `%LOCALAPPDATA%\WinBridge\FrameHUD` 部署完整目录。保留 `FrameHUD.pyw`、`control.py`、`modes.py`、`settings_ui.py`、`telemetry.py`、`capture.py`、`meter.py`、`tray.py` 和 `Shortcut.ps1`。更新前备份现有目录。Mac 端需保存该账户的独立 SSH 地址和密钥。专用电源账户不能执行这些操作。
- 需要 Python 3.14 x64、Tk、psutil、Pillow，以及 Intel 签名的 PresentMon 2.6.1 命令行程序。将经核验的程序放在 `%USERPROFILE%\WBPresent.exe`。启动时会核对 `capture.py` 中的 SHA-256。远程启动和创建快捷方式需要 `%LOCALAPPDATA%\Python\pythoncore-3.14-64\pythonw.exe`，SSH 环境中也需能执行 `python -I`。本地入口为 `pythonw.exe -I FrameHUD.pyw --settings`。从 Windows 快捷方式启动时按系统提示确认管理员权限。
- 保存设置时旧的 `settings.json` 备份到 `settings.bak`。恢复上次设置时先从 Windows 托盘退出，再用备份覆盖 `settings.json`。在 Mac 点「恢复默认」后需点「应用到 Windows」。如需移除组件，先断开串流并确认刷新率已恢复，再退出托盘程序，删除桌面快捷方式和本工具的目录。保留共用的 Python 和 WBPresent.exe。

可在 Windows 本地的 FrameHUD 目录运行以下命令，先确认 Python 和 PresentMon 的路径与版本。未安装第三方 Python 依赖时，在同一 Python 环境安装 `psutil` 和 `Pillow` 后再核验。

```powershell
$python = Join-Path $env:LOCALAPPDATA 'Python\pythoncore-3.14-64\python.exe'
& $python -I -c "import tkinter, psutil, PIL"
Get-AuthenticodeSignature "$env:USERPROFILE\WBPresent.exe" | Select-Object Status,SignerCertificate
Get-FileHash "$env:USERPROFILE\WBPresent.exe" -Algorithm SHA256
```

如需桌面快捷方式，确认文件已部署后运行 `.\Shortcut.ps1`。远程启动依赖可在当前交互会话中创建临时任务的权限。遇到启动失败时先在 Windows 本机核对权限、程序路径和 FrameHUD 目录中的 `last-error.txt`，保留系统 UAC 和脚本执行策略。

## 帧数据复核

采集时加入 `--no_track_gpu --no_track_display --no_track_input --v1_metrics --qpc_time`，逐条读取对应 PID 与交换链的 QPC 时间戳。每 100 毫秒用 [ControlTraceW](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/nf-evntrace-controltracew) 请求自己的 ETW 会话交付事件。该刷新与游戏的 VSync 无关。帧率按时间戳计算，不使用回调到达时间。多交换链时选择最近 2 秒内有效事件数最多的一条，独立保存数据。ETW 报丢失时清空滚动窗口。缺少有效帧事件时不沿用旧帧率，全局硬件监控保持独立。

开发复核需退出日常实例，将启动参数改为 `--verify`，启动游戏后在 validation 下短暂记录约 180 秒逐帧样本及读数。普通模式不写逐帧文件。验证模式会在 validation 下生成 frames.csv 与 readings.csv，再次采样前请另存上轮记录。按 PID、交换链和 QPC 起止时间匹配同一统计窗口，复算 AVG 和 1% Low。避免混用不同启动会话的时间戳。
