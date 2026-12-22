# WinBridge · wingames 1.3.1

在 Mac 上连接 Windows 游戏主机。wingames 使用独立安装的官方 Moonlight 客户端和 Windows 上的 Sunshine 服务，提供网络唤醒、串流设置、显示刷新率管理、性能浮层和可选的远程电源控制。

[双机安装与验收指南](Guide.html) · [FrameHUD 性能监控](windows/FrameHUD/README.md) · [KVM 切换](KVM.md) · [网络唤醒](WOL.md)

## 从源码安装

Mac 端需要 Apple Silicon、macOS 14 或更新版本、Xcode Command Line Tools 和 Swift 6.1。Windows 端需要 Windows 11 和已安装的 Sunshine。两台设备需能通过同一 IPv4 私网子网通信。桌面串流支持单主机和默认服务端口。

下载并解压 [win_bridge 源码](https://github.com/unjuryo/win_bridge)，或在本地检出仓库。在项目根目录执行以下命令。

```sh
scripts/test.sh
scripts/install.sh
open "$HOME/Applications/wingames.app"
```

安装脚本会先构建应用，在 `~/Applications` 保留旧版时间戳备份，然后安装新版。生成的应用使用本地临时签名，未经过 Apple Developer ID 公证。若电脑上没有 Moonlight，脚本会从官方发行页下载 6.2.0，并校验 SHA-256 和签名。已安装的 Moonlight 会保留。运行 PowerShell 测试需要 `pwsh`。

源码仓库不包含预先编译的 `dist/`。只想构建时运行 `scripts/build.sh`，可在本地得到 `dist/wingames.app` 与 `dist/wingames.zip`。运行 `scripts/package.sh` 可生成源码包和 Windows 部署包。也可直接把 `windows/` 复制到 Windows。应用内「查看指南」会打开离线 HTML。

## 第一次连接

1. 核对两端路由。独立网线模式使用 Mac 的 `en0` 和 `192.168.250.1/24`，Windows 使用 `192.168.250.2/24`，有线口不设网关。已有同子网的普通局域网可关闭「网线直连」。普通启动不会改动网络、代理和防火墙。
2. 在 Windows 本机配置 Sunshine，打开本机管理页面，确认 Desktop 和 Steam Big Picture 的应用名称。使用 `Get-NetAdapter -Physical` 读取有线网卡的 MAC 地址。
3. 在 Mac 打开 Moonlight，添加 Windows 主机，在 Sunshine 输入配对码。先验证桌面串流，再断开并退出独立客户端。
4. 在 wingames 填写主机 IPv4、有线 MAC 和需要的可选设置。保存后点击「连接桌面」。主机离线时应用会按需发送 WOL。直接打开应用或点击 Dock 只显示控制台。
5. 需要切换 Desktop 和 Steam 时先断开当前会话。在串流中点击「返回串流」可回到 Moonlight，保存的画质调整在下次连接时生效。

先用固定 60 FPS 检查配对、显示和输入，成功后逐项提高分辨率、帧率或码率。在 Moonlight 中按 Control + Option + Shift + S 查看实际接收、解码和渲染数据。

## 帧率与画面

| 选项 | Moonlight 请求 | Windows 与 Mac 的刷新率 |
|---|---|---|
| 无上限（480 FPS） | 480 FPS | 在各自的当前显示模式下分别选择最高档 |
| 自动匹配刷新率 | 最高共同档对应的 FPS | 两端切换到相同刷新率 |
| 固定档，如 120、240 或 400 FPS | 所选 FPS | 保留原刷新率 |

前两项需要 Windows 登录账户已部署 FrameHUD 的 `modes.py`，并在 Mac 保存该账户的独立 SSH 地址与密钥。连接前点「检测最高档」可预览本次目标。切换 KVM、显示器或缩放后请重新检测。

wingames 保留桌面分辨率和缩放，按需临时调整 Mac 主屏及 Windows 唯一的 MTT 虚拟屏。断开后恢复。Windows 端连续 50 秒未收到续期时，会核对屏幕和模式，再尝试恢复。

预设会修改分辨率和码率。若目标为 4K、HEVC、500 Mbps，应先选预设，再设分辨率、编码和码率。当请求帧率高于 Mac 显示刷新率且差值大于 5 时，Moonlight 6.2.0 会关闭垂直同步和帧节奏控制。480 FPS 仅为请求值，实际输出取决于主机渲染、捕获、编解码、网络和屏幕。

### 黑屏排查

在「诊断」里可选「渲染设备丢失时发送本机通知」。只有开启此选项时才请求 macOS 通知权限。摘要保存在本机，最多 12 次。wingames 仅读取自己启动的 Moonlight 日志，不把配对信息或原始日志写入摘要。若客户端没有将系统错误写进会话日志，自动断开不会触发。

「渲染器」默认选「原生 Metal」，也可选「沿用 Moonlight」「Vulkan」或「AV 显示层」。wingames 只在启动客户端时临时设置渲染偏好，确认实际选择、启动失败或退出后恢复原值。比较渲染器时保持分辨率、编码和码率相同。

出现黑屏时打开「诊断」，查看实际渲染器、接收帧率、渲染帧率和排队时间。没有对应记录的项目显示 N/A。检测到设备丢失时，wingames 只断开受管客户端，保留 Windows 主机和游戏运行，不触发退出电源策略或循环重连。若见 `VK_ERROR_DEVICE_LOST`，核实当时选择的渲染器和系统是否同时发生 GPU 重置。切换渲染路径有助于排查，仍需在实际设备上验证稳定性。对外分享日志前应删除账户、地址、配对信息和其他敏感字段。

## 在 Mac 配置性能监控

按 [FrameHUD 部署说明](windows/FrameHUD/README.md) 在 Windows 登录账户安装完整目录，包括 `control.py` 和 `modes.py`。专用电源账户只允许电源命令，不能控制浮层或切换刷新率。

「每次连接串流时自动开启全局浮层」默认开启，可在 Mac 的「性能监控」中关闭，选择立即保存。桌面和 Steam 视频连接成功后，wingames 通过独立 SSH 检查一次浮层状态，沿用 Windows 保存的指标和布局。手动暂停后，本次串流不会自动重开。

1. 在主窗口或菜单栏点「性能监控…」，也可以在 wingames 前台按 ⌘F。开启「全局浮层」，从 15 项指标中勾选需要的项目。
2. 在「布局与采样」选择分组、纵向或紧凑布局，调整字号、位置、颜色和统计窗口。点「应用到 Windows」，无需重连 Moonlight。关闭面板保留已应用的设置。
3. AVG、1% Low 和 FRAME 根据前台应用的 Present 事件计算，可能包含帧生成。切回桌面仍可查看全局 CPU、GPU 和内存读数。CPU 频率为估算值。

## SSH 与电源控制

**已有 SSH 的主机**可使用现有 Windows 登录账户。在设置中填写独立 SSH 地址和 `~/.ssh/` 下的密钥文件名，并将经过核验的管理地址主机公钥记录放在 `~/Library/Application Support/WinBridge/known_hosts`。管理连接可走另一块网卡，视频和 WOL 仍使用主机 IPv4。程序优先读取界面保存的设置，兼容旧版 `~/Library/Application Support/WinBridge/profile.json`。只有已配置该文件时才使用 `scripts/check-live.sh` 检查其路由、服务和 SSH 状态。

**新建专用电源账户**可按 [指南](Guide.html#keys) 使用 `windows/Setup.ps1`。先预览操作。执行带 `-Apply` 的命令会创建标准账户 `winbridge`、设置公钥和强制命令、重启 sshd、调整防火墙，并可选创建共享。请在本机核实 Sunshine 签名及防火墙规则，限制来源地址和接口，保留管理端口 47990 仅供本机使用。

**仅断开串流**可以关闭控制窗口或 Moonlight 窗口，也可以选择菜单中的「断开连接」。⌘Q 会按已保存的主动退出策略处理受管会话。主窗口、应用菜单、菜单栏和 Dock 右键菜单都提供需确认的关机与重启操作。重启只能主动选择。确认后先等待受管串流退出。安全关机使用 Windows 原生 `shutdown.exe /s /t 0`，不检查负载、进程名单或 HOLD，不强制结束应用。请先保存游戏和文件，未保存的工作可能阻止关机。主动退出时缺少回执不会弹出失败窗口或重发命令。睡眠、休眠和重启保留负载保护。独立 SSH 采用应用内置的 `Power.ps1`，专用强制命令账户需同步更新服务端脚本。

**恢复网络**时，Mac 运行 `scripts/direct.sh rollback`，Windows 在脚本目录运行 `.\Direct.ps1 Rollback -Adapter 'Ethernet'`，网卡名换成自己的。网络回滚保留 Sunshine 和防火墙规则。如需回退部署，先核对 `C:\ProgramData\WinBridge` 内的 SSH 配置备份及停用规则清单，逐项恢复。保留其他服务所需的访问权限。

## Steam 大屏幕与桌面快捷键

wingames 全屏使用无边框窗口，默认将系统组合键留给 Mac。Control + ↑ 打开调度中心，Control + ← 或 → 切换空间。Control + Option + Shift + K 可临时切换系统按键捕获。

若已部署可选的 Steam 登录任务，正常登录 Windows 后会在交互式桌面请求 `steam://open/bigpicture`。任务不启用自动登录。分阶段启动依赖既有的任务、启动项与备份，部署前需核对实际环境。登录后检查 Steam 是否在前台、Sunshine 是否正确捕获桌面、系统提示能否正常访问。

已使用 `WinBridge-SteamConsole` 的环境可查看下列日志。若另外部署过 `StartupOrder.ps1`，应先从原备份目录运行该脚本的 `Verify` 和 `Rollback`，再根据需要撤销 Steam 登录任务。保留该目录的原始文件和校验清单。

```powershell
$console = Join-Path $env:LOCALAPPDATA 'WinBridge\SteamConsole'
Get-Content "$console\last-Login.log"
# 仅在要撤销登录任务时执行
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$console\SteamConsole.ps1" Rollback
```

## 项目结构

- `Sources/Core.swift` 处理参数、路由、WOL、服务探测和 SSH。`Controller.swift` 管理窗口、菜单、串流进程和主动退出策略。
- `Sources/Home.swift` 提供图形配置，使用 UserDefaults 保存设置。认证交给系统 OpenSSH、钥匙串、Finder 和 Moonlight。
- `windows/` 包含主机侧的 PowerShell 工具和可选 FrameHUD。请按功能部署。
- `Tests/` 包含本地测试。视频协商日志只能确认协商结果，双机验收还需确认实际画面、输入、稳态性能和异常退出后的恢复。
