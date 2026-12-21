"""wingames SSH endpoint. Only the interactive Tk process changes a live HUD."""
import base64
import ctypes as C
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid

HOME = Path(__file__).resolve().parent
CONFIG = HOME/'settings.json'
METRICS = ('avg','low','frameTime','gpu','gpuTemp','gpuPower','gpuClock','vram',
           'memClock','fan','enc','dec','cpu','cpuClock','ram')
VALUE_KEYS = METRICS + ('vramTotal','ramTotal')
DEFAULT = dict(metrics=['avg','low','gpu','gpuTemp','gpuPower','vram','cpu','ram'],
               layout='分组',corner='右上',margin=40,size=32,opacity=100,
               window=10, refresh=250, accent='薄荷绿')
COLORS = {'薄荷绿':'#64f6ca', '天蓝':'#70ccff', '琥珀':'#ffd07a', '白色':'#ffffff'}
OPTIONS = {'layout':['紧凑','分组','纵向'], 'corner':['左上','右上','左下','右下'],
           'margin':[8,16,24,40,64,96,144,216],
           'size':[18,22,26,32,38,46,54], 'opacity':[55,70,80,86,95,100],
           'window':[3,5,10,15,30,60], 'refresh':[250,500,1000], 'accent':list(COLORS)}


class Refused(Exception):
    pass


def valid(cfg):
    if type(cfg) is not dict or set(cfg) != set(DEFAULT):
        raise ValueError()
    for key, choices in OPTIONS.items():
        if type(cfg[key]) is not type(DEFAULT[key]) or cfg[key] not in choices:
            raise ValueError()
    metrics = cfg['metrics']
    if type(metrics) is not list or not 1 <= len(metrics) <= len(METRICS):
        raise ValueError()
    if any(type(m) is not str or m not in METRICS for m in metrics):
        raise ValueError()
    if len(set(metrics)) != len(metrics):
        raise ValueError()
    return dict(cfg, metrics=[m for m in METRICS if m in metrics])


def payload(d):
    if type(d) is not dict or set(d) != {'enabled','config'} or type(d['enabled']) is not bool:
        raise ValueError()
    if type(d['config']) is dict and ('target' in d['config'] or 'metrics' not in d['config']):
        raise Refused('请更新 Mac 的 wingames 后再配置全局监控。')
    return dict(enabled=d['enabled'], config=valid(d['config']))


def load():
    if CONFIG.is_file():
        try:
            cfg = json.loads(CONFIG.read_text('utf8'))
            # Migrate saved v1 preferences in memory. The first explicit save
            # preserves the original bytes as settings.bak.
            if type(cfg) is dict:
                cfg.pop('target',None)
                cfg.setdefault('metrics',DEFAULT['metrics'])
                cfg.setdefault('layout',DEFAULT['layout'])
            return valid(cfg)
        except (ValueError, TypeError):
            pass
    return valid(DEFAULT)


def atomic(dest, raw):
    tmp = dest.with_name('.framehud-'+uuid.uuid4().hex+'.tmp')
    try:
        with tmp.open('xb') as file:
            file.write(raw)
        os.replace(tmp,dest)
    finally:
        tmp.unlink(missing_ok=True)


def save(cfg):
    cfg = valid(cfg)
    raw = json.dumps(cfg,ensure_ascii=False,indent=2).encode('utf8')
    if CONFIG.is_file():
        old = CONFIG.read_bytes()
        if raw == old:
            return
        atomic(CONFIG.with_suffix('.bak'),old)
    atomic(CONFIG,raw)


def result(enabled, cfg, readings=None, updated_at=None):
    values = dict.fromkeys(VALUE_KEYS)
    if (enabled and isinstance(readings,dict) and type(updated_at) in (float,int)
            and 0 < updated_at <= time.monotonic() < updated_at + 3):
        for key in VALUE_KEYS:
            x = readings.get(key)
            if type(x) not in (float,int) or not math.isfinite(x) or x < 0:
                continue
            if key in ('gpu','fan','enc','dec','cpu') and x > 100:
                continue
            if key in ('avg','low','frameTime','vramTotal','ramTotal') and x == 0:
                continue
            values[key] = float(x)
    return dict(ok=True, enabled=enabled, config=cfg, values=values,
                active=any(x is not None for x in values.values()),
                avg=values['avg'], low=values['low'])


def send_json(dest, obj):
    atomic(dest,json.dumps(obj,ensure_ascii=True,allow_nan=False).encode('ascii'))


def read_json(path):
    with path.open('rb') as f:
        raw = f.read(8193)
    if len(raw)>8192:
        raise ValueError()
    return json.loads(raw)


def service(app):
    """Called by Tk on the UI thread. An expired request must never run later."""
    path = HOME / ('request-%d.json'%os.getpid())
    if not path.is_file():
        return
    try:
        msg = read_json(path)
        ident = uuid.UUID(hex=msg['id']).hex
        if ident != msg['id'] or not 0 < msg['deadline']-time.monotonic() <= 8:
            path.unlink(missing_ok=True)
            return
        path.unlink()
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return
    try:
        if msg['action']=='apply':
            data=payload(msg['payload'])
            cfg, enabled = data['config'],data['enabled']
            if app.form and app.form.winfo_exists():
                raise Refused('请先保存或关闭 Windows 侧的设置窗口，再从 Mac 应用。')
            save(cfg)
            changed = app.enabled != enabled
            app.cfg,app.enabled=cfg,enabled
            app.next_draw=app.next_tip=0
            if changed:
                app.panel.hide()
                app.sample=None
                app.values={}
                app.updated_at=0
                app.source.reset()
            app.tick()
        elif msg['action']!='status':
            raise ValueError()
        # Hardware telemetry remains useful with no DXGI target or an
        # unavailable PresentMon source. Missing readings stay null.
        reply = result(app.enabled,app.cfg,app.values,app.updated_at)
        reply['updatedAt'] = app.updated_at if reply['active'] else None
    except Refused as exc:
        reply=dict(ok=False,error=str(exc))
    except Exception:
        reply=dict(ok=False,error='Windows 无法应用设置，请刷新状态确认。')
    try:
        send_json(HOME/('response-'+ident+'.json'),reply)
    except OSError:
        pass


