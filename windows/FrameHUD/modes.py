"""wingames display mode bridge. Invoke with python -I from the same user's SSH login.

query | set 3840x2160 144 <32 lowercase hex> | keep <token> | restore <token>
Only a single, active VDD by MTT may be changed. Never change resolution or
registry settings. Renew every 15 seconds. The Console worker owns rollback.
"""
import ctypes as C
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
import uuid

HOME = Path(__file__).resolve().parent
STATE = HOME / 'refresh-lease.json'
LEASE = 50
RES = ('1920x1080', '2560x1440', '3840x2160')
HEX = re.compile('[0-9a-f]{32}')
U = C.c_uint32
DM_DISPLAYFREQUENCY = 0x400000
CDS_TEST = 2


class Refused(Exception):
    pass


def check(args):
    if args == ['query']:
        return
    if args and isinstance(args[-1], str) and HEX.fullmatch(args[-1]):
        if len(args) == 2 and args[0] in ('keep', 'restore'):
            return
        if (len(args) == 4 and args[0] == 'set' and args[1] in RES
                and re.fullmatch('[1-9][0-9]{0,3}', args[2]) and int(args[2]) > 1):
            return
    raise Refused('命令、分辨率、刷新率或会话令牌无效。')


def fail(exc):
    return dict(ok=False, error=str(exc) if isinstance(exc, Refused) else 'Windows 显示模式操作失败。')


def raw(obj):
    return json.dumps(obj, ensure_ascii=True, separators=(',', ':'), allow_nan=False)


def write(path, data):
    tmp = HOME / ('.mode-' + uuid.uuid4().hex + '.tmp')
    try:
        with tmp.open('x', encoding='ascii') as f:
            f.write(raw(data))
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def read(path):
    with path.open('rb') as f:
        data = f.read(65537)
    if len(data) > 65536:
        raise Refused('显示状态文件无效。')
    return json.loads(data)


@contextmanager
def lock():
    # The SSH and Console sessions share this per-user directory.
    import msvcrt
    with (HOME / 'refresh.lock').open('a+b') as f:
        f.seek(0)
        until = time.monotonic() + 3
        while True:
            try:
                msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
                break
            except OSError:
                if time.monotonic() >= until:
                    raise Refused('显示切换正在进行。')
                time.sleep(.05)
        try:
            yield
        finally:
            f.seek(0)
            msvcrt.locking(f.fileno(), msvcrt.LK_UNLCK, 1)


def console_only():
    k = C.windll.kernel32
    k.WTSGetActiveConsoleSessionId.restype = U
    sid = U()
    if (not k.ProcessIdToSessionId(os.getpid(), C.byref(sid)) or not sid.value
            or sid.value != k.WTSGetActiveConsoleSessionId()
            or C.windll.user32.GetSystemMetrics(0x1000)):
        raise Refused('未处于 Windows 本地控制台会话。')


def text(b, off, length):
    return b[off:off + length*2].decode('utf-16-le', 'replace').split(chr(0))[0]


def device_info(kind, luid, index):
    b = C.create_string_buffer({1:84, 2:420}[kind])
    struct.pack_into('<IIQI', b, 0, kind, len(b), luid, index)
    if C.windll.user32.DisplayConfigGetDeviceInfo(b):
        raise Refused('显示器标识读取失败。')
    return text(b, 20, 32) if kind == 1 else text(b, 36, 64)


def topology():
    # QDC_ONLY_ACTIVE_PATHS. A clone has multiple paths even with one desktop.
    u = C.windll.user32
    n, m = U(), U()
    if u.GetDisplayConfigBufferSizes(2, C.byref(n), C.byref(m)) or not n.value:
        raise Refused('未检测到活动显示器。')
    paths, modes = C.create_string_buffer(72*n.value), C.create_string_buffer(64*m.value)
    if u.QueryDisplayConfig(2, C.byref(n), paths, C.byref(m), modes, None):
        raise Refused('显示拓扑正在变化，请稍后重试。')
    primary = None
    for i in range(64):
        b = C.create_string_buffer(840)
        struct.pack_into('<I', b, 0, len(b))
        if not u.EnumDisplayDevicesW(None, i, b, 0):
            break
        if struct.unpack_from('<I', b, 324)[0] & 5 == 5:
            primary = text(b, 4, 32)
            break
    for i in range(n.value):
        off = i*72
        src, source_id = struct.unpack_from('<QI', paths, off)
        name = device_info(1, src, source_id)
        if name == primary:
            target, target_id = struct.unpack_from('<QI', paths, off+20)
            monitor = device_info(2, target, target_id)
            num, den = struct.unpack_from('<II', paths, off+48)
            identity = [name, src, source_id, target, target_id, monitor]
            return identity, n.value == 1 and monitor == 'VDD by MTT', (num, den)
    raise Refused('未找到活动主屏。')


