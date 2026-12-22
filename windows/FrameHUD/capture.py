"""Read a single named PresentMon session and shut down only that session."""
import csv
import ctypes as c
from datetime import datetime
import hashlib
import json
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

# EVENT_TRACE_PROPERTIES (Win64). Only operate on our randomly named session.
STOP, FLUSH = 1, 3
def control_session(name, command):
    props = c.create_string_buffer(4224)
    struct.pack_into('<I',props,0,len(props))
    struct.pack_into('<II',props,112,2168,120)
    code = c.windll.advapi32.ControlTraceW(c.c_ulonglong(0), c.c_wchar_p(name),
                                          c.byref(props), command)
    return code, (struct.unpack_from('<I',props,88)[0],struct.unpack_from('<I',props,100)[0])

def log_event(event, **fields):
    """Infrequent lifecycle events only. A write failure must not disable recovery."""
    path = BASE / 'collector.jsonl'
    try:
        if path.is_file() and path.stat().st_size >= 512*1024:
            path.replace(path.with_suffix('.jsonl.1'))
        record = dict(time=datetime.now().astimezone().isoformat(timespec='milliseconds'),
                      event=event, **fields)
        with path.open('a',encoding='utf8') as f:
            f.write(json.dumps(record,ensure_ascii=False)+'\n')
    except OSError:
        pass

def drain_errors(stream, tail):
    # Never leave an unread pipe blocking PresentMon. Keep a bounded tail even
    # if a diagnostic is emitted without a newline.
    with stream:
        while chunk := stream.read(512):
            tail[0] = (tail[0]+chunk)[-2048:]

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
        self.failures = 0
        self.retry_at = 0
        self.recovering = False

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

    def ensure(self,pid,now):
        """Supervise the stable foreground target on the Tk thread."""
        changed = pid != self.pid
        if changed:
            self.stop()
            self.pid = pid
        if not pid:
            return changed
        p = self.proc
        if p is not None:
            code = p.poll()
            if code is not None:
                self._failed('exit',now,code)
            elif self.error or not self.thread.is_alive():
                self._failed('reader',now)
            elif not self.pump.is_alive():
                self._failed('flush',now)
            elif not self.errors.is_alive():
                self._failed('stderr',now)
            else:
                # A healthy process can legitimately have no Presents (menus,
                # static windows). Never use sample count as a restart trigger.
                if now-self.started >= 30:
                    self.failures = 0
                return False
            return True
        if now < self.retry_at:
            return False
        self.started = now
        try:
            self._start(pid)
        except (OSError, RuntimeError, sp.SubprocessError) as exc:
            self.error = str(exc)[:256]
            self._failed('start',now)
        return True

    def _failed(self,reason,now,code=None):
        p = self.proc
        self._stop_collector()
        self.failures += 1
        delay = min(30, .5 * 2**min(6,self.failures-1))
        self.retry_at = now + delay
        self.recovering = True
        log_event('failure',reason=reason,target_pid=self.pid,collector_pid=p.pid if p else None,
                  session=self.session,exit_code=code,uptime_s=round(now-self.started,3),
                  final_exit_code=p.returncode if p else None,
                  error=self.error,stderr=self.stderr[0].strip(),retry_s=delay)

    def _start(self,pid):
        self.error=''
        self.session = 'WB.FrameHUD.'+uuid.uuid4().hex
        self.stderr = ['']
        self.after = counter()
        self.meter.reset(pid)
        self.loss = None
        cmd = [PM,'--session_name',self.session,'--process_id',str(pid),
               '--no_track_gpu','--no_track_display','--no_track_input','--v1_metrics',
               '--qpc_time','--output_stdout','--no_console_stats','--terminate_on_proc_exit']
        self.proc = sp.Popen(cmd,stdin=sp.DEVNULL,stdout=sp.PIPE,stderr=sp.PIPE,
                             creationflags=sp.CREATE_NO_WINDOW, text=True, encoding='utf-8',errors='replace')
        self.wake = threading.Event()
        self.errors = threading.Thread(target=drain_errors,args=(self.proc.stderr,self.stderr),daemon=True)
        self.thread = threading.Thread(target=self.consume,args=(self.proc,pid),daemon=True)
        self.pump = threading.Thread(target=self.drain,args=(self.proc,self.session,self.wake),daemon=True)
        self.errors.start()
        self.thread.start()
        self.pump.start()

    def drain(self,p,session,wake):
        while not wake.wait(.1) and p is self.proc and p.poll() is None:
            code,loss=control_session(session,FLUSH)
            if p is self.proc and not code and loss!=self.loss:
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
        except Exception as exc:
            if p is self.proc:
                self.error = str(exc)[:256]
        finally:
            p.stdout.close()

    def read(self,seconds):
        r = self.meter.read(counter(),seconds)
        if self.recovering and r and r.low is not None:
            log_event('recovered',target_pid=self.pid,collector_pid=self.proc.pid,
                      session=self.session,intervals=r.n,avg=round(r.avg,2),low=round(r.low,2))
            self.recovering = False
            self.failures = 0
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
        self._stop_collector()
        self.pid=0
        self.failures=0
        self.retry_at=0
        self.recovering=False
        self.error=''

    def _stop_collector(self):
        p,self.proc=self.proc,None
        self.meter.reset(0)
        if not p:
            return
        self.wake.set()
        # A forcibly terminated process can leave ETW running. Stop exactly
        # this session, even if poll() already returned an exit code.
        code,_=control_session(self.session,STOP)
        if code not in (0,4201):  # ERROR_WMI_INSTANCE_NOT_FOUND
            log_event('cleanup_error',session=self.session,winerror=code)
        if p.poll() is None:
            try:
                p.wait(timeout=1)
            except sp.TimeoutExpired:
                try:
                    p.terminate()
                    p.wait(timeout=1)
                except (OSError, sp.TimeoutExpired) as exc:
                    log_event('cleanup_error',session=self.session,error=str(exc)[:256])
                # The process may still have been starting at the first STOP.
                control_session(self.session,STOP)
        for worker in (self.pump,self.thread,self.errors):
            if worker.is_alive():
                worker.join(timeout=.5)

    def close_files(self):
        for f in self.files:
            f.close()
        self.files=[]

    def close(self):
        self.stop()
        with self.filelock:
            self.close_files()
