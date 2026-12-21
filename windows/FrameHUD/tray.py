"""Win32 tray for FrameHUD. Tk dispatches messages on the creating thread."""
import ctypes as C
from ctypes import wintypes as W
import time

user = C.WinDLL("user32", use_last_error=True)
shell = C.WinDLL("shell32", use_last_error=True)
kernel = C.WinDLL("kernel32", use_last_error=True)
gdi = C.WinDLL("gdi32", use_last_error=True)
CLASS_NAME = "WinBridgeFrameHUDTray"
_CALLBACK = 0x8000 + 0x261
_ACTIONS = {"settings": _CALLBACK + 1, "toggle": _CALLBACK + 2, "exit": _CALLBACK + 3}
_NAMES = {message: key for key, message in _ACTIONS.items()}
_WNDPROC = C.WINFUNCTYPE(C.c_ssize_t, W.HWND, W.UINT, C.c_size_t, C.c_ssize_t)


class _Class(C.Structure):
    _fields_ = [
        ("style", W.UINT), ("lpfnWndProc", _WNDPROC),
        ("cbClsExtra", C.c_int), ("cbWndExtra", C.c_int),
        ("hInstance", W.HINSTANCE), ("hIcon", W.HICON),
        ("hCursor", W.HANDLE), ("hbrBackground", W.HBRUSH),
        ("lpszMenuName", W.LPCWSTR), ("lpszClassName", W.LPCWSTR),
    ]


class _IconData(C.Structure):
    _fields_ = [
        ("cbSize", W.DWORD), ("hWnd", W.HWND), ("uID", W.UINT),
        ("uFlags", W.UINT), ("uCallbackMessage", W.UINT), ("hIcon", W.HICON),
        ("szTip", W.WCHAR * 128), ("dwState", W.DWORD), ("dwStateMask", W.DWORD),
        ("szInfo", W.WCHAR * 256), ("uVersion", W.UINT),
        ("szInfoTitle", W.WCHAR * 64), ("dwInfoFlags", W.DWORD),
        ("guidItem", C.c_byte * 16), ("hBalloonIcon", W.HICON),
    ]


class _IconInfo(C.Structure):
    _fields_ = [("icon", W.BOOL), ("hotX", W.DWORD), ("hotY", W.DWORD),
                ("mask", W.HBITMAP), ("color", W.HBITMAP)]


def _api(dll, name, result, *args):
    fn = getattr(dll, name)
    fn.argtypes, fn.restype = args, result
    return fn


_module = _api(kernel, "GetModuleHandleW", W.HINSTANCE, W.LPCWSTR)
_find = _api(user, "FindWindowW", W.HWND, W.LPCWSTR, W.LPCWSTR)
_post = _api(user, "PostMessageW", W.BOOL, W.HWND, W.UINT, C.c_size_t, C.c_ssize_t)
_register = _api(user, "RegisterClassW", W.WORD, C.POINTER(_Class))
_unregister = _api(user, "UnregisterClassW", W.BOOL, W.LPCWSTR, W.HINSTANCE)
_created = _api(user, "RegisterWindowMessageW", W.UINT, W.LPCWSTR)("TaskbarCreated")
_create = _api(user, "CreateWindowExW", W.HWND, W.DWORD, W.LPCWSTR, W.LPCWSTR, W.DWORD,
               C.c_int, C.c_int, C.c_int, C.c_int, W.HWND, W.HMENU, W.HINSTANCE, C.c_void_p)
_destroy = _api(user, "DestroyWindow", W.BOOL, W.HWND)
_default = _api(user, "DefWindowProcW", C.c_ssize_t, W.HWND, W.UINT, C.c_size_t, C.c_ssize_t)
_tray = _api(shell, "Shell_NotifyIconW", W.BOOL, W.DWORD, C.POINTER(_IconData))
_popup = _api(user, "CreatePopupMenu", W.HMENU)
_append = _api(user, "AppendMenuW", W.BOOL, W.HMENU, W.UINT, C.c_size_t, W.LPCWSTR)
_track = _api(user, "TrackPopupMenu", W.UINT, W.HMENU, W.UINT, C.c_int, C.c_int,
              C.c_int, W.HWND, C.c_void_p)
_destroy_menu = _api(user, "DestroyMenu", W.BOOL, W.HMENU)
_cursor = _api(user, "GetCursorPos", W.BOOL, C.POINTER(W.POINT))
_foreground = _api(user, "SetForegroundWindow", W.BOOL, W.HWND)
_load_icon = _api(user, "LoadIconW", W.HICON, W.HINSTANCE, C.c_void_p)
_destroy_icon = _api(user, "DestroyIcon", W.BOOL, W.HICON)
_create_icon = _api(user, "CreateIconIndirect", W.HICON, C.POINTER(_IconInfo))
_bitmap = _api(gdi, "CreateBitmap", W.HBITMAP, C.c_int, C.c_int, W.UINT, W.UINT, C.c_void_p)
_delete = _api(gdi, "DeleteObject", W.BOOL, W.HANDLE)


def notify(action="settings"):
    """Return whether the tray exists on this desktop. Ping never posts a message."""
    if action != "ping" and action not in _ACTIONS:
        raise ValueError(action)
    hwnd = _find(CLASS_NAME, None)
    if hwnd and action != "ping":
        _post(hwnd, _ACTIONS[action], 0, 0)
    return bool(hwnd)