def devmode(name, index):
    # DEVMODEW has a fixed 220-byte public part, with dmSize at offset 68.
    b = C.create_string_buffer(220)
    struct.pack_into('<H', b, 68, len(b))
    return b if C.windll.user32.EnumDisplaySettingsW(name, index, b) else None


def snapshot():
    console_only()
    identity, unique, rate = topology()
    name = identity[0]
    cur = devmode(name, -1)
    if cur is None:
        raise Refused('无法读取当前显示模式。')
    bpp, w, h, flags, hz = struct.unpack_from('<5I', cur, 168)
    rates = {}
    for index in range(16384):
        b = devmode(name, index)
        if b is None:
            break
        depth, x, y, mask, freq = struct.unpack_from('<5I', b, 168)
        key = f'{x}x{y}'
        if key in RES and depth == bpp and not mask & 2 and freq > 1:
            rates.setdefault(key, set()).add(freq)
    if not w or not h or hz < 2:
        raise Refused('主屏未报告有效的分辨率或刷新率。')
    # Only manipulate verified, exact integer rates on the unique virtual target.
    num, den = rate
    eligible = unique and den > 0 and num == hz*den and not flags & 2
    public = dict(ok=True, width=w, height=h, hz=hz, modes={k:sorted(v) for k,v in rates.items()})
    return public, identity if eligible else None


def verify_identity(view, identity, lease):
    if not identity or identity != lease['identity']:
        raise Refused('屏幕已变化或不是唯一的 MTT 虚拟屏。')
    if f"{view['width']}x{view['height']}" != lease['resolution']:
        raise Refused('屏幕分辨率已变化，不覆盖用户设置。')


def switch(lease, from_hz, to_hz):
    # TEST first. Flags=0 applies dynamically without CDS_UPDATEREGISTRY.
    for flags in (CDS_TEST, 0):
        view, identity = snapshot()
        verify_identity(view, identity, lease)
        if view['hz'] != from_hz:
            raise Refused('屏幕刷新率已变化，不覆盖用户设置。')
        if to_hz not in view['modes'].get(lease['resolution'], []):
            raise Refused('主屏不支持该刷新率。')
        if from_hz == to_hz:
            return view
        b = devmode(identity[0], -1)
        if b is None:
            raise Refused('无法读取主屏显示参数。')
        struct.pack_into('<I', b, 72, DM_DISPLAYFREQUENCY)
        struct.pack_into('<I', b, 184, to_hz)
        rc = C.windll.user32.ChangeDisplaySettingsExW(identity[0], b, None, flags, None)
        if rc:
            raise Refused(f'Windows 拒绝刷新率切换（{rc}）。')
    until = time.monotonic() + 2.5
    while time.monotonic() < until:
        time.sleep(.12)
        try:
            view, identity = snapshot()
        except Refused:
            continue
        if identity == lease['identity'] and f"{view['width']}x{view['height']}" == lease['resolution'] and view['hz'] == to_hz:
            return view
    raise Refused('切换后未能确认显示模式。')


def load_lease(token):
    state = read(STATE) if STATE.is_file() else None
    if not state or state.get('token') != token:
        raise Refused('未找到匹配的刷新率会话。')
    return state


def live(lease):
    return 0 < lease['expires'] - time.time() <= LEASE + 1


def rollback(lease):
    # Caller must own the file lock. A hotplug or manual change invalidates our right to restore.
    state = load_lease(lease['token'])
    view, identity = snapshot()
    try:
        verify_identity(view, identity, state)
        if view['hz'] not in (state['original'], state['requested']):
            raise Refused('屏幕刷新率已被更改，跳过恢复。')
    except Refused:
        STATE.unlink(missing_ok=True)
        raise
    if view['hz'] != state['original']:
        view = switch(state, state['requested'], state['original'])
    STATE.unlink(missing_ok=True)
    return view


def apply(args):
    _, resolution, rate, token = args
    hz = int(rate)
    if STATE.is_file():
        prior = read(STATE)
        if not live(prior):
            rollback(prior)
        elif (prior['token'], prior['resolution'], prior['requested']) == (token, resolution, hz):
            view, identity = snapshot()
            verify_identity(view, identity, prior)
            if view['hz'] != hz:
                raise Refused('刷新率已手动更改。')
            return view, None
        else:
            raise Refused('另一串流会话持有刷新率租约。')
    view, identity = snapshot()
    if not identity:
        raise Refused('只允许调整唯一的 MTT 虚拟屏。')
    if resolution != f"{view['width']}x{view['height']}":
        raise Refused('串流与当前主屏分辨率不一致。')
    if any(x not in view['modes'].get(resolution, []) for x in (hz,view['hz'])):
        raise Refused('主屏不支持该刷新率或无法恢复原模式。')
    state = dict(token=token, identity=identity, resolution=resolution, original=view['hz'],
                 requested=hz, expires=time.time()+LEASE, worker=os.getpid())
    write(STATE, state)
    try:
        view = switch(state, state['original'], hz)
        state.update(view=view, expires=time.time()+LEASE)
        write(STATE, state)
        return view, state
    except Exception:
        try:
            rollback(state)
        except Exception:
            # A temporary query failure during a mode change can hide the
            # new state. Let the same Console worker retry the guarded undo.
            raise Refused('切换失败，无法确认原模式。请检查 Windows 显示设置。')
        raise


