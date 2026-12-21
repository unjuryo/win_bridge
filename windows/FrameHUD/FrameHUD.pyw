"""System telemetry and foreground submission rates for Windows and Sunshine."""
import ctypes as C
from ctypes import wintypes as W
import os
from pathlib import Path
import sys
import time
import traceback

HOME = Path(__file__).resolve().parent
sys.path.insert(0,str(HOME))
U = C.windll.user32
U.GetForegroundWindow.restype=W.HWND
U.WindowFromPoint.argtypes=(W.POINT,)
U.WindowFromPoint.restype=W.HWND
U.GetClassNameW.argtypes=(W.HWND,W.LPWSTR,C.c_int)
U.GetAncestor.restype=W.HWND
U.GetAncestor.argtypes=(W.HWND,W.UINT)
U.GetWindowLongW.argtypes=(W.HWND,C.c_int)
U.SetWindowLongW.argtypes=(W.HWND,C.c_int,W.LONG)
U.GetWindowThreadProcessId.argtypes=(W.HWND,C.POINTER(W.DWORD))
U.GetWindowRect.argtypes=(W.HWND,C.POINTER(W.RECT))
U.SetWindowPos.argtypes=(W.HWND,W.HWND,C.c_int,C.c_int,C.c_int,C.c_int,W.UINT)
U.ShowWindow.argtypes=(W.HWND,C.c_int)
U.MonitorFromWindow.argtypes=(W.HWND,W.DWORD)
U.MonitorFromWindow.restype=W.HANDLE
U.GetMonitorInfoW.argtypes=(W.HANDLE,C.c_void_p)
U.SetProcessDpiAwarenessContext(C.c_void_p(-4))

import tkinter as tk
from tkinter import font as tkfont
import psutil
from capture import Source
from tray import Tray, notify

class Monitor(C.Structure):
    _fields_=[('size',W.DWORD),('screen',W.RECT),('work',W.RECT),('flags',W.DWORD)]

from control import METRICS, COLORS, load, service
from telemetry import Telemetry
from settings_ui import show_settings
BG='#010203'  # Win32 color key, no visible panel fill
MUTED='#e5edf6'
WHITE='#f8fafc'
# Short overlay labels, with unit suffixes. The UI supplies Chinese descriptions.
LABEL = dict(zip(METRICS, ('AVG','1% LOW','FRAME','GPU','TEMP','POWER','CORE','VRAM',
                          'MEM CLK','FAN','ENC','DEC','CPU','CPU EST','RAM')))
SUFFIX = dict(zip(METRICS, ('','',' ms','%','°C',' W',' MHz',' GiB',' MHz','%','%','%','%',' GHz',' GiB')))
# These strings reserve space for a metric and its unit, independent of live values.
# All rows share exactly the same label and reading origins for a given column.
RESERVE = dict(zip(METRICS, ('8888.8','8888.8','888.88 ms','100%','100°C','888 W',
                             '8888 MHz','88.8 GiB','88888 MHz','100%','100%','100%',
                             '100%','8.88 GHz','888.8 GiB')))

