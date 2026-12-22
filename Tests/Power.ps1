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
# Stop before the native invocation. Exercise the real dispatch and flags
# without allowing the fixture to run any Windows power operation.
$marker='    & "$env:SystemRoot\System32\shutdown.exe" $flag /t 0'
$cut=$src.IndexOf($marker)
if ($cut -lt 0 -or $src.Substring($cut).Split([char]10)[0].TrimEnd() -cne $marker) { throw 'Unsafe shutdown flags' }
$fixture=$src.Substring(0,$cut)
if ($fixture -match 'shutdown\.exe|Stop-Computer|Restart-Computer|SetSuspendState|Stop-Process|taskkill') { throw 'Unsafe test fixture' }
$fixture=$fixture.Replace('Start-Sleep -Seconds 2','Start-Sleep -Milliseconds 1')
$fixture += '    Write-Output "DRY-RUN $flag /t 0"; exit 0' + "`n}`nthrow 'Unexpected power request'"
$original=$env:SSH_ORIGINAL_COMMAND
try {
    Set-Content "$dir/Power.ps1" $fixture
    New-Item -ItemType File "$dir/HOLD" | Out-Null
    foreach ($action in 'status','sleep','hibernate','restart') {
        $env:SSH_ORIGINAL_COMMAND=$action
        if ((& "$dir/Power.ps1") -ne 'BUSY HOLD') { throw $action }
    }
    $env:SSH_ORIGINAL_COMMAND='shutdown'
    if ((& "$dir/Power.ps1") -ne 'DRY-RUN /s /t 0') { throw 'HOLD blocked confirmed shutdown' }
    $env:SSH_ORIGINAL_COMMAND='unexpected'
    try { & "$dir/Power.ps1"; throw 'Not rejected' } catch { if ($_.Exception.Message -ne 'Unknown command') { throw } }
    Write-Host 'Power guard tests passed'
    Remove-Item "$dir/HOLD"
    $env:SSH_ORIGINAL_COMMAND='status'
    (Get-Process -Id $PID).ProcessName | Set-Content "$dir/protect.txt"
    if ((& "$dir/Power.ps1") -notlike 'BUSY *') { throw 'Missed protected process' }
    $env:SSH_ORIGINAL_COMMAND='shutdown'
    if ((& "$dir/Power.ps1") -ne 'DRY-RUN /s /t 0') { throw 'Busy process blocked confirmed shutdown' }
    Write-Host 'Non-forced shutdown dispatch passed'
} finally {
    $env:SSH_ORIGINAL_COMMAND=$original
    Remove-Item -LiteralPath $dir.FullName -Recurse -Force
}
