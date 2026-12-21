#Requires -RunAsAdministrator
param([Parameter(Mandatory)][string]$PublicKeyFile,
      [ipaddress]$MacIP='192.168.250.1',[ipaddress]$HostIP='192.168.250.2',
      [switch]$Apply,[switch]$Share)
$ErrorActionPreference='Stop'
$key=(Get-Content -Raw -LiteralPath $PublicKeyFile).Trim()
if ($key -notmatch '^ssh-ed25519 [A-Za-z0-9+/]{68}( [^\r\n]*)?$') { throw 'Expected one Mac Ed25519 public key.' }
foreach ($ip in $MacIP,$HostIP) {
    if ("$ip" -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)') { throw 'Private IPv4 required.' }
}
$addr=Get-NetIPAddress -IPAddress "$HostIP" -AddressState Preferred
$root="$env:ProgramData\WinBridge"
$ssh="$env:ProgramData\ssh"
$conf="$ssh\sshd_config"
$user='winbridge'
$cap=Get-WindowsCapability -Online -Name 'OpenSSH.Server*'
Write-Host "Interface $($addr.InterfaceAlias), host $HostIP, Mac $MacIP, OpenSSH $($cap.State)"
Write-Host 'Apply adds a local standard account, restricts OpenSSH and Sunshine inbound rules, restarts sshd, and optionally creates an SMB share.'
if (!$Apply) { return }
if ((Get-LocalUser -Name $user -ErrorAction SilentlyContinue) -or (Test-Path $root)) { throw 'Existing account or installation. Do not overwrite.' }
if ($Share -and ((Get-SmbShare -Name WinBridge -ErrorAction SilentlyContinue) -or (Test-Path C:\WinBridgeShare))) { throw 'Share name or directory already exists.' }
if ($env:ProgramData -ne 'C:\ProgramData') { throw 'Custom ProgramData not supported.' }
if ((Get-ExecutionPolicy) -in "Restricted","AllSigned") { throw 'Local policy blocks unsigned scripts. Review policy or sign the helper first.' }
if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
$exe="$env:SystemRoot\System32\OpenSSH\sshd.exe"
if (!(Test-Path $conf)) {
    New-Item -ItemType Directory -Path $ssh -Force | Out-Null
    Copy-Item "$env:SystemRoot\System32\OpenSSH\sshd_config_default" $conf
}
New-Item -ItemType Directory -Path $root | Out-Null
& icacls $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX'
if ($LASTEXITCODE) { throw 'ACL failed' }
Copy-Item $conf "$root\sshd_config.before"
Copy-Item "$PSScriptRoot\Power.ps1" $root
'python','pythonw','blender','ffmpeg','ComfyUI' | Set-Content "$root\protect.txt" -Encoding ascii
$key.Split(' ')[0..1] -join ' ' | Set-Content "$root\authorized_keys" -Encoding ascii
$pass=Read-Host 'New local winbridge account password (unique, strong; also used for SMB)' -AsSecureString
$account=New-LocalUser -Name $user -Password $pass
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $account
$section=@"

Match User winbridge
    AuthenticationMethods publickey
    PasswordAuthentication no
    AuthorizedKeysFile C:/ProgramData/WinBridge/authorized_keys
    DisableForwarding yes
    PermitTTY no
    ForceCommand C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File C:/ProgramData/WinBridge/Power.ps1
"@
[IO.File]::AppendAllText($conf,"`r`n"+$section+"`r`n")
& "$env:SystemRoot\System32\OpenSSH\ssh-keygen.exe" -A
& $exe -t
if ($LASTEXITCODE) { Copy-Item "$root\sshd_config.before" $conf -Force; throw 'Invalid sshd config; original restored' }
$existing=Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow | Where-Object { $_.DisplayName -eq 'Sunshine' -or $_.Name -eq 'OpenSSH-Server-In-TCP' }
$existing.Name | Set-Content "$root\previous-rules.txt"
if ($existing) { $existing | Disable-NetFirewallRule | Out-Null }
$common=@{Direction='Inbound';Action='Allow';RemoteAddress="$MacIP";LocalAddress="$HostIP";InterfaceAlias=$addr.InterfaceAlias;Profile='Any';Group='WinBridge'}
New-NetFirewallRule @common -DisplayName 'WinBridge SSH' -Protocol TCP -LocalPort 22 -Program $exe
New-NetFirewallRule @common -DisplayName 'WinBridge Sunshine TCP' -Protocol TCP -LocalPort 47984,47989,48010
New-NetFirewallRule @common -DisplayName 'WinBridge Sunshine UDP' -Protocol UDP -LocalPort 47998,47999,48000,48002,48010
if ($Share) {
    New-Item -ItemType Directory C:\WinBridgeShare | Out-Null
    $name="$env:COMPUTERNAME\winbridge"
    & icacls C:\WinBridgeShare /grant "${name}:(OI)(CI)M"
    if ($LASTEXITCODE) { throw 'Share ACL failed' }
    New-SmbShare -Name WinBridge -Path C:\WinBridgeShare -ChangeAccess $name -EncryptData $true
    New-NetFirewallRule @common -DisplayName 'WinBridge SMB' -Protocol TCP -LocalPort 445
}
Set-Service sshd -StartupType Automatic
Restart-Service sshd
Get-Content "$ssh\ssh_host_ed25519_key.pub"
& "$env:SystemRoot\System32\OpenSSH\ssh-keygen.exe" -lf "$ssh\ssh_host_ed25519_key.pub"
