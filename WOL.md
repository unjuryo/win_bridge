# 网络唤醒与回滚

wingames 通过选定的局域网接口向子网广播地址发送 UDP 9 魔术包。只打开控制台不会唤醒主机。点击「连接桌面」后应用先检测 Sunshine，再按需发送唤醒包。菜单中的「仅唤醒」可用于独立测试。

## 先核对配置

1. 确认 Windows 主机通电且网线已连接。在 Windows PowerShell 检查实际使用的有线网卡和 MAC 地址，核对 wingames 中的地址。若启用了直连，检查 Mac 的目标路由是否走 `en0`，默认路由应仍指向原上网接口。
2. 查阅主板说明，核对 Wake on LAN、PCI-E 唤醒、ErP 和 Deep Sleep 设置。记录固件原值后再逐项调整。[华硕 WOL 指南](https://www.asus.com/support/faq/1045950/) 给出部分主板的 Advanced → APM Configuration → Power On By PCI-E 路径。其他型号请以主板说明为准。
3. 在 Windows 网卡属性核对 Wake on Magic Packet、电源管理和允许唤醒的设备。仅对目标有线网卡做必要调整。固件和驱动必须支持对应的唤醒状态。

```powershell
Get-NetAdapter -Physical
Get-NetAdapterPowerManagement
powercfg /a
powercfg /devicequery wake_armed
powercfg /requests
```

## 分别测试睡眠和关机

先保存工作，确保有人能在需要时操作 Windows 电源键。记录上次系统启动时间，先测试睡眠唤醒，再按需单独测试休眠或正常关机唤醒。不要把切断交流供电与正常关机视为同一条件。

- 主机进入待机后，观察网卡链路。链路降速可能是待机行为。Mac 发包计数增加只能说明发送端尝试发包，无法证明关机中的网卡已收到。
- 在 Mac 点击「仅唤醒」或「连接桌面」。记录发包时间、链路恢复、Sunshine 可达和画面出现时间。若没有响应，先停止等待，再按电源键，避免将手动启动误计为 WOL。
- 回到 Windows 后检查 `powercfg /lastwake`、系统事件和启动时间。事件 1074 表示有进程发起关机或重启，单独一条事件不能证明随后成功唤醒。确认桌面、显示刷新率、输入设备与串流均已恢复。

```powershell
(Get-CimInstance Win32_OperatingSystem).LastBootUpTime
powercfg /lastwake
Get-WinEvent -FilterHashtable @{LogName='System';Id=12,27,41,1074,6006,6008} -MaxEvents 20 |
    Select-Object TimeCreated,ProviderName,Id
```

## 快速启动与恢复

[微软电源状态说明](https://learn.microsoft.com/windows/win32/power/system-power-states) 介绍了快速启动、休眠和关机状态。部分平台只能从睡眠唤醒。若关机后无法唤醒，可在 Windows「电源选项 → 选择电源按钮的功能」记下快速启动原状态，临时取消「启用快速启动」，保存后正常关机再测。请遵循本机电源策略。

```powershell
Get-ItemPropertyValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' HiberbootEnabled
powercfg /a
```

测试后在同一界面恢复原设置。若原部署已有 `%LOCALAPPDATA%\WinBridge\WOL` 备份，先核对目录内 `before.json` 对应的是此次修改及原值，再由原账户审核并执行配套的 `rollback.ps1`。固件调整需单独恢复。以上步骤不需要关闭防火墙或修改代理。