def grid(cfg, available, font_for_size):
    fields = cfg['metrics']
    compact = cfg['layout']=='紧凑'
    vertical = cfg['layout']=='纵向'
    groups = [fields] if compact or vertical else [
        [k for k in group if k in fields]
        for group in (METRICS[:3],METRICS[3:12],METRICS[12:])]
    columns = min(max(map(len,groups)), 1 if vertical else 6 if compact else 3)
    # Reduce column count before shrinking the requested font on small screens.
    for size in range(cfg['size'], 5, -1):
        font=font_for_size(size)
        label={k:font.measure(LABEL[k]) for k in fields}
        value={k:font.measure(RESERVE[k]) for k in fields}
        inset=max(3,round(size*.13))
        pad=round(size*(.38 if compact else .55))
        gutter=round(size*(.86 if compact else 1.36))
        stride=font.metrics('linespace')+round(size*(.03 if compact else .16))
        for count in range(columns,0,-1):
            lines=[row[i:i+count] for row in groups for i in range(0,len(row),count)]
            height=stride*len(lines)+2*inset
            if height>available[1]:
                break
            x=inset
            tracks=[]
            for j in range(count):
                keys=[row[j] for row in lines if j<len(row)]
                anchor=x+max(label[k] for k in keys)+pad
                tracks.append((x,anchor))
                x=anchor+max(value[k] for k in keys)+gutter
            width=x-gutter+inset
            if width<=available[0]:
                cells={k:(tracks[j][0],tracks[j][1],inset+i*stride+stride//2)
                       for i,row in enumerate(lines) for j,k in enumerate(row)}
                return (width,height),font,cells
    raise ValueError('当前显示区域不足以排下所选指标')

def reading(key,value):
    if value is None:
        return '—'
    if key=='cpuClock':
        value/=1000
    precision = 2 if key in ('frameTime','cpuClock') else (1 if key in ('avg','low','vram','ram') else 0)
    return f'{value:.{precision}f}'+SUFFIX[key]

def monitor(h):
    m=Monitor()
    m.size=C.sizeof(m)
    if U.GetMonitorInfoW(U.MonitorFromWindow(h,2),C.byref(m)):
        b=m.screen
        return b.left,b.top,b.right,b.bottom
    return 0,0,U.GetSystemMetrics(0),U.GetSystemMetrics(1)

def foreground():
    h=U.GetForegroundWindow()
    bounds=monitor(h)
    cls=C.create_unicode_buffer(80)
    if h and U.GetClassNameW(h,cls,len(cls)) and cls.value in ('Progman','WorkerW'):
        left,top,right,bottom=bounds
        hit=U.WindowFromPoint(W.POINT((left+right)//2,(top+bottom)//2))
        h=(U.GetAncestor(hit,2) if hit else None) or h
    p=W.DWORD()
    if not h or not U.GetWindowThreadProcessId(h,C.byref(p)) or not p.value or p.value==os.getpid():
        return 0,bounds
    try:
        name=psutil.Process(p.value).name().lower()
    except (psutil.Error,OSError):
        return 0,bounds
    # The desktop still shows machine-wide counters without labelling DWM as game FPS.
    if name in {'explorer.exe','dwm.exe','shellexperiencehost.exe','lockapp.exe','searchhost.exe',
                'nvidia overlay.exe','startmenuexperiencehost.exe','textinputhost.exe'}:
        return 0,bounds
    return p.value,bounds

class Panel:
    def __init__(self,root):
        self.top=tk.Toplevel(root)
        self.top.withdraw()
        self.top.overrideredirect(True)
        self.top.configure(bg=BG)
        self.top.attributes('-topmost',True,'-transparentcolor',BG)
        self.canvas=tk.Canvas(self.top,bg=BG,highlightthickness=0,bd=0)
        self.canvas.pack()
        self.top.geometry('+0+0')
        self.top.update_idletasks()
        self.handle=U.GetAncestor(self.top.winfo_id(),2)
        self.visible=False
        self.cfg=None
        self.style()

    def style(self):
        # Layered + transparent + tool window + no activation. No input hooks.
        ex=U.GetWindowLongW(self.handle,-20)
        U.SetWindowLongW(self.handle,-20,ex|0x80000|0x20|0x80|0x8000000)

    def hide(self):
        if self.visible:
            self.top.withdraw()
            self.visible=False

    def show(self,cfg,bounds,values):
        left,top,right,bottom=bounds
        stamp=(cfg,bounds)
        if self.cfg!=stamp:
            self.top.attributes('-alpha',cfg['opacity']/100,'-transparentcolor',BG)
            cv=self.canvas
            cv.delete('all')
            tint=COLORS[cfg['accent']]
            available=(right-left-cfg['margin']-4,bottom-top-cfg['margin']-4)
            self.dim,self.font,cells=grid(cfg,available,
                lambda px:tkfont.Font(root=self.top,family='Segoe UI Semibold',size=-px))
            w,h=self.dim
            cv.config(width=w,height=h)
            self.cells={}
            for k,(label_x,value_x,y) in cells.items():
                label_color=tint if k in ('avg','gpu','cpu') else (tint if cfg['accent']=='白色' else MUTED)
                cv.create_text(label_x,y,text=LABEL[k],fill=label_color,
                               font=self.font,anchor='w')
                self.cells[k]=cv.create_text(value_x,y,text='',fill=tint if k=='low' or cfg['accent']=='白色' else WHITE,
                                              font=self.font,anchor='w')
            self.top.geometry(f'{w}x{h}')
            self.top.update_idletasks()
            self.cfg=(cfg.copy(),bounds)
        w,h=self.dim
        for k,item in self.cells.items():
            self.canvas.itemconfig(item,text=reading(k,values.get(k)))
        pad=cfg['margin']
        x=left+pad if '左' in cfg['corner'] else right-pad-w
        y=top+pad if '上' in cfg['corner'] else bottom-pad-h
        if not self.visible:
            self.style()
            self.top.deiconify()
            self.top.update_idletasks()
            self.style()
            self.visible=True
        U.SetWindowPos(self.handle,W.HWND(-1),max(left,min(x,right-w)),max(top,min(y,bottom-h)),
                       w,h,0x10|0x40|0x200)

class App:
    def __init__(self,root):
        self.root=root
        self.cfg=load()
        self.enabled=True
        self.sample=None
        self.values={}
        self.updated_at=0
        self.telemetry=Telemetry()
        self.candidate_since=0
        self.panel=Panel(root)
        self.status=tk.StringVar(value='正在读取全局性能')
        self.form=None
        self.source=Source('--verify' in sys.argv)
        self.tray=Tray(root,self.settings,self.toggle,self.root.quit)
        self.inactive=0
        self.previous=0
        self.next_draw=0
        self.last_pid=0
        self.last_error=''
        self.next_tip=0
        self.root.after(100,self.poll)

    def toggle(self):
        self.enabled=not self.enabled
        self.panel.hide()
        self.source.reset()
        self.next_tip=self.next_draw=0

    def poll(self):
        try:
            self.tick()
        except Exception as e:
            self.panel.hide()
            self.status.set('监控出错  '+str(e)[:50])
            if str(e)!=self.last_error:
                log_error()
                self.last_error=str(e)
        service(self)
        self.root.after(125,self.poll)

    def tick(self):
        s=self.source
        now=time.monotonic()
        if not self.enabled:
            self.panel.hide()
            if s.pid:
                s.stop()
            self.values={}
            self.updated_at=0
            self.previous=0
            self.status.set('监控已暂停')
        else:
            pid,bounds=foreground()
            if pid!=self.previous:
                self.candidate_since=now
                self.previous=pid
                self.next_draw=0
                s.reset()
            if pid!=s.pid and now-self.candidate_since>.28:
                if pid:
                    s.start(pid)
                elif s.pid:
                    s.stop()
                self.next_draw=0
            if now>=self.next_draw:
                self.next_draw=now+self.cfg['refresh']/1000
                r=s.read(self.cfg['window']) if pid and pid==s.pid and not s.error else None
                self.values=self.telemetry.read().copy()
                self.values.update(avg=r.avg if r else None,low=r.low if r else None,
                                   frameTime=1000/r.avg if r and r.avg else None)
                self.updated_at=time.monotonic()
                self.panel.show(self.cfg,bounds,self.values)
                self.status.set('全局监控   ·   '+'   '.join(LABEL[k]+' '+reading(k,self.values.get(k))
                               for k in ('avg','gpu','cpu')))
        if now>=self.next_tip:
            self.tray.update('FrameHUD  ·  '+self.status.get(),self.enabled)
            self.next_tip=now+2

    def settings(self):
        show_settings(self)

    def close(self):
        self.panel.hide()
        self.tray.close()
        self.source.close()
        self.telemetry.close()

def log_error():
    (HOME/'last-error.txt').write_text(traceback.format_exc(),encoding='utf8')

def main():
    action=next((a for a in ('exit','toggle','settings') if '--'+a in sys.argv),'settings')
    if '--managed' in sys.argv and notify('ping'):
        return
    if notify(action) or action in ('exit','toggle'):
        return
    if not C.windll.shell32.IsUserAnAdmin():
        raise PermissionError('请使用桌面快捷方式，以管理员身份启动逐帧监控。')
    root=tk.Tk()
    root.withdraw()
    app=App(root)
    try:
        if '--settings' in sys.argv:
            root.after(80,app.settings)
        root.mainloop()
    finally:
        app.close()
        root.destroy()

if __name__=='__main__':
    try:
        main()
    except Exception as exc:
        log_error()
        if '--verify' not in sys.argv and '--managed' not in sys.argv:
            U.MessageBoxW(None,str(exc),'FrameHUD',0x10)
        sys.exit(1)