def watch(lease):
    # Runs inside the interactive task independently of the SSH transport.
    failures = 0
    while True:
        time.sleep(1)
        try:
            with lock():
                if not STATE.is_file():
                    return
                state = read(STATE)
                if (state['token'], state['worker']) != (lease['token'], os.getpid()):
                    return
                if not live(state):
                    rollback(state)
                    return
                if state['original'] != state['requested']:
                    view, identity = snapshot()
                    if (identity != state['identity'] or view['hz'] != state['requested']
                            or f"{view['width']}x{view['height']}" != state['resolution']):
                        STATE.unlink(missing_ok=True)
                        return
                failures = 0
        except Exception:
            failures += 1
            if failures >= 30:
                return


def keep(token):
    with lock():
        state = load_lease(token)
        if not live(state) or 'view' not in state:
            raise Refused('刷新率租约已过期。')
        import psutil
        if not psutil.pid_exists(state['worker']):
            raise Refused('刷新率看门狗已退出。')
        state['expires'] = time.time() + LEASE
        write(STATE, state)
        return state['view']


def files(nonce):
    if not HEX.fullmatch(nonce):
        raise Refused('任务编号无效。')
    return [HOME / ('mode-'+nonce+'.'+ext) for ext in ('request','result')]


def worker(nonce):
    req, reply = files(nonce)
    lease = None
    try:
        console_only()
        C.windll.user32.SetProcessDPIAware()
        with lock():
            msg = read(req)
            req.unlink()
            args = msg['args']
            check(args)
            if not 0 < msg['deadline'] - time.monotonic() <= 10:
                raise Refused('显示请求已过期。')
            if args[0] == 'query':
                view, _ = snapshot()
            elif args[0] == 'restore':
                view = rollback(load_lease(args[1]))
            elif args[0] == 'set':
                view, lease = apply(args)
            else:
                raise Refused('无效的显示请求。')
    except Exception as exc:
        view = fail(exc)
        # If the first rollback was interrupted, preserve token ownership and
        # try again promptly. Never adopt another worker's lease.
        try:
            with lock():
                pending = read(STATE) if STATE.is_file() else None
                if pending and pending.get('worker') == os.getpid() and 'view' not in pending:
                    pending.update(expires=0)
                    write(STATE, pending)
                    lease = pending
        except Exception:
            pass
    try:
        write(reply, view)
    finally:
        if lease:
            watch(lease)


def interactive(args):
    import psutil
    nonce = uuid.uuid4().hex
    task = 'WBRefresh-' + nonce
    req, result = files(nonce)
    tool = Path(os.environ['SystemRoot']) / 'System32/schtasks.exe'
    python = Path(sys.executable).with_name('pythonw.exe')
    if not python.is_file():
        raise Refused('未找到 pythonw.exe。')
    cmd = subprocess.list2cmdline([str(python), '-I', str(Path(__file__).resolve()), '--worker', nonce])
    def run(*a):
        return subprocess.run([str(tool), *a], capture_output=True, timeout=4,
                              creationflags=subprocess.CREATE_NO_WINDOW).returncode
    created = False
    try:
        write(req, dict(args=args, deadline=time.monotonic()+9))
        if run('/create','/tn',task,'/tr',cmd,'/sc','ONCE','/st','00:00','/it',
               '/ru',psutil.Process().username(),'/rl','LIMITED'):
            raise Refused('无法创建 Windows 交互查询任务。')
        created = True
        if run('/run','/tn',task):
            raise Refused('无法启动 Windows 交互查询任务。')
        until = time.monotonic() + (5 if args[0]=='query' else 10)
        while time.monotonic() < until:
            if result.is_file():
                return read(result)
            time.sleep(.08)
        raise Refused('未收到显示器结果，请确认 Windows 用户已登录。')
    finally:
        if created:
            try:
                run('/delete','/tn',task,'/f')
            except (OSError, subprocess.TimeoutExpired):
                pass
        req.unlink(missing_ok=True)
        result.unlink(missing_ok=True)


def main(args):
    if len(args) == 2 and args[0] == '--worker':
        worker(args[1])
        return
    try:
        check(args)
        answer = keep(args[1]) if args[0] == 'keep' else interactive(args)
    except Exception as exc:
        answer = fail(exc)
    print(raw(answer), flush=True)


if __name__ == '__main__':
    main(sys.argv[1:])