def _graph_icon(enabled):
    """A small frame-time graph. A missing optional Pillow falls back to a shared icon."""
    color = mask = None
    try:
        from PIL import Image, ImageDraw
        im = Image.new("RGBA", (32, 32))
        draw = ImageDraw.Draw(im)
        accent = "#6af4b3" if enabled else "#9ba8b7"
        draw.rounded_rectangle((1, 2, 30, 29), radius=6, fill="#112434", outline=accent, width=2)
        draw.line([(4, 18), (9, 18), (13, 10), (18, 23), (22, 14), (27, 14)],
                  fill=accent, width=3, joint="curve")
        if not enabled:
            draw.line([(7, 6), (25, 25)], fill="#f4f4f4", width=3)
        pixels = im.tobytes("raw", "BGRA")
        color = _bitmap(32, 32, 1, 32, pixels)
        mask = _bitmap(32, 32, 1, 1, bytes(128))
        if color and mask:
            return _create_icon(C.byref(_IconInfo(1, 0, 0, mask, color)))
    except (ImportError, OSError, ValueError, TypeError):
        pass
    finally:
        if color:
            _delete(color)
        if mask:
            _delete(mask)
    return None


class Tray:
    def __init__(self, root, on_settings, on_toggle, on_exit):
        self.root = root
        self._handlers = dict(settings=on_settings, toggle=on_toggle, exit=on_exit)
        self._instance = _module(None)
        self._closed = self._added = False
        self._visible = True
        self._menu_open = False
        self._tip = ""
        self._last_click = -1.0
        self._pending = []
        self._timer = None
        self._icons = {}
        self._callback = _WNDPROC(self._proc)  # Keep alive until DestroyWindow returns.
        self._class = _Class()
        self._class.lpfnWndProc = self._callback
        self._class.hInstance = self._instance
        self._class.lpszClassName = CLASS_NAME
        if not _register(C.byref(self._class)):
            raise C.WinError(C.get_last_error())
        # Hidden top-level WS_EX_TOOLWINDOW receives TaskbarCreated broadcasts.
        # No Tk window is subclassed or modified.
        self.hwnd = _create(0x80, CLASS_NAME, "FrameHUD", 0x80000000, 0, 0, 0, 0,
                            None, None, self._instance, None)
        if not self.hwnd:
            code = C.get_last_error()
            _unregister(CLASS_NAME, self._instance)
            raise C.WinError(code)
        try:
            self._icons = {True: _graph_icon(True), False: _graph_icon(False)}
            self._fallback = _load_icon(None, 32512)
            self._data = _IconData()
            self._data.cbSize = C.sizeof(_IconData)
            self._data.hWnd, self._data.uID = self.hwnd, 1
            # Keep the default shell notification behavior (WM_LBUTTONUP / WM_RBUTTONUP).
            self._data.uFlags, self._data.uCallbackMessage = 7, _CALLBACK
            self._retry = 0.0
            self.update("FrameHUD · 单击设置，右键菜单", True)
            self._timer = root.after(65, self._dispatch)
        except BaseException:
            self.close()
            raise

    def _proc(self, hwnd, msg, wp, lp):
        if not self._closed:
            if msg in _NAMES:
                self._pending.append(_NAMES[msg])
                return 0
            if msg == _CALLBACK:
                if lp == 0x202:  # WM_LBUTTONUP
                    now = time.monotonic()
                    if now - self._last_click > .35:
                        self._pending.append("settings")
                    self._last_click = now
                elif lp == 0x205 and not self._menu_open:  # WM_RBUTTONUP
                    self._menu(hwnd)
                return 0
            if _created and msg == _created:
                self._added = False
                self._retry = 0.0
                return 0
            if msg == 0x10:  # WM_CLOSE
                self._pending.append("exit")
                return 0
        return _default(hwnd, msg, wp, lp)

    def _menu(self, hwnd):
        menu = _popup()
        if not menu:
            return
        self._menu_open = True
        try:
            _append(menu, 0, 1, "设置…")
            _append(menu, 0, 2, "隐藏浮层" if self._visible else "显示浮层")
            _append(menu, 0x800, 0, None)
            _append(menu, 0, 3, "退出")
            pos = W.POINT()
            _cursor(C.byref(pos))
            _foreground(hwnd)
            cmd = _track(menu, 0x182, pos.x, pos.y, 0, hwnd, None)
            _post(hwnd, 0, 0, 0)
            if 1 <= cmd <= 3:
                self._pending.append(("settings", "toggle", "exit")[cmd - 1])
        finally:
            _destroy_menu(menu)
            self._menu_open = False

    def _dispatch(self):
        # Leave the native window procedure before calling any Tk functions.
        if self._closed:
            return
        self._timer = self.root.after(65, self._dispatch)
        if not self._added and time.monotonic() >= self._retry:
            self._apply()
        if not self._menu_open and self._pending:
            self._handlers[self._pending.pop(0)]()

    def _apply(self):
        self._data.hIcon = self._icons.get(self._visible) or self._fallback
        self._data.szTip = self._tip
        if self._added and _tray(1, C.byref(self._data)):  # NIM_MODIFY
            return
        self._added = bool(_tray(0, C.byref(self._data)))  # NIM_ADD
        self._retry = time.monotonic() + 2.0

    def update(self, text, visible):
        if self._closed:
            return
        tip = str(text or "FrameHUD").replace("\x00", "").encode("utf-16-le")[:254].decode("utf-16-le", "ignore")
        if (tip, bool(visible)) == (self._tip, self._visible):
            return
        self._tip, self._visible = tip, bool(visible)
        self._apply()

    def close(self):
        if self._closed:
            return
        self._closed = True
        if self._timer is not None:
            try:
                self.root.after_cancel(self._timer)
            except (RuntimeError, ValueError):
                pass
            self._timer = None
        if self._added:
            _tray(2, C.byref(self._data))  # NIM_DELETE
        _destroy(self.hwnd)
        _unregister(CLASS_NAME, self._instance)
        for icon in self._icons.values():
            if icon:
                _destroy_icon(icon)
        self._icons.clear()
        self._pending.clear()
        self._handlers.clear()
