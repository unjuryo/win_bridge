# Run in the interactive win session after disconnecting Moonlight.
param([Parameter(Mandatory)][ValidateSet('Dual','Single','Sunshine')]$Part)
$ErrorActionPreference='Stop'
$d=Join-Path $HOME 'WinBridge-Kvm1'
if($Part -eq 'Sunshine'){
 $c='C:\Program Files\Sunshine\config\sunshine.conf'
 if(!(Test-Path "$d\sunshine.conf")){throw 'No Sunshine backup'}
 if(!(Test-Path "$d\after-kvm.conf")){Copy-Item $c "$d\after-kvm.conf"}
 Copy-Item "$d\sunshine.conf" $c -Force
 Restart-Service SunshineService
}else{
 $mode=if($Part -eq 'Dual'){'Restore'}else{'UndoSingle'}
 & "$d\layout.ps1" -Mode $mode -Wait 5
}
