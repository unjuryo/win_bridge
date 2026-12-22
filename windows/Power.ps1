$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$action = $env:SSH_ORIGINAL_COMMAND
if ($action -cnotin @('status','sleep','hibernate','shutdown','restart')) { throw 'Unknown command' }
function Get-Blocker {
    if (Test-Path "$root\HOLD") { return 'HOLD' }
    $names = @('python','pythonw','blender','ffmpeg','ComfyUI')
    if (Test-Path "$root\protect.txt") { $names += Get-Content "$root\protect.txt" | Where-Object { $_.Trim() } }
    if ($action -eq 'restart') { $names += @('SB-Win64-Shipping','OllamaSetup','OllamaSetup.tmp') }
    $jobs = Get-Process | Where-Object { $_.ProcessName -in $names }
    if ($jobs) { return ($jobs.ProcessName -join ',') }
    $smi = "$env:SystemRoot\System32\nvidia-smi.exe"
    if (!(Test-Path $smi)) { throw 'nvidia-smi unavailable' }
    # WDDM reports desktop C+G contexts even when no compute job is running.
    if (Get-Process ollama -ErrorAction SilentlyContinue) {
        $models = & ollama ps
        if ($LASTEXITCODE -ne 0 -or !$models) { throw 'Ollama status unavailable' }
        if (@($models).Count -gt 1) { return 'Ollama model loaded' }
    }
    $contexts = & $smi
    if ($LASTEXITCODE -ne 0 -or !$contexts) { throw 'GPU process query failed' }
    if ($contexts -match '\s[0-9]+\s+C\s+') { return 'CUDA process' }
    foreach ($n in 1..2) {
        $cpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        if ($null -eq $cpu) { throw 'CPU query failed' }
        if ($cpu -ge 25) { return "CPU $cpu%" }
        $gpu = & $smi --query-gpu=utilization.gpu --format=csv,noheader,nounits
        if ($LASTEXITCODE -ne 0 -or $null -eq $gpu) { throw 'GPU query failed' }
        foreach ($value in $gpu) {
            if ($value -notmatch '^\d+$') { throw 'Unknown GPU utilization' }
            if ([int]$value -ge 20) {
                $engines = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine
                $active = @($engines | Where-Object { $_.UtilizationPercentage -gt 0 })
                if (!$active) { return "GPU $value%" }
                foreach ($e in $active) {
                    if ($e.Name -notmatch '^pid_(\d+)_' -or $e.Name -notlike '*engtype_3D') { return "GPU $value%" }
                    $owner = Get-Process -Id ([int]$Matches[1])
                    # Big Picture keeps rendering while idle. This exception is for confirmed restart only.
                    if ($action -eq 'restart' -and $owner.ProcessName -eq 'steamwebhelper') {
                        $steamRoot = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath
                        $expected = [IO.Path]::GetFullPath((Join-Path $steamRoot 'bin\cef\cef.win64\steamwebhelper.exe'))
                        if ($owner.Path -eq $expected) {
                            $sig = Get-AuthenticodeSignature -FilePath $expected
                            if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match '^CN=Valve Corp\.,') { continue }
                        }
                    }
                    if ($owner.ProcessName -notin 'wallpaper64','wallpaper32','dwm') { return "GPU $value%" }
                }
            }
        }
        if ($n -eq 1) { Start-Sleep -Seconds 1 }
    }
    if (Test-Path "$root\HOLD") { return 'HOLD' }
}
# Shutdown is explicitly confirmed in wingames. Let Windows close applications
# normally. Keep workload checks for the other transitions and status only.
if ($action -ne 'shutdown') {
    if ($action -ne 'status') { Start-Sleep -Seconds 2 }
    $reason = Get-Blocker
    if ($reason) { Write-Output "BUSY $reason"; exit 0 }
    if ($action -eq 'status') { Write-Output "READY $env:COMPUTERNAME"; exit 0 }
}
if ($action -in 'shutdown','restart') {
    $flag = if ($action -eq 'restart') { '/r' } else { '/s' }
    # A positive timeout implies /f. Keep /t 0 and never force-close apps.
    & "$env:SystemRoot\System32\shutdown.exe" $flag /t 0
    if ($LASTEXITCODE -ne 0) { throw 'Shutdown refused' }
    [Console]::WriteLine('ACCEPTED')
    [Console]::Out.Flush()
    exit 0
}
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class BridgePower {
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr p,uint a,out IntPtr t);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool LookupPrivilegeValue(string s,string n,out long id);
    [StructLayout(LayoutKind.Sequential,Pack=4)] struct Priv { public int count; public long id; public int attr; }
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool AdjustTokenPrivileges(IntPtr t,bool all,ref Priv p,int len,IntPtr prev,IntPtr needed);
    [DllImport("powrprof.dll",SetLastError=true)] public static extern byte SetSuspendState(byte h,byte force,byte disableWake);
    public static void Enable() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(),40,out token)) throw new Exception("Token unavailable");
        try {
            Priv p = new Priv { count=1, attr=2 };
            if (!LookupPrivilegeValue(null,"SeShutdownPrivilege",out p.id) ||
                !AdjustTokenPrivileges(token,false,ref p,0,IntPtr.Zero,IntPtr.Zero) ||
                Marshal.GetLastWin32Error()!=0) throw new Exception("Missing SeShutdownPrivilege");
        } finally { CloseHandle(token); }
    }
}
'@
[BridgePower]::Enable()
if (Test-Path "$root\HOLD") { Write-Output 'BUSY HOLD'; exit 0 }
[Console]::WriteLine('ACCEPTED')
[Console]::Out.Flush()
Start-Sleep -Milliseconds 500
if (![BridgePower]::SetSuspendState([byte]($action -eq 'hibernate'),0,0)) { throw 'Suspend refused' }
