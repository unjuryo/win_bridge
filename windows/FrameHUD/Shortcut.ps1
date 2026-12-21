# Execute on Windows from the installed FrameHUD directory. No change to UAC.
$ErrorActionPreference='Stop'
$homeDir=Join-Path $env:LOCALAPPDATA 'WinBridge\FrameHUD'
$python=Join-Path $env:LOCALAPPDATA 'Python\pythoncore-3.14-64\pythonw.exe'
$app=Join-Path $homeDir 'FrameHUD.pyw'
if(!(Test-Path $app) -or !(Test-Path $python)){throw 'Install FrameHUD and Python 3.14 first'}
# Use Unicode code points for compatibility with legacy Windows PowerShell file encodings.
$title=-join [char[]](0x4e32,0x6d41,0x5e27,0x7387,0x76d1,0x63a7)
$dest=Join-Path ([Environment]::GetFolderPath('Desktop')) ("FrameHUD - "+$title+".lnk")
if(Test-Path $dest){Copy-Item -LiteralPath $dest -Destination (Join-Path $homeDir ('shortcut-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.lnk.bak')) -ErrorAction Stop}
$shell=New-Object -ComObject WScript.Shell
$lnk=$shell.CreateShortcut($dest)
$lnk.TargetPath=$python
$lnk.Arguments='-I "'+$app+'" --settings'
$lnk.WorkingDirectory=$homeDir
$lnk.Description='FrameHUD | Game AVG + 1% Low'
$lnk.IconLocation="$env:windir\System32\perfmon.exe,0"
$lnk.Save()
# Set the shortcut's RunAsUser flag. Shell will show the regular UAC prompt.
$raw=[IO.File]::ReadAllBytes($dest)
$raw[21]=$raw[21] -bor 0x20
[IO.File]::WriteAllBytes($dest,$raw)
$check=$shell.CreateShortcut($dest)
if($check.TargetPath -ne $python -or $check.Arguments -ne $lnk.Arguments -or !([IO.File]::ReadAllBytes($dest)[21] -band 0x20)){
 throw 'Shortcut validation failed'
}
'Desktop shortcut verified'
