# Temporary logon diagnostic. Does not record titles, typed text or screen content.
param([int]$Seconds=125)
$ErrorActionPreference='Stop'
$log=Join-Path $PSScriptRoot 'boot-windows.log'
"$(Get-Date -Format o) Start"|Set-Content $log
try{
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
public class AuditWin {
 delegate bool Callback(IntPtr w,IntPtr l);
 [DllImport("user32.dll")] static extern bool EnumWindows(Callback cb,IntPtr p);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
 [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
 [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr w,out int pid);
 [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w,[Out]int[] r);
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr w,StringBuilder s,int n);
 [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr w,int a,out int v,int n);
 public static void Run(string file,int secs){
 SetThreadDpiAwarenessContext(new IntPtr(-4));
 var stop=DateTime.UtcNow.AddSeconds(secs);
 var old=new Dictionary<IntPtr,string>();
 while(DateTime.UtcNow<stop){
 var next=new Dictionary<IntPtr,string>();var fg=GetForegroundWindow();
 EnumWindows(delegate(IntPtr w,IntPtr l){
 int pid,cloak;int[] r=new int[4];
 if(!IsWindowVisible(w)||IsIconic(w)||!GetWindowRect(w,r)||r[2]-r[0]<90||r[3]-r[1]<50||r[2]<=0||r[3]<=0)return true;
 if(DwmGetWindowAttribute(w,14,out cloak,4)==0&&cloak!=0)return true;
 GetWindowThreadProcessId(w,out pid);
 string name;
 try{using(var p=Process.GetProcessById(pid)){name=p.ProcessName;}}catch{return true;}
 var c=new StringBuilder(90);GetClassName(w,c,90);
 string info=name+" "+pid+" "+c+" "+(w==fg?"front":"back")+" "+String.Join(",",r);
 next[w]=info;
 if(!old.ContainsKey(w)||old[w]!=info)File.AppendAllText(file,DateTime.Now.ToString("HH:mm:ss.fff")+" + "+info+Environment.NewLine);
 return true;
 },IntPtr.Zero);
 foreach(var x in old)if(!next.ContainsKey(x.Key))File.AppendAllText(file,DateTime.Now.ToString("HH:mm:ss.fff")+" - "+x.Value+Environment.NewLine);
 old=next;
 System.Threading.Thread.Sleep(120);
 }
 }
}
'@
[AuditWin]::Run($log,$Seconds)
"$(Get-Date -Format o) End"|Add-Content $log
}catch{$_|Out-File "$log.err";throw}
