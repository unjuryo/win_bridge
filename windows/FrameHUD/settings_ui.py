"""Optional Windows-side FrameHUD settings. The Mac and tray share control.py."""
import ctypes as C
from ctypes import wintypes as W
import tkinter as tk
from tkinter import messagebox

from control import DEFAULT, OPTIONS, COLORS, valid, save

# Tuple order is the order saved to the Mac/Windows shared schema.
_METRICS = (
    ('avg', '平均 FPS'), ('low', '1% Low'), ('frameTime', '帧时间'),
    ('gpu', 'GPU 占用'), ('gpuTemp', 'GPU 温度'), ('gpuPower', 'GPU 功耗'),
    ('gpuClock', '核心频率'), ('vram', '显存占用'), ('memClock', '显存频率'),
    ('fan', '风扇转速'), ('enc', '编码器占用'), ('dec', '解码器占用'),
    ('cpu', 'CPU 占用'), ('cpuClock', 'CPU 频率'), ('ram', '内存占用'),
)
_FIELDS = (
    ('layout', '布局', ''), ('corner', '显示位置', ''),
    ('size', '字号', ' px'), ('margin', '边距', ' px'),
    ('accent', '强调色', ''), ('opacity', '文字不透明度', '%'),
    ('window', '统计窗口', ' 秒'), ('refresh', '刷新间隔', ' ms'),
)
_BG, _BOX, _IDLE, _HOVER = '#0f1823', '#182636', '#243549', '#31465e'
_INK, _SUB, _MINT = '#f6f9fc', '#acbed1', '#64f6ca'


def _display(win):
    # FrameHUD already enables per-monitor DPI awareness before importing Tk.
    left, top, width, height = 0, 0, win.winfo_screenwidth(), win.winfo_screenheight()
    dpi = win.winfo_fpixels('1i')
    try:
        api = C.windll.user32
        work = W.RECT()
        if api.SystemParametersInfoW(0x30, 0, C.byref(work), 0):  # SPI_GETWORKAREA
            left, top = work.left, work.top
            width, height = work.right - left, work.bottom - top
        dpi = api.GetDpiForWindow(W.HWND(win.winfo_id())) or dpi
    except (AttributeError, OSError, C.ArgumentError):
        pass
    # Pixel fonts and spacing scale together. Cap large Windows text scaling on
    # short displays so the save row stays inside the desktop work area.
    scale = min(max(1.0, dpi / 96, height / 1500), width / 710, height / 820, 2.5)
    return left, top, width, height, scale