def running():
    import psutil
    k=C.windll.kernel32
    k.WTSGetActiveConsoleSessionId.restype=C.c_uint32
    sid=k.WTSGetActiveConsoleSessionId()
    if sid==0xffffffff:
        return None
    gui = HOME/'FrameHUD.pyw'
    for p in psutil.process_iter(['name']):
        if (p.info['name'] or '').lower() not in ('pythonw.exe','python.exe'):
            continue
        session=C.c_uint32()
        if not k.ProcessIdToSessionId(p.pid,C.byref(session)) or session.value!=sid:
            continue
        try:
            if any(Path(s)==gui for s in p.cmdline()[1:]):
                return p.pid
        except (psutil.Error,OSError):
            continue
    return None


def launch():
    import psutil
    python=Path(os.environ['LOCALAPPDATA'])/'Python/pythoncore-3.14-64/pythonw.exe'
    gui=HOME/'FrameHUD.pyw'
    if not python.is_file() or not gui.is_file():
        raise Refused('找不到 Windows 端 FrameHUD 或 Python 3.14。')
    task='WBFrameHUD-'+uuid.uuid4().hex
    tool=Path(os.environ['SystemRoot'])/'System32/schtasks.exe'
    def run(*args):
        return subprocess.run([tool,*args],capture_output=True,timeout=4,
                              creationflags=subprocess.CREATE_NO_WINDOW).returncode
    cmd=subprocess.list2cmdline([str(python),'-I',str(gui),'--managed'])
    if run('/create','/tn',task,'/tr',cmd,'/sc','ONCE','/st','00:00','/it',
           '/ru',psutil.Process().username(),'/rl','HIGHEST'):
        raise Refused('Windows 无法创建临时启动任务，请检查 SSH 账户的管理员权限。')
    try:
        if run('/run','/tn',task):
            raise Refused('无法启动浮层，请确认 Windows 已登录。')
        end=time.monotonic()+5
        while time.monotonic()<end:
            time.sleep(.15)
            pid=running()
            if pid:
                return pid
        raise Refused('未找到交互式浮层，请确认已登录同一 Windows 账户。')
    finally:
        if run('/delete','/tn',task,'/f'):
            raise Refused('Windows 临时任务清理失败，请核对计划任务中的 '+task)


def exchange(pid, data):
    ident=uuid.uuid4().hex
    request=HOME/('request-%d.json'%pid)
    answer=HOME/('response-'+ident+'.json')
    end=time.monotonic()+6
    msg=dict(id=ident,deadline=end,action='status' if data is None else 'apply',payload=data)
    send_json(request,msg)
    try:
        while time.monotonic()<end:
            if answer.is_file():
                obj=read_json(answer)
                if obj.get('ok') is not True:
                    raise Refused(str(obj.get('error','浮层未确认操作。'))[:120])
                if not isinstance(obj.get('values'),dict):
                    raise Refused('请在 Windows 退出旧版浮层，再从 Mac 启用全局监控。')
                cfg=valid(obj['config'])
                enabled=obj['enabled']
                if type(enabled) is not bool or (data and data!=dict(enabled=enabled,config=cfg)):
                    raise Refused('浮层回执与请求不符，请刷新状态。')
                return result(enabled,cfg,obj['values'],obj.get('updatedAt'))
            time.sleep(.05)
        raise Refused('浮层未及时响应，请刷新状态或检查 Windows 端版本。')
    finally:
        request.unlink(missing_ok=True)
        answer.unlink(missing_ok=True)


def command(args):
    if args==['status']:
        data=None
    elif len(args)==2 and args[0]=='apply' and len(args[1])<=4096:
        data=payload(json.loads(base64.b64decode(args[1],validate=True).decode('utf8')))
    else:
        raise ValueError()
    import msvcrt
    # The kernel releases the file lock even if SSH closes unexpectedly.
    with (HOME/'.control.lock').open('a+b') as lock:
        lock.seek(0)
        deadline=time.monotonic()+1
        while True:
            try:
                msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
                break
            except OSError:
                remaining=deadline-time.monotonic()
                if remaining<=0:
                    raise Refused('已有一项浮层操作正在进行，请稍后刷新。')
                time.sleep(min(.05,remaining))
        pid=running()
        if not pid and data and data['enabled']:
            pid=launch()
        if pid:
            return exchange(pid,data)
        if data:
            save(data['config'])
        return result(False,load())


if __name__=='__main__':
    try:
        reply=command(sys.argv[1:])
    except Refused as exc:
        reply=dict(ok=False,error=str(exc))
    except (ValueError, TypeError, KeyError, OverflowError):
        reply=dict(ok=False,error='请至少选择一项指标，并检查监控参数。')
    except Exception:
        reply=dict(ok=False,error='无法连接 Windows 端浮层，请检查安装目录、登录会话与权限。')
    print(json.dumps(reply,ensure_ascii=True,allow_nan=False,separators=(',',':')))
