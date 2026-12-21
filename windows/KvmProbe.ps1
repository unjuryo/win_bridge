param([int]$Seconds=180)
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
try {
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class KvmRead {
 [StructLayout(LayoutKind.Sequential)] public struct R {public int l,t,r,b; public override string ToString(){return l+","+t+","+r+","+b;}}
 [StructLayout(LayoutKind.Sequential)] public struct P {public int x,y;}
 [StructLayout(LayoutKind.Sequential)] public struct C {public int size,flags;public IntPtr cur;public P pos;}
 [DllImport("user32.dll")] public static extern bool GetCursorInfo(ref C c);
 [DllImport("user32.dll")] public static extern bool GetCursorPos(out P p);
 [DllImport("user32.dll")] public static extern bool GetClipCursor(out R r);
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(IntPtr w,out int id);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w,out R r);
 [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr w);
 [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);
 [DllImport("user32.dll")] public static extern int GetSystemMetrics(int k);
 [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
 public static string Read(IntPtr game){
 SetThreadDpiAwarenessContext(new IntPtr(-4));
 int id;var w=GetForegroundWindow(); GetWindowThreadProcessId(w,out id);
 C c=new C();c.size=Marshal.SizeOf(c); P p;R r,g;
 string a="fg="+id+" gameFG="+(game==w)+" game="+(GetWindowRect(game,out g)?g.ToString():"?")+" min="+IsIconic(game);
 a+=" cursor="+(GetCursorInfo(ref c)?c.flags.ToString():"?")+" xy="+(GetCursorPos(out p)?p.x+","+p.y:"?")+" clip="+(GetClipCursor(out r)?r.ToString():"?");
 a+=" mouse="+GetSystemMetrics(19)+" screens="+GetSystemMetrics(80)+" down=";
 foreach(int k in new int[]{1,2,4,5,6,16,17,18,91,92})if(GetAsyncKeyState(k)<0)a+=k+",";
 return a;
 }
}
'@
$until=(Get-Date).AddSeconds($Seconds)
$i=0
do {
 $game=Get-Process SB-Win64-Shipping -ErrorAction SilentlyContinue|select -First 1
 $w=[IntPtr]::Zero
 if($game){$w=$game.MainWindowHandle}
 $state=[KvmRead]::Read($w)
 if($i%5 -eq 0){
 $screens=(Get-CimInstance -Namespace root/wmi -Class WmiMonitorID -ErrorAction SilentlyContinue|? Active|% InstanceName) -join ','
 $hid=(Get-PnpDevice -Class Mouse,Keyboard -PresentOnly -ErrorAction SilentlyContinue|% InstanceId) -join ','
 $geo="PID=$($game.Id)"
 }
 $line="$state $geo $screens $hid"
 if($line -ne $last -or $i%10 -eq 0){Add-Content -Encoding utf8 .\trace.txt "$(Get-Date -Format HH:mm:ss.fff) $line";$last=$line}
 $i++
 Start-Sleep -Milliseconds 350
}while((Get-Date) -lt $until -and !(Test-Path .\stop))
}catch{$_|Out-File .\err.txt}
