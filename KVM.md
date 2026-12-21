# KVM 切换与虚拟显示器

适用于在实体显示器与 Windows 虚拟屏之间切换的双机环境。首次配置请保留可用的 Windows 本地显示和输入路径，先在桌面或安全的游戏菜单中测试。

## 选择显示布局

1. 让 Windows 同时识别实体屏和虚拟屏，记下原有主屏、分辨率、刷新率、缩放和 Sunshine 输出设置。先确认两块屏幕都能正常显示，且能回到原布局。
2. 若切到 Windows 后鼠标跑到另一块屏幕，检查系统是否使用了「扩展这些显示器」。希望两端看同一桌面时，可选择「复制这些显示器」并采用双方都支持的显示模式。复制模式可能降低可用刷新率。
3. 切回 Mac 后确认 Windows 仍有活动输出。部分 KVM 会在切换时移除实体屏的 EDID。若只剩虚拟屏，确认它处于活动状态，且 Sunshine 日志中的捕获分辨率、刷新率和输出名称符合预期。不要禁用唯一可用的显示器。
4. 切换前后分别记录显示设置。若由 Windows 管理显示模式，先核对 Sunshine 的自动改屏设置，避免多个工具同时改变布局。保留原始配置以便恢复。

**切换后重新检测刷新率。** 在 wingames 1.3.0 中，「无上限（480 FPS）」请求 480 FPS，两端各取最高档。「自动匹配刷新率」选择最高共同档。两项均需独立 SSH 和 FrameHUD 的 `modes.py`，连接前点「检测最高档」可预览。Windows 只在唯一活动屏为 MTT 虚拟屏时允许临时切换，断开后恢复。若需保留复制显示的刷新率，请选固定档。用 Moonlight 统计核对实际接收和渲染帧率。

## 从 Mac 切到 Windows 再切回

1. 在 wingames 连接桌面。游戏需要相对鼠标时按 Control + Option + Shift + M，返回桌面可切回绝对坐标。
2. 在 Moonlight 前台按一次 Control + Option + Shift + Z 释放捕获，松开所有键后切 KVM。该快捷键用于切换状态，连按会恢复捕获。等 USB 重新枚举后移动鼠标。游戏可能隐藏系统指针，可用 Alt + Tab 切到桌面核对。
3. 切回 Mac 并让 Moonlight 处于前台。若尚未捕获，再按一次相同快捷键。Control + Option + Shift + Q 可断开串流。wingames 的 ⌘Q 会执行主动退出策略，切换设备时应避免使用。
4. 检查两端的显示、键鼠、手柄、音频和画面更新。确认没有多余的会话或重复输入。动态切换时编码器可能重建，恢复后检查 Sunshine 与 Moonlight 日志是否持续报错。

**调整浮层无需切换 KVM。** 在 Mac 打开「性能监控…」（⌘F），选择指标并调整统计窗口、字号或颜色，点「应用到 Windows」。需要已保存的独立 SSH 账户和已部署的 FrameHUD。部署步骤见 FrameHUD 目录下的 README.md。关闭面板不会停止浮层或断开串流。

## 常见问题

- **切换后游戏窗口消失。** 在 Windows 交互桌面先确认进程是否仍在，检查任务栏缩略图和窗口位置。将焦点切回游戏，必要时使用 Windows + Shift + 左右箭头把窗口移到活动屏。若窗口大小异常，先恢复原显示布局。不要为恢复窗口强制结束游戏。
- **有声音但画面全黑。** 用 wingames 的「诊断」查看 Moonlight 是否记录设备丢失。若日志出现 `VK_ERROR_DEVICE_LOST`，核对 Mac 同时段的 GPU 事件，下一次可选「原生 Metal」测试。若 Windows 端没有活动输出，先接回实体屏并检查 Sunshine 的捕获目标。更多检查见 [双机指南](Guide.html#stream)。
- **热插拔手柄后 Moonlight 无响应。** wingames 默认仅在子进程中将 `SDL_JOYSTICK_HIDAPI`、`SDL_JOYSTICK_IOKIT`、`SDL_JOYSTICK_MFI` 设为 0。打开「转发手柄」可在下一次连接恢复默认行为。直接启动独立 Moonlight 不会应用这些设置。
- **游戏轮盘无法使用鼠标。** 在 Windows 核对是否仍有可用的鼠标设备和 Raw Input 枚举。先保留物理鼠标测试。虚拟鼠标驱动即使能提供设备枚举，也不能证明游戏能正常读取相对位移。若曾安装额外驱动，请核实本机的安装记录、设备绑定及驱动签名，按对应安装器的恢复说明处理，避免使用其他设备的实例 ID 或驱动包编号。

## 回退与复核

先断开串流，在 Windows 交互式桌面恢复原始显示布局。双屏时可恢复扩展或复制模式，只剩虚拟屏时核对原分辨率和刷新率。若改过 Sunshine 的显示策略，使用该主机的备份恢复，先保存当前配置，服务重启会中断串流。驱动更新后显示路径标识可能变化，恢复失败时用 Windows 显示设置手动处理。

旧部署如已保留 `WinBridge-Kvm1` 目录、原脚本和对应备份，可在原 Windows 账户检查 `KvmRollback.ps1`。仅当旧脚本、设备和备份都匹配时，才可分别用 `Dual`、`Single` 或 `Sunshine` 恢复原双屏、单屏或服务配置。恢复服务需管理员权限。旧部署的 `KvmMouse.ps1` 用于核验原虚拟鼠标，只有核验通过且无需该设备时才考虑其 `-Remove` 参数。仓库不提供这些设备专用的备份或绑定信息。

若使用旧版布局检查工具，`Inspect` 可用于只读核对。采样工具只应在本地可写目录运行，日志可能含窗口位置、进程编号、设备标识和按键状态。分享前请脱敏。若要降级 Mac 应用，先确认已断开，再退出 wingames，将当前应用改名，恢复安装脚本保留的时间戳备份。

参考 [Windows SetDisplayConfig](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setdisplayconfig) 和 [Sunshine 显示配置](https://docs.lizardbyte.dev/projects/sunshine/master/md_docs_2configuration.html)。
