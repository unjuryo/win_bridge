Import-Module Microsoft.PowerShell.Management,Microsoft.PowerShell.Utility
$ErrorActionPreference='Stop'
Get-ChildItem windows/*.ps1 | ForEach-Object {
    $errors=$null
    $null=[Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$null,[ref]$errors)
    if ($errors) { throw "$errors" }
    Write-Host "Parsed $($_.Name)"
}
$src=Get-Content -Raw windows/Power.ps1
Add-Type ([regex]::Match($src,"(?s)Add-Type @'(.+?)'@").Groups[1].Value)
$dir=New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid()))
# Never include any real power actions in the test helper.
$fixture=$src.Substring(0,$src.IndexOf("if (`$action -in 'shutdown'") )
$fixture=$fixture.Replace('Start-Sleep -Seconds 2','Start-Sleep -Milliseconds 1')
$fixture += "throw 'Unexpected power request'"
Set-Content "$dir/Power.ps1" $fixture
New-Item -ItemType File "$dir/HOLD" | Out-Null
foreach ($action in 'status','sleep','hibernate','restart','shutdown') {
    $env:SSH_ORIGINAL_COMMAND=$action
    if ((& "$dir/Power.ps1") -ne 'BUSY HOLD') { throw $action }
}
$env:SSH_ORIGINAL_COMMAND='unexpected'
try { & "$dir/Power.ps1"; throw 'Not rejected' } catch { if ($_.Exception.Message -ne 'Unknown command') { throw } }
Write-Host 'Power guard tests passed'

Remove-Item "$dir/HOLD"
$env:SSH_ORIGINAL_COMMAND='status'
(Get-Process -Id $PID).ProcessName | Set-Content "$dir/protect.txt"
if ((& "$dir/Power.ps1") -notlike 'BUSY *') { throw 'Missed protected process' }
Write-Host 'Protected process test passed'
