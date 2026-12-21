#Requires -RunAsAdministrator
param([ValidateSet('Check','Apply','Rollback')][string]$Mode='Check',[string]$Adapter)
$ErrorActionPreference='Stop'
Get-NetAdapter -Physical | Format-Table Name,Status,MacAddress,LinkSpeed
if (!$Adapter) {
    if ($Mode -ne 'Check') { throw 'Specify -Adapter' }
    Get-NetIPConfiguration
    return
}
$nic=Get-NetAdapter -Physical | Where-Object Name -eq $Adapter
if (!$nic -or @($nic).Count -ne 1) { throw 'Select one physical Ethernet adapter.' }
$i=$nic.ifIndex
$path="$env:ProgramData\WinBridge-Direct-$($nic.InterfaceGuid).json"
$ip='192.168.250.2'
if ($Mode -eq 'Apply') {
    if (Test-Path $path) { throw 'Existing state. Check or rollback first.' }
    if ($nic.Status -ne 'Up' -or $nic.MediaType -ne '802.3') { throw 'Connect Ethernet first.' }
    $old=Get-NetIPInterface -InterfaceIndex $i -AddressFamily IPv4
    if ($old.Dhcp -ne 'Enabled' -or (Get-NetIPAddress -InterfaceIndex $i -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object IPAddress -notlike '169.254.*')) { throw 'Only unused DHCP adapters supported.' }
    if ((Get-DnsClientServerAddress -InterfaceIndex $i -AddressFamily IPv4).ServerAddresses) { throw 'Existing DNS. Stop.' }
    $route=Find-NetRoute -RemoteIPAddress '192.168.250.1' | Where-Object DestinationPrefix
    if (($route -and $route.DestinationPrefix -ne '0.0.0.0/0') -or (Get-NetRoute -AddressFamily IPv4 | Where-Object DestinationPrefix -like '192.168.250.*')) { throw 'Overlapping route.' }
    @{Adapter=$nic.InterfaceGuid;Dhcp='Enabled'} | ConvertTo-Json | Set-Content $path
    New-NetIPAddress -InterfaceIndex $i -IPAddress $ip -PrefixLength 24
    Start-Sleep 3
    $route=Find-NetRoute -RemoteIPAddress '192.168.250.1' | Where-Object DestinationPrefix
    if ($route.InterfaceIndex -ne $i -or $route.NextHop -ne '0.0.0.0') { throw 'Route mismatch. Run Rollback.' }
}
if ($Mode -eq 'Rollback') {
    if (!(Test-Path $path)) { throw 'No saved state.' }
    Get-NetIPAddress -InterfaceIndex $i -IPAddress $ip -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false
    Set-NetIPInterface -InterfaceIndex $i -AddressFamily IPv4 -Dhcp Enabled
    Remove-Item -LiteralPath $path
}
Get-NetIPConfiguration -InterfaceIndex $i
Find-NetRoute -RemoteIPAddress '192.168.250.1'
