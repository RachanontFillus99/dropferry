"""The small ferry next to the clock: shows that Dropferry is running. A click opens the window, a right click a menu.
Only Windows' own functions, so there is nothing extra to install."""
import ctypes
import threading
from ctypes import wintypes as w

ADD, DELETE = 0, 2
CLICKED = 0x8000 + 1  # a number of our own, for what happens on the icon
CLOSE, LEFT_UP, RIGHT_UP = 0x0010, 0x0202, 0x0205


class Tray:
    def __init__(self, picture, tip, menu):
        """`menu` is a list of (function that gives the text, function). A plain click does the first one."""
        self.picture, self.tip, self.menu = str(picture), tip, menu
        self.window, self.ready = None, threading.Event()

    def start(self):
        threading.Thread(target=self.run, daemon=True).start()

    def stop(self):
        """Without this the icon would stay until the mouse passes over it."""
        if self.window:
            self.user.SendMessageTimeoutW(self.window, CLOSE, 0, 0, 0, 1000, None)

    def run(self):
        Procedure = ctypes.WINFUNCTYPE(ctypes.c_ssize_t, w.HWND, w.UINT, w.WPARAM, w.LPARAM)

        class Kind(ctypes.Structure):
            _fields_ = [("style", w.UINT), ("procedure", Procedure), ("extra1", ctypes.c_int), ("extra2", ctypes.c_int),
                        ("program", w.HINSTANCE), ("icon", w.HICON), ("cursor", w.HANDLE), ("brush", w.HBRUSH),
                        ("menu", w.LPCWSTR), ("name", w.LPCWSTR)]

        class Icon(ctypes.Structure):
            _fields_ = [("size", w.DWORD), ("window", w.HWND), ("id", w.UINT), ("flags", w.UINT), ("message", w.UINT),
                        ("icon", w.HICON), ("tip", w.WCHAR * 128), ("state", w.DWORD), ("mask", w.DWORD),
                        ("info", w.WCHAR * 256), ("version", w.UINT), ("title", w.WCHAR * 64), ("info_flags", w.DWORD),
                        ("guid", ctypes.c_byte * 16), ("balloon", w.HICON)]
        # Own copies, so that these types do not disturb other users of the same functions.
        user, shell, kernel = self.user, _, _ = [ctypes.WinDLL(n) for n in ("user32", "shell32", "kernel32")]
        user.DefWindowProcW.restype = ctypes.c_ssize_t
        user.DefWindowProcW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]
        user.CreateWindowExW.restype = w.HWND
        user.CreateWindowExW.argtypes = [w.DWORD, w.LPCWSTR, w.LPCWSTR, w.DWORD, *[ctypes.c_int] * 4, w.HWND, w.HMENU, w.HINSTANCE, w.LPVOID]
        user.LoadImageW.restype = w.HANDLE
        user.LoadImageW.argtypes = [w.HINSTANCE, w.LPCWSTR, w.UINT, ctypes.c_int, ctypes.c_int, w.UINT]
        user.CreatePopupMenu.restype = w.HMENU
        user.AppendMenuW.argtypes = [w.HMENU, w.UINT, ctypes.c_size_t, w.LPCWSTR]
        user.TrackPopupMenu.argtypes = [w.HMENU, w.UINT, ctypes.c_int, ctypes.c_int, ctypes.c_int, w.HWND, w.LPVOID]
        user.DestroyMenu.argtypes = [w.HMENU]
        user.SetForegroundWindow.argtypes = user.DestroyWindow.argtypes = [w.HWND]
        user.PostMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]
        user.SendMessageTimeoutW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM, w.UINT, w.UINT, w.LPVOID]
        user.GetMessageW.argtypes = [w.LPMSG, w.HWND, w.UINT, w.UINT]
        user.DispatchMessageW.argtypes = [w.LPMSG]
        user.RegisterClassW.argtypes = [ctypes.POINTER(Kind)]
        shell.Shell_NotifyIconW.argtypes = [w.DWORD, ctypes.POINTER(Icon)]
        kernel.GetModuleHandleW.restype = w.HMODULE
        kernel.GetModuleHandleW.argtypes = [w.LPCWSTR]
        restarted = user.RegisterWindowMessageW("TaskbarCreated")
        program = kernel.GetModuleHandleW(None)
        side = user.GetSystemMetrics(49)
        icon = Icon(size=ctypes.sizeof(Icon), id=1, flags=1 | 2 | 4, message=CLICKED, tip=self.tip[:127],
                    icon=user.LoadImageW(None, self.picture, 1, side, side, 0x10))

        def show():
            # At login the taskbar may not be there yet; then "TaskbarCreated" follows.
            self.shown = bool(shell.Shell_NotifyIconW(ADD, ctypes.byref(icon)))

        def choose(window):
            menu, spot = user.CreatePopupMenu(), w.POINT()
            for number, (text, _) in enumerate(self.menu, 1):
                user.AppendMenuW(menu, 0, number, text())
            user.GetCursorPos(ctypes.byref(spot))
            user.SetForegroundWindow(window)  # or the menu would stay when somebody clicks elsewhere
            number = user.TrackPopupMenu(menu, 0x100 | 0x2, spot.x, spot.y, 0, window, None)
            user.PostMessageW(window, 0, 0, 0)
            user.DestroyMenu(menu)
            if number:
                self.do(number - 1)

        def procedure(window, message, wide, long):
            if message == CLICKED and long == LEFT_UP:
                self.do(0)
            elif message == CLICKED and long == RIGHT_UP:
                choose(window)
            elif message == restarted:
                show()
            elif message == CLOSE:
                shell.Shell_NotifyIconW(DELETE, ctypes.byref(icon))
                user.DestroyWindow(window)
                user.PostQuitMessage(0)
            else:
                return user.DefWindowProcW(window, message, wide, long)
            return 0

        kind = Kind(procedure=Procedure(procedure), program=program, name="DropferryTray")
        user.RegisterClassW(ctypes.byref(kind))
        self.window = icon.window = user.CreateWindowExW(0, kind.name, "Dropferry tray", 0, 0, 0, 0, 0, None, None, program, None)
        show()
        self.ready.set()
        message = w.MSG()
        while user.GetMessageW(ctypes.byref(message), None, 0, 0) > 0:
            user.DispatchMessageW(ctypes.byref(message))
        self.window = None
        user.UnregisterClassW(kind.name, w.HINSTANCE(program))

    def do(self, number):
        # Not in this thread, or the icon would hang for as long as it takes.
        threading.Thread(target=self.menu[number][1], daemon=True).start()