def show_settings(app):
    if app.form and app.form.winfo_exists():
        app.form.deiconify()
        app.form.lift()
        app.form.focus_force()
        return

    win = app.form = tk.Toplevel(app.root)
    win.withdraw()
    win.title('FrameHUD  ·  性能浮层')
    win.configure(bg=_BG)
    win.resizable(False, False)
    left, top, width, height, scale = _display(win)
    px = lambda value: max(1, round(value * scale))
    font = lambda size, bold=False: ('Microsoft YaHei UI', -px(size), 'bold' if bold else 'normal')

    def label(parent, text, size=13, color=_INK, bold=False, **kw):
        return tk.Label(parent, text=text, anchor='w', bg=parent['bg'], fg=color,
                        font=font(size, bold), bd=0, padx=0, pady=0, **kw)

    def button(parent, title, command, primary=False):
        return tk.Button(parent, text=title, command=command, bd=0, relief='flat',
                         font=font(13, primary), cursor='hand2', highlightthickness=0,
                         bg=_MINT if primary else _IDLE, fg=_BG if primary else _INK,
                         activebackground='#9ff9df' if primary else _HOVER,
                         activeforeground=_BG if primary else _INK,
                         padx=px(16), pady=px(7))

    def card():
        area = tk.Frame(win, bg=_BOX, padx=px(15), pady=px(12))
        area.pack(fill='x', padx=px(22), pady=(0, px(12)))
        return area

    header = tk.Frame(win, bg=_BG)
    header.pack(fill='x', padx=px(24), pady=(px(17), px(12)))
    label(header, 'FRAMEHUD     /     WINDOWS', 11, _MINT, True).pack(anchor='w')
    label(header, '全局性能监控', 22, _INK, True).pack(anchor='w', pady=(px(3), px(4)))
    label(header, '自动跟随前台应用。FPS 按主机提交帧统计，可能包含生成帧。', 12, _SUB).pack(anchor='w')

    box = card()
    box.grid_columnconfigure(1, weight=1)
    body = tk.Frame(box, bg=_BOX)
    body.grid(row=1, column=0, columnspan=3, sticky='ew', pady=px(6))
    for col in range(3):
        body.grid_columnconfigure(col, weight=1, uniform='metrics')
    label(box, '显示指标', 15, _INK, True).grid(row=0, column=0, sticky='w')
    summary = label(box, '', 12, _SUB)
    summary.grid(row=0, column=1, sticky='w', padx=px(11))
    picks, chips, vars_, menus = {}, {}, {}, {}

    def redraw():
        selected = sum(v.get() for v in picks.values())
        color = COLORS[vars_['accent'].get()]
        summary.configure(text=f'已选 {selected} / {len(_METRICS)}' if selected else '请至少选择一项',
                          fg=_SUB if selected else '#ffb589')
        for key, name in _METRICS:
            flag = picks[key].get()
            chips[key].configure(text=('✓   ' if flag else '＋   ') + name,
                                 fg=color if flag else _SUB,
                                 activeforeground=color if flag else _INK)
        for key, title, unit in _FIELDS:
            menus[key].configure(text=f'{vars_[key].get()}{unit}   ▾',
                                 fg=color if key == 'accent' else _INK)

    def select_all():
        for v in picks.values():
            v.set(True)
        redraw()

    select = button(box, '全选', select_all)
    select.configure(padx=px(10), pady=px(3), font=font(12))
    select.grid(row=0, column=2, sticky='e')
    for i, (key, name) in enumerate(_METRICS):
        row, col = divmod(i, 3)
        var = picks[key] = tk.BooleanVar(win, value=key in app.cfg.get('metrics', ()))
        chip = chips[key] = tk.Checkbutton(
            body, text=name, variable=var, indicatoron=False, anchor='w', command=redraw,
            font=font(13), cursor='hand2', bd=0, relief='flat', offrelief='flat',
            bg=_IDLE, selectcolor='#204841', activebackground=_HOVER,
            padx=px(11), pady=px(6), highlightthickness=0)
        chip.grid(row=row, column=col, sticky='ew', padx=px(3), pady=px(3))

    label(box, '1% Low 需要至少 100 个帧间隔。CPU 动态频率不可用时显示横线（—）。',
          12, _SUB).grid(row=2, column=0, columnspan=3, sticky='w')

    options = card()
    label(options, '外观与采样', 15, _INK, True).grid(row=0, column=0, columnspan=4,
                                                     sticky='w', pady=(0, px(5)))
    for col in (1, 3):
        options.grid_columnconfigure(col, weight=1, uniform='values')
    for i, (key, title, unit) in enumerate(_FIELDS):
        row, col = 1 + i // 2, (i % 2) * 2
        var = vars_[key] = tk.StringVar(win, value=app.cfg.get(key, DEFAULT[key]))
        label(options, title, 13, _SUB).grid(row=row, column=col, sticky='w',
                                              padx=(px(24) if col else 0, px(14)))
        field = menus[key] = tk.Menubutton(
            options, bg=_IDLE, fg=_INK, bd=0, relief='flat', anchor='center',
            activebackground=_HOVER, activeforeground=_INK, direction='below',
            font=font(13), width=15, padx=px(6), pady=px(5), takefocus=True,
            cursor='hand2', indicatoron=False, highlightthickness=0)
        menu = tk.Menu(field, tearoff=False, font=font(13))
        for opt in OPTIONS[key]:
            menu.add_radiobutton(label=f'{opt}{unit}', variable=var, value=opt, command=redraw)
        field.configure(menu=menu)
        field.grid(row=row, column=col + 1, sticky='ew', pady=px(3))

    foot = tk.Frame(win, bg=_BG)
    foot.pack(fill='x', padx=px(22), pady=(0, px(17)))
    label(foot, '', 12, _MINT, textvariable=app.status, width=53).pack(
        anchor='w', fill='x', pady=(0, px(10)))

    def close(event=None):
        if app.form is win:
            app.form = None
        win.destroy()

    def defaults():
        for key, var in picks.items():
            var.set(key in DEFAULT['metrics'])
        for key, var in vars_.items():
            var.set(DEFAULT[key])
        redraw()

    def apply():
        selected = [key for key, _ in _METRICS if picks[key].get()]
        if not selected:
            messagebox.showwarning('FrameHUD', '请至少选择一项显示指标。', parent=win)
            return
        try:
            cfg = {key: type(DEFAULT[key])(v.get()) for key, v in vars_.items()}
            cfg['metrics'] = selected
            cfg = valid(cfg)
            save(cfg)
        except (TypeError, ValueError):
            messagebox.showwarning('FrameHUD', '设置无效，请检查选项后重试。', parent=win)
            return
        except OSError:
            messagebox.showerror('FrameHUD', '保存失败，请检查设置目录的写入权限。', parent=win)
            return
        app.cfg = cfg
        app.enabled = True
        app.next_draw = app.next_tip = 0
        app.panel.hide()
        close()

    button(foot, '恢复默认', defaults).pack(side='left')
    button(foot, '保存并启用', apply, True).pack(side='right')
    button(foot, '取消', close).pack(side='right', padx=px(8))
    win.protocol('WM_DELETE_WINDOW', close)
    win.bind('<Escape>', close)
    redraw()
    win.update_idletasks()
    x = left + max(0, (width - win.winfo_reqwidth()) // 2)
    y = top + max(0, (height - win.winfo_reqheight() - px(34)) // 2)
    win.geometry(f'+{x}+{y}')
    win.deiconify()
    win.lift()
    win.focus_force()
