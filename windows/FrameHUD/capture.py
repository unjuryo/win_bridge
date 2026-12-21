"""Read a single named PresentMon session and shut down only that session."""
import csv
import ctypes as c
import hashlib
import struct
from pathlib import Path
import subprocess as sp
import threading
import time
import uuid
from meter import Meter

BASE = Path(__file__).resolve().parent
PM = Path.home() / 'WBPresent.exe'
EXPECTED = '809c339627136cb618b1c702a330045614d90bed42a9a4c74f0d817d8142845a'
def counter(fn=c.windll.kernel32.QueryPerformanceCounter):
    x = c.c_longlong()
    if not fn(c.byref(x)):
        raise OSError('QPC unavailable')
    return x.value
FREQ = counter(c.windll.kernel32.QueryPerformanceFrequency)

# EVENT_TRACE_PROPERTIES (Win64). Flush only the collector we just started, by
# its random name. This does not flush the graphics pipeline or game queues.
def flush_session(name):
    props = c.create_string_buffer(4224)
    struct.pack_into('<I',props,0,len(props))
    struct.pack_into('<II',props,112,2168,120)
    code = c.windll.advapi32.ControlTraceW(c.c_ulonglong(0), c.c_wchar_p(name),
                                          c.byref(props), 3)
    if not code:
        return struct.unpack_from('<I',props,88)[0],struct.unpack_from('<I',props,100)[0]
    return None

class Source:
    def __init__(self, validate=False):
        if not PM.is_file() or hashlib.sha256(PM.read_bytes()).hexdigest() != EXPECTED:
            raise RuntimeError('需要原有的 Intel PresentMon 2.6.1，文件缺失或校验不符。')
        self.meter = Meter(FREQ)
        self.pid = 0
        self.proc = None
        self.error = ''
        self.files = []
        self.validation = validate
        self.deadline = 0
        self.filelock = threading.Lock()
        self.after = 0
        self.loss = None

    def begin_validation(self):
        if not self.validation or self.files:
            return
        folder = BASE / 'validation'
        folder.mkdir(exist_ok=True)
        self.files = [open(folder / f,'w',encoding='ascii',newline='') for f in ('frames.csv','readings.csv')]
        self.fw,self.rw = [csv.writer(f) for f in self.files]
        self.fw.writerow('pid chain qpc freq'.split())
        self.rw.writerow('pid chain first last n avg low ageMs lost'.split())
        self.deadline = time.monotonic()+180
        self.validation=False

    def start(self,pid):
        self.stop()
        self.error=''
        self.pid = pid
        self.after = counter()
        self.meter.reset(pid)
        self.session = 'WB.FrameHUD.'+uuid.uuid4().hex
        self.loss = None
        cmd = [PM,'--session_name',self.session,'--process_id',str(pid),
               '--no_track_gpu','--no_track_display','--no_track_input','--v1_metrics',
               '--qpc_time','--output_stdout','--no_console_stats','--terminate_on_proc_exit']
        self.proc = sp.Popen(cmd,stdin=sp.DEVNULL,stdout=sp.PIPE,stderr=sp.PIPE,
                             creationflags=sp.CREATE_NO_WINDOW, text=True, encoding='utf-8',errors='replace')
        self.thread = threading.Thread(target=self.consume,args=(self.proc,pid),daemon=True)
        self.thread.start()
        # Keep collection latency independent of the user's UI refresh preference.
        self.wake = threading.Event()
        self.pump = threading.Thread(target=self.drain,args=(self.proc,self.session,self.wake),daemon=True)
        self.pump.start()

    def drain(self,p,session,wake):
        while not wake.wait(.1) and p is self.proc and p.poll() is None:
            loss=flush_session(session)
            if p is self.proc and loss is not None and loss!=self.loss:
                if any(loss):
                    self.reset()
                self.loss=loss

    def consume(self,p,pid):
        try:
            reader = csv.reader(p.stdout)
            columns = next(reader,[])
            if columns:
                idx = [columns.index(k) for k in ('ProcessID','SwapChainAddress','QPCTime')]
                for row in reader:
                    if p is not self.proc:
                        continue  # drain until the named session closes
                    if len(row) != len(columns):
                        continue
                    try:
                        target, chain, stamp = int(row[idx[0]]), int(row[idx[1]],16), int(row[idx[2]])
                    except (ValueError, IndexError):
                        continue
                    if target!=pid or stamp < self.after:
                        continue
                    if self.meter.push(pid,chain,stamp) and (self.validation or self.files):
                        with self.filelock:
                            self.begin_validation()
                            if self.files:
                                self.fw.writerow([pid,chain,stamp,FREQ])
            code = p.wait()
            if p is self.proc and code:
                self.error='PresentMon 启动失败，代码 '+str(code)
        except Exception as exc:
            if p is self.proc:
                self.error = str(exc)[:100]

    def read(self,seconds):
        r = self.meter.read(counter(),seconds)
        if self.files:
            with self.filelock:
                if r:
                    self.rw.writerow([r.pid,r.chain,r.first,r.last,r.n,format(r.avg,'.6f'),
                        '' if r.low is None else format(r.low,'.6f'),format(r.age,'.2f'),
                        self.loss[0] if self.loss else ''])
                for f in self.files:
                    f.flush()
                if time.monotonic() > self.deadline:
                    self.close_files()
        return r

    def reset(self):
        self.after = counter()
        self.meter.reset(self.pid)

    def stop(self):
        p,self.proc=self.proc,None
        self.pid=0
        self.meter.reset(0)
        if not p:
            return
        self.wake.set()
        self.pump.join(timeout=.5)
        if p.poll() is None:
            # PresentMon 2.6.1 explicitly supports stopping a named ETW session.
            try:
                sp.run([PM,'--session_name',self.session,'--terminate_existing_session'],
                       creationflags=sp.CREATE_NO_WINDOW,capture_output=True, timeout=3)
                p.wait(timeout=2)
            except sp.TimeoutExpired:
                if p.poll() is None:
                    p.terminate()
                    p.wait(timeout=2)
        self.thread.join(timeout=0.5)

    def close_files(self):
        for f in self.files:
            f.close()
        self.files=[]

    def close(self):
        self.stop()
        with self.filelock:
            self.close_files()
