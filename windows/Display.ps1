#Requires -RunAsAdministrator
param([ValidateSet('Check','Install','Remove')][string]$Mode='Check',
      [string]$Package="$env:USERPROFILE\WinBridge-VDD-26.12.3.zip")
$ErrorActionPreference='Stop'
$root='C:\VirtualDisplayDriver'
$marker="$root\WinBridge.device"
function Find-BridgeDisplay {
    Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Display'" | Where-Object { $_.HardwareID -contains 'Root\MttVDD' }
}
if ($Mode -eq 'Check') {
    Get-PnpDevice -Class Monitor,Display -PresentOnly | Format-Table Status,FriendlyName,InstanceId
    return
}
if ($Mode -eq 'Remove') {
    $id=(Get-Content -LiteralPath $marker -Raw).Trim()
    if (!$id -or !(Find-BridgeDisplay | Where-Object DeviceID -eq $id)) { throw 'No matching WinBridge device' }
    $inf=(Get-CimInstance Win32_PnPSignedDriver | Where-Object DeviceID -eq $id).InfName
    pnputil.exe /remove-device $id
    if ($LASTEXITCODE) { throw 'Check device status before continuing' }
    if ($inf -match '^oem[0-9]+\.inf$') { pnputil.exe /delete-driver $inf }
    Remove-Item -LiteralPath $marker
    return
}
if ((Test-Path $root) -or (Find-BridgeDisplay)) { throw 'Existing driver or configuration, will not overwrite' }
if ((Get-FileHash -LiteralPath $Package).Hash -ne '9238068c6288e05445381e7bfb111d71e1a554d44f5f9293d5156d181c83c066') { throw 'Unexpected driver archive' }
$stage=Join-Path $env:ProgramFiles ('WinBridge-VDD-'+[guid]::NewGuid())
Expand-Archive -LiteralPath $Package -DestinationPath $stage
$sig=Get-AuthenticodeSignature "$stage\MttVDD.cat"
if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notlike '*CN=SignPath Foundation*') { throw 'Invalid catalog signature' }
$gpu=Get-CimInstance Win32_VideoController | Where-Object Name -like 'NVIDIA GeForce RTX*' | Select-Object -First 1
if (!$gpu) { throw 'Expected NVIDIA GPU' }
[xml]$config=Get-Content "$stage\vdd_settings.xml" -Raw
$config.vdd_settings.gpu.friendlyname=$gpu.Name
$config.vdd_settings.monitors.count='1'
$config.vdd_settings.auto_resolutions.preferred_mode.fallback_width='3840'
$config.vdd_settings.auto_resolutions.preferred_mode.fallback_height='2160'
$config.vdd_settings.auto_resolutions.preferred_mode.fallback_refresh='120'
foreach ($modeNode in $config.vdd_settings.resolutions.resolution) {
    if ($modeNode.width -eq '3840') { $modeNode.refresh_rate='120' }
}
# Register only the hardware ID declared in the validated display package.
Add-Type @'
using System;
using System.Text;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class BridgeDisplay {
    [StructLayout(LayoutKind.Sequential)] struct Info {public int size; public Guid cls; public uint dev; public IntPtr reserved;}
    [DllImport("setupapi.dll",SetLastError=true)] static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid g,IntPtr hwnd);
    [DllImport("setupapi.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool SetupDiCreateDeviceInfoW(IntPtr h,string name,ref Guid g,string desc,IntPtr parent,uint flags,ref Info d);
    [DllImport("setupapi.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool SetupDiSetDeviceRegistryPropertyW(IntPtr h,ref Info d,uint prop,byte[] data,int size);
    [DllImport("setupapi.dll",SetLastError=true)] static extern bool SetupDiCallClassInstaller(uint f,IntPtr h,ref Info d);
    [DllImport("setupapi.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern bool SetupDiGetDeviceInstanceIdW(IntPtr h,ref Info d,StringBuilder id,int len,out int need);
    [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr h);
    public static string Register() {
        Guid g=new Guid("4d36e968-e325-11ce-bfc1-08002be10318");
        IntPtr h=SetupDiCreateDeviceInfoList(ref g,IntPtr.Zero);
        if(h==new IntPtr(-1)) throw new Win32Exception();
        try {
            Info d=new Info{size=Marshal.SizeOf(typeof(Info))};
            byte[] ids=Encoding.Unicode.GetBytes("Root\\MttVDD\0\0");
            StringBuilder id=new StringBuilder(512); int need;
            if(!SetupDiCreateDeviceInfoW(h,"Display",ref g,null,IntPtr.Zero,1,ref d) ||
               !SetupDiSetDeviceRegistryPropertyW(h,ref d,1,ids,ids.Length) ||
               !SetupDiCallClassInstaller(0x19,h,ref d) ||
               !SetupDiGetDeviceInstanceIdW(h,ref d,id,id.Capacity,out need)) throw new Win32Exception();
            return id.ToString();
        } finally { SetupDiDestroyDeviceInfoList(h); }
    }
}
'@
pnputil.exe /add-driver "$stage\MttVDD.inf"
if ($LASTEXITCODE) { throw 'Windows did not accept driver package' }
New-Item -ItemType Directory -Path $root | Out-Null
$config.Save("$root\vdd_settings.xml")
$id=[BridgeDisplay]::Register()
$id | Set-Content -LiteralPath $marker
pnputil.exe /add-driver "$stage\MttVDD.inf" /install
Start-Sleep 5
Get-PnpDevice -InstanceId $id | Format-List Status,FriendlyName,InstanceId,Problem
Get-PnpDevice -Class Monitor -PresentOnly | Format-Table Status,FriendlyName
