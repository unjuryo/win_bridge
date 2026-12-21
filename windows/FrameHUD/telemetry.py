"""Host-wide sensors for FrameHUD. Sampling does not depend on game visibility.

All blocking driver / performance-counter calls run on a single background
thread. read() returns a copy of the latest snapshot or unknown readings.
"""
import ctypes as c
import math
import threading
import time

import psutil

_FIELDS = ('gpu', 'gpuTemp', 'gpuPower', 'gpuClock', 'memClock', 'vram',
           'vramTotal', 'fan', 'enc', 'dec', 'cpu', 'cpuClock', 'ram',
           'ramTotal', 'cpuTemp')
_GIB = 1024 ** 3
_UINT = c.c_uint32


def _system_dll(name):
    # Never resolve a driver or system DLL relative to a working directory.
    return c.WinDLL(name, winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32


class _Memory(c.Structure):
    _fields_ = [('version', _UINT)] + [
        (f, c.c_uint64) for f in ('total', 'reserved', 'free', 'used')]


class _Nvml:
    def __init__(self):
        self.lib = _system_dll('nvml.dll')
        if self.lib.nvmlInit_v2():
            raise OSError('NVML initialization failed')
        try:
            count = _UINT()
            if self.lib.nvmlDeviceGetCount_v2(c.byref(count)):
                raise OSError('NVML device enumeration failed')
            self.handle = None
            for index in range(count.value):
                handle = c.c_void_p()
                if self.lib.nvmlDeviceGetHandleByIndex_v2(index, c.byref(handle)):
                    continue
                if self.handle is None:
                    self.handle = handle
                name = c.create_string_buffer(128)
                if not self.lib.nvmlDeviceGetName(handle, name, len(name)) and b'5090' in name.value:
                    self.handle = handle
                    break
            if self.handle is None:
                raise OSError('No available NVIDIA device')
        except Exception:
            self.close()
            raise

    def call(self, suffix, *args):
        try:
            return getattr(self.lib, 'nvmlDeviceGet'+suffix)(self.handle, *args) == 0
        except (AttributeError, OSError):
            return False

    def collect(self, data):
        usage = (_UINT * 2)()
        if self.call('UtilizationRates', c.byref(usage)):
            data['gpu'] = float(usage[0])
        # v1 folds driver-reserved pages into used; v2 matches nvidia-smi.
        mem = _Memory(version=(2 << 24) | c.sizeof(_Memory))
        if self.call('MemoryInfo_v2', c.byref(mem)) and mem.total:
            data['vram'] = mem.used / _GIB
            data['vramTotal'] = mem.total / _GIB
        for key, api, params in (
            ('gpuTemp', 'Temperature', (0,)), ('gpuPower', 'PowerUsage', ()),
            ('gpuClock', 'ClockInfo', (0,)), ('memClock', 'ClockInfo', (2,)),
            ('fan', 'FanSpeed', ()),
        ):
            value = _UINT()
            if self.call(api, *params, c.byref(value)):
                data[key] = value.value / (1000 if key == 'gpuPower' else 1)
        for key, api in (('enc', 'EncoderUtilization'), ('dec', 'DecoderUtilization')):
            value, period = _UINT(), _UINT()
            if self.call(api, c.byref(value), c.byref(period)):
                data[key] = float(value.value)

    def close(self):
        self.lib.nvmlShutdown()


class _PdhValue(c.Structure):
    _fields_ = [('status', _UINT), ('number', c.c_double)]


class _Clock:
    """Estimated MHz while active, averaged across logical processors.

    On the tested 9800X3D system psutil's current and max both report the
    nominal 4700 MHz. Never display this static value as a live frequency.
    """
    def __init__(self):
        self.base = psutil.cpu_freq().max
        if not self.base or self.base <= 0:
            raise OSError('CPU nominal clock unavailable')
        self.lib = _system_dll('pdh.dll')
        self.query, self.counter = c.c_void_p(), c.c_void_p()
        if self.lib.PdhOpenQueryW(None, None, c.byref(self.query)):
            raise OSError('PDH unavailable')
        path = r'\Processor Information(_Total)\% Processor Performance'
        if self.lib.PdhAddEnglishCounterW(self.query, path, None, c.byref(self.counter)):
            self.close()
            raise OSError('Processor performance counter unavailable')

    def read(self):
        if self.lib.PdhCollectQueryData(self.query):
            return None
        metric = _PdhValue()
        # PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, allows boost above nominal.
        rc = self.lib.PdhGetFormattedCounterValue(self.counter, 0x8200, None, c.byref(metric))
        if not rc and metric.status in (0, 1) and math.isfinite(metric.number) and metric.number > 0:
            return round(self.base * metric.number / 100, 1)
        return None

    def close(self):
        self.lib.PdhCloseQuery(self.query)


class Telemetry:
    """Nonblocking one-second snapshots. None = unavailable, distinct from 0%."""

    def __init__(self):
        self._stop = threading.Event()
        self._snapshot = (0., dict.fromkeys(_FIELDS))
        self._worker = threading.Thread(target=self._loop, name='FrameHUD-sensors', daemon=True)
        self._worker.start()

    def read(self) -> dict[str, float | None]:
        when, data = self._snapshot
        if self._stop.is_set() or time.monotonic() - when > 3.0:
            return dict.fromkeys(_FIELDS)
        return data.copy()

    def close(self):
        self._stop.set()
        self._worker.join(timeout=0.5)

    def _loop(self):
        gpu = clock = None
        primed = False
        try:
            try:
                gpu = _Nvml()
            except (AttributeError, OSError):
                pass
            try:
                clock = _Clock()
            except (AttributeError, OSError, psutil.Error):
                pass
            while not self._stop.is_set():
                start = time.monotonic()
                result = dict.fromkeys(_FIELDS)
                if gpu is not None:
                    gpu.collect(result)
                try:
                    cpu = psutil.cpu_percent(interval=None)
                    if primed:
                        result['cpu'] = cpu
                    primed = True
                except (OSError, psutil.Error):
                    primed = False
                try:
                    ram = psutil.virtual_memory()
                    result['ram'] = (ram.total - ram.available) / _GIB
                    result['ramTotal'] = ram.total / _GIB
                except (OSError, psutil.Error):
                    pass
                if clock is not None:
                    try:
                        result['cpuClock'] = clock.read()
                    except OSError:
                        pass
                # No reliable package-temperature source on this Windows host.
                # ACPI thermal zones are not a substitute for a CPU sensor.
                self._snapshot = start, result
                self._stop.wait(max(0.05, start + 1.0 - time.monotonic()))
        finally:
            if gpu is not None:
                gpu.close()
            if clock is not None:
                clock.close()
